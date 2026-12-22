defmodule AshEnterpriseWeb.A2ui.Judgments.FactsUI do
  @moduledoc """
  The facts current now, per subject and predicate (ADR 0061). The surface
  is `AshJudgments.A2ui.Facts`, bound to this application's facts
  resource. Read-only. Served at `/app/judgments/facts`.

  Each row selects its fact, and the selected fact's lineage is listed under
  the table (`AshEnterprise.SystemOne.FactLineage`, S1-111): its admission and
  grade, the decision and whether its band table is certified, the judgments it
  read, the instrument that answered and the evidence cited, each a step or a
  typed gap, read as the signed-in person. `?ctx[fact]=<id>` opens the surface
  with that fact selected.
  """
  use AshJudgments.A2ui.Facts,
    resource: AshEnterprise.SystemOne.Fact,
    lineage: AshEnterprise.SystemOne.FactLineage
end
