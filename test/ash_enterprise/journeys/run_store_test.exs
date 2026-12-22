defmodule AshEnterprise.Journeys.RunStoreTest do
  @moduledoc """
  Keeping journey runs (`AshEnterprise.Journeys.RunStore`): every run kept once, under
  its key, with immutable manifest and figure versions read back by digest, and marked
  not evidence when a reader may not take it as such.

  The runs are the team journey's approved CI run (`priv/journeys/en/`), given a tree
  and a capture list, and runs derived from it.
  """

  use AshEnterprise.DataCase, async: true

  @moduletag evidence: true

  require Ash.Query

  alias AshEnterprise.Journeys.{FigureStore, RunStore}
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality.JourneyRun
  alias AshEvidence.DocumentVersion
  alias AshJourneys.Manifest
  alias AshJourneys.Manifest.Measurement

  @id "create_and_rename_a_team"
  @approved Path.join(Application.app_dir(:ash_enterprise), "priv/journeys/en/#{@id}")
  @tree_id "0123456789abcdef0123456789abcdef01234567"

  # Token-shaped, built here so no source line holds one.
  @jwt [~s({"alg":"HS256"}), ~s({"sub":"store-test"}), "store-test-signature"]
       |> Enum.map_join(".", &Base.url_encode64(&1, padding: false))

  setup do
    {:ok, approved} = Manifest.read(Path.join(@approved, Manifest.file_name()))

    captured = %{
      approved
      | run_id: "store-#{System.unique_integer([:positive])}",
        capture: Manifest.capture_kinds(),
        tree: %{commit: approved.commit, id: @tree_id, clean: true}
    }

    %{captured: captured}
  end

  # A run directory holding `manifest` and the approved run's figures.
  defp run_dir(manifest, opts \\ []) do
    dir = Path.join(System.tmp_dir!(), "run-store-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for step <- manifest.steps,
        figure <- step.figures,
        figure.file not in Keyword.get(opts, :without, []) do
      File.cp!(Path.join(@approved, figure.file), Path.join(dir, figure.file))
    end

    Manifest.write!(manifest, dir)
    dir
  end

  defp kept(manifest) do
    JourneyRun
    |> Ash.Query.filter(run_id == ^manifest.run_id)
    |> Ash.read!(actor: SystemActor.oban())
  end

  defp version(sha) do
    DocumentVersion
    |> Ash.Query.filter(sha256 == ^sha and is_nil(tenant))
    |> Ash.read_one!()
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp codes(run), do: Enum.map(run.reasons, & &1["code"])

  describe "a run it keeps" do
    test "a clean first attempt that captured is kept as evidence, its bytes read back",
         %{captured: captured} do
      dir = run_dir(captured)
      bytes = File.read!(Path.join(dir, Manifest.file_name()))

      assert {:ok, ref} = RunStore.put(dir)
      assert ref == sha256(bytes)
      assert {:ok, ^bytes} = RunStore.fetch(ref)
      assert version(ref).kind == RunStore.manifest_kind()

      assert [run] = kept(captured)
      assert run.evidence
      assert run.reasons == []
      assert {run.journey, run.locale, run.attempt} == {@id, "en", 1}
      assert {run.commit, run.tree_id, run.clean} == {captured.commit, @tree_id, true}
      assert run.environment == :test
      assert run.manifest_sha256 == ref

      # Each figure an immutable version, its digest the manifest's.
      expected =
        for step <- captured.steps, figure <- step.figures do
          %{"key" => Manifest.figure_key(step, figure), "file_sha256" => figure.file_sha256}
        end

      assert run.figures == expected

      for %{"file_sha256" => sha} <- run.figures do
        figure = version(sha)
        assert figure.kind == FigureStore.kind()
        assert sha256(figure.bytes) == sha
      end
    end

    test "a run from a dirty tree, a flaky run and a retried run are kept, not evidence",
         %{captured: captured} do
      dirty = %{
        captured
        | run_id: captured.run_id <> "-dirty",
          tree: %{captured.tree | clean: false}
      }

      assert {:ok, _} = RunStore.put(run_dir(dirty))
      assert [run] = kept(dirty)
      refute run.evidence
      assert codes(run) == ["dirty_tree"]

      [first | rest] = captured.steps

      flaky = %{
        captured
        | run_id: captured.run_id <> "-flaky",
          steps: [%{first | attempts: 2} | rest]
      }

      assert {:ok, _} = RunStore.put(run_dir(flaky))
      assert [run] = kept(flaky)
      refute run.evidence
      assert codes(run) == ["flaky"]
      assert hd(run.reasons)["message"] =~ "#{first.name} (attempt 2)"

      # The run's second attempt is a run of its own, under its own key.
      assert {:ok, _} = RunStore.put(run_dir(captured))
      assert {:ok, _} = RunStore.put(run_dir(%{captured | retries: 1}))
      assert [one, two] = Enum.sort_by(kept(captured), & &1.attempt)
      assert {one.attempt, one.evidence} == {1, true}
      assert {two.attempt, two.evidence, codes(two)} == {2, false, ["retried"]}
    end

    test "a run that captured nothing is kept, not evidence", %{captured: captured} do
      plain = %{captured | capture: nil}
      assert {:ok, _} = RunStore.put(run_dir(plain))
      assert [run] = kept(plain)
      assert codes(run) == ["not_captured"]
    end

    test "a snapshot is redacted before it is stored", %{captured: captured} do
      [first | rest] = captured.steps

      snapshot = %{
        "url" => Measurement.url("https://example.test/teams?x=1"),
        "a11y" => Measurement.text("surface", "- paragraph: Session key: " <> @jwt),
        "data_model" =>
          Measurement.data_model("teams", %{"api_token" => "plain-session-value", "name" => "Ops"})
      }

      manifest = %{captured | steps: [%{first | snapshot: snapshot} | rest]}
      assert {:ok, ref} = RunStore.put(run_dir(manifest))
      assert {:ok, bytes} = RunStore.fetch(ref)
      refute bytes =~ @jwt
      refute bytes =~ "plain-session-value"
      assert bytes =~ "Session key: [redacted]"
    end
  end

  describe "a run it refuses, writing no row" do
    test "a second run under a kept key, whatever its bytes", %{captured: captured} do
      assert {:ok, ref} = RunStore.put(run_dir(captured))

      replayed = %{
        captured
        | started_at: ~U[2026-12-01 00:00:00.000000Z],
          finished_at: ~U[2026-12-01 00:01:00.000000Z]
      }

      for manifest <- [captured, replayed] do
        assert {:error, {:refused, :duplicate_run, message}} = RunStore.put(run_dir(manifest))
        assert message =~ "attempt 1"
      end

      assert [run] = kept(captured)
      assert run.manifest_sha256 == ref
      assert {:ok, bytes} = RunStore.fetch(ref)
      assert sha256(bytes) == ref
    end

    test "a run that names no tree, or no commit, or no full commit SHA", %{captured: captured} do
      for manifest <- [
            %{captured | tree: nil},
            %{captured | tree: %{captured.tree | commit: nil}}
          ] do
        assert {:error, {:refused, :unknown_tree, _}} = RunStore.put(run_dir(manifest))
      end

      # A short SHA does not even read.
      short = %{captured | tree: %{captured.tree | commit: "b40a596"}}
      assert {:error, {:refused, :unreadable, message}} = RunStore.put(run_dir(short))
      assert message =~ "full lowercase hex SHA"

      assert kept(captured) == []
    end

    test "a manifest that does not read: a token, a value over the bound, an operated capture",
         %{captured: captured} do
      [first | rest] = captured.steps

      raw = %{
        "status" => "measured",
        "region" => "surface",
        "text" => "key " <> @jwt,
        "redacted" => 0
      }

      token = %{captured | steps: [%{first | snapshot: %{"a11y" => raw}} | rest]}

      big = String.duplicate("x", Measurement.max_bytes() + 1)
      over = %{"status" => "measured", "region" => "surface", "text" => big, "redacted" => 0}
      large = %{captured | steps: [%{first | snapshot: %{"a11y" => over}} | rest]}

      operated = %{captured | environment: :operated}

      for {manifest, pattern} <- [
            {token, "token-shaped"},
            {large, "never cut"},
            {operated, "operated"}
          ] do
        dir = run_dir(manifest)
        bytes = File.read!(Path.join(dir, Manifest.file_name()))
        assert {:error, {:refused, :unreadable, message}} = RunStore.put(dir)
        assert message =~ pattern
        assert version(sha256(bytes)) == nil
      end

      assert kept(captured) == []

      assert {:error, {:refused, :unreadable, _}} =
               RunStore.put(System.tmp_dir!() <> "/no-such-run")
    end

    test "a figure that is missing, or not the bytes the manifest names", %{captured: captured} do
      [figure | _] = hd(captured.steps).figures

      assert {:error, {:refused, :missing_figure, _}} =
               RunStore.put(run_dir(captured, without: [figure.file]))

      dir = run_dir(captured)
      File.write!(Path.join(dir, figure.file), "not the figure")
      assert {:error, {:refused, :figure_mismatch, message}} = RunStore.put(dir)
      assert message =~ Manifest.figure_key(hd(captured.steps), figure)

      assert kept(captured) == []
    end
  end

  describe "what it keeps is never changed" do
    test "a kept run and a stored version have no action that changes them" do
      assert JourneyRun |> Ash.Resource.Info.actions() |> Enum.map(& &1.type) |> Enum.sort() ==
               [:create, :read]

      refute DocumentVersion |> Ash.Resource.Info.actions() |> Enum.any?(&(&1.type == :update))
    end

    test "only the machinery keeps a run", %{captured: captured} do
      input = %{
        run_id: captured.run_id,
        journey: @id,
        locale: "en",
        attempt: 1,
        commit: captured.commit,
        environment: :test,
        status: :passed,
        evidence: true,
        manifest_sha256: String.duplicate("a", 64)
      }

      assert {:error, %Ash.Error.Forbidden{}} =
               JourneyRun
               |> Ash.Changeset.for_create(:record, input, actor: nil)
               |> Ash.create()
    end
  end
end
