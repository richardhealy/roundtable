defmodule RoundtableWeb.SpectatorLiveTest do
  use RoundtableWeb.ConnCase, async: false

  require Phoenix.ChannelTest
  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_push: 2]
  import Phoenix.LiveViewTest

  alias Roundtable.Session
  alias Roundtable.Session.Registry
  alias RoundtableWeb.UserSocket

  setup do
    %{id: "t-" <> Integer.to_string(System.unique_integer([:positive]))}
  end

  test "a table no one has opened shows a placeholder and starts no session",
       %{conn: conn, id: id} do
    {:ok, view, html} = live(conn, ~p"/tables/#{id}")

    assert html =~ "Table #{id}"
    assert has_element?(view, "#no-table")
    assert Registry.whereis(id) == nil
  end

  test "a running table shows its players, initiative and whose turn it is",
       %{conn: conn, id: id} do
    {:ok, _} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, _} = Session.apply_intent(id, {:join, "bob", %{}})
    {:ok, _} = Session.apply_intent(id, {:set_initiative, [{"amy", 9}, {"bob", 17}]})
    {:ok, seq} = Session.apply_intent(id, :advance_turn)

    {:ok, view, _html} = live(conn, ~p"/tables/#{id}")

    assert element(view, "#seq") |> render() =~ Integer.to_string(seq)
    assert element(view, "#players") |> render() =~ "amy"
    assert element(view, "#players") |> render() =~ "bob"
    # bob rolled higher and went first; after one advance it is amy's turn.
    assert element(view, "#current") |> render() =~ "amy"
    assert element(view, "#round") |> render() =~ "1"
    assert element(view, "#order") |> render() =~ "amy (rolled 9)"
    assert element(view, "#order") |> render() =~ "bob (rolled 17)"
  end

  test "the page follows accepted intents as they happen", %{conn: conn, id: id} do
    {:ok, view, _html} = live(conn, ~p"/tables/#{id}")
    assert has_element?(view, "#no-table")

    {:ok, _} = Session.apply_intent(id, {:join, "amy", %{}})
    # The delta is already in the view's mailbox, so render/1 sees its effect.
    refute has_element?(view, "#no-table")
    assert has_element?(view, "#no-initiative")
    assert element(view, "#players") |> render() =~ "amy"

    {:ok, _} = Session.apply_intent(id, {:set_initiative, [{"amy", 12}, {"cy", 4}]})
    assert element(view, "#current") |> render() =~ "amy"

    {:ok, _} = Session.apply_intent(id, :advance_turn)
    assert element(view, "#current") |> render() =~ "cy"

    {:ok, seq} = Session.apply_intent(id, :advance_turn)
    assert element(view, "#current") |> render() =~ "amy"
    assert element(view, "#round") |> render() =~ "2"
    assert element(view, "#seq") |> render() =~ Integer.to_string(seq)
  end

  test "a table restored from the replica is shown without starting a session",
       %{conn: conn, id: id} do
    snapshot = %{
      table_id: id,
      players: %{"amy" => %{meta: %{}}},
      initiative: %{
        order: [%{combatant_id: "amy", roll: 14}],
        current: "amy",
        round: 3
      },
      last_seq: 7
    }

    :ok = Roundtable.StateReplica.put(id, snapshot)

    {:ok, view, _html} = live(conn, ~p"/tables/#{id}")

    assert element(view, "#seq") |> render() =~ "7"
    assert element(view, "#round") |> render() =~ "3"
    assert Registry.whereis(id) == nil
  end

  test "players with an open channel are marked online", %{conn: conn, id: id} do
    {:ok, socket} = Phoenix.ChannelTest.connect(UserSocket, %{"token" => UserSocket.sign("amy")})
    {:ok, _reply, _channel} = subscribe_and_join(socket, "table:" <> id, %{})
    # The channel has tracked amy in Presence and joined her by the time it
    # pushes the snapshot.
    assert_push "state", %{state: %{players: %{"amy" => _}}}

    {:ok, _} = Session.apply_intent(id, {:join, "bob", %{}})

    {:ok, view, _html} = live(conn, ~p"/tables/#{id}")

    players = element(view, "#players") |> render()
    assert players =~ ~r/amy\s*<span[^>]*>\s*online/
    assert players =~ ~r/bob\s*<\/li>/
  end

  test "a player who connects while the page is open is marked online", %{conn: conn, id: id} do
    {:ok, _} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, view, _html} = live(conn, ~p"/tables/#{id}")
    refute element(view, "#players") |> render() =~ "online"

    {:ok, socket} = Phoenix.ChannelTest.connect(UserSocket, %{"token" => UserSocket.sign("amy")})
    {:ok, _reply, _channel} = subscribe_and_join(socket, "table:" <> id, %{})

    # Presence diffs are broadcast by the tracker shortly after the join, so
    # poll the page for up to a second.
    assert eventually(fn -> element(view, "#players") |> render() =~ "online" end)
  end

  defp retry_after_sleep(fun, attempts) do
    Process.sleep(50)
    eventually(fun, attempts - 1)
  end

  defp eventually(fun, attempts \\ 20) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> retry_after_sleep(fun, attempts)
    end
  end
end
