defmodule AshEnterprise.Provenance.Calculations.Receipt do
  @moduledoc """
  The address of a record's field (ADR 0078), for the button that opens its receipt:

      calculate :name_receipt, :string, {Receipt, field: :name}

  `receipt true` on a surface's `field :name` reads it from `name_receipt`.

  The address holds the record's id and the field's name, and no value. It is `nil`,
  so there is no button, unless the reader has the Why page open (`ont_why`) and the
  receipts beside values turned on (`ont_steward_why`), and the resource is one an
  address can name (`AshEnterprise.Provenance.Registry`). A flag offers a receipt and
  authorizes nothing: the receipt is read as the reader, through the policies of
  every record it asks about. The check reads the reader's precomputed context and
  never queries (`AshEnterprise.Flags.enabled?/2`).

  With `hidden_by: :attribute`, a record whose attribute is set has no receipt: a
  value hidden from its reader (an audited pair's score) does not open beside it.
  """

  use Ash.Resource.Calculation

  alias AshEnterprise.Flags
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Registry
  alias AshProvenance.Address

  @flags ["ont_why", "ont_steward_why"]

  @impl true
  def init(opts) do
    if is_atom(opts[:field]) and not is_nil(opts[:field]),
      do: {:ok, opts},
      else: {:error, "field is required"}
  end

  @impl true
  def load(_query, opts, _context), do: List.wrap(opts[:hidden_by])

  @impl true
  def calculate([], _opts, _context), do: {:ok, []}

  def calculate([%resource{} | _] = records, opts, context) do
    with true <- Enum.all?(@flags, &Flags.enabled?(context.actor, &1)),
         {:ok, type} <- Registry.token(resource) do
      base = Provenance.base()
      {:ok, Enum.map(records, &address(&1, base, type, opts[:field], opts[:hidden_by]))}
    else
      _off_or_unaddressable -> {:ok, Enum.map(records, fn _record -> nil end)}
    end
  end

  defp address(record, base, type, field, hidden_by) when not is_nil(hidden_by) do
    if is_nil(Map.get(record, hidden_by)), do: address(record, base, type, field, nil)
  end

  defp address(record, base, type, field, nil) do
    Address.to_iri(
      Address.new!(
        base: base,
        type: type,
        id: to_string(record.id),
        attribute: Atom.to_string(field)
      )
    )
  end
end
