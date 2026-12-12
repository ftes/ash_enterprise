defmodule AshEnterprise.Test.FaultyExtension do
  @moduledoc """
  An extension whose doors go wrong in each way one can, and a surface behind a door
  nobody declared. Every one of its surfaces must be closed to everybody, on the web and
  on ACP (`AshEnterprise.Surfaces.ExtensionTest`).

  The doors misbehave for a person whose email starts with `faulty-` and answer `false`
  for anyone else, so the rest of the suite does not log their faults.
  """

  @behaviour AshEnterprise.Surfaces.Extension

  alias AshEnterprise.Surfaces.Surface
  alias AshEnterpriseWeb.Test.FaultyLive

  @doors [:faulty_raises, :faulty_throws, :faulty_exits, :faulty_truthy, :faulty_nil]

  @impl true
  def surfaces do
    for {door, order} <- Enum.with_index(@doors ++ [:faulty_undeclared]) do
      name = door |> Atom.to_string() |> String.replace("_", " ")

      %Surface{
        key: door,
        audience: [:member],
        label: String.capitalize(name),
        blurb: "Closed to everybody.",
        group: :faulty,
        order: order,
        path: "/faulty/" <> Atom.to_string(door),
        live: FaultyLive,
        live_action: door,
        door: door,
        acp: %{command: name}
      }
    end
  end

  @impl true
  def groups, do: [%{key: :faulty, label: "Faulty", menu: :work, blurb: "Closed."}]

  @impl true
  def doors, do: @doors

  @impl true
  def open?(door, actor),
    do: String.starts_with?(to_string(actor.email), "faulty-") && misbehave(door)

  defp misbehave(:faulty_raises), do: raise("the door is broken")
  defp misbehave(:faulty_throws), do: throw(true)
  defp misbehave(:faulty_exits), do: exit(:normal)
  defp misbehave(:faulty_truthy), do: :yes
  defp misbehave(:faulty_nil), do: nil

  @impl true
  def audience(_door), do: raise("no sentence either")

  @impl true
  def closed(_door), do: raise("no way out either")
end
