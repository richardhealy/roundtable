defmodule Roundtable.Session.Supervisor do
  @moduledoc """
  Cluster-wide supervisor of session processes, backed by `Horde.DynamicSupervisor`.
  `process_redistribution: :active` migrates a node's sessions onto survivors when
  membership changes; `members: :auto` tracks connected nodes. `start_session/1` is
  unchanged from the single-node version.

  The restart limit is raised from OTP's default of 3 restarts in 5 seconds.
  That limit counts the restarts of every table together, and Horde runs its
  process supervisor under a `:one_for_all` parent that allows no restarts, so
  passing it restarts the whole session tree and every table on the node. With
  thousands of tables on a node, four crashes in five seconds says nothing
  about the supervisor itself. The cost is that a table which crashes on every
  start is retried up to 100 times in 5 seconds before the same thing happens.
  """

  alias Roundtable.Session.Server

  @sup __MODULE__
  @max_restarts 100
  @max_seconds 5

  @doc "Child spec to start the underlying Horde dynamic supervisor."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(_opts) do
    Supervisor.child_spec(
      {Horde.DynamicSupervisor,
       name: @sup,
       strategy: :one_for_one,
       members: :auto,
       process_redistribution: :active,
       max_restarts: @max_restarts,
       max_seconds: @max_seconds},
      id: @sup
    )
  end

  @doc "Start a session for `table_id` under supervision."
  @spec start_session(term()) :: {:ok, pid()} | {:error, term()}
  def start_session(table_id) do
    Horde.DynamicSupervisor.start_child(@sup, {Server, table_id})
  end
end
