defmodule AshEnterprise.Acceptance.EvidenceWorld do
  @moduledoc """
  Where a fixture is in a run's evidence (`AshAcceptance.Evidence.World`), for the
  evidence compiler (`mix ash_enterprise.certify.compile`).

  The journeys' world (`AshEnterprise.Journeys.World`) seeds each person it binds as
  `<name>@example.com`, on every run, so a person's row is the record whose `email` is
  that address, and their `email` attribute is that address. Only the people the world
  declares (`AshEnterprise.Journeys.World.fixtures/0`) are known; anything else is
  `:unknown`, which leaves an observation that needs it unknown, never a pass.
  """

  @behaviour AshAcceptance.Evidence.World

  alias AshEnterprise.Journeys.World

  @impl true
  def row(fixture, _context) do
    case email(fixture) do
      {:ok, email} -> {:ok, %{"email" => email}}
      :unknown -> :unknown
    end
  end

  @impl true
  def attribute(fixture, "email", _opts, _context), do: email(fixture)
  def attribute(_fixture, _attribute, _opts, _context), do: :unknown

  defp email([kind, name]) when is_binary(kind) and is_binary(name) do
    if Enum.any?(World.fixtures(), fn {k, n} -> to_string(k) == kind and n == name end),
      do: {:ok, World.email(name)},
      else: :unknown
  end

  defp email(_fixture), do: :unknown
end
