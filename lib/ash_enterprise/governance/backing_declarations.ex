defmodule AshEnterprise.Governance.BackingDeclarations do
  @moduledoc """
  The host lists behind the backing facets that have no machine-readable
  declaration in a package yet ([ADR 0081](../../../docs/adr/0081-the-ontology-view-is-derived.md),
  decision 3): `projected` and `folded`. The strangler kinds (`facade`,
  `strangled`, `union`, `derived`) are read from `ash_strangler`'s own
  declarations and never listed here, and a resource with no other kind is
  `owned`, so this module is the whole of what the overlay cannot read from a
  declaration.

  "Names, modules and table prefixes are never evidence of a kind": each list
  names the mechanism that writes the rows, and a test holds every entry
  against that mechanism's code (`AshEnterprise.Governance.OntologyTest`).
  """

  # Rows a declared projection writes deterministically from recorded sources.
  # The calendar projector upserts a CalendarEvent per landed SourceObject
  # (`AshEnterprise.Canonical.Projection.project_calendar_event/3`). The Person
  # upserts it also writes are a byproduct of one event's organizer and
  # attendees; the person's identity attributes themselves are the fold's, so
  # the person is listed under `@folded` and not here.
  @projected [
    %{
      resource: AshEnterprise.Canonical.CalendarEvent,
      projector: AshEnterprise.Canonical.Projection,
      system: :calendar,
      source: AshEnterprise.Ingestion.SourceObject
    }
  ]

  # Values a survivorship fold resolves from assertions: the golden person's
  # name and email are the fold of its attribute assertions through
  # `AshEnterprise.Mdm.Refold` (ADR 0081's worked example of a folded
  # resource). A test holds `attributes` against `Refold.attributes/0` and the
  # resource against the golden resource the MDM merge names.
  @folded [
    %{
      resource: AshEnterprise.Canonical.Person,
      fold: AshEnterprise.Mdm.Refold,
      attributes: [:name, :email],
      source: AshEnterprise.Mdm.AttributeAssertion
    }
  ]

  @doc "The resources a declared projection writes, with the projector, its system and the recorded source each reads."
  @spec projected() :: [map()]
  def projected, do: @projected

  @doc "The resources whose values a survivorship fold writes, with the fold, its attributes and the assertion source."
  @spec folded() :: [map()]
  def folded, do: @folded

  @doc "The `projected` declaration for `resource`, if any."
  @spec projected(module()) :: map() | nil
  def projected(resource) do
    Enum.find(@projected, &(&1.resource == resource))
  end

  @doc "The `folded` declaration for `resource`, if any."
  @spec folded(module()) :: map() | nil
  def folded(resource) do
    Enum.find(@folded, &(&1.resource == resource))
  end
end
