defmodule AshEnterprise.ErlexecSourceBuildTest do
  @moduledoc """
  erlexec runs the planning solver through a native program, `exec-port`. Compiled as a
  dependency, it downloads that program prebuilt unless `REBUILD_ERLEXEC` is set. This
  repository compiles it from the source `mix.lock` pins, so the variable has to be set
  wherever dependencies are compiled: the shell, the image and every CI job.
  """

  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @beam "./.github/actions/setup-beam"
  @name "REBUILD_ERLEXEC"

  defp read(path), do: File.read!(Path.join(@root, path))
  defp yaml(path), do: path |> read() |> YamlElixir.read_from_string!()

  defp sets?(step), do: to_string(step["run"]) =~ ~r/#{@name}=1.*GITHUB_ENV/
  defp mix?(step), do: to_string(step["run"]) =~ ~r/(^|[\s;&|(])mix [a-z]/m

  # A local action's steps in place of the step that uses it.
  defp expand(steps) do
    Enum.flat_map(steps, fn
      %{"uses" => "./" <> action} -> expand(yaml("#{action}/action.yml")["runs"]["steps"])
      step -> [step]
    end)
  end

  test "this build has the variable" do
    assert System.get_env(@name) == "1",
           "#{@name} is not set: run mix inside devenv, or export #{@name}=1"
  end

  test "the development shell sets it" do
    assert read("devenv.nix") =~ ~r/^\s*#{@name} = "1";/m
  end

  test "the image sets it before it compiles anything" do
    assert [before, _after] = String.split(read("Dockerfile"), "RUN mix deps.compile", parts: 2)
    assert before =~ ~r/^ENV #{@name}="1"$/m
  end

  test "every CI job that runs mix has it first" do
    jobs =
      for path <- Path.wildcard(Path.join(@root, ".github/workflows/*.yml")),
          {name, %{"steps" => steps}} <- yaml(Path.relative_to(path, @root))["jobs"],
          steps = expand(steps),
          first_mix = Enum.find_index(steps, &mix?/1),
          do: {"#{Path.basename(path)} #{name}", steps, first_mix}

    assert length(jobs) > 5

    late =
      for {job, steps, first_mix} <- jobs,
          not (steps |> Enum.take(first_mix) |> Enum.any?(&sets?/1)),
          do: job

    assert late == [], "no #{@name} before the first mix command (use #{@beam})"
  end
end
