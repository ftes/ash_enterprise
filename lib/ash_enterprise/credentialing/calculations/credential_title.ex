defmodule AshEnterprise.Credentialing.Calculations.CredentialTitle do
  @moduledoc """
  `Credential.title`: what tells one credential from another, in the reader's language: its
  kind, whose it is and the body that issued it, such as "Licence, Imogen Hale, Example
  Physiotherapy Board". The person comes before the body, so a name cut short to fit a row
  still says whose it is. Not its number: that is a secured column, and a name is in places a
  secured value never is, such as the browser's title.

  The clinician is read as the reader, so one they may not read, or a part of the name they
  may not see, is left out of it.

  With `whose?: false` it is `Credential.short_title`, the same name without whose it is: what
  a list of one clinician's credentials calls each (`AshEnterprise.Explore.Page.related!/3`).
  """

  use Ash.Resource.Calculation

  alias AshA2ui.TypeMapper
  alias AshEnterprise.Credentialing.Credential
  alias AshEnterprise.Explore.Labels

  @impl true
  def init(opts), do: {:ok, Keyword.put_new(opts, :whose?, true)}

  @impl true
  def load(_query, opts, _context),
    do: [:kind, :issuer] ++ if(opts[:whose?], do: [:clinician_id], else: [])

  @impl true
  def calculate(credentials, opts, context) do
    credentials = if opts[:whose?], do: whose(credentials, context), else: credentials

    locale = Labels.locale(context.actor)
    kinds = TypeMapper.choices(Credential, :kind)
    choice = TypeMapper.choice_context(Credential, :kind)

    Enum.map(credentials, fn credential ->
      kind =
        case List.keyfind(kinds, credential.kind, 0) do
          {_kind, label} -> Labels.choice(label, choice, locale)
          nil -> nil
        end

      Labels.joined(
        [kind, if(opts[:whose?], do: name(credential.clinician)), credential.issuer],
        ", "
      )
    end)
  end

  # Read here, as the reader: a calculation's own loads are not asked of the clinician's
  # policies.
  defp whose(credentials, context),
    do:
      Ash.load!(credentials, [clinician: [:title]],
        actor: context.actor,
        tenant: context.tenant,
        authorize?: context.authorize?
      )

  defp name(%{title: title}), do: title
  defp name(_none_to_read), do: nil
end
