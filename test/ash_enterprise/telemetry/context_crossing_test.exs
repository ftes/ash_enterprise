defmodule AshEnterprise.Telemetry.ContextCrossingTest do
  @moduledoc """
  A span keeps its place in the trace when the work it covers moves to another process.

  Nothing carries a trace context between processes by itself. `OpentelemetryEcto` and
  `OpentelemetryAsh.get_span_context/0` both look it up with `opentelemetry_process_propagator`: in
  the calling process first, then in the process that called it. These tests hold the spans this
  application really produces to that: a query from a `Task`, an Ash action handed to a `Task`, a
  LiveView event and an Oban job.

  The spans are read back from the trace sink, which the suite's pipeline feeds synchronously.
  """

  # Serial: it clears and reads the node-global trace sink (`TraceSink.clear/0`,
  # `TraceSink.last/1`), so another test's traces with the same span names (a drained
  # ledger job, a query) would be found in place of its own, and its clear wipes theirs.
  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias AshEnterprise.Ledger.UserDrainWorker
  alias AshEnterprise.Repo
  alias AshEnterprise.Telemetry.TraceSink
  alias OpenTelemetry.Tracer

  require OpenTelemetry.Tracer

  @query "ash_enterprise.repo.query"

  defmodule QueryLive do
    @moduledoc false
    use Phoenix.LiveView

    def mount(_params, _session, socket), do: {:ok, socket}

    def render(assigns), do: ~H"<button id=\"go\" phx-click=\"go\">Go</button>"

    def handle_event("go", _params, socket) do
      AshEnterprise.Repo.query!("SELECT 1")
      fn -> AshEnterprise.Repo.query!("SELECT 2") end |> Task.async() |> Task.await()
      {:noreply, socket}
    end
  end

  setup do
    TraceSink.clear()
    on_exit(&TraceSink.clear/0)
  end

  test "a query in a Task is the calling span's child" do
    Tracer.with_span "crossing.task" do
      Task.await(Task.async(fn -> Repo.query!("SELECT 1") end))
    end

    trace = trace_with("crossing.task")
    assert named(trace, @query).parent_span_id == named(trace, "crossing.task").span_id
  end

  test "a query in a Task outside any span starts its own trace" do
    Task.await(Task.async(fn -> Repo.query!("SELECT 1") end))

    assert [%{name: @query} = span] = trace_with(@query).spans
    assert TraceSink.root_span?(span)
  end

  test "the context Ash hands a Task is the caller's, from the caller or from a Task of its own" do
    Tracer.with_span "crossing.ash" do
      here = AshEnterprise.Telemetry.AshTracer.get_span_context()
      # No context of its own, so it is looked up in the process that called it.
      there = Task.await(Task.async(&AshEnterprise.Telemetry.AshTracer.get_span_context/0))
      assert here == there

      fn -> Tracer.with_span("crossing.ash.child", do: :ok) end
      |> Ash.ProcessHelpers.async(tracer: AshEnterprise.Telemetry.AshTracer)
      |> Task.await()
    end

    trace = trace_with("crossing.ash")

    assert named(trace, "crossing.ash.child").parent_span_id ==
             named(trace, "crossing.ash").span_id
  end

  test "a LiveView event owns its own queries and those of a Task it starts", %{conn: conn} do
    {:ok, view, _html} = live_isolated(conn, QueryLive)
    TraceSink.clear()
    view |> element("#go") |> render_click()

    trace = trace_with("#{inspect(QueryLive)}.handle_event#go")
    assert [parent, parent] = for(%{name: @query} = span <- trace.spans, do: span.parent_span_id)
    assert parent == named(trace, "#{inspect(QueryLive)}.handle_event#go").span_id
  end

  # The link back to the span that enqueued a job is the telemetry package's engine
  # (`AshEnterprise.Telemetry.ObanEngine`), and its own suite covers it.
  test "a job starts a trace of its own and owns its queries" do
    Tracer.with_span "crossing.request" do
      {:ok, _job} = UserDrainWorker.nudge(0)
    end

    assert %{success: 1} = Oban.drain_queue(queue: :ash_strangler_ledger)

    trace = trace_with("process ash_strangler_ledger")
    job = named(trace, "process ash_strangler_ledger")

    refute named(trace, "crossing.request")
    assert Enum.any?(trace.spans, &(&1.name == @query and &1.parent_span_id == job.span_id))
  end

  defp trace_with(name) do
    trace = Enum.find(TraceSink.last(50), &named(&1, name))
    assert trace, "no complete trace has a span named #{name}"
    trace
  end

  defp named(trace, name), do: Enum.find(trace.spans, &(&1.name == name))
end
