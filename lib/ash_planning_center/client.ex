defmodule AshPlanningCenter.Client do
  @moduledoc """
  Transport boundary for Planning Center.

  A client can be replaced globally with `config :ash_planning_center, :client`
  or per Ash query by setting `:planning_center_client` in the query context.
  The latter keeps tests and higher-order compositions deterministic without
  mutating global configuration.
  """

  alias AshPlanningCenter.Client.{Error, Response}

  @type method :: :get | :post | :put | :patch | :delete
  @callback request(method(), String.t(), keyword()) ::
              {:ok, Response.t()} | {:error, Error.t()}

  @spec request(method(), String.t(), keyword()) ::
          {:ok, Response.t()} | {:error, Error.t()}
  def request(method, path, opts \\ []) do
    context = Keyword.get(opts, :context, %{}) || %{}

    client =
      context_client(context) ||
        Application.get_env(:ash_planning_center, :client, AshPlanningCenter.Client.Req)

    client.request(method, path, Keyword.delete(opts, :context))
  end

  defp context_client(context) when is_map(context), do: Map.get(context, :planning_center_client)
  defp context_client(_), do: nil
end

defmodule AshPlanningCenter.Client.Response do
  @moduledoc false

  @enforce_keys [:status, :body]
  defstruct [:status, :body, headers: %{}]

  @type t :: %__MODULE__{
          status: non_neg_integer(),
          body: term(),
          headers: term()
        }
end

defmodule AshPlanningCenter.Client.Error do
  @moduledoc false

  defexception [:message, :status, :body, :reason]

  @type t :: %__MODULE__{
          message: String.t(),
          status: non_neg_integer() | nil,
          body: term(),
          reason: term()
        }
end

defmodule AshPlanningCenter.Client.Req do
  @moduledoc false
  @behaviour AshPlanningCenter.Client

  alias AshPlanningCenter.Client.{Error, Response}

  @default_base_url "https://api.planningcenteronline.com"

  @impl true
  def request(method, path, opts) do
    with {:ok, auth_header} <- auth_header(),
         {:ok, base_url} <- base_url(),
         {:ok, full_url} <- url(base_url, path) do
      caller_headers =
        Enum.reject(Keyword.get(opts, :headers, []), fn {k, _} ->
          String.downcase(to_string(k)) == "authorization"
        end)

      request_opts =
        [
          method: method,
          url: full_url,
          params: Keyword.get(opts, :params, %{}),
          redirect: false,
          max_redirects: 0,
          compressed: false,
          into: capped_collector(max_body_bytes()),
          headers:
            [
              {"accept", "application/json"},
              auth_header
            ] ++ caller_headers
        ]
        |> maybe_put_json(Keyword.get(opts, :body))

      case Req.request(request_opts) do
        {:ok, %Req.Response{} = response} ->
          classify(response)

        {:error, reason} ->
          {:error,
           %Error{
             message: "Planning Center request failed",
             reason: reason
           }}
      end
    end
  end

  defp auth_header do
    case Application.get_env(:ash_planning_center, :auth) do
      {:basic, application_id, secret}
      when is_binary(application_id) and is_binary(secret) ->
        encoded = Base.encode64(application_id <> ":" <> secret)
        {:ok, {"authorization", "Basic " <> encoded}}

      {:bearer, token} when is_binary(token) ->
        {:ok, {"authorization", "Bearer " <> token}}

      nil ->
        {:error,
         %Error{
           message: "Planning Center authentication is not configured",
           reason: :missing_auth
         }}

      other ->
        {:error,
         %Error{
           message: "Planning Center authentication configuration is invalid",
           reason: {:invalid_auth, auth_shape(other)}
         }}
    end
  end

  defp auth_shape({kind, _, _}), do: {kind, :redacted, :redacted}
  defp auth_shape({kind, _}), do: {kind, :redacted}
  defp auth_shape(other), do: other

  @default_max_body_bytes 5_000_000
  @default_allowed_hosts ["api.planningcenteronline.com"]

  defp max_body_bytes do
    case Application.get_env(:ash_planning_center, :max_body_bytes, @default_max_body_bytes) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_max_body_bytes
    end
  end

  # Req 0.7 `into: fun` receives `{:data, chunk}` and `{req, resp}`, and returns
  # `{:cont | :halt, {req, resp}}`. The body is accumulated in `resp.private`.
  defp capped_collector(cap) do
    fn {:data, chunk}, {req, resp} ->
      acc = Req.Response.get_private(resp, :pc_body, [])
      size = Req.Response.get_private(resp, :pc_size, 0) + byte_size(chunk)

      if size > cap do
        {:halt, {req, Req.Response.put_private(resp, :pc_overflow, true)}}
      else
        resp =
          resp
          |> Req.Response.put_private(:pc_body, [chunk | acc])
          |> Req.Response.put_private(:pc_size, size)

        {:cont, {req, resp}}
      end
    end
  end

  defp classify(%Req.Response{} = response) do
    status = response.status

    cond do
      Req.Response.get_private(response, :pc_overflow, false) ->
        {:error,
         %Error{
           message: "Planning Center response body exceeded the configured cap",
           status: status,
           reason: :body_too_large
         }}

      status in 300..399 ->
        {:error,
         %Error{
           message: "Planning Center redirect refused (HTTP #{status})",
           status: status,
           reason: :redirect_refused
         }}

      status in 200..299 ->
        {:ok,
         %Response{
           status: status,
           body: collected_body(response),
           headers: response.headers
         }}

      true ->
        {:error,
         %Error{
           message: "Planning Center returned HTTP #{status}",
           status: status,
           body: response |> collected_body() |> truncate_body(),
           reason: :http_error
         }}
    end
  end

  defp collected_body(response) do
    raw =
      response
      |> Req.Response.get_private(:pc_body, [])
      |> Enum.reverse()
      |> IO.iodata_to_binary()

    case Jason.decode(raw) do
      {:ok, decoded} -> decoded
      {:error, _} -> raw
    end
  end

  defp base_url do
    base = Application.get_env(:ash_planning_center, :base_url, @default_base_url)

    if Application.get_env(:ash_planning_center, :allow_insecure_base_url, false) == true do
      {:ok, String.trim_trailing(base, "/")}
    else
      allowed = Application.get_env(:ash_planning_center, :allowed_hosts, @default_allowed_hosts)

      case URI.parse(base) do
        %URI{scheme: "https", host: host} when is_binary(host) ->
          if host in allowed,
            do: {:ok, String.trim_trailing(base, "/")},
            else: invalid_base(:host_not_allowed)

        _ ->
          invalid_base(:insecure_scheme)
      end
    end
  end

  defp invalid_base(why) do
    {:error,
     %Error{
       message: "Planning Center base_url refused (#{why})",
       reason: {:invalid_base_url, why}
     }}
  end

  defp url(base_url, path) do
    trimmed = String.trim_leading(path, "/")

    if String.contains?(trimmed, "..") or String.contains?(trimmed, "://") or
         String.starts_with?(path, "//") do
      {:error,
       %Error{
         message: "Planning Center request path refused (traversal or absolute URL)",
         reason: :invalid_path
       }}
    else
      {:ok, base_url <> "/" <> trimmed}
    end
  end

  @max_error_body 2_048

  defp truncate_body(body) when is_binary(body) and byte_size(body) > @max_error_body,
    do: binary_part(body, 0, @max_error_body) <> "...[truncated]"

  defp truncate_body(body), do: body

  defp maybe_put_json(opts, nil), do: opts
  defp maybe_put_json(opts, body), do: Keyword.put(opts, :json, body)
end
