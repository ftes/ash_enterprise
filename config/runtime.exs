import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/ash_enterprise start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :ash_enterprise, AshEnterpriseWeb.Endpoint, server: true
end

# The audited deployment class (AshEnterprise.Security.AuditedDeployment).
# DEPLOYMENT_CLASS=audited refuses to boot, naming every problem, unless this is the
# production configuration, self-registration and the showcase's fault panel are off, and
# DEPLOYMENT_COMMIT is the full git sha of the commit it runs.
# Unset (dev, test, CI, a demo) checks nothing. Never keyed on MIX_ENV alone: an instance
# can run the dev configuration and hold real data, and declaring the class is what says so.
AshEnterprise.Security.AuditedDeployment.assert!(System.get_env(), config_env())

if AshEnterprise.Security.AuditedDeployment.class(System.get_env()) == :audited do
  config :ash_enterprise, :deployment_class, :audited
end

# The commit this deployment runs. An operated journey run is production evidence only
# when it ran at this commit (AshEnterprise.Journeys.EvidenceSink); unset, none is. An
# audited deployment must set it (checked above); any other may leave it unset.
if commit = System.get_env("DEPLOYMENT_COMMIT") do
  config :ash_enterprise, :deployment_commit, commit
end

# The deployment's feature-flag kill switch (ADR 0072): `FLAGS_OFF=key1,key2` turns those
# declared flags off in every tenant, whatever its rows say. Rows are not rewritten, so
# removing a key restores each tenant's choice. Not read under test.
if config_env() != :test do
  config :ash_enterprise, AshEnterprise.Flags.Catalogue,
    killed: AshEnterprise.Flags.Catalogue.parse_killed(System.get_env("FLAGS_OFF"))
end

# The directory of reviewed planning model artifacts (`<key>/<key>.mzn`, `<key>.mzc.mzn`,
# `validator.ex`). Deployment-owned and kept out of the repository: private models live elsewhere
# and are named here. Unset, no model can run.
if planning_model_dir = System.get_env("PLANNING_MODEL_DIR") do
  config :ash_enterprise, planning_model_dir: planning_model_dir
end

# The showcase's fault panel defaults per environment (on in dev and test, off in prod). An
# instance that runs the dev config but is shown to people turns it off with
# `SHOWCASE_FAULT_CONTROLS=false`; `true` turns it on, and only takes effect where the fault
# points were compiled in.
case System.get_env("SHOWCASE_FAULT_CONTROLS") do
  value when value in ~w(true 1) ->
    config :ash_enterprise, AshEnterprise.Showcase, fault_controls?: true

  value when value in ~w(false 0) ->
    config :ash_enterprise, AshEnterprise.Showcase, fault_controls?: false

  _ ->
    :ok
end

# Self-registration at /register (`AshEnterprise.Accounts.Changes.RefuseSelfRegistration`) is
# on in dev and off in a release. `SELF_REGISTRATION=false` turns it off on an instance that
# runs the dev config but is shown to people; `true` turns it on. Not read under test: the
# suite registers its users, and a developer's shell must not change that.
if config_env() != :test do
  case System.get_env("SELF_REGISTRATION") do
    value when value in ~w(true 1) -> config :ash_enterprise, self_registration?: true
    value when value in ~w(false 0) -> config :ash_enterprise, self_registration?: false
    _ -> :ok
  end
end

# The fixed seed password (`AshEnterprise.Platform.Seeder.default_password!/0`) is allowed in dev
# and refused in a release. `FIXED_SEED_PASSWORD=false` refuses it on an instance that runs the
# dev config but is shown to people, so its seed and demo runs need `--password-file`. There is
# no switch that allows it in a release. Not read under test, for the same reason as above.
if config_env() != :test and System.get_env("FIXED_SEED_PASSWORD") in ~w(false 0) do
  config :ash_enterprise, fixed_seed_password?: false
end

# The dev config signs cookies, sessions and tokens with secrets written in config/dev.exs, which
# anyone can read in this repository. An instance that runs the dev config but holds real data
# gives its own: `SECRET_KEY_BASE` (64 bytes or more; the keyset cursor key is derived from it, as
# in prod) and `TOKEN_SIGNING_SECRET` (32 bytes or more). A value that is set but short stops the
# boot. Unset, the dev defaults stand. Production reads both below and has no default.
if config_env() == :dev do
  if secret_key_base = System.get_env("SECRET_KEY_BASE") do
    if byte_size(secret_key_base) < 64,
      do: raise("SECRET_KEY_BASE is set but shorter than 64 bytes (mix phx.gen.secret)")

    config :ash_enterprise, AshEnterpriseWeb.Endpoint, secret_key_base: secret_key_base

    config :ash,
      keyset_signing_secret: AshEnterprise.Secrets.keyset_signing_secret(secret_key_base)
  end

  if token_signing_secret = System.get_env("TOKEN_SIGNING_SECRET") do
    if byte_size(token_signing_secret) < 32,
      do: raise("TOKEN_SIGNING_SECRET is set but shorter than 32 bytes (mix phx.gen.secret 32)")

    config :ash_enterprise, token_signing_secret: token_signing_secret
  end
end

# The pre-flight gate's System One rung (AST-79; docs/system-one/pre-flight-gate-system-one.md),
# dev only and off by default. AGENT_GATE_TENANT names the organisation whose judgment ledger
# records the gate's questions; setting it turns the rung on in the gate daemon. A deferred
# call is then put to the in-zone model, and answered ask until a person certifies the
# agent_gate_* band tables. The adapter's ASH_AGENT_GATE_TIMEOUT must exceed the timeout here.
if config_env() == :dev do
  if gate_tenant = System.get_env("AGENT_GATE_TENANT") do
    config :ash_enterprise, AshEnterprise.Quality.ToolCalls.Rung, tenant: gate_tenant

    config :ash_agent_tools, :gate,
      system_one: AshEnterprise.Quality.ToolCalls.Rung,
      system_one_timeout: 8_000
  end
end

# The deployment's OpenID Connect identity provider (ADR 0071): its issuer URL, this
# application's client id and secret there, and the callback it redirects to
# (`<origin>/auth/user/oidc/callback`). Used only when the build declared the strategy
# (OIDC_BASE_URL set at compile time, config/config.exs); a missing value refuses every
# sign-in through it. OIDC_CA_FILE, optional, is a PEM bundle the provider's certificate is
# verified against instead of the default trust store, for a provider whose certificate is
# signed by a private certificate authority (`AshEnterprise.Accounts.OidcHttp`); a set but
# unusable file refuses the sign-in, and verification is never turned off. Not read under
# test, which configures a provider of its own.
if config_env() != :test do
  oidc =
    for {key, variable} <- [
          base_url: "OIDC_BASE_URL",
          client_id: "OIDC_CLIENT_ID",
          client_secret: "OIDC_CLIENT_SECRET",
          redirect_uri: "OIDC_REDIRECT_URI",
          ca_file: "OIDC_CA_FILE"
        ],
        value = System.get_env(variable),
        value not in [nil, ""],
        do: {key, value}

  if oidc != [], do: config(:ash_enterprise, oidc: oidc)
end

# Dev's :debug level logs every query with its parameters, and on an instance holding real
# data those parameters are names and addresses. `LOG_LEVEL=info` keeps them out of the log.
case System.get_env("LOG_LEVEL") do
  level when level in ~w(debug info notice warning error) ->
    config :logger, level: String.to_existing_atom(level)

  _ ->
    :ok
end

config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Which model interprets agent requests, as a ReqLLM spec ("provider:model-id").
#
# Set only when present so the default stays in `AshEnterprise.AI.model/0` and
# there is one place to read it. ReqLLM finds the matching API key from the
# environment itself, so choosing a provider here is the whole change --
# `AI_INTERPRETER_MODEL=openrouter:anthropic/claude-haiku-4.5` needs
# OPENROUTER_API_KEY and nothing else.
if model = System.get_env("AI_INTERPRETER_MODEL") do
  config :ash_enterprise, :ai, interpreter_model: model
end

# The in-zone generative profile and the ADR 0042 flow guard
# (`AshEnterprise.AI.Models`). Not read under test: the suite sets what each
# test needs, and a developer's shell must not change which model a test sees.
#
#   S1_GEN_BASE_URL + S1_GEN_MODEL  an OpenAI-compatible runtime the operator
#                                   has declared inside the deployment's zone;
#                                   both set => the default model for the helper
#                                   (an explicit AI_INTERPRETER_MODEL still wins)
#   S1_GEN_API_KEY                  its key, if any; read per call, so it never
#                                   sits in application config
#   S1_GEN_REASONING_EFFORT         none (default) | minimal | low | medium | high
#   REQUIRE_IN_ZONE_MODELS=true     refuse every model call, and every
#                                   instrument profile, outside the zone
if config_env() != :test do
  gen_base_url = System.get_env("S1_GEN_BASE_URL", "")
  gen_model = System.get_env("S1_GEN_MODEL", "")

  if gen_base_url != "" and gen_model != "" do
    config :ash_enterprise, :ai,
      in_zone_generative: [
        model: gen_model,
        base_url: gen_base_url,
        api_key: {:system, "S1_GEN_API_KEY"},
        reasoning_effort: System.get_env("S1_GEN_REASONING_EFFORT", "none"),
        # The zone the operator declared this host in; the canonical store's
        # zone is the only one a single-zone deployment has.
        zone: System.get_env("CANONICAL_ZONE")
      ]
  end

  config :ash_enterprise, :ai,
    require_in_zone_models: System.get_env("REQUIRE_IN_ZONE_MODELS") in ~w(1 true yes)
end

# The user ACP sessions run as (`AshEnterprise.Acp.system_actor/0`), by email.
# Unset, it is the legacy seed's admin@example.com; a deployment seeded with a
# real operator names that user here, typically from a
# gitignored devenv.local.nix. Read at boot, so changing it needs a restart.
if operator_email = System.get_env("ACP_OPERATOR_EMAIL") do
  config :ash_enterprise, :acp_operator_email, operator_email
end

# The product name on the header, the browser tab, the sign-in screen, mail and
# the ACP agent's handshake (`AshEnterprise.Brand.product_name/0`). Set only
# when present so the "Ash Enterprise" default stays in that module; a
# deployment can set PRODUCT_NAME in a gitignored devenv.local.nix. Read
# at boot, so changing it needs a restart.
case System.get_env("PRODUCT_NAME") do
  name when is_binary(name) and name != "" -> config :ash_enterprise, :product_name, name
  _ -> :ok
end

# ## Zone admission (ADR 0042) -- deployment configuration
#
# `ZONE_DECLARATIONS`: comma-separated paths of this deployment's zone
# declarations (`AshEnterprise.Zones`). A real declaration describes somebody's
# infrastructure, so it lives with the deployment (a gitignored path), never
# in this repository.
#
# `CANONICAL_ZONE`: the id of the declared zone the canonical store is in.
# Setting it points the Gmail and Slack projections at the real gate
# (`AshEnterprise.Canonical.Projections.ZoneAdmission`), which admits a landed
# record on its linked account's tags. Unset, both keep the template default
# and admit nothing. Never in test: tests declare their own zones.
if config_env() != :test do
  if declarations = System.get_env("ZONE_DECLARATIONS") do
    config :ash_enterprise, AshEnterprise.Zones,
      declarations: declarations |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
  end

  # `STORE_DECLARATIONS`: path of the JSON file mapping this deployment's stores
  # and egress destinations to declared zone ids (`mix ash_enterprise.residency`,
  # docs/runbooks/residency.md). Like a zone declaration it is deployment-private.
  if stores = System.get_env("STORE_DECLARATIONS") do
    config :ash_enterprise, AshEnterprise.Zones.ResidencyReport, stores: stores
  end

  if zone = System.get_env("CANONICAL_ZONE") do
    config :ash_enterprise, AshEnterprise.Canonical.Projections.ZoneAdmission, zone: zone

    config :ash_enterprise, AshEnterprise.Canonical.Projections.Gmail,
      zone_gate: AshEnterprise.Canonical.Projections.ZoneAdmission

    config :ash_enterprise, AshEnterprise.Canonical.Projections.Slack,
      zone_gate: AshEnterprise.Canonical.Projections.ZoneAdmission
  end
end

# ## The business-event ledger (ADR 0051)
#
# `BUSINESS_EVENTS_REGION`: the ledger region its rows, chain and feed live in
# (one of ca, us, eu, local; default local). Set it before the first event is
# recorded: a row's region is permanent, and a change starts a new chain.
# The rows' residency tag is the canonical store's zone (`CANONICAL_ZONE`),
# because the facts are derived from that store and live where it does.
if config_env() != :test do
  business_events =
    [
      region:
        case System.get_env("BUSINESS_EVENTS_REGION") do
          nil -> nil
          "ca" -> :ca
          "us" -> :us
          "eu" -> :eu
          "local" -> :local
          other -> raise "BUSINESS_EVENTS_REGION must be ca, us, eu or local, got: #{other}"
        end,
      residency_tag: System.get_env("CANONICAL_ZONE")
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)

  if business_events != [] do
    config :ash_enterprise, AshEnterprise.BusinessEvents, business_events
  end
end

# The zone the daily-loop surfaces cut "today" in and print times in
# (`AshEnterprise.Platform.LocalTime`). An IANA name; the default is set in
# config/config.exs. Read at boot.
if display_time_zone = System.get_env("DISPLAY_TIME_ZONE") do
  config :ash_enterprise, :display_time_zone, display_time_zone
end

# ## Instrument profiles (ash_judgments) -- host configuration, not code
#
# The judgment substrate's instruments are declared HERE and only here:
# which models exist, which host serves each, and under what residency.
# Nothing model-specific may appear in code -- models are re-chosen (the
# S1-23 model-agnostic ruling), and the homelab hosts below are prototype
# instruments behind wire contracts, not facts about the product (ADR 0042;
# docs/plans/system-one.md). Swapping a model, moving one between hosts or
# retiring one is an edit to this file (or its environment variables), never
# a code change. `{:system, "VAR"}` references resolve at call time, so a
# release can be repointed without a rebuild; no URL, key or digest is ever
# committed.
#
# The two-host reality of this deployment (the Ontario zone, ADR 0042):
# the CPU host serves the decision router, the M5 Pro serves the larger
# decision model. Both are in-zone (`:in_cluster`) `:ca` profiles. Digest
# pins are deliberately absent: `pin` defaults to `:optional`, and the
# profile layer fetches and verifies digests at warm time
# (`AshJudgments.Profile.warm/1`). Compliance paths that feed admission
# need a pinned digest -- enable it per profile by adding
# `pin: :required` and `digest: {:system, "VAR"}`, never a literal.
#
# `:model_routes` names which host answers for which model. A configured,
# non-empty route map is authoritative: a model with no entry fails loud
# (`AshJudgments.Errors.RouteMissing`) rather than falling back silently.
#
# The Splash profile's model id is the one `S1_GEN_MODEL` already names for
# `AshEnterprise.AI.Models`, so the two never disagree about which model
# that runtime serves; the fallback is the id the zone record declares.
splash_model = System.get_env("S1_GEN_MODEL", "incoai/Qwen3.8-27B-Splash")

config :ash_judgments,
  # The stack's region; every profile's region is guarded against it.
  region: :ca,
  # This host's tenant disclosure policy (ADR 0042: in-zone allowed,
  # sub-processor only on a recorded per-tenant opt-in -- see
  # `AshEnterprise.Zones.ResidencyPolicy` and
  # `AshEnterprise.Accounts.Organization.sub_processor_opt_in`).
  residency_policy: AshEnterprise.Zones.ResidencyPolicy,
  # The in-zone runtimes (OLLAYA_*, S1_GEN_*) check no key, but ReqLLM
  # refuses an empty one, so an unset or empty key sends "in-zone-no-key".
  profiles: [
    [
      name: :laya_cpu,
      model: "laya:typed-decisions",
      base_url: {:system, "OLLAYA_BASE_URL"},
      api_key: {:system, "OLLAYA_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca
    ],
    [
      name: :winnow_gpu,
      model: "winnow:e4b",
      base_url: {:system, "S1_OLLAYA_GPU_BASE_URL"},
      api_key: {:system, "OLLAYA_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca
    ],
    [
      # The larger winnow on the same GPU host. The agent_reply_style family
      # judges through it: on the S1-92 calibration set, winnow:e4b left most
      # replies in the review band.
      name: :winnow_gpu_12b,
      model: "winnow:12b",
      base_url: {:system, "S1_OLLAYA_GPU_BASE_URL"},
      api_key: {:system, "OLLAYA_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca
    ],
    [
      # The generative rung on the same M5 Pro host (S1-21 proved
      # /api/generate there): policy-to-question proposals
      # (AshEnterprise.SystemOne.QuestionProposal) draft through this
      # profile. The profile registry's wire vocabulary is the decision
      # wire today, so the proposal transport translates the resolved
      # profile to the Ollama-compatible generative wire at call time —
      # the *_generative name is the rung marker (ADR 0046: generative
      # instruments are in-zone runtimes only).
      name: :winnow_generative,
      model: "winnow:e4b",
      base_url: {:system, "S1_OLLAYA_GPU_BASE_URL"},
      api_key: {:system, "OLLAYA_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca
    ],
    [
      # The zone's OpenAI-compatible generative runtime on the M5 Pro box
      # (zone member `inference-m5-pro-splash`, role
      # generative-vision-inference): Splash enforces `json_schema`
      # response formats. A second generative rung beside winnow's, because
      # Ollaya 0.9.0 serves decisions only -- it answers /api/generate and
      # /api/chat with 404. The proposal transport speaks the OpenAI wire to
      # it (`:generative_wires` below).
      name: :splash_generative,
      model: splash_model,
      base_url: {:system, "S1_GEN_BASE_URL"},
      api_key: {:system, "S1_GEN_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca,
      # A whole policy's proposals in one structured answer outlasts the
      # 30 s local default.
      receive_timeout: 300_000
    ],
    [
      # The decide and verdict stages of a mission's judge
      # (`AshEnterprise.Execution.Missions.Judge`, `AshJudgments.Acceptance`):
      # the same in-zone Splash runtime, as its own profile so the mission
      # judge's calls are named apart from the proposal drafts.
      name: :mission_judge,
      model: splash_model,
      base_url: {:system, "S1_GEN_BASE_URL"},
      api_key: {:system, "S1_GEN_API_KEY", "in-zone-no-key"},
      residency: :in_cluster,
      region: :ca
    ]
  ],
  model_routes: %{
    "laya:typed-decisions" => {:system, "OLLAYA_BASE_URL"},
    "winnow:e4b" => {:system, "S1_OLLAYA_GPU_BASE_URL"},
    "winnow:12b" => {:system, "S1_OLLAYA_GPU_BASE_URL"},
    splash_model => {:system, "S1_GEN_BASE_URL"}
  },
  # The host ledger the registry's judge actions record into (AST-88). The
  # package never defines the persisted resource; this one carries the
  # platform base — AshEvents audit, tenancy, policies — so every recorded
  # observation and every tombstone is an attributed audit event. See
  # `AshEnterprise.SystemOne.Judgment`.
  ledger: AshEnterprise.SystemOne.Judgment,
  # The materialised-facts table the admission side routes to (RFC §7.4):
  # `AshJudgments.Facts.Materialiser` writes here through the host
  # resource that includes Facts.Fragment.
  facts: AshEnterprise.SystemOne.Fact

# The calibration harness's input seam (`mix ash_judgments.calibrate`): a
# family's labelled pairs are an exported eval-set file,
# `<S1_EVAL_SET_DIR>/<family>.eval-set.json`, never a database read (the task
# boots no repo). The runs themselves are recorded through
# `AshEnterprise.SystemOne.Calibration.record_run/2`, which carries the actor
# and tenant the task's own create cannot. See
# `AshEnterprise.SystemOne.CalibrationInput`.
config :ash_judgments,
  calibration_input: {AshEnterprise.SystemOne.CalibrationInput, :load, []}

config :ash_enterprise, AshEnterprise.SystemOne.CalibrationInput,
  eval_set_dir: System.get_env("S1_EVAL_SET_DIR")

# Which generative wire each *_generative profile speaks
# (`AshEnterprise.SystemOne.QuestionProposal.Transport`). The profile
# registry's wire vocabulary is the decision wire, so the generative wire is
# host configuration beside it. A profile not listed here speaks the
# Ollama-compatible wire. `:openai` takes the call options its runtime
# needs: Splash reasons by default and its reasoning tokens count against
# `max_tokens`, so its effort is `:none`. It cannot decode under `pattern`
# or the conditional `allOf` rules -- it checks them only after generating
# and answers a violation with a 500 and no output -- so both stay off its
# wire schema; the host's decode still enforces them.
config :ash_enterprise, AshEnterprise.SystemOne.QuestionProposal.Transport,
  generative_wires: %{
    splash_generative: [
      wire: :openai,
      reasoning_effort: :none,
      max_tokens: 8192,
      wire_schema_drop: ["pattern", "allOf"]
    ]
  }

# The judge a certifying run compiles acceptance criteria with (`ash_acceptance`,
# `mix ash_enterprise.certify.compile`, the certify workflow). Only environment variable
# NAMES are here; the certify job's environment (`homelab-certify`) holds the values,
# and nothing reads them until a compile loads the judge, so the app boots without them.
#
#   * AE_JUDGE_BASE_URL, AE_JUDGE_MODEL  the homelab judge's OpenAI-compatible base URL
#                                    (through its gateway, ending in /v1) and model id.
#                                    This application's evidence goes to the homelab only,
#                                    never to another host's cloud GPUs.
#   * AE_JUDGE_GATEWAY_TOKEN         the gateway's bearer token.
#   * AE_JUDGE_DIGEST                optional: the model digest the endpoint must report.
#                                    Set, a judge reporting another digest, or none, stops
#                                    the compile (`AshAcceptance.Judge.ready/1`).
#   * VOYAGE_API_KEY                 recall and rerank (stages 1 and 2).
#   * AE_VOYAGE_ZERO_DAY_RETENTION   `confirmed` once the Voyage organisation has
#                                    zero-day retention on. Anything else: Voyage is
#                                    refused, and so is the compile.
#
# The ledger is chosen per compile (`AshEnterprise.Acceptance.Certify`): given a tenant,
# on a deployment, the app's judgment ledger (`AshEnterprise.SystemOne.Judgment`, through
# `AshJudgments.Acceptance.Ledger`) in that tenant; with none, on the certify job's hosted
# runner, which holds no database, a file beside the candidate
# (`AshEnterprise.Acceptance.FileLedger`). An unavailable judge stops the compile: no
# other model is tried.
voyage_zero_day? = System.get_env("AE_VOYAGE_ZERO_DAY_RETENTION") == "confirmed"

splash =
  [
    base_url_env: "AE_JUDGE_BASE_URL",
    model_env: "AE_JUDGE_MODEL",
    api_key_env: "AE_JUDGE_GATEWAY_TOKEN"
  ] ++
    case System.get_env("AE_JUDGE_DIGEST", "") do
      "" -> []
      digest -> [digest: digest]
    end

config :ash_acceptance, :judge,
  embedder:
    {AshAcceptance.Adapters.Voyage,
     model: "voyage-4", api_key_env: "VOYAGE_API_KEY", zero_day_retention: voyage_zero_day?},
  reranker:
    {AshAcceptance.Adapters.Voyage,
     model: "rerank-2.5", api_key_env: "VOYAGE_API_KEY", zero_day_retention: voyage_zero_day?},
  decider: {AshAcceptance.Adapters.Splash, splash},
  verdicter: {AshAcceptance.Adapters.Splash, splash}

# The judge of a mission's judged criteria (`AshEnterprise.Execution.Missions.Judge`,
# ADR 0089): off unless AE_MISSION_JUDGE=1, so a judged criterion waits on a person.
# On, it is an `ash_acceptance` judge whose decide and verdict stages are
# `AshJudgments.Acceptance` over the in-zone `:mission_judge` profile above. Recall and
# rerank are Voyage's, as for the certify compile, so the judge's residency is
# `:sub_processor`: it judges only for a tenant with a recorded sub-processor opt-in, and
# for none under REQUIRE_IN_ZONE_MODELS (`AshEnterprise.Zones.ResidencyPolicy`).
#
# Every decision and verdict is recorded before it is used, in the app's judgment ledger
# (`AshEnterprise.SystemOne.Judgment`, through `AshJudgments.Acceptance.Ledger`), in the
# mission's tenant.
#
# No band table is certified, so a judged criterion the model answers is `review`.
if System.get_env("AE_MISSION_JUDGE") == "1" do
  config :ash_enterprise, AshEnterprise.Execution.Missions.Judge,
    residency: :sub_processor,
    judge: [
      embedder:
        {AshAcceptance.Adapters.Voyage,
         model: "voyage-4", api_key_env: "VOYAGE_API_KEY", zero_day_retention: voyage_zero_day?},
      reranker:
        {AshAcceptance.Adapters.Voyage,
         model: "rerank-2.5", api_key_env: "VOYAGE_API_KEY", zero_day_retention: voyage_zero_day?},
      decider: {AshJudgments.Acceptance, profile: :mission_judge},
      verdicter: {AshJudgments.Acceptance, profile: :mission_judge},
      ledger: {AshJudgments.Acceptance.Ledger, resource: AshEnterprise.SystemOne.Judgment}
    ]
end

# The credential registry's connector (ADR 0063): the one HTTP client for the registry
# (`AshEnterprise.Credentialing.RegistryApi.Transport`) reads this at call time.
#
#   * CREDENTIAL_REGISTRY_URL         the registry's base URL. Unset: the in-process fake
#                                     answers (dev, demo), so the template runs offline.
#   * CREDENTIAL_REGISTRY_API_KEY     the bearer key. A URL with no key is "not configured":
#                                     calls fail before anything is sent. A secret of the same
#                                     class as the database password.
#   * CREDENTIAL_REGISTRY_RESIDENCY   `in_cluster` or `sub_processor` (the default). A
#                                     sub-processor needs the tenant's recorded opt-in before a
#                                     licence number is sent (`RegistryDisclosureGate`).
#   * CREDENTIAL_REGISTRY_WEBHOOK_SECRETS
#                                     comma-separated HMAC secrets for the provider webhook
#                                     ingress (`POST /webhooks/credential-registry`); several at
#                                     once is how a secret is rotated. None: the route answers 503.
if config_env() != :test do
  registry_residency =
    case System.get_env("CREDENTIAL_REGISTRY_RESIDENCY") do
      "in_cluster" -> :in_cluster
      _ -> :sub_processor
    end

  config :ash_enterprise, AshEnterprise.Credentialing.RegistryApi.Transport,
    base_url: System.get_env("CREDENTIAL_REGISTRY_URL"),
    api_key: System.get_env("CREDENTIAL_REGISTRY_API_KEY"),
    residency: registry_residency

  config :ash_enterprise, AshEnterprise.Credentialing.RegistryWebhook,
    secrets:
      "CREDENTIAL_REGISTRY_WEBHOOK_SECRETS"
      |> System.get_env("")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
end

# The evaluation tenant (`AshEnterprise.Quality.Evaluation`, ADR 0058):
#
#   * QUALITY_EVALUATION_TENANT   the `unique_name` of the one synthetic organization whose
#                                 suite runs' answers the in-zone judge grades. Unset, none is.
#                                 Never a tenant whose answers a real person wrote or reads.
if config_env() != :test do
  config :ash_enterprise, AshEnterprise.Quality.Evaluation,
    tenant: System.get_env("QUALITY_EVALUATION_TENANT")
end

# The inbound alert webhook (`POST /webhooks/alerts-signoz`, `/webhooks/alerts-glitchtip`,
# `AshEnterprise.Automation.AlertWebhook`): an alert from SigNoz or GlitchTip recorded as an
# occurrence a recipe can match.
#
#   * ALERT_WEBHOOK_KEYS   comma-separated `id:organization_id:secret` entries. A request names
#                          its key in `x-alert-key` and signs with that key's secret; what it
#                          records goes into that key's organization and no other. A secret of
#                          the same class as the database password. None: the routes answer 503.
if config_env() != :test do
  config :ash_enterprise, AshEnterprise.Automation.AlertWebhook,
    keys:
      "ALERT_WEBHOOK_KEYS"
      |> System.get_env("")
      |> String.split(",", trim: true)
      |> Enum.flat_map(fn entry ->
        case entry |> String.trim() |> String.split(":", parts: 3) do
          [id, organization_id, secret] ->
            [%{id: id, organization_id: organization_id, secret: secret}]

          _ ->
            []
        end
      end)
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :ash_enterprise, AshEnterpriseWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/ash_enterprise_web/router\.ex$",
        ~r"lib/ash_enterprise_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]

  # A live reload can interrupt a Playwright navigation during a parallel asset build.
  if System.get_env("E2E_PLAYWRIGHT") == "1" do
    config :ash_enterprise, AshEnterpriseWeb.Endpoint, watchers: [], live_reload: [patterns: []]
  end

  # The crypto-shredding master key (ADR 0024, AshEnterprise.Erasure.Crypto).
  # ERASURE_MASTER_KEY wins when set. Otherwise one is generated on first use
  # into the devenv state directory, beside the Postgres data directory whose
  # keys it wraps, and reused on every boot after that. Never committed.
  #
  # Deleting this file is an irreversible shred of every erasure scope in the
  # dev database at once -- which is coherent if the database goes with it
  # (`rm -rf .devenv/state`), and data loss if it does not.
  # An empty ERASURE_MASTER_KEY (what `cp .env.example .env` style templates
  # leave behind) counts as unset rather than as a malformed key.
  erasure_master_key =
    case System.get_env("ERASURE_MASTER_KEY") do
      key when key not in [nil, ""] ->
        key

      _unset ->
        state_dir =
          case System.get_env("DEVENV_STATE") do
            dir when dir not in [nil, ""] -> dir
            _ -> Path.expand("../.devenv/state", __DIR__)
          end

        key_path = Path.join([state_dir, "erasure", "master.key"])

        unless File.exists?(key_path) do
          File.mkdir_p!(Path.dirname(key_path))
          File.write!(key_path, Base.encode64(:crypto.strong_rand_bytes(32)))
          File.chmod!(key_path, 0o600)
        end

        key_path |> File.read!() |> String.trim()
    end

  config :ash_enterprise, AshEnterprise.Erasure, master_key: erasure_master_key
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :ash_enterprise, AshEnterprise.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The evidence substrate's repo rides the SAME production database (the
  # orchestrator joins its packets to the host's ledger rows); the migration
  # set stays the package's (config.exs). Same pool sizing as the host repo.
  config :ash_evidence, AshEvidence.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  # Both signing salts come from the environment. A missing, blank, short or
  # repeated value stops the boot; there is no default to fall back to.
  signing_salts = AshEnterprise.Security.SigningSalts.fetch_from_env!(System.get_env())

  config :ash_enterprise, session_signing_salt: signing_salts.session

  # Keyset cursors are signed, so Ash refuses a cursor it did not hand out: one a client
  # wrote to page past a value it may not see (ADR 0073). The key is derived from
  # SECRET_KEY_BASE, never the key itself, so there is no further secret to manage.
  config :ash, keyset_signing_secret: AshEnterprise.Secrets.keyset_signing_secret(secret_key_base)

  host = System.get_env("PHX_HOST") || "example.com"

  config :ash_enterprise, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :ash_enterprise, AshEnterpriseWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base,
    live_view: [signing_salt: signing_salts.live_view]

  config :ash_enterprise,
    token_signing_secret:
      System.get_env("TOKEN_SIGNING_SECRET") ||
        raise("Missing environment variable `TOKEN_SIGNING_SECRET`!")

  # The crypto-shredding master key (ADR 0024): base64 of 32 random bytes,
  # e.g. `openssl rand -base64 32`. It wraps every erasure scope's key, so
  # losing it is an irreversible shred of everything at once, and leaking it
  # with a database copy makes every live scope readable. Same class of secret
  # as the database password; there is deliberately no default.
  config :ash_enterprise, AshEnterprise.Erasure,
    master_key:
      System.get_env("ERASURE_MASTER_KEY") ||
        raise("Missing environment variable `ERASURE_MASTER_KEY`!")

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :ash_enterprise, AshEnterpriseWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :ash_enterprise, AshEnterprise.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end

# ## OpenTelemetry
#
# `config/config.exs` sets `traces_exporter: :none`, because exporting by
# accident is worse than not exporting. This is the switch that turns it on, and
# it is here rather than there because an endpoint is a deployment fact.
#
# Set OTEL_EXPORTER_OTLP_ENDPOINT (e.g. http://collector:4318) and traces start
# flowing; leave it unset and nothing changes. OTEL_EXPORTER_OTLP_HEADERS carries
# credentials for a hosted collector, in the W3C `key=value,key=value` form.
#
# See docs/adr/0065-signoz-and-glitchtip-observability-backends.md for where these land.
if otlp_endpoint = System.get_env("OTEL_EXPORTER_OTLP_ENDPOINT") do
  config :opentelemetry,
    sampler: AshEnterprise.Telemetry.sampler(:always_on),
    processors:
      AshEnterprise.Telemetry.processors(
        trace_sink: Application.get_env(:ash_enterprise_telemetry, :trace_sink?, false)
      )

  config :opentelemetry_exporter,
    otlp_protocol: :http_protobuf,
    otlp_endpoint: otlp_endpoint,
    otlp_headers: System.get_env("OTEL_EXPORTER_OTLP_HEADERS")

  config :opentelemetry, :resource,
    service: %{
      name: System.get_env("OTEL_SERVICE_NAME", "ash_enterprise"),
      namespace: "ash_enterprise"
    }

  # Metrics, beside the traces: a reader that exports every fifteen seconds, and the
  # reporter that feeds it (`AshEnterpriseWeb.Telemetry.exported_metrics/0`). The
  # endpoint and headers are read from the same OTEL_EXPORTER_OTLP_* variables.
  config :opentelemetry_experimental,
    readers: [
      %{
        module: :otel_metric_reader,
        config: %{
          exporter: {:otel_exporter_metrics_otlp, %{protocol: :http_protobuf}},
          export_interval_ms: 15_000
        }
      }
    ]

  config :ash_enterprise, :otlp_metrics?, true

  # The audit chain itself, as OTLP log records (AshEnterprise.Audit.ExportWorker): the
  # same collector, one cursor per chain, at least once with a dedupe key. Unset, the
  # worker exports nothing.
  config :ash_enterprise, AshEnterprise.Audit.ExportWorker,
    endpoint: otlp_endpoint,
    headers: System.get_env("OTEL_EXPORTER_OTLP_HEADERS"),
    service_name: System.get_env("OTEL_SERVICE_NAME", "ash_enterprise")
end

# GitHub's transport, for CC8.1's repository-settings sweep: the one HTTP client for
# GitHub (`AshOperationsGithub.Transport`, from the `ash_operations_github` pack) reads
# this at call time. With no token, calls fail with `not_configured` before anything is
# sent, and the sweep records the criterion as unknown.
#
#   * EVIDENCE_GITHUB_TOKEN   a fine-grained token with read-only *Administration* and
#                             *Metadata* on the declared repositories (classic branch
#                             protection and a ruleset's bypass actors need it). A secret
#                             of the same class as the database password.
#   * EVIDENCE_GITHUB_API     the API base URL. Unset: https://api.github.com.
if config_env() != :test do
  config :ash_operations_github, AshOperationsGithub.Transport,
    api: System.get_env("EVIDENCE_GITHUB_API") || "https://api.github.com",
    token: System.get_env("EVIDENCE_GITHUB_TOKEN")
end
