defmodule AshEnterprise.Artifacts.Differs.RuleSet do
  @moduledoc """
  Two revisions of a rule set (`AshCompliance.Resources.RuleSetRevision`), compared by
  `AshCompliance.RuleSet.Diff` over the rule bundle they pin (`rules_json`), never its
  text: the layer and combining algorithm, each rule by its id, and each fact the rules
  read.

  A bundle that does not decode is an error, not an empty rule set.

  The package owns the comparison, so it changes with the bundle format it reads. This
  module gives the aspects their labels in this application's catalogue and turns the
  package's plain change maps into `AshVersions.Change`s.
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  use AshVersions.Differ.Wrapper,
    diff: AshCompliance.RuleSet.Diff,
    aspects: [
      layer: dgettext_noop("artifacts", "Layer"),
      rules: dgettext_noop("artifacts", "Rules"),
      facts: dgettext_noop("artifacts", "Facts")
    ]
end
