defmodule AshEnterprise.Acp.TryAgain do
  @moduledoc """
  Ends an ACP call that could not be answered for a trouble of this deployment's. `ash_acp`
  sends the message of what a call raised to the client, so this one names nothing that
  failed (that is in the log).
  """

  defexception message: "This is a problem on our side, so nothing was done. Try again."
end
