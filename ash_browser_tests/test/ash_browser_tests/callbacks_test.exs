defmodule AshBrowserTests.CallbacksTest do
  @moduledoc false
  # A callback of a module that no test has called yet is found: the module is loaded
  # to be asked. A run that captures evidence asks its host for `stack/1` before it
  # calls the host for anything else (journey_evidence_test.exs).
  use ExUnit.Case, async: false

  alias AshBrowserTests.Callbacks

  @tag :tmp_dir
  test "a module that is not loaded yet is loaded to be asked", %{tmp_dir: dir} do
    module = Module.concat(__MODULE__, "NotLoaded#{System.unique_integer([:positive])}")

    [{^module, beam}] =
      Code.compile_string("defmodule #{inspect(module)} do def stack(_context), do: nil end")

    :code.purge(module)
    :code.delete(module)
    File.write!(Path.join(dir, "#{module}.beam"), beam)
    Code.prepend_path(dir)
    on_exit(fn -> Code.delete_path(dir) end)

    refute function_exported?(module, :stack, 1)
    assert Callbacks.defines?(module, :stack, 1)
    refute Callbacks.defines?(module, :stack, 2)
  end

  test "a module that does not exist defines nothing" do
    refute Callbacks.defines?(AshBrowserTests.CallbacksTest.Missing, :stack, 1)
  end
end
