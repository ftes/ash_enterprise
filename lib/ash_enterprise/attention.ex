defmodule AshEnterprise.Attention do
  @moduledoc """
  What needs someone, as records with a state (ADR 0092): one list, and the worst
  severity open in it.

  It is a read model. Nothing is stored here: each `AshEnterprise.Attention.Item` is
  computed, when it is asked for, from the record that has the state (a task, a run, a
  compliance finding), read as the person asking, in their tenant, under that record's own
  policies. Someone changes an item's state where the record is decided, never here.

  ## Asking

      Attention.items(:unacked, actor: actor, tenant: tenant)
      Attention.worst_open_severity(actor: actor, tenant: tenant)
      Attention.summary(actor: actor, tenant: tenant)

  The modes are ADR 0092's: `:unacked`, `:all`, `:shelved`, `:blocked` and `:rectified`
  (`AshEnterprise.Attention.Item` says what each holds).

  ## What it promises

    * **A source that cannot be read is said to be unknown.** It becomes an item of its own,
      blocked and critical, in every mode the source has a part in; the answer is never
      shorter, or calmer, without saying why (`AshEnterprise.Attention.Reading`).
    * **Unknown is never a pass.** A state that means "not known" is `:blocked`, and so is a
      state this reads for the first time (`AshEnterprise.Attention.Scale.blocked?/1`).
    * **A closed door is silence.** A finding's own policy says whose it is, not who may
      look at compliance; a door says that (ADR 0035). To a person it refuses, they contribute nothing: no
      item, no count, no severity, and no word that there was something to refuse.
    * **The order is total.** Severity, then active before resolved, then unacknowledged
      first, then newest, then the item's id, so the same items always come in the same
      order.
    * **The bound is said.** Each source gives at most `AshEnterprise.Attention.Reading.bound/0`
      items, its worst, chosen in the database; a source that had more says so in an item.
  """

  use Ash.Domain, otp_app: :ash_enterprise

  alias AshEnterprise.Attention.{Item, Proposal}

  resources do
    # No table: an item is computed from the record whose state it is.
    resource Item do
      define :unacked_items, action: :unacked
      define :all_items, action: :all
      define :shelved_items, action: :shelved
      define :blocked_items, action: :blocked
      define :rectified_items, action: :rectified
      define :summary, action: :summary
      define :worst_open_severity, action: :worst_open_severity
    end

    # No table either: what waits for a decision, which nothing is wrong about. It has no part
    # in the list or the badge above.
    resource Proposal do
      define :waiting_proposals, action: :waiting
    end
  end

  @typedoc "Which items a list holds (ADR 0092)."
  @type mode :: :unacked | :all | :shelved | :blocked | :rectified

  @doc "The items of `mode`, in order, as the actor in `opts` and in its tenant."
  @spec items(mode(), keyword()) :: {:ok, [Item.t()]} | {:error, Ash.Error.t()}
  def items(mode \\ :unacked, opts)
  def items(:unacked, opts), do: unacked_items(opts)
  def items(:all, opts), do: all_items(opts)
  def items(:shelved, opts), do: shelved_items(opts)
  def items(:blocked, opts), do: blocked_items(opts)
  def items(:rectified, opts), do: rectified_items(opts)
end
