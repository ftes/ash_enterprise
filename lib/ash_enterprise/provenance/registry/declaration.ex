defmodule AshEnterprise.Provenance.Registry.Declaration do
  @moduledoc """
  What the registry of addresses (`AshEnterprise.Provenance.Registry`) may declare,
  checked while it compiles.

  One token for two resources would answer one address two ways. Two tokens for one
  resource would leave its older addresses behind. A resource that is both registered
  and left out says two things about who may reach it. The lists themselves are
  checked, before any map can keep the last of a duplicate and hide it.
  """

  @token ~r/\A[a-z][a-z0-9_]*\z/

  @doc """
  `:ok`, or an `ArgumentError` naming the conflict. `pairs` is `[{token, resource}]`
  and `left_out` is `[{reason, [resource]}]`.
  """
  @spec check!([{String.t(), module()}], [{String.t(), [module()]}]) :: :ok
  def check!(pairs, left_out) do
    tokens = Enum.map(pairs, &elem(&1, 0))
    resources = Enum.map(pairs, &elem(&1, 1))
    omitted = Enum.flat_map(left_out, &elem(&1, 1))

    refuse(Enum.reject(tokens, &(&1 =~ @token)), "a type token is not a lowercase identifier")
    refuse(repeated(tokens), "two resources are registered under one type token")
    refuse(repeated(resources), "a resource is registered under two type tokens")
    refuse(repeated(omitted), "a resource is left out twice")
    refuse(Enum.filter(omitted, &(&1 in resources)), "a resource is registered and left out")
  end

  defp repeated(names), do: Enum.uniq(names -- Enum.uniq(names))

  defp refuse([], _problem), do: :ok

  defp refuse(names, problem),
    do: raise(ArgumentError, "#{problem}: #{Enum.map_join(names, ", ", &name/1)}")

  defp name(name) when is_binary(name), do: name
  defp name(module), do: inspect(module)
end
