defmodule AshEnterprise.Compliance.Authorship do
  @moduledoc """
  Who writes a rule set and who puts it into force, for `AshCompliance.Authorship`
  (`config :ash_compliance, authorship:`). A draft goes into force only by a person who did
  not write it (ADR 0077).

  It is a separation of duties and not row access, so it is no policy and no `forbid_if`: the
  grants say who may put a rule set into force, and this says which of them it may be for this
  one (`docs/manifesto/03-authorization-is-data.md`).

    * **A person** is themselves. Somebody acting as another person
      (`AshPlatform.Attribution.acting_as/2`) is both of them: what they draft has two
      authors, and they put into force only what neither of them wrote.
    * **A person whose account is not active** is nobody, whatever session they still hold.
      The account is read when the act runs.
    * **An automation principal** writes as the person it acts for and puts nothing into force.
      So does a person who has asked for work to run as one.
    * **A system actor** with authority is the system. The seeds name `SystemActor.seed/0`.
    * **Anything else** is unknown, a call that names no actor and the `ai` label included.
  """

  @behaviour AshCompliance.Authorship

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Platform.AutomationPrincipal
  alias AshPlatform.{Attribution, SystemActor}

  require Ash.Query

  @impl true
  def who(%SystemActor{} = actor),
    do: if(SystemActor.privileged?(actor), do: :system, else: :unknown)

  def who(%AutomationPrincipal{id: id}) when is_binary(id), do: {:automation, [id]}

  def who(%User{id: id} = user) when is_binary(id) do
    people = Enum.uniq([id | List.wrap(Attribution.operator_id(user))])

    cond do
      AutomationPrincipal.requested(user) -> {:automation, people}
      active?(people) -> {:person, people}
      true -> :unknown
    end
  end

  def who(_actor), do: :unknown

  # The platform's own question about the accounts. Nothing it reads leaves here.
  defp active?(ids) do
    User
    |> Ash.Query.filter(id in ^ids and lifecycle_status == :active)
    |> Ash.count!(authorize?: false) == length(ids)
  end
end
