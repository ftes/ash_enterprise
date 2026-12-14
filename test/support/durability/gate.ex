defmodule AshEnterprise.Durability.Gate do
  @moduledoc """
  Stops a piece of work at a named moment, until the test has done something there.

  For a test that has to act between two steps of work another process does, in this node or
  in a second BEAM (`:peer`). The moments are telemetry events, which run in the process that
  emits them, so holding the handler holds the work exactly there, with whatever it has and
  has not committed. Nothing waits on a clock.

  The gate is in the node that does the work; a test in another node calls every function but
  `handle/4` with `:peer.call/5`:

    * `open/1` starts the gate (ending an earlier one) and attaches it to the moments, each
      `{name, event, match}`: `match` is a map the event's metadata must contain;
    * `next/0` waits until some process is held and returns its moment's name, or `:closed`;
    * `release/0` lets that process go on;
    * `close/0` detaches the moments: nothing more is held, and a process already held stays
      so until `release/0`.
  """

  use GenServer

  @type moment :: {atom(), [atom()], map()}

  @spec open([moment()]) :: :ok
  def open(moments) do
    if GenServer.whereis(__MODULE__), do: GenServer.stop(__MODULE__)

    # Not linked: `:peer.call/5` runs this in a process that ends with the call.
    {:ok, _gate} = GenServer.start(__MODULE__, nil, name: __MODULE__)

    for {name, event, match} <- moments do
      :ok = :telemetry.attach({__MODULE__, name}, event, &__MODULE__.handle/4, {name, match})
    end

    :ok
  end

  @spec next() :: atom()
  def next, do: GenServer.call(__MODULE__, :next, :infinity)

  @spec release() :: :ok
  def release, do: GenServer.call(__MODULE__, :release)

  @spec close() :: :ok
  def close do
    for %{id: {__MODULE__, _name} = id} <- :telemetry.list_handlers([]), do: :telemetry.detach(id)
    GenServer.call(__MODULE__, :close)
  end

  @doc false
  def handle(_event, _measurements, metadata, {name, match}) do
    if Map.take(metadata, Map.keys(match)) == match,
      do: GenServer.call(__MODULE__, {:hold, name}, :infinity)
  end

  # `held` is the process stopped at a moment (the work is one process, so one at a time),
  # `next` the test waiting for one.
  @impl GenServer
  def init(nil), do: {:ok, %{held: nil, next: nil, closed?: false}}

  @impl GenServer
  def handle_call({:hold, _name}, _from, %{closed?: true} = state), do: {:reply, :ok, state}

  def handle_call({:hold, name}, from, %{held: nil} = state) do
    if state.next, do: GenServer.reply(state.next, name)
    {:noreply, %{state | held: {name, from}, next: nil}}
  end

  def handle_call(:next, _from, %{closed?: true} = state), do: {:reply, :closed, state}
  def handle_call(:next, from, %{held: nil} = state), do: {:noreply, %{state | next: from}}
  def handle_call(:next, _from, %{held: {name, _held}} = state), do: {:reply, name, state}

  def handle_call(:release, _from, %{held: {_name, held}} = state) do
    GenServer.reply(held, :ok)
    {:reply, :ok, %{state | held: nil}}
  end

  def handle_call(:close, _from, state) do
    if state.next, do: GenServer.reply(state.next, :closed)
    {:reply, :ok, %{state | next: nil, closed?: true}}
  end
end
