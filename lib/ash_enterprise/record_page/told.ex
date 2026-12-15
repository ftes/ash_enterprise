defmodule AshEnterprise.RecordPage.Told do
  @moduledoc """
  What an audit event says to its reader (`AshEnterprise.RecordPage.History`): `told` is all
  of it, and `part:` one part of that, in words.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.RecordPage.History

  @impl true
  def load(_query, opts, _context), do: if(opts[:part], do: [:told], else: History.reads())

  @impl true
  def calculate(events, opts, context) do
    case opts[:part] do
      nil -> History.tell(events, context)
      part -> Enum.map(events, &Map.fetch!(&1.told, part))
    end
  end
end
