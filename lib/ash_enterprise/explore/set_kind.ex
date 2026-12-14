defmodule AshEnterprise.Explore.SetKind do
  @moduledoc "What a saved set keeps (`AshEnterprise.Explore.SavedSet`)."

  use Ash.Type.Enum,
    values: [
      dynamic: [label: "The question, asked again each time"],
      static: [label: "The records found now"]
    ]
end
