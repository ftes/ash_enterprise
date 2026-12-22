defmodule AshEnterprise.Audit.KnownAt.Snapshot do
  @moduledoc """
  One record as its audit events described it at a cutoff (`AshEnterprise.Audit.KnownAt`).

  `fields` has an entry for every attribute the resource declares. `digest` identifies the
  evidence: it is taken over the chain hashes of the events the snapshot was folded from, so
  it changes when, and only when, a different set of events is read.
  """

  @enforce_keys [:resource, :record_id, :destroyed?, :fields, :last_sequence, :digest]
  defstruct [:resource, :record_id, :destroyed?, :fields, :last_sequence, :digest]

  @typedoc """
  What the log says about one attribute.

    * `{:known, value}` - the action recorded this value as the one it wrote.
    * `{:submitted, value}` - the caller submitted this value. The log does not say whether
      the action changed it before writing.
    * `:never_written` - the record's whole history is here and no event wrote it.
    * `{:unknown, reason}` - the log cannot answer. Never to be read as `nil`.
  """
  @type field ::
          {:known, term()}
          | {:submitted, term()}
          | :never_written
          | {:unknown,
             :redacted
             | :history_incomplete
             | :outside_tenant
             | :upsert
             | :argument
             | :generated
             | :uncastable}

  @type t :: %__MODULE__{
          resource: module(),
          record_id: Ash.UUID.t(),
          destroyed?: boolean(),
          fields: %{atom() => field()},
          last_sequence: pos_integer(),
          digest: String.t()
        }
end
