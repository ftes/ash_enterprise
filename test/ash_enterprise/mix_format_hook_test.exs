defmodule AshEnterprise.MixFormatHookTest do
  @moduledoc """
  `scripts/mix-format-hook.sh` is the pre-commit hook for `mix format` (.githooks/pre-commit). It is
  run here against a temporary git repository, with a stand-in `devenv` where the real one
  would be slow or absent.

  A pass formats nothing it should not; a refusal is a non-zero exit. The only exit 0 that
  checked nothing is the one that says so: devenv or `deps/` missing.
  """

  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/mix-format-hook.sh", __DIR__)
  @formatted "defmodule Hooked do\n  def a, do: 1\nend\n"
  @unformatted "defmodule  Hooked do\ndef a,   do: 1\nend\n"

  setup do
    dir = Path.join(System.tmp_dir!(), "mix-format-hook-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "deps"))
    File.mkdir_p!(Path.join(dir, "bin"))
    {_, 0} = System.cmd("git", ["init", "-q"], cd: dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    # A PATH holding only what the script needs, so a missing devenv is really missing.
    for tool <- ~w(git timeout dirname sleep) do
      File.ln_s!(System.find_executable(tool), Path.join([dir, "bin", tool]))
    end

    {:ok, dir: dir}
  end

  defp write!(dir, name, content) do
    File.write!(Path.join(dir, name), content)
    name
  end

  # Runs the hook in `dir`. `env` entries with a nil value are unset.
  defp hook(dir, files, env) do
    System.cmd(System.find_executable("bash"), [@script | files],
      cd: dir,
      env: env,
      stderr_to_stdout: true
    )
  end

  defp devenv_stand_in!(dir, body) do
    path = Path.join([dir, "bin", "devenv"])
    File.write!(path, "#!#{System.find_executable("bash")}\n" <> body)
    File.chmod!(path, 0o755)
  end

  # Inside "devenv": DEVENV_ROOT set and the real mix on PATH.
  defp in_devenv(dir), do: [{"DEVENV_ROOT", dir}]

  test "a formatted file passes and is left as it was", %{dir: dir} do
    file = write!(dir, "ok.ex", @formatted)

    assert {_, 0} = hook(dir, [file], in_devenv(dir))
    assert File.read!(Path.join(dir, file)) == @formatted
  end

  test "an unformatted file refuses the commit and is formatted for review", %{dir: dir} do
    file = write!(dir, "bad.ex", @unformatted)

    assert {out, 1} = hook(dir, [file], in_devenv(dir))
    assert out =~ "reformatted bad.ex"
    assert File.read!(Path.join(dir, file)) == @formatted
  end

  test "outside a devenv shell it formats through `devenv shell`", %{dir: dir} do
    # The stand-in runs the command it is given, as `devenv shell -- <cmd>` does.
    devenv_stand_in!(dir, "shift 2\nexec \"$@\"\n")
    file = write!(dir, "bad.ex", @unformatted)
    env = [{"DEVENV_ROOT", nil}, {"PATH", "#{dir}/bin:#{System.get_env("PATH")}"}]

    assert {out, 1} = hook(dir, [file], env)
    assert out =~ "reformatted bad.ex"
    assert File.read!(Path.join(dir, file)) == @formatted
  end

  test "a failing `mix format` refuses the commit", %{dir: dir} do
    devenv_stand_in!(dir, "echo boom >&2\nexit 3\n")
    file = write!(dir, "ok.ex", @formatted)

    assert {out, 3} = hook(dir, [file], [{"DEVENV_ROOT", nil}, {"PATH", "#{dir}/bin"}])
    assert out =~ "boom"
    assert out =~ "`mix format` failed (exit 3"
  end

  test "devenv missing skips, and says formatting was not checked", %{dir: dir} do
    file = write!(dir, "bad.ex", @unformatted)

    assert {out, 0} = hook(dir, [file], [{"DEVENV_ROOT", nil}, {"PATH", "#{dir}/bin"}])
    assert out =~ "SKIPPED (devenv is not on PATH)"
    assert out =~ "Formatting was NOT checked"
    assert File.read!(Path.join(dir, file)) == @unformatted
  end

  test "deps missing skips, and says formatting was not checked", %{dir: dir} do
    File.rm_rf!(Path.join(dir, "deps"))
    file = write!(dir, "bad.ex", @unformatted)

    assert {out, 0} = hook(dir, [file], in_devenv(dir))
    assert out =~ "SKIPPED (deps/ is missing"
    assert out =~ "Formatting was NOT checked"
  end

  test "a format that does not finish in time refuses the commit", %{dir: dir} do
    devenv_stand_in!(dir, "exec sleep 60\n")
    file = write!(dir, "ok.ex", @formatted)
    env = [{"DEVENV_ROOT", nil}, {"PATH", "#{dir}/bin"}, {"MIX_FORMAT_HOOK_TIMEOUT", "1"}]

    started = System.monotonic_time(:second)
    assert {out, 1} = hook(dir, [file], env)
    assert out =~ "did not finish in 1s"
    assert System.monotonic_time(:second) - started < 30
  end
end
