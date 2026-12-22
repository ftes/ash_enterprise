defmodule AshEnterprise.Explore.Changes.KeepExploration do
  @moduledoc """
  Fills a saved set from the exploration it is saved from: the type and the question of the
  address, held to the page of the person saving it, and for a static set the records that
  page finds for them. An exploration they could not open is not kept.
  """

  use Ash.Resource.Change
  use Gettext, backend: AshEnterpriseWeb.Gettext

  alias Ash.Changeset
  alias AshEnterprise.Explore
  alias AshEnterprise.Explore.{Page, Question}

  @impl true
  def change(changeset, _opts, %{actor: actor}) do
    Changeset.before_action(changeset, &keep(&1, actor))
  end

  defp keep(changeset, actor) do
    question = changeset |> Changeset.get_argument(:question) |> Question.new()

    with {:ok, type} <- Explore.fetch(Changeset.get_argument(changeset, :type), actor),
         true <- Question.keepable?(question),
         %{surface: surface} = Page.build!(type, actor, asked: Question.asked(question)),
         {:ok, question} <- Question.ask(surface, question) do
      changeset
      |> Changeset.force_change_attribute(:type, type.key)
      |> keep(Changeset.get_attribute(changeset, :kind), surface, question, actor)
    else
      _not_theirs_to_ask ->
        refuse(changeset, :title, dgettext_noop("errors", "this exploration cannot be saved"))
    end
  end

  defp keep(changeset, :dynamic, _surface, question, _actor),
    do: Changeset.force_change_attribute(changeset, :question, question)

  defp keep(changeset, :static, surface, question, actor) do
    case Question.ids(surface, question, actor) do
      {:ok, [_ | _] = ids} ->
        Changeset.force_change_attribute(changeset, :member_ids, ids)

      {:ok, []} ->
        refuse(changeset, :kind, dgettext_noop("errors", "there are no records here to keep"))

      :too_many ->
        refuse(
          changeset,
          :kind,
          dgettext_noop(
            "errors",
            "this finds more than %{bound} records: narrow it, or keep the question"
          ),
          bound: Question.bound()
        )

      :error ->
        refuse(changeset, :title, dgettext_noop("errors", "this exploration cannot be saved"))
    end
  end

  defp refuse(changeset, field, message, vars \\ []),
    do: Changeset.add_error(changeset, [field: field, message: message] ++ vars)
end
