defmodule AshEnterprise.Induction.GateSnapshot do
  @moduledoc """
  The gate walk's snapshot codec for the research facade: every
  `Boxic.DMN.Model` a gate candidate carries travels through the
  checkpoint as base64 of its Erlang external term, under a marker key,
  and comes back a model on resume.

  Why not XML: the live seed table's `<description>` provenance is not
  retained by the DMN loader, so `DMN.encode_xml/2` refuses the model on
  fidelity grounds — and a snapshot must survive, not pass an artifact
  gate. The external term format round-trips exactly. The checkpoint's
  JSON :map carries the base64 as a string; the codec is the only reader
  and writer, the data is machinery-written, and `binary_to_term/2`
  without `:safe` is bounded by the loader's own struct.

  The kernel's resumable snapshot is plain data, and the facade stores it
  as JSON — which a candidate struct is not. The laws space needs no codec
  (its candidates are plain maps); the gate space does, so its walks pass
  `snapshot_encode`/`snapshot_decode` (`opts/0`) and everything else stays
  the facade's business. Decoder-side results stay plain maps, exactly as
  the laws path's JSON round trip leaves them — the kernel accepts those,
  and a resumed walk reproduces the uninterrupted frontier bit-for-bit
  either way.
  """

  alias Boxic.DMN

  # Sobelow reads `@sobelow_skip` out of the source AST, so nothing in the
  # compiled module ever consults it and Elixir reports it as "set but never
  # used" — which `--warnings-as-errors` turns into a failed build.
  # Persisting it writes the value into the beam's attribute chunk, which
  # counts as a use (the audit/export pattern).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  # Sobelow reads the skip from the source AST; persisting it keeps the
  # compiler honest (the audit/export pattern). The decoder's input is
  # machinery-written — the checkpoint's own :state, the only writer being
  # `encode/1` in this module — and the iron-law #10 rationale holds: the
  # keys are the kernel's fixed vocabulary, restored through
  # `String.to_existing_atom/1` upstream in the facade.
  @marker "__dmn_model__"

  @doc "The facade opts a gate walk passes: `snapshot_encode` and `snapshot_decode`."
  @spec opts() :: keyword()
  def opts do
    [snapshot_encode: &encode/1, snapshot_decode: &decode/1]
  end

  @spec encode(term()) :: term()
  def encode(term), do: walk(term)

  @spec decode(term()) :: term()
  def decode(term), do: unwrap(term)

  defp walk(%DMN.Model{} = model) do
    %{@marker => Base.encode64(:erlang.term_to_binary(model))}
  end

  # Keys keep their own kind: the checkpoint's JSON round trip already
  # turns atom keys into strings, and the facade restores the vocabulary
  # it knows on the way back.
  defp walk(%{} = map), do: Map.new(map, fn {k, v} -> {k, walk(v)} end)
  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)

  defp walk(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> Enum.map(&walk/1) |> List.to_tuple()
  end

  defp walk(other), do: other

  # Skipped by name, on this function, the audit/export way: the decoder's
  # input is machinery-written (the checkpoint's own :state; encode/1 in
  # this module is the only writer) and the atoms all pre-exist once Boxic
  # is loaded — the :safe flag enforces it.
  @sobelow_skip ["Misc.BinToTerm"]
  defp unwrap(%{@marker => encoded}) when is_binary(encoded) do
    # `:safe` never creates atoms; every atom in the model pre-exists once
    # Boxic is loaded (the field names, hit policies, profile names are its
    # own), which is also what keeps the decoder inside the dependency's
    # vocabulary — the iron-law #10 rationale, enforced by the flag.
    :erlang.binary_to_term(Base.decode64!(encoded), [:safe])
  end

  defp unwrap(%{} = map), do: Map.new(map, fn {k, v} -> {k, unwrap(v)} end)
  defp unwrap(list) when is_list(list), do: Enum.map(list, &unwrap/1)

  defp unwrap(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> Enum.map(&unwrap/1) |> List.to_tuple()
  end

  defp unwrap(other), do: other
end
