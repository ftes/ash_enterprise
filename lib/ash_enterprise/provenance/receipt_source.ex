defmodule AshEnterprise.Provenance.ReceiptSource do
  @moduledoc """
  Where a value came from, as the receipt a page draws beside it (ADR 0078, the
  2026-12-12 amendment): `AshA2ui.Receipt.Source` over
  `AshEnterprise.Provenance.explain/2`.

  The answer is the Why page's and the assistant's: each step and each gap is a row
  of `AshEnterprise.Provenance.Why`, in the same order and the same words, so a
  value has one explanation wherever it is asked for.

  ## Read as the reader

  The address came from a browser. It says which value is asked about and gives no
  right to read it: the walk reads the record as `opts[:actor]` in `opts[:tenant]`,
  and the page's own door (`:why`) is asked here too, because a receipt can be
  opened from an address alone (`?ctx[receipt]=<address>`).

  Whatever keeps a value from the reader gets one answer, the same to the last word:
  a malformed address, a type nobody declared, a record that is not there, one in
  another tenant, one the reader may not read, and a door that is closed. Telling
  them apart would say which addresses have a record.

  ## What is settled

  `mark` is decided here; an `AshProvenance.Step` has no such field.

    * A step is a recorded act, so it is `:admitted`. No explainer names an act that
      waits for a decision, so none is `:proposed`.
    * A step whose record fails the audit chain's verification, or whose chain could
      not be verified, is `:unknown`: the log names the act, and the log is in doubt.
    * A gap is `:unknown`, with its own kind and what it says.

  A `:failed` gap makes the whole answer an `{:error, receipt}`: something that
  should have been read was not, and the page says that it could not be read in full.
  """

  @behaviour AshA2ui.Receipt.Source

  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.Explainers.Audit
  alias AshEnterprise.Provenance.{Registry, Why}
  alias AshEnterprise.Surfaces.Doors
  alias AshProvenance.{Address, Gap, Integrity, Step}

  @impl true
  def explain(address, opts) do
    in_locale(opts[:locale], fn -> answer(address, opts) end)
  end

  # A surface is built in a task of its own, which has no locale of the reader's.
  defp in_locale(nil, fun), do: fun.()
  defp in_locale(locale, fun), do: Gettext.with_locale(AshEnterpriseWeb.Gettext, locale, fun)

  defp answer(address, opts) do
    with true <- Doors.open?(:why, opts[:actor]),
         {:ok, %{explanation: explanation, correlation_ids: correlation_ids}} <-
           address
           |> as_of(opts[:as_of])
           |> Provenance.explain(actor: opts[:actor], tenant: opts[:tenant]) do
      receipt(address, explanation, correlation_ids)
    else
      _closed_or_not_found -> {:error, refused(address)}
    end
  end

  # A page read as of an instant asks about the value it shows, not today's. Only a
  # temporal record has an earlier one, and an address that names an instant keeps its own.
  defp as_of(address, nil), do: address

  defp as_of(address, instant) do
    with {:ok, %Address{as_of: nil} = parsed} <- Address.parse(address, base: Provenance.base()),
         {:ok, resource} <- Registry.resource(parsed.type),
         true <- Ash.Resource.Info.temporal?(resource) do
      Address.to_iri(%{parsed | as_of: instant})
    else
      _its_own_or_none -> address
    end
  end

  @doc """
  An answer that was read, as the receipt of `address`: `{:ok, receipt}`, or
  `{:error, receipt}` when part of it failed.
  """
  @spec receipt(String.t(), AshProvenance.Explanation.t(), map()) ::
          {:ok, AshA2ui.Receipt.t()} | {:error, AshA2ui.Receipt.t()}
  def receipt(address, explanation, correlation_ids) do
    bounds = explanation.bounds
    found = explanation.steps ++ explanation.gaps
    # The row that says the walk was cut is the receipt's own `cut?`.
    rows = explanation |> Why.rows(correlation_ids) |> Enum.reject(&(&1.relation == :cut))

    receipt = %{
      address: address,
      subject_label: label(explanation.subject),
      cut?: bounds.cut?,
      bounds: Map.take(bounds, [:max_depth, :max_steps, :depth, :step_count]),
      steps: found |> Enum.zip(rows) |> Enum.map(&step/1)
    }

    if Enum.any?(explanation.gaps, &(&1.kind == :failed)),
      do: {:error, receipt},
      else: {:ok, receipt}
  end

  # One answer for every address that opens nothing. It holds what was asked and
  # nothing that was found out.
  defp refused(address) do
    %{
      address: address,
      subject_label: "",
      cut?: false,
      bounds: %{max_depth: 0, max_steps: 0, depth: 0, step_count: 0},
      steps: [
        %{
          what: dgettext("provenance", "Nothing to show for this address"),
          mark: :unknown,
          gap: %{
            kind: :unreadable,
            detail:
              dgettext("provenance", "It names no value, or the value is not yours to read.")
          }
        }
      ]
    }
  end

  # `what` is the step's relation in words, so a receipt's own `relation` is left out.
  defp step({%Step{} = step, row}) do
    %{
      what: row.what,
      mark: mark(step),
      value: step.value,
      at: step.at,
      by: row[:by],
      on_behalf_of: row[:on_behalf_of],
      summary: step_summary(row),
      context: row[:context],
      integrity: row[:integrity],
      activity: row[:activity],
      correlation_id: row[:correlation_id]
    }
  end

  defp step({%Gap{} = gap, row}) do
    %{
      what: row.what,
      mark: :unknown,
      gap: %{kind: gap.kind, detail: sentence([row[:summary], from(row)])},
      at: gap.at,
      activity: row[:activity]
    }
  end

  defp mark(%Step{integrity: %Integrity{status: status}}) when status in [:altered, :broken_link],
    do: :unknown

  defp mark(%Step{} = step), do: if(Audit.unverified?(step), do: :unknown, else: :admitted)

  # What the report has a column for and a receipt's step does not: what the step
  # came from, the plan it ran, and that it speaks of the record and not the value.
  defp step_summary(row) do
    sentence([
      row[:summary],
      from(row),
      row[:plan] && dgettext("provenance", "Plan: %{plan}", plan: row.plan),
      row.granularity == :record &&
        dgettext("provenance", "About the record, not this value alone")
    ])
  end

  defp from(%{from: from}), do: dgettext("provenance", "From: %{from}", from: from)
  defp from(_row), do: nil

  defp sentence(parts) do
    case Enum.filter(parts, &(is_binary(&1) and &1 != "")) do
      [] -> nil
      said -> Enum.join(said, ". ")
    end
  end

  # The field's name, in the words the pages use for it.
  defp label(%Address{attribute: nil}), do: ""

  defp label(%Address{attribute: attribute}) do
    Gettext.dgettext(
      AshEnterpriseWeb.Gettext,
      "a2ui_metadata",
      Phoenix.Naming.humanize(attribute)
    )
  end
end
