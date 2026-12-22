defmodule AshEnterprise.Credentialing.Calculations.FullName do
  @moduledoc """
  `Clinician.title`: the clinician's full name, what tells one from another. A part the
  reader may not see, or that is empty, is left out; with neither, there is no name.
  """

  use Ash.Resource.Calculation

  @impl true
  def load(_query, _opts, _context), do: [:first_name, :last_name]

  @impl true
  def calculate(clinicians, _opts, _context),
    do:
      Enum.map(
        clinicians,
        &AshEnterprise.Explore.Labels.joined([&1.first_name, &1.last_name], " ")
      )
end
