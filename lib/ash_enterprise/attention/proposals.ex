defmodule AshEnterprise.Attention.Proposals do
  @moduledoc """
  Reads every place that holds proposals and puts them in one list, oldest first
  (`AshEnterprise.Attention.Proposal`).

  ## Each place on its own

  A place is read as the reader, in their tenant, with authorization on. One that cannot be
  read does not leave the list short without a word: it becomes a row that says so. One the
  reader is refused is silence, as a closed door is everywhere else.

  Each place gives `bound/0` rows, its oldest, and a row of its own when it had more.

  ## One cause, one row

  A task whose subject is a proposal in the list is that proposal asking for its decision, so
  only the proposal is listed.
  """

  use Ash.Resource.Preparation
  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Logger

  alias AshEnterprise.Attention.Proposal
  alias AshEnterprise.Attention.Proposals.Places
  alias AshEnterprise.Explore.Labels

  @bound 100

  @doc "The most rows one place gives."
  @spec bound() :: pos_integer()
  def bound, do: @bound

  @impl true
  def prepare(query, _opts, _context) do
    Ash.Query.before_action(query, fn query ->
      context = query.context[:private] || %{}
      actor = context[:actor]

      rows =
        Gettext.with_locale(AshEnterpriseWeb.Gettext, Labels.locale(actor), fn ->
          waiting(actor, query.tenant)
        end)

      Ash.DataLayer.Simple.set_data(query, rows)
    end)
  end

  # A person in no tenant: every place is some tenant's, so there is nothing to ask.
  defp waiting(_actor, nil), do: numbered([unread(:all)])

  defp waiting(actor, tenant) do
    opts = [actor: actor, tenant: tenant, authorize?: true]

    Places.all()
    |> Enum.flat_map(&read(&1, opts))
    |> once()
    |> Enum.sort_by(&{at(&1), &1.id})
    |> numbered()
  end

  defp numbered(rows),
    do: Enum.with_index(rows, fn row, position -> %{row | position: position} end)

  # What cannot be told comes first: it may be older than anything listed.
  defp at(%{notice: :unread}), do: 0
  defp at(%{at: at}), do: DateTime.to_unix(at, :microsecond)

  defp read(place, opts) do
    {rows, beyond} = place |> Places.rows(@bound + 1, opts) |> Enum.split(@bound)
    if beyond == [], do: rows, else: [more(place, List.last(rows)) | rows]
  rescue
    error ->
      if refused?(error) do
        []
      else
        # What failed is for the operator's log: the reader is told only that it did.
        Logger.error(
          "Proposals: #{place} could not be read: #{Exception.format(:error, error, __STACKTRACE__)}"
        )

        [unread(place)]
      end
  end

  defp refused?(%Ash.Error.Forbidden{}), do: true
  defp refused?(_error), do: false

  defp once(rows) do
    listed = for %{id: id} <- rows, into: MapSet.new(), do: id

    Enum.reject(rows, fn row ->
      subject = row.__metadata__[:subject]
      subject != nil and MapSet.member?(listed, subject)
    end)
  end

  defp unread(place) do
    %Proposal{
      id: "unread:#{place}",
      standing: :unknown,
      title: gettext("Some proposals could not be read. What waits there is not known."),
      at: DateTime.utc_now(),
      notice: :unread
    }
  end

  defp more(place, last) do
    %Proposal{
      id: "more:#{place}",
      kind: last.kind,
      title: gettext("More of these wait than the %{count} listed.", count: @bound),
      at: last.at,
      notice: :more
    }
  end
end
