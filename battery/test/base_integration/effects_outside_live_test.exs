defmodule Battery.Integration.EffectsOutsideLiveTest do
  @moduledoc """
  Effects — nothing leaves from a scenario or an evaluation (ADR 0080, decision 5).

  The seam: ash_bpmn's execution context and ash_operations' execution context meet at one
  provider. A BPMN service task reaches its callee only for an instance running `:live`, and
  the callee here (`Battery.Operations.ProcessTasks.register_activation/1`) makes its outbound
  call through a declared operation, passing on the context the engine handed it. Both
  packages refuse for themselves; this is the proof that no combination of them lets a request
  reach the provider outside `:live`.

  The refusals come first. Asserted, counting every request that reaches the provider's
  transport and every row the disclosure gate would have recorded:

    * a `:scenario`, `:eval` or `:shadow` process run with a service task that makes an outbound
      call sends nothing, calls no invoker and fails at the task with a typed refusal; with a
      stub the process declares, it answers from the stub and still sends nothing;
    * a stub declared for one task answers for that task only, and the next task, which has
      none, is refused;
    * a missing, unknown or unreadable context is refused at the task and at the operation, even
      with a stub declared, and is never taken for live;
    * an operation called outside `:live` is refused with its own typed error, and neither the
      transport nor the disclosure gate is asked; a missing, unknown or unreadable context is
      refused the same way;
    * a `:live` process run and a `:live` operation call still go out, once.
  """

  use ExUnit.Case, async: false

  require Ash.Query

  alias AshBpmn.Runtime.Interpreter
  alias Battery.Bpmn.{Instance, Invoker, ProcessEvent}
  alias Battery.Bpmn.Definition, as: ProcessDefinition
  alias Battery.Decisions.{Definition, Evaluation}
  alias Battery.Execution.Member
  alias Battery.Operations.{ProcessTasks, Registry, Submission}
  alias Battery.OperationsStub

  @non_live [:scenario, :eval, :shadow]

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(Battery.Repo, sandbox: false)

    for table <- ~w(battery_submissions battery_members bpmn_definitions bpmn_instances
                    bpmn_tokens bpmn_process_events) do
      Battery.Repo.query!("DELETE FROM " <> table)
    end

    Enum.each([Evaluation, Definition], &Battery.Repo.delete_all/1)
    AshBpmn.Runtime.Oban.TestJobs.clear()
    Invoker.clear_calls()

    # The gate permits ordinary data, so a refusal below is never the gate's.
    {:ok, _published} =
      %{
        key: "battery_disclosure_permitted",
        name: "Battery disclosure permitted",
        xml: Battery.Fixtures.disclosure_permitted_dmn(1)
      }
      |> Definition.create!()
      |> Definition.publish()

    # Every request that reaches the provider is counted; it accepts the activation.
    count =
      OperationsStub.install!(fn
        %{method: "POST", request_path: "/activations"} = conn ->
          OperationsStub.json(conn, 201, %{"id" => "act-live-1"})
      end)

    %{
      count: count,
      member: Ash.create!(Member, %{name: "Dana (nurse)", role: "nurse"}),
      submission: Ash.create!(Submission, %{data_class: "general", consent_on_file: false})
    }
  end

  # ── processes ───────────────────────────────────────────────────────────────

  defp register_task(id, incoming, outgoing, stub?) do
    stub =
      if stub?,
        do:
          ~s(<ash:stub><ash:output name="activation_id" from="&quot;stub-activation&quot;"/></ash:stub>),
        else: ""

    """
    <bpmn2:serviceTask id="#{id}">
      <bpmn2:extensionElements>
        <ash:taskConfig action="register_activation"/>
        #{stub}
        <ash:promote><ash:signal name="activation_id"/></ash:promote>
      </bpmn2:extensionElements>
      <bpmn2:incoming>#{incoming}</bpmn2:incoming>
      <bpmn2:outgoing>#{outgoing}</bpmn2:outgoing>
    </bpmn2:serviceTask>
    """
  end

  # `stubs` says, task by task, whether the process declares a stub for it.
  defp run(ctx, stubs, context) do
    key = "outside_live_#{System.unique_integer([:positive])}"
    definition = publish_process!(key, process_xml(stubs))

    opts = [definition: definition, subject: ctx.submission]
    opts = if context == :omitted, do: opts, else: opts ++ [execution_context: context]

    AshBpmn.start_instance(Battery.Domain, opts)
  end

  defp process_xml([stub?]), do: single(stub?)
  defp process_xml(stubs), do: chain(stubs)

  defp single(stub?) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                       id="Definitions_outside_live"
                       targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="Process_outside_live" isExecutable="true">
        <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        #{register_task("Register", "F1", "F2", stub?)}
        <bpmn2:endEvent id="End"><bpmn2:incoming>F2</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="Register"/>
        <bpmn2:sequenceFlow id="F2" sourceRef="Register" targetRef="End"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  # Two register tasks in a row; `[true, false]` declares a stub for the first only.
  defp chain([first, second]) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <bpmn2:definitions xmlns:bpmn2="http://www.omg.org/spec/BPMN/20100524/MODEL"
                       xmlns:ash="https://github.com/lukegalea/ash_bpmn/ns"
                       id="Definitions_outside_live_chain"
                       targetNamespace="https://github.com/lukegalea/ash_bpmn/ns">
      <bpmn2:process id="Process_outside_live_chain" isExecutable="true">
        <bpmn2:startEvent id="Start"><bpmn2:outgoing>F1</bpmn2:outgoing></bpmn2:startEvent>
        #{register_task("First", "F1", "F2", first)}
        #{register_task("Second", "F2", "F3", second)}
        <bpmn2:endEvent id="End"><bpmn2:incoming>F3</bpmn2:incoming></bpmn2:endEvent>
        <bpmn2:sequenceFlow id="F1" sourceRef="Start" targetRef="First"/>
        <bpmn2:sequenceFlow id="F2" sourceRef="First" targetRef="Second"/>
        <bpmn2:sequenceFlow id="F3" sourceRef="Second" targetRef="End"/>
      </bpmn2:process>
    </bpmn2:definitions>
    """
  end

  defp publish_process!(key, xml) do
    defn = ProcessDefinition.create!(%{key: key, name: "Battery #{key}", xml: xml})

    unless defn.graph, do: raise("#{key} failed to compile: #{inspect(defn.errors)}")

    Battery.Repo.query!(
      "UPDATE bpmn_definitions SET status = 'published' WHERE id = '#{defn.id}'"
    )

    ProcessDefinition.by_key_version!(defn.key, defn.version)
  end

  defp events(instance, kind) do
    ProcessEvent
    |> Ash.Query.filter(instance_id == ^instance.id and kind == ^kind)
    |> Ash.read!()
  end

  defp status(instance), do: Ash.get!(Instance, instance.id).status

  defp no_request!(ctx), do: assert(ctx.count.("POST", "/activations") == 0)
  defp gate_never_asked!, do: assert(Ash.read!(Evaluation) == [])

  # ── a process run outside :live ─────────────────────────────────────────────

  describe "a process run outside :live, with no stub" do
    for context <- @non_live do
      test "#{context}: nothing is sent, the invoker is not called, the task is refused", ctx do
        {:ok, instance} = run(ctx, [false], unquote(context))

        assert status(instance) == :failed
        no_request!(ctx)
        gate_never_asked!()
        assert Invoker.recorded_calls() == []

        assert [%{data: %{"reason" => "not_live"} = data}] = events(instance, :effect_refused)
        assert data["execution_context"] == unquote(to_string(context))
        assert events(instance, :action_simulated) == []
      end
    end
  end

  describe "a process run outside :live, with a stub the process declares" do
    for context <- @non_live do
      test "#{context}: the task answers from the stub, and nothing is sent", ctx do
        {:ok, instance} = run(ctx, [true], unquote(context))

        assert status(instance) == :completed
        no_request!(ctx)
        gate_never_asked!()
        assert Invoker.recorded_calls() == []

        assert [%{data: %{"promoted" => promoted}}] = events(instance, :action_simulated)
        assert promoted == %{"activation_id" => "stub-activation"}
        assert events(instance, :action_invoked) == []
      end
    end

    test "a stub answers for the task that declares it, and the next task is refused", ctx do
      {:ok, instance} = run(ctx, [true, false], :scenario)

      # The first task answered from its stub; the second has none, so the stub is no licence.
      assert status(instance) == :failed
      assert [%{node_id: "First"}] = events(instance, :action_simulated)

      assert [%{node_id: "Second", data: %{"reason" => "not_live"}}] =
               events(instance, :effect_refused)

      no_request!(ctx)
      gate_never_asked!()
      assert Invoker.recorded_calls() == []
    end
  end

  describe "a missing, unknown or unreadable context is never taken for live" do
    test "no context at the start: refused at the task, with a stub declared or not", ctx do
      # An empty string is cast to nothing by the attribute: it is a missing context too.
      for stubs <- [[false], [true]], context <- [:omitted, nil, ""] do
        {:ok, instance} = run(ctx, stubs, context)

        assert status(instance) == :failed
        assert [%{data: %{"reason" => "missing"}}] = events(instance, :effect_refused)
        assert events(instance, :action_simulated) == []
      end

      no_request!(ctx)
      gate_never_asked!()
      assert Invoker.recorded_calls() == []
    end

    test "a context that is not one of the four is refused at the start: no instance", ctx do
      for context <- [:sandbox, :production, "Live", "LIVE", "production", 1] do
        result = run(ctx, [true], context)

        assert match?({:error, _}, result),
               "#{inspect(context)} started an instance: #{inspect(result)}"
      end

      assert Ash.read!(Instance) == []
      no_request!(ctx)
      assert Invoker.recorded_calls() == []
    end

    test "a stored value that is not one of the four, read back at the task, is refused", ctx do
      {:ok, instance} = run(ctx, [false], :scenario)
      assert status(instance) == :failed

      # A value that reached the column some other way than the start action.
      Battery.Repo.query!(
        "UPDATE bpmn_instances SET execution_context = 'sandbox' WHERE id = '#{instance.id}'"
      )

      definition = Ash.get!(ProcessDefinition, instance.definition_id)

      assert {:error, {:incident, :effect_refused, _message, %{"reason" => "unknown"}}} =
               Interpreter.dispatch(
                 definition.graph,
                 "Register",
                 definition.graph["nodes"]["Register"],
                 %{
                   instance: Ash.get!(Instance, instance.id),
                   token: %{id: Ash.UUID.generate(), fork_id: nil, routing: %{}},
                   subject: ctx.submission,
                   assigns: %{}
                 }
               )

      assert Invoker.recorded_calls() == []
      no_request!(ctx)
    end
  end

  # ── an operation called outside :live ───────────────────────────────────────

  defp create(ctx, context) do
    Registry.create_activation(
      %{client_reference: "SYNTHETIC-ref", disclosure_ref: ctx.submission.id},
      actor: ctx.member,
      context: context
    )
  end

  defp refusal({:error, error}), do: AshOperations.Error.unwrap(error)

  describe "an operation called outside :live" do
    for context <- @non_live do
      test "#{context}: refused with its own typed error; neither transport nor gate is asked",
           ctx do
        error = refusal(create(ctx, %{execution_context: unquote(context)}))

        assert %{reason: :effect_refused, provider_code: "not_live"} = error
        assert error.execution_context == unquote(context)

        no_request!(ctx)
        gate_never_asked!()
      end

      test "#{context}, as the name a job's arguments would carry", ctx do
        error = refusal(create(ctx, %{execution_context: unquote(to_string(context))}))

        assert %{reason: :effect_refused, provider_code: "not_live"} = error
        no_request!(ctx)
      end
    end

    test "a missing context is refused, and is not live", ctx do
      for context <- [%{}, %{execution_context: nil}] do
        assert %{reason: :effect_refused, provider_code: "execution_context_missing"} =
                 refusal(create(ctx, context))
      end

      no_request!(ctx)
      gate_never_asked!()
    end

    test "an unknown context is refused", ctx do
      for value <- [:sandbox, :production, "Live", "LIVE", "liv", "", 1, %{}] do
        assert %{reason: :effect_refused, provider_code: "execution_context_unknown"} =
                 refusal(create(ctx, %{execution_context: value}))
      end

      no_request!(ctx)
      gate_never_asked!()
    end

    test "an errored or unreadable context is refused", ctx do
      for value <- [
            %Ash.NotLoaded{field: :execution_context},
            %Ash.ForbiddenField{field: :execution_context},
            {:error, :unreadable}
          ] do
        assert %{reason: :effect_refused, provider_code: "execution_context_unreadable"} =
                 refusal(create(ctx, %{execution_context: value}))
      end

      no_request!(ctx)
      gate_never_asked!()
    end

    test "the process task's own call refuses when it is handed a context that is not live",
         ctx do
      for context <- @non_live ++ [nil, :sandbox] do
        assert {:error, error} =
                 ProcessTasks.register_activation(%{
                   subject: ctx.submission,
                   execution_context: context
                 })

        assert %{reason: :effect_refused} = AshOperations.Error.unwrap(error)
      end

      no_request!(ctx)
    end
  end

  # ── live work still goes out ────────────────────────────────────────────────

  describe ":live" do
    test "a live process run calls the invoker once and the provider once", ctx do
      {:ok, instance} = run(ctx, [true], :live)

      assert status(instance) == :completed
      assert Enum.map(Invoker.recorded_calls(), &elem(&1, 1)) == ["register_activation"]
      assert ctx.count.("POST", "/activations") == 1

      # A stub does not replace live work.
      assert events(instance, :action_simulated) == []
      assert [%{data: %{"execution_context" => "live"}}] = events(instance, :action_invoked)
    end

    test "a live operation call goes out once, after the gate", ctx do
      assert {:ok, %{"id" => "act-live-1"}} =
               create(ctx, %{execution_context: :live})

      assert ctx.count.("POST", "/activations") == 1
      assert [_one] = Ash.read!(Evaluation)
    end
  end
end
