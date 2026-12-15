defmodule AshEnterprise.Credentialing.Calculations.CredentialTitle do
  @moduledoc """
  `Credential.title`: what tells one credential from another, its kind and whose it is, such
  as "Licence, Imogen Hale", in the reader's language. The clinician is read as the reader,
  so one they may not read, or a part of the name they may not see, is left out of it.
  """

  use Ash.Resource.Calculation

  alias AshA2ui.TypeMapper
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Explore.Labels

  @impl true
  def load(_query, _opts, _context), do: [:kind, :clinician_id]

  # Read here, as the reader: a calculation's own loads are not asked of the clinician's
  # policies.
  @impl true
  def calculate(credentials, _opts, context) do
    credentials =
      Ash.load!(credentials, [clinician: [:title]],
        actor: context.actor,
        tenant: context.tenant,
        authorize?: context.authorize?
      )

    locale = Labels.locale(context.actor)
    kinds = TypeMapper.choices(Credential, :kind)
    choice = TypeMapper.choice_context(Credential, :kind)

    Enum.map(credentials, fn credential ->
      kind =
        case List.keyfind(kinds, credential.kind, 0) do
          {_kind, label} -> Labels.choice(label, choice, locale)
          nil -> nil
        end

      Labels.joined([kind, whose(credential.clinician)], ", ")
    end)
  end

  defp whose(%{title: title}), do: title
  defp whose(_none_to_read), do: nil
end
