defmodule AshEnterprise.Test.HiddenFields do
  @moduledoc """
  A table in Postgres with fields a plain field policy hides, and the table beside it whose
  surface filters and searches through the relationship.

  The application's own secured columns are not enough to show what `ash_a2ui` does with a
  hidden field: `AshPlatform.Security.Preparations.SecuredFieldRefs` rewrites every read of
  a platform resource before it reaches the database. These two read the credentialing
  tables with nothing of the platform's, so only the field policy and the library stand
  between the reader and the value.
  """

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshEnterprise.Test.HiddenFields.Credential
    resource AshEnterprise.Test.HiddenFields.Document
  end
end
