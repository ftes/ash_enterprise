defmodule AshEnterprise.Artifacts.StatusMark do
  @moduledoc """
  `status_mark` of a versioned type (`AshEnterprise.Artifacts`): whether its version is in
  force, as a mark beside its status. A draft is proposed, the version in force is admitted,
  and one that a later version or a rollback put out of force is out of date (stale). Read
  from the type's own lifecycle in the register, so the mark and the version pages say the
  same. A status the register does not place is unknown (`nil`).

  A type outside the register gives its own stages: `{StatusMark, stages: %{draft: :draft,
  admitted: :current, retired: :past}}`.
  """

  use Ash.Resource.Calculation

  @marks %{draft: :proposed, current: :admitted, past: :stale}

  @impl true
  def load(_query, _opts, _context), do: [:status]

  @impl true
  def calculate([], _opts, _context), do: []

  def calculate([%resource{} | _rest] = records, opts, _context) do
    stages = opts[:stages] || stages(resource)
    Enum.map(records, &Map.get(@marks, Map.get(stages, &1.status)))
  end

  defp stages(resource) do
    Enum.find_value(AshEnterprise.Artifacts.artifacts(), %{}, fn
      %{resource: ^resource, lifecycle: {:status, stages}} -> stages
      _other -> nil
    end)
  end
end
