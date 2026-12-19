defmodule Uapg.Discovery.Cache do
  @moduledoc """
  TTL cache for discovery results, in a public ETS table owned by this
  process. Reads go straight to ETS; the process only owns the table and
  sweeps expired entries.

  Start one per host application, or use the one `Uapg.Application` starts
  under the name `Uapg.Discovery.Cache`. `:clock` (a 0-arity fun returning
  milliseconds) is for tests.
  """
  use GenServer

  @sweep_ms 60_000

  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Return the cached value for `key`, or compute it with `fun` and keep it for `ttl_ms`."
  @spec fetch(GenServer.server(), term(), (-> {:ok, term(), non_neg_integer()} | {:error, term()})) ::
          {:ok, term(), :hit | :miss} | {:error, term()}
  def fetch(cache, key, fun) do
    {table, clock} = info(cache)
    now = clock.()

    case :ets.lookup(table, key) do
      [{^key, value, expires}] when expires > now ->
        {:ok, value, :hit}

      _ ->
        case fun.() do
          {:ok, value, ttl_ms} ->
            if ttl_ms > 0, do: :ets.insert(table, {key, value, now + ttl_ms})
            {:ok, value, :miss}

          {:error, _} = e ->
            e
        end
    end
  end

  @spec invalidate(GenServer.server(), term()) :: :ok
  def invalidate(cache, key) do
    {table, _} = info(cache)
    :ets.delete(table, key)
    :ok
  end

  defp info(cache) do
    case :persistent_term.get({__MODULE__, cache}, nil) do
      nil -> GenServer.call(cache, :info)
      info -> info
    end
  end

  @impl true
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end)
    table = :ets.new(__MODULE__, [:set, :public, read_concurrency: true])
    :persistent_term.put({__MODULE__, name}, {table, clock})
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{name: name, table: table, clock: clock}}
  end

  @impl true
  def handle_call(:info, _from, s), do: {:reply, {s.table, s.clock}, s}

  @impl true
  def handle_info(:sweep, s) do
    now = s.clock.()
    :ets.select_delete(s.table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, s}
  end

  @impl true
  def terminate(_reason, s) do
    :persistent_term.erase({__MODULE__, s.name})
    :ok
  end
end
