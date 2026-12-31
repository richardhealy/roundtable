defmodule RoundtableWeb.SpectatorLive do
  @moduledoc """
  Read-only page at `/tables/:table_id` that renders a table's live state:
  players (marked online while they have a channel open), the initiative order
  and whose turn it is.

  The page subscribes to the table's PubSub topic before reading the state, so
  no delta is missed between the read and the subscription. On each delta it
  re-reads the authoritative snapshot instead of applying the delta itself, and
  skips deltas whose seq it has already seen. Presence diffs arrive on the same
  topic and refresh the online markers.

  It reads with `Session.peek_state/1`, so opening the page for a table no one
  has joined shows a placeholder and does not start a session; the page fills in
  when the first player joins.
  """
  use RoundtableWeb, :live_view

  alias Roundtable.Session
  alias RoundtableWeb.Presence

  @impl true
  def mount(%{"table_id" => table_id}, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Roundtable.PubSub, Session.topic(table_id))
    end

    socket =
      socket
      |> assign(table_id: table_id, page_title: "Table #{table_id}")
      |> load_state()
      |> load_presence()

    {:ok, socket}
  end

  @impl true
  def handle_info({:delta, %{seq: seq}}, socket) do
    if seq > socket.assigns.seq do
      {:noreply, load_state(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do: {:noreply, load_presence(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp load_state(socket) do
    case Session.peek_state(socket.assigns.table_id) do
      nil -> assign(socket, snapshot: nil, seq: 0)
      {snapshot, seq} -> assign(socket, snapshot: snapshot, seq: seq)
    end
  end

  defp load_presence(socket) do
    online = socket.assigns.table_id |> Session.topic() |> Presence.list() |> Map.keys()
    assign(socket, online: MapSet.new(online))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section id="spectator" class="space-y-6">
        <header>
          <h1 class="text-2xl font-semibold">Table {@table_id}</h1>
          <p class="text-sm opacity-70">
            Watching live (read only). Last change: <span id="seq">{@seq}</span>.
          </p>
        </header>

        <p :if={is_nil(@snapshot)} id="no-table">
          No one has opened this table yet. This page fills in when the first player joins.
        </p>

        <div :if={@snapshot} class="space-y-6">
          <div>
            <h2 class="text-lg font-semibold">Players</h2>
            <p :if={@snapshot.players == %{}} id="no-players">No players at the table.</p>
            <ul id="players" class="list-disc pl-6">
              <li :for={player_id <- @snapshot.players |> Map.keys() |> Enum.sort()}>
                {player_id}
                <span :if={MapSet.member?(@online, player_id)} class="badge badge-success badge-sm">
                  online
                </span>
              </li>
            </ul>
          </div>

          <div>
            <h2 class="text-lg font-semibold">Initiative</h2>
            <p :if={is_nil(@snapshot.initiative)} id="no-initiative">
              Initiative has not been rolled.
            </p>
            <div :if={@snapshot.initiative} id="initiative" class="space-y-2">
              <p>
                Round <span id="round">{@snapshot.initiative.round}</span>,
                <span id="current">{@snapshot.initiative.current}</span> to act.
              </p>
              <p class="text-sm opacity-70">Turn order, from the combatant acting now:</p>
              <ol id="order" class="list-decimal pl-6">
                <li
                  :for={entry <- @snapshot.initiative.order}
                  class={entry.combatant_id == @snapshot.initiative.current && "font-semibold"}
                >
                  {entry.combatant_id} (rolled {entry.roll})
                </li>
              </ol>
            </div>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
