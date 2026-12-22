# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshEnterprise.Governance.OntologySource do
  @moduledoc """
  This application's `AshOntology.Source`: what the `ash_ontology` generator
  reads to write `docs/ontology.json`.

  The inventoried resources are the data inventory's, so the overlay and the
  inventory describe the same build; the manifest is the semantic manifest of
  this application. The backing kinds the packages declare (the strangler's
  facade, strangled, union and derived) are read by the package; the two kinds
  no package declares yet — `projected` and `folded` — are declared here, in
  `BackingDeclarations`, and surfaced through `backing/1` until the owning
  package declares them. The recipe packs under `priv/packs/` are the source
  of the actions' `bpmn` and `recipes` edges, and the two host extension
  sections the overlay does not carry are named in `sections/0`.
  """

  @behaviour AshOntology.Source

  alias AshEnterprise.Governance.{BackingDeclarations, DataInventory}

  @impl true
  def otp_app, do: :ash_enterprise

  @impl true
  def resources, do: DataInventory.resources()

  @impl true
  def manifest, do: AshAgentTools.semantic_manifest(:ash_enterprise)

  @impl true
  def backing(resource) do
    cond do
      BackingDeclarations.projected(resource) ->
        {:host, "projected",
         [
           %{
             kind: "projected",
             resource: inspect(AshEnterprise.Ingestion.SourceObject),
             relation: AshOntology.Generator.relation_parts(AshEnterprise.Ingestion.SourceObject)
           }
         ]}

      declaration = BackingDeclarations.folded(resource) ->
        {:host, "folded",
         [
           %{
             kind: "folded",
             resource: inspect(declaration.source),
             relation: AshOntology.Generator.relation_parts(declaration.source),
             attributes: declaration.attributes |> Enum.map(&to_string/1) |> Enum.sort()
           }
         ]}

      true ->
        nil
    end
  end

  @impl true
  def packs_dir, do: Path.join(:code.priv_dir(:ash_enterprise), "packs")

  @impl true
  def sections do
    %{
      "AshEnterprise.Integration.Nango.Operations.nango" =>
        "not projected: outbound HTTP operations, described by ash_operations' own manifest",
      "AshEnterprise.SystemOne.JudgedFields.judged_fields" =>
        "not projected: judgment wiring over attributes, not backing"
    }
  end
end
