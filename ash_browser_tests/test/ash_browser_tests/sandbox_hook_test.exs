defmodule AshBrowserTests.SandboxHookTest do
  # async: false: the telemetry handlers are global and are observed being attached.
  use ExUnit.Case, async: false

  alias AshBrowserTests.SandboxHook
  alias AshBrowserTests.TestKey
  alias Phoenix.Ecto.SQL.Sandbox, as: PhoenixSandbox

  @mount [:phoenix, :live_view, :mount, :start]
  @handle_event [:phoenix, :live_view, :handle_event, :start]
  @component_event [:phoenix, :live_component, :handle_event, :start]
  @endpoint [:phoenix, :endpoint, :start]
  @events [@mount, @handle_event, @component_event, @endpoint]

  defp handler?(event) do
    event |> :telemetry.list_handlers() |> Enum.any?(&(&1.id == {SandboxHook, :attached}))
  end

  defp all_attached?, do: Enum.all?(@events, &handler?/1)

  defp socket(connect_info, connected?) do
    transport = if connected?, do: self(), else: nil

    %Phoenix.LiveView.Socket{
      transport_pid: transport,
      private: %{connect_info: connect_info}
    }
  end

  setup do
    SandboxHook.attach()
    :ok
  end

  describe "tolerates anything without detaching" do
    defp bad_input(:nothing), do: %{}
    defp bad_input(:not_a_socket), do: %{socket: :nope}
    defp bad_input(:plain_map), do: %{socket: %{private: %{}}}
    defp bad_input(:no_connect_info), do: %{socket: live_socket(nil)}
    defp bad_input(:non_binary_agent), do: %{socket: live_socket(%{user_agent: 42})}
    defp bad_input(:real_browser), do: %{socket: live_socket(%{user_agent: "Mozilla/5.0 Chrome"})}

    defp bad_input(:malformed_metadata) do
      %{socket: live_socket(%{user_agent: "BeamMetadata (not_base64!!)"})}
    end

    defp bad_input(:not_metadata) do
      encoded = :garbage |> :erlang.term_to_binary() |> Base.url_encode64()
      %{socket: live_socket(%{user_agent: "BeamMetadata (#{encoded})"})}
    end

    defp bad_input(:endpoint_without_conn), do: %{conn: :nope}

    defp live_socket(connect_info) do
      private = if connect_info, do: %{connect_info: connect_info}, else: %{}
      %Phoenix.LiveView.Socket{private: private}
    end

    @inputs ~w(nothing not_a_socket plain_map no_connect_info non_binary_agent real_browser
               malformed_metadata not_metadata endpoint_without_conn)a

    for input <- @inputs, event <- @events do
      @input input
      @event event

      test "#{inspect(event)}: #{input}" do
        :telemetry.execute(@event, %{system_time: 1}, bad_input(@input))
        assert all_attached?()
      end
    end

    test "a stopped sandbox owner does not raise either" do
      owner = spawn(fn -> :ok end)
      ref = Process.monitor(owner)
      assert_receive {:DOWN, ^ref, :process, ^owner, _reason}

      user_agent =
        PhoenixSandbox.encode_metadata(%{
          repo: [AshBrowserTests.Fixture.Repo],
          owner: owner,
          trap_exit: false
        })

      :telemetry.execute(@mount, %{system_time: 1}, %{
        socket: socket(%{user_agent: user_agent}, true)
      })

      assert all_attached?()
    end
  end

  describe "with a sandboxed user agent" do
    test "sets the test key, allows the process and is idempotent" do
      owner = start_supervised!({Task, fn -> Process.sleep(:infinity) end})
      Ecto.Adapters.SQL.Sandbox.start_owner!(AshBrowserTests.Fixture.Repo, [])

      user_agent =
        PhoenixSandbox.encode_metadata(
          PhoenixSandbox.metadata_for([AshBrowserTests.Fixture.Repo], self())
        )

      assert TestKey.decode(user_agent).owner == self()
      refute TestKey.decode("not a sandboxed agent")
      refute TestKey.decode(nil)
      _unused = owner

      socket = socket(%{user_agent: user_agent}, false)
      :telemetry.execute(@mount, %{system_time: 1}, %{socket: socket})
      assert all_attached?()
      assert AshEnterprise.Telemetry.TestKey.current() == TestKey.from_owner(self())
    end

    test "attach/1 twice is fine" do
      assert :ok = SandboxHook.attach()
      assert :ok = SandboxHook.attach()
      assert all_attached?()
    end
  end

  # Issue #242. A test that treats the endpoint as a remote deployment gets requests that
  # carry no sandbox metadata. Each test below forces one ordering: a straggler from an
  # earlier test (a process with no owner of its own) takes the connection and is killed
  # while it holds it, then a request with no metadata reaches the endpoint.
  describe "requests with no metadata, beside a straggler killed mid-query" do
    alias AshBrowserTests.Fixture.Repo
    alias Ecto.Adapters.SQL.Sandbox

    setup do
      on_exit(&SandboxHook.release/0)
    end

    # A process with no owner and no `$callers` that opens a transaction, says so, and
    # waits there to be killed, holding the connection.
    defp straggler do
      parent = self()

      pid =
        spawn(fn ->
          result =
            try do
              Repo.transaction(fn ->
                Repo.query!("SELECT 1")
                send(parent, {:holding, self()})
                Process.sleep(:infinity)
              end)
            rescue
              error -> {:refused, error}
            end

          send(parent, {:straggler, self(), result})
        end)

      receive do
        {:holding, ^pid} -> {:holding, pid}
        {:straggler, ^pid, {:refused, error}} -> {:refused, error}
      after
        5_000 -> flunk("the straggler neither took the connection nor was refused")
      end
    end

    defp kill(pid) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    end

    # What the endpoint does for a request: the endpoint-start event, then a query, in a
    # process of its own with no `$callers`. A query that reaches a proxy as it shuts down
    # exits instead of raising, so both are caught.
    defp request do
      parent = self()
      conn = Plug.Test.conn(:get, "/")

      pid =
        spawn(fn ->
          :telemetry.execute(@endpoint, %{system_time: 1}, %{conn: conn})

          result =
            try do
              {:ok, Repo.query!("SELECT count(*) FROM pg_stat_activity").num_rows}
            rescue
              error -> {:error, error}
            catch
              :exit, reason -> {:exit, reason}
            end

          send(parent, {:request, self(), result})
        end)

      assert_receive {:request, ^pid, result}, 5_000
      result
    end

    test "shared mode: the straggler takes the owner's connection down with it" do
      owner = Sandbox.start_owner!(Repo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(owner) end)

      assert {:ok, 1} = request()
      assert {:holding, straggler} = straggler()
      kill(straggler)

      # Lost either way: a request that comes after the pool has seen the owner's proxy
      # go finds it back in manual mode (what the CI runs logged); one that reaches the
      # proxy as it shuts down exits with it.
      case request() do
        {:error, %DBConnection.OwnershipError{message: message}} ->
          assert message =~ "using mode :manual"

        {:exit, _reason} ->
          :ok

        other ->
          flunk("the request was served after the straggler died: #{inspect(other)}")
      end
    end

    test "an adopted owner: the straggler is refused, and the request is served" do
      owner = Sandbox.start_owner!(Repo)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
      SandboxHook.adopt(PhoenixSandbox.metadata_for([Repo], owner))

      assert {:ok, 1} = request()
      assert {:refused, %DBConnection.OwnershipError{}} = straggler()
      assert {:ok, 1} = request()

      # And the owner's own transaction is the one the requests wrote in.
      assert %{num_rows: 1} = Repo.query!("SELECT 1")
    end

    test "a request that carries metadata is left to the plug, not adopted" do
      owner = Sandbox.start_owner!(Repo)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
      SandboxHook.adopt(PhoenixSandbox.metadata_for([Repo], owner))

      dead = spawn(fn -> :ok end)
      ref = Process.monitor(dead)
      assert_receive {:DOWN, ^ref, :process, ^dead, _reason}

      user_agent = PhoenixSandbox.encode_metadata(PhoenixSandbox.metadata_for([Repo], dead))
      parent = self()

      spawn(fn ->
        conn = Plug.Conn.put_req_header(Plug.Test.conn(:get, "/"), "user-agent", user_agent)
        :telemetry.execute(@endpoint, %{system_time: 1}, %{conn: conn})

        result =
          try do
            Repo.query!("SELECT 1")
          rescue
            error -> error
          end

        send(parent, {:marked, result})
      end)

      assert_receive {:marked, %DBConnection.OwnershipError{}}, 5_000
    end

    test "after release/0, a request with no metadata is allowed nowhere" do
      owner = Sandbox.start_owner!(Repo)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
      SandboxHook.adopt(PhoenixSandbox.metadata_for([Repo], owner))
      assert {:ok, 1} = request()

      SandboxHook.release()
      assert {:error, %DBConnection.OwnershipError{}} = request()
    end
  end
end
