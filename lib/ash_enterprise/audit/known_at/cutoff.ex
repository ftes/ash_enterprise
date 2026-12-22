defmodule AshEnterprise.Audit.KnownAt.Cutoff do
  @moduledoc """
  A point in one tenant's audit chain: every event up to and including `sequence` had been
  recorded, and none after it counts. Built by `AshEnterprise.Audit.KnownAt.cutoff/2`.

  It carries its tenant because a sequence only means something within one chain.
  `history` is `:purged` when the chain's oldest events have been deleted (ADR 0024), so a
  record last written before the purge may be missing altogether.
  """

  @enforce_keys [:tenant, :instant, :sequence, :history]
  defstruct [:tenant, :instant, :sequence, :history]

  @type t :: %__MODULE__{
          tenant: Ash.UUID.t(),
          instant: DateTime.t(),
          sequence: non_neg_integer(),
          history: :complete | :purged
        }
end
