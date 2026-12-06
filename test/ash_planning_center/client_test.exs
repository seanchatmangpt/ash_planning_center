defmodule AshPlanningCenter.ClientTest do
  use ExUnit.Case, async: false

  alias AshPlanningCenter.Client.Error

  setup do
    client = Application.get_env(:ash_planning_center, :client)
    auth = Application.get_env(:ash_planning_center, :auth)

    on_exit(fn ->
      restore_env(:client, client)
      restore_env(:auth, auth)
    end)

    :ok
  end

  test "default transport refuses before network access when authentication is absent" do
    Application.delete_env(:ash_planning_center, :client)
    Application.delete_env(:ash_planning_center, :auth)

    assert {:error, %Error{reason: :missing_auth}} =
             AshPlanningCenter.request(:get, "/people/v2/people")
  end

  test "query context client takes precedence over the globally configured client" do
    Application.put_env(:ash_planning_center, :client, __MODULE__.FailingClient)

    assert {:ok, %AshPlanningCenter.Client.Response{status: 200}} =
             AshPlanningCenter.request(:get, "/people/v2/people",
               context: %{planning_center_client: AshPlanningCenter.TestClient}
             )

    assert_receive {:planning_center_request, :get, "/people/v2/people", _opts}
  end

  test "public request boundary refuses mutations without invoking transport" do
    Application.put_env(:ash_planning_center, :client, __MODULE__.FailingClient)

    assert {:error, %Error{reason: {:unsupported_operation, :post}}} =
             AshPlanningCenter.request(:post, "/people/v2/people", body: %{})
  end

  describe "hardened default transport (real loopback listener)" do
    setup do
      keys = [:base_url, :allow_insecure_base_url, :allowed_hosts, :max_body_bytes]
      saved = Enum.map(keys, &{&1, Application.get_env(:ash_planning_center, &1)})

      Application.delete_env(:ash_planning_center, :client)
      Application.put_env(:ash_planning_center, :auth, {:bearer, "tok"})
      Application.put_env(:ash_planning_center, :allow_insecure_base_url, true)

      on_exit(fn -> Enum.each(saved, fn {k, v} -> restore_env(k, v) end) end)
      :ok
    end

    test "3xx is refused and the redirect target receives no connection" do
      {target, target_port} = listen()
      {origin, origin_port} = listen()

      serve_once(
        origin,
        "HTTP/1.1 302 Found\r\nlocation: http://127.0.0.1:#{target_port}/x\r\n" <>
          "content-length: 0\r\nconnection: close\r\n\r\n"
      )

      point_at(origin_port)

      assert {:error, %Error{reason: :redirect_refused, status: 302}} =
               AshPlanningCenter.request(:get, "/people/v2/people")

      assert {:error, :timeout} = :gen_tcp.accept(target, 300)
    end

    test "body over the cap yields :body_too_large" do
      {l, port} = listen()
      body = String.duplicate("a", 5_000)
      serve_once(l, ok_response(body))
      point_at(port)
      Application.put_env(:ash_planning_center, :max_body_bytes, 1_000)

      assert {:error, %Error{reason: :body_too_large}} =
               AshPlanningCenter.request(:get, "/people/v2/people")
    end

    test "under-cap JSON body is decoded" do
      {l, port} = listen()
      serve_once(l, ok_response(~s({"data":[{"id":"1"}]})))
      point_at(port)

      assert {:ok, %AshPlanningCenter.Client.Response{status: 200, body: %{"data" => [%{"id" => "1"}]}}} =
               AshPlanningCenter.request(:get, "/people/v2/people")
    end

    test "insecure scheme and non-allowlisted host are refused" do
      Application.put_env(:ash_planning_center, :allow_insecure_base_url, false)

      Application.put_env(:ash_planning_center, :base_url, "http://api.planningcenteronline.com")

      assert {:error, %Error{reason: {:invalid_base_url, :insecure_scheme}}} =
               AshPlanningCenter.request(:get, "/people/v2/people")

      Application.put_env(:ash_planning_center, :base_url, "https://evil.example.com")

      assert {:error, %Error{reason: {:invalid_base_url, :host_not_allowed}}} =
               AshPlanningCenter.request(:get, "/people/v2/people")
    end

    defp point_at(port),
      do: Application.put_env(:ash_planning_center, :base_url, "http://127.0.0.1:#{port}")

    defp ok_response(body) do
      "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n" <>
        "content-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n" <> body
    end

    defp listen do
      {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
      {:ok, port} = :inet.port(l)
      on_exit(fn -> :gen_tcp.close(l) end)
      {l, port}
    end

    defp serve_once(listener, response) do
      spawn_link(fn ->
        with {:ok, s} <- :gen_tcp.accept(listener, 5_000) do
          _ = recv_head(s, "")
          :gen_tcp.send(s, response)
          :gen_tcp.close(s)
        end
      end)
    end

    defp recv_head(s, acc) do
      if String.contains?(acc, "\r\n\r\n") do
        acc
      else
        case :gen_tcp.recv(s, 0, 5_000) do
          {:ok, data} -> recv_head(s, acc <> data)
          _ -> acc
        end
      end
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:ash_planning_center, key)
  defp restore_env(key, value), do: Application.put_env(:ash_planning_center, key, value)

  defmodule FailingClient do
    @behaviour AshPlanningCenter.Client

    @impl true
    def request(_method, _path, _opts), do: raise("global client should not be called")
  end
end
