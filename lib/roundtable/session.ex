defmodule Roundtable.Session do
  @moduledoc """
  Public API for working with table sessions: find-or-start a table's process,
  apply intents, and read the authoritative snapshot. Hides the registry and
  supervisor from callers (the channel and tests).
  """

  alias Roundtable.Session.{Registry, Supervisor}
  alias Roundtable.{StateReplica, TableState}

  @doc "The PubSub topic deltas for `table_id` are broadcast on."
  @spec topic(term()) :: String.t()
  def topic(table_id), do: "table:" <> to_string(table_id)

  @doc "Return the running session pid for `table_id`, starting it if needed."
  @spec find_or_start(term()) :: {:ok, pid()}
  def find_or_start(table_id) do
    case Registry.whereis(table_id) do
      pid when is_pid(pid) ->
        {:ok, pid}

      nil ->
        case Supervisor.start_session(table_id) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
        end
    end
  end

  @doc "Apply an intent to `table_id`, starting the session if needed."
  @spec apply_intent(term(), TableState.intent()) ::
          {:ok, pos_integer()} | {:ok, :noop} | {:error, atom()}
  def apply_intent(table_id, intent) do
    {:ok, pid} = find_or_start(table_id)
    GenServer.call(pid, {:apply_intent, intent})
  end

  @doc "Return `{snapshot, current_seq}` for `table_id`, starting the session if needed."
  @spec get_state(term()) :: {map(), non_neg_integer()}
  def get_state(table_id) do
    {:ok, pid} = find_or_start(table_id)
    GenServer.call(pid, :get_state)
  end

  @doc """
  Return `{snapshot, current_seq}` for `table_id` without starting a session.

  Reads the running session if there is one, otherwise the last snapshot in the
  replica, and returns `nil` for a table that has never been opened. Used by
  the spectator page, so watching a table never creates one.
  """
  @spec peek_state(term()) :: {map(), non_neg_integer()} | nil
  def peek_state(table_id) do
    case Registry.whereis(table_id) do
      pid when is_pid(pid) ->
        try do
          GenServer.call(pid, :get_state)
        catch
          # The session stopped between the lookup and the call (a node going
          # down, say); its last snapshot is still in the replica.
          :exit, _reason -> replica_state(table_id)
        end

      nil ->
        replica_state(table_id)
    end
  end

  defp replica_state(table_id) do
    case StateReplica.get(table_id) do
      nil -> nil
      snapshot -> {snapshot, snapshot.last_seq}
    end
  end
end
