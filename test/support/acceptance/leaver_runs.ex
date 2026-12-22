defmodule AshEnterprise.Test.Acceptance.LeaverRuns do
  @moduledoc """
  Recorded runs of `AshEnterprise.Journeys.OffboardingAcceptance` (`a_leaver_loses_access`),
  written as the browser tier writes them (`manifest.json` per run, under
  `<dir>/<run id>/<journey>/<locale>/`), for the certify compile's tests.

  What each step showed is modelled on a real run of the users surface (the CI
  `journey-runs` artifact): its accessibility text, its data model's records with their
  shown and `_values` values, its interactions and expectations, numbered by the journey's
  own IR so a change to the journey changes them too. The declaration hash is the
  journey's own, so a run of a journey that changed is excluded as a real one would be.

  `write!/3` options:

    * `run_id` (default `"ci-1"`), `tree` (`%{commit:, id:}`, default `tree/0`);
    * `retries` and `attempts` (a retried run, a step that passed on its second attempt);
    * `english_on_french: true`: the French users screen shows `Users`, untranslated.

  `pseudo!/2` writes a pseudo-locale run as the runner records one: no capture, no tree.
  """

  alias AshJourneys.Manifest

  @journey "a_leaver_loses_access"
  @commit String.duplicate("a", 40)
  @tree_id String.duplicate("b", 40)
  @admin_id "3f4bcba2-0c6d-431b-b3a3-359d4803153f"
  @dana_id "d347b490-ba9d-4371-bffa-0b625786e6ff"
  @capture ~w(a11y audit data_model expectations interactions url)

  def journey, do: @journey
  def tree, do: %{commit: @commit, id: @tree_id}

  @doc "Writes one run of the journey in `locale` under `dir`; returns the run's directory."
  def write!(dir, locale, opts \\ []) do
    run_id = Keyword.get(opts, :run_id, "ci-1")
    tree = Keyword.get(opts, :tree, tree())
    %{ir: ir, hash: hash} = declared()

    manifest = %Manifest{
      run_id: run_id,
      commit: tree.commit,
      journey: @journey,
      version: ir["version"],
      declaration_hash: hash,
      locale: locale,
      environment: :test,
      browser: %{name: "chromium", version: "158.0.8127.18", executable: "bundled"},
      status: :passed,
      capture: @capture,
      tree: %{commit: tree.commit, id: tree.id, clean: true},
      retries: Keyword.get(opts, :retries, 0),
      steps: Enum.map(ir["steps"], &step(&1, locale, opts))
    }

    run_dir = Path.join([dir, run_id, @journey, locale])
    Manifest.write!(manifest, run_dir)
    run_dir
  end

  @doc """
  A pseudo-locale run, as the runner records one: its steps ran, but it captured nothing
  and names no tree.
  """
  def pseudo!(dir, run_id) do
    %{ir: ir, hash: hash} = declared()
    run_dir = Path.join([dir, run_id, @journey, "en_XA"])
    path = Path.join(run_dir, Manifest.file_name())
    File.mkdir_p!(run_dir)

    steps =
      ir["steps"]
      |> Enum.with_index(1)
      |> Enum.map(fn {step, n} ->
        %{
          "actor" => step["as"],
          "attempts" => 1,
          "correlation_id" => nil,
          "cursor" => %{"from" => 0, "to" => 0},
          "error" => nil,
          "figures" => [],
          "label" => "0#{n}-#{step["name"]}",
          "name" => step["name"],
          "span_ids" => [],
          "status" => "passed"
        }
      end)

    File.write!(
      path,
      Jason.encode!(%{
        "browser" => %{"executable" => "bundled", "name" => "chromium", "version" => "158"},
        "commit" => @commit,
        "declaration_hash" => hash,
        "environment" => "test",
        "format" => Manifest.format(),
        "framing" => %{"locale" => "en_XA"},
        "journey" => @journey,
        "locale" => "en_XA",
        "retries" => 0,
        "run_id" => run_id,
        "status" => "passed",
        "steps" => steps,
        "texts" => %{"title" => "⟦Á ļéáṽéŕ ļöšéš áççéšš~~~~~⟧"},
        "version" => ir["version"]
      })
    )

    run_dir
  end

  defp declared do
    {:ok, journeys} = AshJourneys.Lock.declared([AshEnterprise.Journeys.OffboardingAcceptance])
    Map.fetch!(journeys, @journey)
  end

  defp step(%{"name" => name, "body" => body} = ir_step, locale, opts) do
    nodes = Enum.with_index(body)
    dana = if name in ["deactivate", "signed_out"], do: "inactive", else: "active"

    %Manifest.Step{
      name: name,
      actor: ir_step["as"],
      status: :passed,
      attempts: if(name == "deactivate", do: Keyword.get(opts, :attempts, 1), else: 1),
      snapshot: snapshot(name, locale, dana, opts),
      interactions:
        for({node, i} <- nodes, node["type"] in ["open", "row_action"], do: interaction(node, i)),
      expectations:
        for(
          {%{"type" => "expect"}, i} <- nodes,
          do: %{"node" => i, "type" => "expect", "status" => "passed"}
        ),
      audit: [],
      figures: []
    }
  end

  defp interaction(%{"type" => "open"} = node, i),
    do: %{"node" => i, "type" => "open", "surface" => node["surface"], "status" => "performed"}

  defp interaction(%{"type" => "row_action"} = node, i),
    do: %{
      "node" => i,
      "type" => "row_action",
      "surface" => "users",
      "id" => node["id"],
      "record" => @dana_id,
      "status" => "performed"
    }

  defp snapshot(name, locale, _dana, _opts) when name in ["leaver_is_signed_in", "signed_out"] do
    {path, text} =
      case {name, locale} do
        {"leaver_is_signed_in", "fr"} -> {"/app", ~s(- heading "Interfaces clés" [level=1])}
        {"leaver_is_signed_in", _} -> {"/app", ~s(- heading "Key interfaces" [level=1])}
        {"signed_out", "fr"} -> {"/sign-in", ~s(- button "Se connecter")}
        {"signed_out", _} -> {"/sign-in", ~s(- button "Sign in")}
      end

    %{
      "url" => %{"status" => "measured", "path" => path},
      "a11y" => a11y(text, "page"),
      "data_model" => %{
        "status" => "unmeasured",
        "reason" => "no_surface",
        "detail" => "the surface has no A2UI UI, so no data model"
      }
    }
  end

  defp snapshot(_users_step, locale, dana, opts) do
    %{
      "url" => %{"status" => "measured", "path" => "/app/users"},
      "a11y" => a11y(users_text(locale, dana, opts), "surface"),
      "data_model" => %{
        "status" => "measured",
        "surface_id" => "users",
        "redacted" => 0,
        "value" => %{
          "records" => [
            person(@dana_id, "dana@example.com", dana, locale),
            person(@admin_id, "admin@example.com", "active", locale)
          ],
          "query" => %{"hasMore" => false, "totalCount" => 2, "page" => 1, "pageSize" => 25}
        }
      }
    }
  end

  defp a11y(text, region),
    do: %{"status" => "measured", "region" => region, "text" => text, "redacted" => 0}

  defp person(id, email, status, locale) do
    %{
      "id" => id,
      "email" => email,
      "lifecycle_status" => shown(status, locale),
      "_values" => %{"lifecycle_status" => status}
    }
  end

  defp shown("active", "fr"), do: "Actif"
  defp shown("inactive", "fr"), do: "Inactif"
  defp shown("active", _), do: "Active"
  defp shown("inactive", _), do: "Inactive"

  defp users_text(locale, dana, opts) do
    {heading, email, status, created, actions} =
      if locale == "fr" and !opts[:english_on_french],
        do: {"Utilisateurs", "Courriel", "Statut du cycle de vie", "Créé", "Actions"},
        else: {"Users", "Email", "Lifecycle status", "Created", "Actions"}

    """
    - heading "#{heading}" [level=1]
    - table "#{heading}":
      - rowgroup:
        - row "#{email} #{status} #{created} #{actions}"
      - rowgroup:
        - row "dana@example.com #{shown(dana, locale)}"
        - row "admin@example.com #{shown("active", locale)}"\
    """
  end
end
