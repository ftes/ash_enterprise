defmodule AshEnterprise.Journeys.JourneyGuide do
  @moduledoc """
  The configured journeys as guides, one record per journey and locale: the
  `AshJourneys.JourneyGuide` fragment on the platform base.

  Each record says whether an approved run proves the journey in that locale now
  (`status`), and only if it does, what the guide says (`title`, `goal`,
  `steps`, `outcome`) and which run proves it (`proof`: the commit and run id
  the approved run's manifest recorded). Any other status carries the
  `reasons` instead, and nothing the journey would say. The guide pages
  (`AshEnterprise.Guides`) and the assistant's journey tools
  (`AshEnterprise.Assistant`) read it.

  ## Reads

    * `:read` (`locale`): every journey declaring the locale.
    * `:for_surface` (`surface`, `locale`): those that open, land on or act on
      the surface.
    * `:get` (`id`, `locale`): one, or none.

  ## Who reads a guide

  A reader sees a guide only when they can open every surface its main persona
  acts on (`AshEnterprise.Journeys.Audience`). One additive grant, over the
  surface doors and the actor's precomputed context: it never queries.

  ## Opt-outs

  Nothing is stored: the reads build each record from the compiled journeys and
  the lock in `priv/journeys/`, so there is no table, owner, tenant, lifecycle
  or archive. `audit?: false` because a read writes nothing to record, and
  `lineage?: false` because nothing is written to emit a run for.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Assistant,
    data_layer: Ash.DataLayer.Simple,
    fragments: [AshJourneys.JourneyGuide],
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    audit?: false,
    lineage?: false,
    policies?: false,
    extra_extensions: [AshAgent.Effects]

  policies do
    policy action_type(:read) do
      authorize_if AshEnterprise.Journeys.Audience
    end
  end

  effects do
    action :read,
      kind: :read,
      read_only?: true,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect

    action :for_surface,
      kind: :read,
      read_only?: true,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect

    action :get,
      kind: :read,
      read_only?: true,
      destructive?: false,
      idempotent?: true,
      open_world?: false,
      intent: :inspect
  end
end
