defmodule AshBrowserTests.JourneyTasksTest do
  @moduledoc false
  # `expect task:` as the runner proves it (`AshBrowserTests.Journeys.task!/6`),
  # against hosts that answer from a script: no browser and no process engine.
  use ExUnit.Case, async: true

  alias AshBrowserTests.Journeys

  @task {"accounts.close", "Review", :waiting}
  @subject %{id: "acct-1"}

  # A host whose task/2 gives each answer of `answers` in turn, then the last one
  # for good, and reports each question to the test. With `scheduled:`, it also
  # has run_scheduled/1, which reports each run and gives that answer (or calls
  # it, when it is a function).
  defp host(answers, opts \\ []) do
    host = Module.concat(__MODULE__, "Host#{System.unique_integer([:positive])}")
    {:ok, agent} = Agent.start_link(fn -> answers end)
    test = self()

    scheduled =
      case Keyword.fetch(opts, :scheduled) do
        {:ok, answer} ->
          {:ok, scheduled} = Agent.start_link(fn -> answer end)

          quote do
            def run_scheduled(context) do
              send(unquote(test), {:scheduled, context})

              case Agent.get(unquote(scheduled), & &1) do
                fun when is_function(fun, 0) -> fun.()
                answer -> answer
              end
            end
          end

        :error ->
          nil
      end

    Module.create(
      host,
      quote do
        unquote(scheduled)

        def task(asked, context) do
          send(unquote(test), {:asked, asked, context})

          Agent.get_and_update(unquote(agent), fn
            [last] -> {last, [last]}
            [answer | rest] -> {answer, rest}
          end)
        end
      end,
      Macro.Env.location(__ENV__)
    )

    host
  end

  test "a task in the expected state is recorded with its instance" do
    host = host([{:ok, %{state: :waiting, instance: 42}}])

    assert Journeys.task!(host, @task, :account, @subject, %{persona: :admin}) == %{
             process: "accounts.close",
             task: "Review",
             state: :waiting,
             subject: "account",
             instance: "42"
           }

    assert_received {:asked, %{process: "accounts.close", task: "Review", subject: @subject},
                     %{persona: :admin}}
  end

  test "the host is asked again until the instance reaches the task" do
    host =
      host([
        {:error, "no process instance has this account as its subject"},
        {:ok, %{state: :waiting, instance: "i-1"}}
      ])

    assert %{state: :waiting, instance: "i-1"} =
             Journeys.task!(host, @task, :account, @subject, %{}, timeout: 5_000)

    assert_received {:asked, _, _}
    assert_received {:asked, _, _}
  end

  test "a task never in the expected state fails with the last answer" do
    host = host([{:ok, %{state: :completed, instance: "i-1"}}])

    error =
      assert_raise ExUnit.AssertionError, fn ->
        Journeys.task!(host, @task, :account, @subject, %{}, timeout: 300)
      end

    assert error.message ==
             "expect task Review of accounts.close waiting for account: it is completed, " <>
               "after 300 ms"

    host = host([{:error, "the instance has not reached Review"}])

    assert_raise ExUnit.AssertionError,
                 ~r/waiting for account: the instance has not reached Review, after/,
                 fn -> Journeys.task!(host, @task, :account, @subject, %{}, timeout: 300) end
  end

  test "an answer without an instance, or of another shape, is never recorded" do
    for {answer, message} <- [
          {{:ok, %{state: :waiting, instance: nil}},
           ~r/waiting for account: it gave no instance id/},
          {{:ok, %{state: :waiting}}, ~r/waiting for account: it gave no instance id/},
          {{:ok, %{state: :waiting, instance: ""}}, ~r/it gave no instance id/},
          {:ok, ~r/the host answered :ok, after/},
          {{:ok, %{state: :started, instance: "i-1"}}, ~r/the host answered .*:started/},
          {{:error, :not_found}, ~r/the host answered \{:error, :not_found\}/}
        ] do
      assert_raise ExUnit.AssertionError, message, fn ->
        Journeys.task!(host([answer]), @task, :account, @subject, %{}, timeout: 0)
      end
    end
  end

  describe "the host's scheduled work" do
    test "runs before each ask, so an engine that waits for its scheduler is answered" do
      host =
        host(
          [
            {:error, "no process instance has this account as its subject"},
            {:ok, %{state: :waiting, instance: "i-1"}}
          ],
          scheduled: :ok
        )

      assert %{instance: "i-1"} =
               Journeys.task!(host, @task, :account, @subject, %{persona: :admin}, timeout: 5_000)

      assert_received {:scheduled, %{persona: :admin}}
      assert_received {:asked, _, _}
      assert_received {:scheduled, _}
      assert_received {:asked, _, _}
    end

    test "an answer other than :ok fails the step, whatever the task would say" do
      for answer <- [:error, {:error, :sweep_failed}, nil, {:ok, :ran}] do
        host = host([{:ok, %{state: :waiting, instance: "i-1"}}], scheduled: answer)

        error =
          assert_raise ExUnit.AssertionError, fn ->
            Journeys.task!(host, @task, :account, @subject, %{}, timeout: 5_000)
          end

        assert error.message =~ "run_scheduled/1 answered #{inspect(answer)}, not :ok"
        refute_received {:asked, _, _}
      end
    end

    test "a raise is not caught, and nothing is asked after it" do
      host =
        host([{:ok, %{state: :waiting, instance: "i-1"}}],
          scheduled: fn -> raise "the sweep crashed" end
        )

      assert_raise RuntimeError, "the sweep crashed", fn ->
        Journeys.task!(host, @task, :account, @subject, %{}, timeout: 5_000)
      end

      refute_received {:asked, _, _}
    end

    test "a host without it is only asked" do
      host = host([{:ok, %{state: :waiting, instance: "i-1"}}])

      assert %{instance: "i-1"} = Journeys.task!(host, @task, :account, @subject, %{})
      refute_received {:scheduled, _}
    end
  end

  test "a host with no task/2 cannot prove a task expectation" do
    assert_raise ArgumentError,
                 ~r/implements no task\/2, so `expect task: \{"accounts.close", "Review", :waiting\}` cannot be proven/,
                 fn -> Journeys.task!(AshBrowserTests.Ledger, @task, :account, @subject, %{}) end
  end
end
