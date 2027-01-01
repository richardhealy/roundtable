defmodule Roundtable.SessionTest do
  use ExUnit.Case, async: false

  alias Roundtable.Session

  setup do
    # unique id per test so concurrent tables don't collide
    %{id: "t-" <> Integer.to_string(System.unique_integer([:positive]))}
  end

  test "find_or_start is idempotent and returns the same pid", %{id: id} do
    {:ok, pid} = Session.find_or_start(id)
    assert {:ok, ^pid} = Session.find_or_start(id)
  end

  test "accepted intents broadcast seq'd deltas in monotonic order", %{id: id} do
    Phoenix.PubSub.subscribe(Roundtable.PubSub, Session.topic(id))
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, 2} = Session.apply_intent(id, {:set_initiative, [{"amy", 18}, {"bob", 9}]})
    {:ok, 3} = Session.apply_intent(id, :advance_turn)

    assert_receive {:delta, %{seq: 1, type: :player_joined}}
    assert_receive {:delta, %{seq: 2, type: :initiative_set}}
    assert_receive {:delta, %{seq: 3, type: :turn_advanced, payload: %{current: "bob"}}}
  end

  test "rejected and no-op intents neither consume seq nor broadcast", %{id: id} do
    Phoenix.PubSub.subscribe(Roundtable.PubSub, Session.topic(id))
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    assert {:ok, :noop} = Session.apply_intent(id, {:join, "amy", %{}})
    assert {:error, :not_a_player} = Session.apply_intent(id, {:leave, "zzz"})
    {:ok, 2} = Session.apply_intent(id, {:leave, "amy"})

    assert_receive {:delta, %{seq: 1}}
    assert_receive {:delta, %{seq: 2}}
    refute_received {:delta, %{seq: 3}}
  end

  test "rewinding the first turn of combat neither consumes seq nor broadcasts", %{id: id} do
    Phoenix.PubSub.subscribe(Roundtable.PubSub, Session.topic(id))
    {:ok, 1} = Session.apply_intent(id, {:set_initiative, [{"amy", 18}, {"bob", 9}]})
    assert {:ok, :noop} = Session.apply_intent(id, :rewind_turn)
    assert {:ok, 2} = Session.apply_intent(id, :advance_turn)

    assert_receive {:delta, %{seq: 1, type: :initiative_set}}
    assert_receive {:delta, %{seq: 2, type: :turn_advanced, payload: payload}}
    assert payload == %{current: "bob", round: 1}
  end

  test "get_state returns snapshot + current seq", %{id: id} do
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    {snapshot, seq} = Session.get_state(id)
    assert seq == 1
    assert Map.has_key?(snapshot.players, "amy")
  end

  test "a killed session restarts and restores prior state, continuing seq", %{id: id} do
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, 2} = Session.apply_intent(id, {:set_initiative, [{"amy", 18}, {"bob", 9}]})
    assert Roundtable.StateReplica.get(id).last_seq == 2

    # kill the running session; Horde restarts it; it restores from the replica
    pid = Roundtable.Session.Registry.whereis(id)
    Process.exit(pid, :kill)
    Process.sleep(200)

    {state, seq} = Session.get_state(id)
    assert seq == 2
    assert Map.has_key?(state.players, "amy")
    assert {:ok, 3} = Session.apply_intent(id, :advance_turn)
  end

  test "applying an intent emits a telemetry stop event with its result", %{id: id} do
    test_pid = self()

    :telemetry.attach(
      {__MODULE__, :intent, make_ref()},
      [:roundtable, :session, :intent, :stop],
      fn _n, meas, meta, _ -> send(test_pid, {:intent, meas, meta}) end,
      nil
    )

    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    assert_receive {:intent, %{duration: d}, %{type: :join, result: :accepted}} when is_integer(d)

    {:ok, :noop} = Session.apply_intent(id, {:join, "amy", %{}})
    assert_receive {:intent, _meas, %{type: :join, result: :noop}}

    {:error, :not_a_player} = Session.apply_intent(id, {:leave, "zzz"})
    assert_receive {:intent, _meas, %{type: :leave, result: :rejected}}
  end

  test "starting a session emits a started event; a broadcast emits a delta event", %{id: id} do
    test_pid = self()

    :telemetry.attach_many(
      {__MODULE__, :lifecycle, make_ref()},
      [[:roundtable, :session, :started], [:roundtable, :delta, :broadcast]],
      fn name, _meas, meta, _ -> send(test_pid, {name, meta}) end,
      nil
    )

    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    assert_receive {[:roundtable, :session, :started], %{restored: false}}
    assert_receive {[:roundtable, :delta, :broadcast], %{type: :player_joined}}
  end

  test "a non-integer roll is rejected without crashing or restarting the session", %{id: id} do
    Phoenix.PubSub.subscribe(Roundtable.PubSub, Session.topic(id))
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, pid} = Session.find_or_start(id)

    assert {:error, :invalid_roll} =
             Session.apply_intent(id, {:set_initiative, [{"amy", nil}, {"bob", 9}]})

    assert Session.Registry.whereis(id) == pid
    assert {:ok, 2} = Session.apply_intent(id, {:set_initiative, [{"amy", 18}, {"bob", 9}]})
    assert_receive {:delta, %{seq: 2, type: :initiative_set}}
    refute_received {:delta, %{seq: 3}}
  end

  test "a burst of malformed intents on one table leaves other tables running", %{id: id} do
    other = id <> "-other"
    {:ok, 1} = Session.apply_intent(other, {:join, "z", %{}})
    {:ok, pid_other} = Session.find_or_start(other)

    # More than the supervisor's restart intensity (3 in 5s) if each one crashed.
    for _ <- 1..5 do
      assert {:error, :invalid_roll} =
               Session.apply_intent(id, {:set_initiative, [{"amy", "18"}]})
    end

    assert Process.alive?(pid_other)
    assert Session.Registry.whereis(other) == pid_other
    assert {snapshot, 1} = Session.get_state(other)
    assert Map.has_key?(snapshot.players, "z")
  end

  test "crashing one table does not disturb another", %{id: id} do
    other = id <> "-other"
    {:ok, pid_a} = Session.find_or_start(id)
    {:ok, 1} = Session.apply_intent(other, {:join, "z", %{}})
    {:ok, pid_b} = Session.find_or_start(other)

    Process.exit(pid_a, :kill)
    Process.sleep(50)

    assert Process.alive?(pid_b)
    # table A restarts fresh on next use
    {snapshot, _seq} = Session.get_state(id)
    assert snapshot.players == %{}
  end

  test "many table crashes in quick succession leave the other tables running", %{id: id} do
    # OTP's default restart limit (3 in 5 seconds) counts every child of the
    # supervisor together, so the fourth crash of any table inside 5 seconds
    # used to restart the whole session supervisor and every table on the node.
    {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
    {:ok, bystander} = Session.find_or_start(id)
    supervisor = Process.whereis(Roundtable.Session.Supervisor)
    ref = Process.monitor(bystander)

    for n <- 1..10 do
      {:ok, pid} = Session.find_or_start("#{id}-crash-#{n}")
      Process.exit(pid, :kill)
    end

    refute_receive {:DOWN, ^ref, :process, _, _}, 200
    assert Process.alive?(bystander)
    assert Process.whereis(Roundtable.Session.Supervisor) == supervisor
    assert {:ok, ^bystander} = Session.find_or_start(id)
  end

  describe "peek_state/1" do
    test "returns nil for a table that was never opened, and starts no session", %{id: id} do
      assert Session.peek_state(id) == nil
      assert Session.Registry.whereis(id) == nil
    end

    test "reads a running session's snapshot and seq", %{id: id} do
      {:ok, 1} = Session.apply_intent(id, {:join, "amy", %{}})
      {:ok, 2} = Session.apply_intent(id, {:join, "bob", %{}})

      assert Session.peek_state(id) == Session.get_state(id)
      assert {%{players: players}, 2} = Session.peek_state(id)
      assert Map.keys(players) |> Enum.sort() == ["amy", "bob"]
    end

    test "falls back to the replica when no session is running", %{id: id} do
      snapshot = %{table_id: id, players: %{"amy" => %{meta: %{}}}, initiative: nil, last_seq: 4}
      :ok = Roundtable.StateReplica.put(id, snapshot)

      assert Session.peek_state(id) == {snapshot, 4}
      assert Session.Registry.whereis(id) == nil
    end
  end
end
