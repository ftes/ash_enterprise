defmodule AshBrowserTests.Callbacks do
  @moduledoc """
  The callbacks of the application under test that this package calls: those of a journey
  host, a surfaces host, a tables host, a personas module or an app provider. One that is
  optional is asked for with `defines?/3`.
  """

  @doc """
  Whether `module` defines `name/arity`, loading it first. `function_exported?/3` answers
  `false` for a module that is not loaded yet, and a module of the application is loaded
  the first time a test calls it. Without the load, an optional callback would be skipped
  or called depending on the order the tests ran in.
  """
  @spec defines?(module(), atom(), arity()) :: boolean()
  def defines?(module, name, arity),
    do: Code.ensure_loaded?(module) and function_exported?(module, name, arity)
end
