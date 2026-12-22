defmodule AshBrowserTests.Journeys.Secrets do
  @moduledoc """
  Keeps the values of the sessions a run installed
  (`AshBrowserTests.Journeys.Session.secrets/1`) out of what the run writes: its
  error messages, failure snapshots, HAR and run manifest.

  The runner knows each value it installed, so it replaces each one wherever it
  appears, whatever it looks like, on top of the token-shaped redaction a
  measurement already gets (`AshJourneys.Manifest.Measurement.redact/1`).
  """

  @redacted "[redacted]"

  @doc """
  `term` with each of `secrets` replaced by `#{@redacted}` in every string inside
  it: in a string, and in the keys and values of maps, lists, tuples and
  structs. `secrets` are replaced longest first, so one inside another goes with
  it.
  """
  @spec scrub(term(), [String.t()]) :: term()
  def scrub(term, []), do: term

  def scrub(text, secrets) when is_binary(text),
    do: Enum.reduce(secrets, text, &String.replace(&2, &1, @redacted))

  def scrub(list, secrets) when is_list(list), do: Enum.map(list, &scrub(&1, secrets))

  def scrub(tuple, secrets) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> scrub(secrets) |> List.to_tuple()

  def scrub(%DateTime{} = time, _secrets), do: time

  def scrub(%_{} = struct, secrets) do
    struct
    |> Map.from_struct()
    |> scrub(secrets)
    |> then(&struct(struct.__struct__, &1))
  end

  def scrub(%{} = map, secrets),
    do: Map.new(map, fn {key, value} -> {scrub(key, secrets), scrub(value, secrets)} end)

  def scrub(other, _secrets), do: other

  @doc "Whether any of `secrets` appears in `text`."
  @spec leaks?(String.t(), [String.t()]) :: boolean()
  def leaks?(text, secrets) when is_binary(text),
    do: Enum.any?(secrets, &String.contains?(text, &1))
end
