defmodule AshEnterprise.Execution.InvocationRequest do
  @moduledoc """
  What a request for a governed invocation answers: the map
  `AshEnterprise.Execution.Actions.RequestInvocation` returns, as a type.

  A generic action that asks for a governed target returns this rather than a
  bare `:map`, so its declaration says what the caller gets back. An ash_ai
  tool over such an action can then set `output_schema?: true`, and MCP
  clients are told the result's shape (ADR 0046 item 1: the declaration is the
  only source of an output shape).

  Every key is always present. `invocation_id`, `target` and `status` are never
  nil; `failure_class` and `error_code` are set when the request was rejected,
  `reason` when the request was made with one (the first one: a repeat request
  keeps it), and `approval_url` when it waits for an approval.
  """

  use Ash.Type.NewType,
    subtype_of: :map,
    constraints: [
      fields: [
        invocation_id: [
          type: :uuid,
          allow_nil?: false,
          description: "The invocation's id, to follow the request."
        ],
        target: [
          type: :string,
          allow_nil?: false,
          description: "The governed action the request is for."
        ],
        status: [
          type: :string,
          allow_nil?: false,
          description: "Where the request stands, such as awaiting_approval."
        ],
        failure_class: [
          type: :string,
          description: "Why the request was rejected, when it was."
        ],
        error_code: [
          type: :string,
          description: "The error the rejection carries, when it was rejected."
        ],
        reason: [
          type: :string,
          description:
            "The reason the request carries, as its approver reads it: the one it was first made with."
        ],
        approval_url: [
          type: :string,
          description: "Where the request waits for a person to approve it, when it does."
        ]
      ]
    ]
end
