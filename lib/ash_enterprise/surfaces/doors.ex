defmodule AshEnterprise.Surfaces.Doors do
  @moduledoc """
  The doors in front of registry surfaces (`AshEnterprise.Surfaces`), one
  predicate per door, enforced by both transports: the web
  (`AshEnterpriseWeb.SurfaceDoor`, on mount) and ACP
  (`AshEnterprise.Acp.Commands`, before a route is returned, and again in
  `Console.open`).

  A door decides nothing the policies do not. Behind it every surface still
  reads as the actor; the door exists so a person without the grant is told
  so, instead of looking at an empty table — and, for the compliance
  surfaces, because the foreign `ash_compliance` resources cannot carry this
  application's policy block (ADR 0035), so the door *is* where the grant
  those policies would check gets checked. Which tenant's rows they show is
  not the door's: it is their read policy's
  (`AshEnterprise.Compliance.ReadScope`).

    * `:signed_in` — any actor.
    * `:operator` — a read grant on erasure scopes, whose privileges are
      reserved to the Platform Operator
      (`AshEnterprise.Security.Privilege.operator_only?/1`).
    * `:platform_operator` — the platform operator in person
      (`c:AshAgent.Approval.Authority.operator?/1`): no read grant, however wide, opens it,
      and no system actor passes. For the people who are in no organization yet.
    * `:compliance` — a read grant on `AshCompliance.Resources.Finding`, the
      exact `(role, privilege, depth)` tuple the derived catalogue creates and
      the seeded Administrator role picks up.
    * `:lineage` — a read grant on `AshEnterprise.Lineage.Run`: every
      Administrator, and any role given it as a grant row.
    * `:audit` — a read grant on `AshEnterprise.Audit.EventLog`.
    * `:builder` — the builder capability
      (`AshEnterprise.Security.Privilege.builder_capability/0`) reaches in the
      actor's precomputed context (`ActorContext.builder?/1`). It is a grant, not a
      role name: a role called "Builder" that holds none does not open it.
    * `:model_map` — the builder capability *and* the `ont_model_map` flag: both
      must hold. A closed door here has no route to send anyone to
      (`closed/2` answers `:no_route`, and the transport answers 404): the page
      does not advertise itself to someone it is not for.
    * `:why` — the `ont_why` flag is on for the actor (ADR 0072). A flag offers a
      page and never authorizes it: the page reads as the actor, through the
      policies of every record it asks about.
    * `:guide` — a guide's door, which needs its journey: the reader can open
      every surface the journey's main persona acts on, or opens when it acts on
      none (`AshEnterprise.Journeys.Audience`). `AshEnterprise.Surfaces.open?/2` checks
      it; on its own, without a journey, it admits nobody.

  An extension (`AshEnterprise.Surfaces.Extension`) adds doors of its own and answers for
  them. It cannot add one of the doors above: that does not compile, and these clauses
  come first. Its answer is taken only when it is exactly `true`. A callback that is
  missing, raises or answers something else leaves the door closed, and a door nobody
  declared is closed.

  Reads the actor's precomputed `ActorContext` (attached once per request or
  ACP session); `ActorContext.for_actor/1` only builds one for an actor that
  arrives without it.
  """

  alias AshEnterprise.Execution.Authority
  alias AshEnterprise.Flags
  alias AshEnterprise.Security.ActorContext
  alias AshEnterprise.Surfaces.{Extensions, Surface}

  require Extensions
  require Logger

  @built_in ~w(signed_in operator platform_operator compliance lineage audit builder why guide model_map)a

  # Which extension answers for each door it added.
  @owners Extensions.door_owners!(Extensions.declared(), @built_in)

  @gates %{
    operator: AshEnterprise.Erasure.Scope,
    compliance: AshCompliance.Resources.Finding,
    lineage: AshEnterprise.Lineage.Run,
    audit: AshEnterprise.Audit.EventLog
  }

  @doc "The doors this application declares, which no extension may declare."
  @spec built_in() :: [Surface.door()]
  def built_in, do: @built_in

  @doc "Whether `door` is open for `actor`."
  @spec open?(Surface.door(), term()) :: boolean()
  def open?(_door, nil), do: false
  def open?(:signed_in, _actor), do: true
  def open?(:why, actor), do: Flags.enabled?(ActorContext.for_actor(actor), "ont_why")

  def open?(:platform_operator, actor), do: Authority.operator?(actor)

  # The builder capability is a grant, never a role name
  # (`ActorContext.builder?/1`), and its own predicate because a system actor
  # bypasses grants but is not a person who builds: it opens no builder page.
  def open?(:builder, actor), do: ActorContext.builder?(actor)

  # The model map needs both: the builder capability and the `ont_model_map`
  # flag. A flag offers a page and never authorizes it, so the capability must
  # hold beside it.
  def open?(:model_map, actor),
    do: open?(:builder, actor) and Flags.enabled?(ActorContext.for_actor(actor), "ont_model_map")

  def open?(door, actor) when is_map_key(@gates, door) do
    context = ActorContext.for_actor(actor)
    grant = ActorContext.grant(context, Map.fetch!(@gates, door), :read)

    context.system? or grant.global? or grant.basic? or MapSet.size(grant.business_unit_ids) > 0
  end

  def open?(door, actor) do
    case owner(door) do
      # A door nobody declared.
      nil -> false
      extension -> ask(extension, door, actor)
    end
  end

  # An extension's answer opens the door only when it is `true`. Anything that goes
  # wrong while asking leaves it closed, so a fault in an extension shows nobody a page.
  # Public for the test of an extension that has no `open?/2` at all.
  @doc false
  def ask(extension, door, actor) do
    case extension.open?(door, actor) do
      answer when is_boolean(answer) -> answer
      other -> refuse(extension, door, "answered #{inspect(other)}, not a boolean")
    end
  rescue
    error -> refuse(extension, door, Exception.format(:error, error, __STACKTRACE__))
  catch
    kind, reason -> refuse(extension, door, Exception.format(kind, reason, __STACKTRACE__))
  end

  defp refuse(extension, door, problem) do
    Logger.error("The door #{inspect(door)} is closed: #{inspect(extension)}.open?/2 #{problem}")
    false
  end

  # `[]` rather than `Map.get/2`, which warns in a build with no extension that an empty
  # map has no doors.
  defp owner(door), do: owners()[door]
  defp owners, do: @owners

  @typedoc "What a closed door does: a redirect to the launcher with a message, or no route at all."
  @type closed ::
          {:redirect, String.t(), (Surface.t() -> String.t())} | :no_route

  @doc """
  What happens when `door` is closed: most doors redirect to the launcher with
  a flash naming who the surface is for. `:model_map` has no route for someone
  it is not for — it answers `:no_route`, and the transport answers 404 rather
  than offering a page that is not theirs. So does a surface that says
  `when_closed: :no_route`, whatever its door. An extension's door redirects unless its
  `c:AshEnterprise.Surfaces.Extension.closed/1` answers `:no_route`.
  """
  @spec closed(Surface.door(), Surface.t()) :: closed()
  def closed(:model_map, _surface), do: :no_route
  def closed(_door, %Surface{when_closed: :no_route}), do: :no_route

  def closed(door, _surface) do
    if answer(door, :closed, :redirect) == :no_route,
      do: :no_route,
      else: {:redirect, "/app", &refusal/1}
  end

  @doc "The sentence a person gets at a closed surface: who it is for."
  @spec refusal(Surface.t()) :: String.t()
  def refusal(%Surface{flag: nil} = surface),
    do: "#{surface.label} is for #{audience(surface.door)}."

  def refusal(%Surface{} = surface),
    do: "#{surface.label} is for #{audience(surface.door)} who have it turned on."

  @doc "Who a door admits, as the end of a sentence (`\"… is for <audience>.\"`)."
  @spec audience(Surface.door()) :: String.t()
  def audience(door) when door in [:operator, :platform_operator], do: "the platform operator"
  def audience(:compliance), do: "people with a compliance grant"
  def audience(:lineage), do: "people with a lineage grant"
  def audience(:audit), do: "people with an audit grant"
  def audience(:builder), do: "people with the builder capability"
  def audience(:why), do: "people who have it turned on"
  def audience(:guide), do: "people who can open the surfaces it acts on"
  def audience(:model_map), do: "people with the builder capability and the flag on"
  def audience(:signed_in), do: "signed-in people"

  def audience(door) do
    case answer(door, :audience, nil) do
      audience when is_binary(audience) -> audience
      _none -> "the people it is open to"
    end
  end

  # An extension's optional word on one of its doors, or `default`. Never a reason to
  # fail: this runs while a refusal is being written.
  defp answer(door, callback, default) do
    extension = owner(door)

    if extension && Code.ensure_loaded?(extension) && function_exported?(extension, callback, 1),
      do: apply(extension, callback, [door]),
      else: default
  rescue
    _error -> default
  catch
    _kind, _reason -> default
  end
end
