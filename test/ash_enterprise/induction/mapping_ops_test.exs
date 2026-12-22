defmodule AshEnterprise.Induction.MappingOpsTest do
  @moduledoc """
  Phase 1 (ADR 0096): the closed mapping-operator vocabulary, recovered from
  recorded `{source, target}` pairs through the evaluator's own `run/3`.
  Planted operators come back ranked first; a target no operator reaches
  hands its mass to the out-of-model share; every candidate is by
  construction something `AshMdm.Mapping.Evaluator` would run unchanged.
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Induction.MappingOps

  describe "propose_field_op/2" do
    test "recovers a planted trim" do
      # Inner runs of whitespace stay: trim, not collapse_whitespace.
      pairs = [
        {"  Zoe   Smith  ", "Zoe   Smith"},
        {"  Data Team ", "Data Team"},
        {"\tprojects", "projects"}
      ]

      assert {:ok, %{candidates: [top | _], posterior: posterior, advisory?: true}} =
               MappingOps.propose_field_op(pairs)

      assert top.rule["op"] == "trim"
      assert top.exact? == true
      assert top.total_score == 0.0
      assert posterior.unknown_share < 0.5
    end

    test "recovers a planted case mode" do
      pairs = [
        {"ZOË SMITH", "zoë smith"},
        {"DATA TEAM", "data team"},
        {"PROJECTS", "projects"}
      ]

      assert {:ok, %{candidates: [top | _]}} = MappingOps.propose_field_op(pairs)

      assert top.rule == %{
               "op" => "case",
               "args" => %{"mode" => "down"},
               "path" => "v",
               "target" => "out"
             }

      assert top.exact? == true
    end

    test "recovers fold_accents on accented pairs" do
      pairs = [
        {"Zoë", "Zoe"},
        {"ﬁn", "fin"},
        {"Déjà", "Deja"}
      ]

      assert {:ok, %{candidates: [top | _]}} = MappingOps.propose_field_op(pairs)
      assert top.rule["op"] == "fold_accents"
      assert top.exact? == true
    end

    test "recovers parse_decimal on comma-grouped numbers" do
      pairs = [
        {"1,234.50", Decimal.new("1234.50")},
        {"42", Decimal.new("42")},
        {" 7,0 ", Decimal.new("70")}
      ]

      assert {:ok, %{candidates: [top | _]}} = MappingOps.propose_field_op(pairs)
      assert top.rule["op"] == "parse_decimal"
      assert top.exact? == true
    end

    test "recovers parse_date with its order argument" do
      pairs = [
        {"07/04/2026", ~D[2026-07-04]},
        {"12/25/2026", ~D[2026-12-25]}
      ]

      assert {:ok, %{candidates: [top | _]}} = MappingOps.propose_field_op(pairs)
      assert top.rule["op"] == "parse_date"
      assert top.rule["args"] == %{"order" => "mdy"}
      assert top.exact? == true
    end

    test "a target no operator reaches hands its mass to the out-of-model share" do
      pairs = [
        {"abc", "42"},
        {"def", "17"},
        {"ghi", "0"}
      ]

      assert {:ok, %{candidates: candidates, posterior: posterior}} =
               MappingOps.propose_field_op(pairs)

      assert Enum.all?(candidates, &(&1.exact? == false))
      # The grid is exhaustive: no exact fit means no explanation, so the
      # out-of-model share is the whole posterior.
      assert posterior.unknown_share == 1.0
      assert posterior.calibrated? == false
    end

    test "an operator that refuses one source value misses that pair, and the fit still ranks first" do
      pairs = [{"abc", Decimal.new("0")}, {"1,234.5", Decimal.new("1234.5")}]

      assert {:ok, %{stats: stats, candidates: candidates}} = MappingOps.propose_field_op(pairs)

      # Nothing crashes: a refused value is a miss, and the whole grid runs.
      assert stats.crashed == 0
      assert stats.evaluated == stats.grid

      parse_decimal = Enum.find(candidates, &(&1.rule["op"] == "parse_decimal"))
      assert parse_decimal.pair_scores == [1, 0]
      assert parse_decimal.total_score == 1.0
      assert hd(candidates).rule["op"] == "parse_decimal"
    end

    test "is deterministic" do
      pairs = [{"  Zoe  ", "Zoe"}, {"ZOË", "zoë"}]
      {:ok, first} = MappingOps.propose_field_op(pairs, seed: 7)
      {:ok, second} = MappingOps.propose_field_op(pairs, seed: 7)

      assert first == second
    end

    test "refuses empty and malformed pairs" do
      assert {:error, :empty_pairs} = MappingOps.propose_field_op([])
      assert {:error, :malformed_pairs} = MappingOps.propose_field_op([{:a, :b}, :not_a_pair])
      assert {:error, {:not_a_list, :x}} = MappingOps.propose_field_op(:x)
    end

    test "the grid is the closed vocabulary's argument-closed subset" do
      ops = Enum.map(MappingOps.op_grid(), &elem(&1, 0)) |> Enum.uniq() |> Enum.sort()

      # Every grid op is a real operator; nothing outside the argument-closed
      # subset (constant, regex_extract, digest, …) is searched.
      assert ops ==
               ~w(case collapse_whitespace fold_accents identity parse_date parse_decimal trim)
    end
  end
end
