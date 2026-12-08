# ash_planning_center

`ash_planning_center` is an Elixir library that presents Planning Center as Ash
resources: a remote Planning Center entity is an `Ash.Resource`, and network
access happens inside manual Ash actions (mix.exs `description`: "Ash-native
resources and actions over the Planning Center API"). Planning Center remains
the remote system of record; callers use the normal Ash resource and domain
interface. The repository's own `README.md` at HEAD describes this as Ash's
supported external-API pattern; no Ash framework document is in the tree to
check that against. The public domain is
`AshPlanningCenter.Domain` (`lib/ash_planning_center/domain.ex`), and the
request boundary in `lib/ash_planning_center.ex` is observation-only: only GET
is admitted, and any other method returns `{:unsupported_operation, method}`
without invoking the transport.

## Architecture

```text
Planning Center JSON:API
          |
          v
AshPlanningCenter.Client (transport; default Req implementation)
          |
          v
AshPlanningCenter.JSONAPI (document decoder)
          |
          v
manual Ash.Resource actions (lib/ash_planning_center/people/person.ex)
          |
          v
AshPlanningCenter.People.Person (generated projection of the OpenAPI schema)
          |
          v
AshPlanningCenter.Domain
```

The transport and JSON:API decoder are generic. Product-specific endpoint
semantics live in the Ash resources and their manual actions. The generated
resource is only a projection: `AshPlanningCenter.OpenAPI`
(`lib/ash_planning_center/open_api.ex`) fetches the pinned Planning Center
People OpenAPI document (version `2026-06-04`, schema key
`person_attributes`), validates it, and writes it to a Turtle graph, which
`ggen_igniter` then projects through the pack under
`priv/ggen/planning-center-people/`.

| Module | Role |
| --- | --- |
| `AshPlanningCenter` | public request boundary; GET only |
| `AshPlanningCenter.Client` | client behaviour plus `Req`, `Response`, `Error` modules |
| `AshPlanningCenter.JSONAPI` | JSON:API document to Ash struct projection |
| `AshPlanningCenter.OpenAPI` | pinned OpenAPI fetch, validation, Turtle uplift |
| `AshPlanningCenter.People.Person` | generated resource (`generated/people/person.ex`, do not edit) |
| `AshPlanningCenter.People.Person.Read` / `.Get` | manual read actions |
| `AshPlanningCenter.Domain` | `list_people/1` and `get_person/2` |
| `Mix.Tasks.AshPlanningCenter.Generate` | `mix ash_planning_center.generate` |

## Current boundary

| Surface | Standing |
| --- | --- |
| JSON:API document decoding | implemented; covered by fake-transport tests |
| Personal Access Token/basic authentication | implemented; live account verification still required |
| OAuth bearer authentication | implemented; live account verification still required |
| People list/get | implemented; live account verification still required |
| Ash filtering over bounded People reads | implemented by bounded remote scanning |
| Ash sorting | `UNSUPPORTED` until a semantics-preserving translation exists |
| Planning Center writes | `UNSUPPORTED`; the public boundary refuses non-GET |
| Other Planning Center products | extension points only |

`UNKNOWN` live-account behavior is not promoted to `ALIVE` by mocked transport
or compilation alone.

## Requirements

mix.exs pins `elixir: "~> 1.19"`. CI (`.github/workflows/ci.yml`) runs on OTP
28.1 / Elixir 1.19.0. Runtime dependencies are `ash ~> 3.0 and >= 3.38.0`,
`req ~> 0.7.4`, and `jason ~> 1.4`; `ggen_igniter` is a dev/test-only
dependency pinned to a git ref.

## Installation

```elixir
def deps do
  [
    {:ash_planning_center, github: "seanchatmangpt/ash_planning_center"}
  ]
end
```

mix.exs `package/0` lists the `MIT` license (see `LICENSE`), the GitHub link,
and the packaged files `lib mix.exs README.md LICENSE`.

## Authentication

The repository's own `README.md` states that Planning Center supports Personal
Access Tokens for single-organization tools and OAuth bearer tokens for
third-party integrations. No Planning Center document is in the tree, so that
is the upstream README's claim, not something verified here. What the tree
shows is that `auth_header/0` in `lib/ash_planning_center/client.ex` admits
`{:basic, application_id, secret}` and `{:bearer, token}`. Configure one of
the following at runtime:

```elixir
config :ash_planning_center,
  auth: {:basic, System.fetch_env!("PCO_APPLICATION_ID"), System.fetch_env!("PCO_SECRET")}
```

or:

```elixir
config :ash_planning_center,
  auth: {:bearer, System.fetch_env!("PCO_ACCESS_TOKEN")}
```

With no `:auth` set, a request fails with `{:error, %Error{reason: :missing_auth}}`.

## Base URL and transport hardening

The default base URL is `https://api.planningcenteronline.com`. The Req client
(`AshPlanningCenter.Client.Req`, `lib/ash_planning_center/client.ex`) enforces:

- an `https` scheme, and a host in `:allowed_hosts` (default
  `["api.planningcenteronline.com"]`), otherwise
  `{:invalid_base_url, :insecure_scheme}` or `{:invalid_base_url, :host_not_allowed}`;
- no redirects: a 3xx is returned as `{:error, %Error{reason: :redirect_refused}}`;
- a response body cap, `:max_body_bytes` (default 5,000,000), otherwise `:body_too_large`.

To point at a controlled test service, set both `:base_url` and either
`:allowed_hosts` or `:allow_insecure_base_url: true` (the test suite does this
against a loopback listener). The caller-supplied `authorization` header is
dropped; only the configured `:auth` is sent.

## People

```elixir
people = AshPlanningCenter.Domain.list_people!()
person = AshPlanningCenter.Domain.get_person!("123")
```

`get_person/2` returns `nil` rather than raising when the record is missing
(`not_found_error?: false` in `AshPlanningCenter.Domain`).

Reads default to 25 results and an explicit `Ash.Query.limit/2` above 100 adds
the error "People reads are bounded to at most 100 results" (the `prepare` in
`generated/people/person.ex`). The manual read (`Person.Read`) scans remote
pages of up to 100 records when an Ash filter must be evaluated locally, and
stops with `{:scan_limit_exceeded, 1000}` once the scan reaches 1,000 remote
records. Server-side query parameters can be passed through unchanged via the
`:remote_params` action argument: `normalize_params/1` in
`lib/ash_planning_center/people/person.ex` stringifies keys and the map is
sent as Req `:params`. The `where[status]` key in the example below is copied
from the repository's `README.md`; its Planning Center meaning is not
verifiable from the tree, so confirm it against the live API before relying
on it.

```elixir
query =
  AshPlanningCenter.People.Person
  |> Ash.Query.for_read(:read, %{
    remote_params: %{"where[status]" => "active"}
  })
  |> Ash.Query.limit(50)

Ash.read!(query, domain: AshPlanningCenter.Domain)
```

Attributes that are not projected onto the resource are retained on the struct
in `remote_attributes`, `remote_relationships`, `links`, and `meta`.

## Development

There is no Justfile; the only alias in mix.exs `aliases/0` is `generate`,
which runs the `ash_planning_center.generate` task.

CI (`.github/workflows/ci.yml`, job `verify`) runs, in order: resolve
dependencies; `ash_planning_center.generate`; a `git diff --exit-code` on the
generated `person.ex`; the formatting check; then the steps titled "Compile"
(warnings as errors) and "Test" (the ExUnit suite). The exact commands are the
`run:` lines of that workflow.

`mix ash_planning_center.generate` (`lib/mix/tasks/ash_planning_center.generate.ex`)
fetches the pinned OpenAPI document, writes it to a Turtle graph in the system
temp directory, and delegates to `ggen_igniter.sync` with `--on-stale refuse`.
Pass `--input tmp/people-openapi.json` to replay an offline copy; it goes
through the same version and server checks as a live fetch. The generated
resource is committed, so CI fails if regeneration produces a diff.

Tests (12 ExUnit cases: `git show HEAD:<file> | grep -c 'test "'` gives 7 in
`test/ash_planning_center/client_test.exs` and 5 in
`test/ash_planning_center/people/person_test.exs`) inject a fake client through
`config :ash_planning_center, :client` or `context: %{planning_center_client: ...}`
on the query (`AshPlanningCenter.TestClient` in `test/test_helper.exs`). The
transport hardening cases use a real loopback TCP listener. No case contacts a
live Planning Center account.

## Testing in a consumer app

The client behaviour is `AshPlanningCenter.Client` with one callback,
`request(method, path, opts)`. A consumer can swap the transport globally with
`config :ash_planning_center, :client, MyClient` or per query through the
`:planning_center_client` context key; the context client wins over the global
one.

## DfCM extension rule

Expand in this order:

1. reuse the transport and decoder;
2. model the remote entity as an Ash resource;
3. add a manual action with an explicit bounded capability;
4. verify remote semantics with fixtures and then a real Planning Center
   account;
5. only after repeated semantics are observed, compose or extract a reusable
   data-layer/generator abstraction;
6. introduce writes only through an explicit authority, consequence, receipt,
   and replay boundary.

This keeps reversible read possibilities broad while preventing an observed
remote object from silently acquiring write authority.

## Repository status

| Item | Value |
| --- | --- |
| As-of commit | `cac3b5ef00c2` |
| Branch | `main` |
| Primary language | Elixir (`.ex`, 885 lines; `git ls-files '*.ex' \| xargs wc -l`) |
| Active source lines | 1,389 across `.ex`/`.exs`/`.eex`/`.yml` (885 + 368 + 85 + 51); `git ls-files '*.<ext>' \| xargs wc -l` per extension |
| Last commit | 2026-12-05 (`git log -1 --format=%cI`) |
| Status | active |
| Evidence | HEAD `cac3b5e` is dated 2026-12-05, 3 days before the 2026-12-08 sweep; README.md was last changed 2026-09-11 |

Notes on the tree: 29 tracked files (`git ls-tree -r --name-only HEAD | wc -l`).
The repository's own review notes live under `docs/jira/`; they are survey and
migration receipts, not a statement that the project is archived.
