defmodule AshEnterprise.Platform.StarterRoles do
  @moduledoc """
  The starter roles every new tenant gets, as data.

  `seed_tenant/1` creates each recipe's role holding its grants
  (`AshEnterprise.Platform.Seeder.ensure_role/3`), existing tenants receive
  updates through `regrant/2` and the
  `mix ash_enterprise.platform.grant_<role>` tasks, and callers read a role's
  name or its `{resource, verb}` grants from here instead of from a copy.

  A host adds its own starter roles without touching this module: a module
  with `recipes/0` on `config :ash_enterprise, :starter_roles` —
  `all/0` appends them, `seed_tenant/1` creates them, and
  `AshEnterprise.Platform.Seeder.ensure_role/3`, `regrant/2` and
  `assign_role/3` take their keys and recipe maps like any platform one. Keys
  are unique across every recipe.
  """

  @type grant :: {resource :: module() | String.t(), verb :: atom()}

  @type recipe :: %{
          required(:key) => atom(),
          required(:name) => String.t(),
          required(:description) => String.t(),
          required(:grants) => [grant()]
        }

  @doc """
  Every starter role of this build: the platform's five (`recipes/0`) followed
  by each configured module's, in config order.
  """
  @spec all() :: [recipe()]
  def all, do: recipes() ++ Enum.flat_map(configured(), & &1.recipes())

  @doc "The platform's starter roles."
  @spec recipes() :: [recipe()]
  def recipes do
    [
      %{
        key: :data_steward,
        name: "Data Steward",
        description:
          "Decides MDM match candidates (confirm, reject, unsure) and runs the MDM egress. " <>
            "Seeded by the platform.",
        grants: [
          {AshEnterprise.Mdm.MatchCandidate, :read},
          {AshEnterprise.Mdm.MatchCandidate, :write},
          {AshEnterprise.Mdm.StagedRecord, :read},
          {AshEnterprise.Mdm.ImportBatch, :read},
          {AshEnterprise.Mdm.ImportRowRefusal, :read},
          {AshEnterprise.Mdm.Mapping, :read},
          {AshEnterprise.Mdm.SourceIdentity, :read},
          {AshEnterprise.Canonical.Person, :read},
          {AshEnterprise.SystemOne.HumanVerdict, :create},
          {AshEnterprise.Mdm.Egress, :read}
        ]
      },
      %{
        key: :judgment_certifier,
        name: "Judgment certifier",
        description:
          "Approves and revokes band-table certification: the person whose " <>
            "confirmation lets a calibrated band table go live. Held by a " <>
            "named person, never implied by Administrator. Seeded by the platform.",
        grants: [
          {AshEnterprise.SystemOne.CalibrationRun, :read},
          {AshEnterprise.SystemOne.BandTableCertification, :read}
        ]
      },
      %{
        key: :qa,
        name: AshEnterprise.Quality.Certification.qa_role(),
        description:
          "Certifies releases: decides the review items of a certification candidate, " <>
            "waives an insufficient criterion with a written reason, and signs, two " <>
            "people to a release. Held by named people, never implied by Administrator. " <>
            "Seeded by the platform.",
        grants: [
          {AshEnterprise.Quality.CertificationCandidate, :read},
          {AshEnterprise.Quality.CertificationReviewItem, :read},
          {AshEnterprise.Quality.CertificationReviewItem, :write},
          {AshEnterprise.Quality.CertificationWaiver, :read},
          {AshEnterprise.Quality.CertificationWaiver, :create},
          {AshEnterprise.Quality.CertificationSignature, :read},
          {AshEnterprise.Quality.CertificationSignature, :create}
        ]
      },
      %{
        key: :on_call,
        name: "On-call",
        description:
          "Triages incidents: an alert that opens an incident gives this role the " <>
            "triage task (the incident_triage pack). Held by the people on the rota, " <>
            "never implied by Administrator. Seeded by the platform.",
        grants: [{AshEnterprise.Automation.Incident, :read}]
      },
      %{
        key: :builder,
        name: "Builder",
        description:
          "Builds processes, decisions and recipes, and follows their runs in the " <>
            "execution explorer. The builder capability is a grant, not a role name: " <>
            "a role called Builder that holds none builds nothing. Seeded by the " <>
            "platform.",
        grants: [
          {AshEnterprise.Bpmn.Definition, :read},
          {AshEnterprise.Decisions.Definition, :read},
          {AshEnterprise.Bpmn.Subscription, :read},
          {AshEnterprise.Execution.Entry, :read},
          {AshEnterprise.Security.Privilege.builder_capability(), :read}
        ]
      }
    ]
  end

  @doc "The modules `config :ash_enterprise, :starter_roles` names, in config order."
  @spec configured() :: [module()]
  def configured, do: Application.get_env(:ash_enterprise, :starter_roles, [])

  @doc "The starter role whose key is `key`, or a raise."
  @spec fetch!(atom()) :: recipe()
  def fetch!(key) do
    Enum.find(all(), &(&1.key == key)) ||
      raise ArgumentError, "no starter role #{inspect(key)}"
  end

  @doc "The starter role named `name`, or nil."
  @spec by_name(String.t()) :: recipe() | nil
  def by_name(name), do: Enum.find(all(), &(&1.name == name))
end
