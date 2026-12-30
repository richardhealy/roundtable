---
pagetitle: "roundtable: project dossier"
lang: en-GB
---

```{=html}
<section class="title-page">
  <p class="kicker">Project dossier</p>
  <h1 class="doc-title">roundtable</h1>
  <p class="one-liner">A real-time multiplayer session server on the BEAM. One supervised process per table holds the authoritative state, clients send intents, and every accepted change goes out as a numbered delta, so clients stay in step and a table keeps running when the node it lives on is killed.</p>
  <div class="byline">
    <img class="avatar" src="assets/author.jpg" alt="Richard Fernandez">
    <div>
      <p class="author">Richard Fernandez</p>
      <p class="date">30 December 2026</p>
    </div>
  </div>
  <p class="stack-line">Elixir 1.18 · Erlang/OTP 28 · Phoenix 1.8 Channels and Presence · Horde · DeltaCrdt · libcluster · Bandit</p>
</section>
```

## 1. Summary

roundtable is the server side of a shared tabletop game session: the players at a table, the initiative order and whose turn it is. Each table runs as its own Erlang process, which is the only thing allowed to change that table's state. Clients connect over a Phoenix Channel, send intents such as "advance the turn", and receive every accepted change as a delta stamped with a sequence number. It is meant for anyone building a live, turn-based shared screen (a virtual tabletop, a quiz, a board game) who needs one source of truth that does not drift between players.

The repository holds about 2,000 lines of Elixir and Erlang in `lib/` and `src/` (about 1,400 without the generated Phoenix components), 60 tests and 5 property tests, a load-test task, a three-node demo cluster and a production release image. Milestones M0 to M8 of the spec are done, and so is one of the three stretch goals, a read-only LiveView page for watching a table.

## 2. The problem

Four friends are in a fight in an online game. Amy and Bob both rolled 18 for initiative, the goblin rolled 9. Amy's browser thinks it is Bob's turn; Bob's thinks it is still Amy's because his laptop missed a message while the Wi-Fi dropped. Bob clicks "end turn" and the goblin gets skipped on one screen but not the others. Nobody can say which screen is right.

That is what goes wrong when each client keeps its own copy of shared state and swaps changes peer to peer, or when a server relays messages without owning the state:

- **No authority.** Two clients can make conflicting changes at the same moment and there is no single place that decides which one counts.
- **No ordering.** Without a sequence number a client cannot tell a late message from a new one, or notice that it missed one.
- **Reconnects lose state.** A client that drops and rejoins has to rebuild what happened from whatever messages it happened to keep.
- **Bad input takes things down.** If the process holding the state crashes on a malformed message, everyone at the table loses their session.
- **A server dying ends the game.** If the state lives in one machine's memory, losing that machine loses the table.

## 3. The approach

roundtable gives each table one authoritative process and makes every client a thin view of it.

1. **One GenServer per table.** `Roundtable.Session.Server` serialises every intent for its table, so there is never a race between two players' clicks. A crash in one table cannot touch another, because they share no memory.
2. **A pure transition function.** `TableState.apply_intent/2` validates an intent and returns the new state and a delta, or `:noop`, or `{:error, reason}`. It reads no clock, allocates no sequence numbers and broadcasts nothing, so it can be tested exhaustively, including with property tests.
3. **Numbered deltas.** Only accepted, state-changing intents take a sequence number (from an Erlang `:atomics` counter in `src/roundtable_seq.erl`) and broadcast. Rejections and no-ops do neither, so the sequence has no gaps a client might read as lost messages.
4. **Snapshot on join.** A joining or rejoining client gets the full current state and its sequence number, then applies only deltas with a higher number.
5. **Replicated state.** Every accepted change writes the table's snapshot to a `DeltaCrdt` map that is copied to every node. Tables are registered and supervised cluster-wide by Horde, so when a node dies its tables restart on a survivor and pick up from the replica.

### Alternatives considered

| Option | Why it was not chosen |
|---|---|
| Clients keep their own state and sync peer to peer | No single authority, so conflicting changes need merge rules; ordering and reconnects become the client's problem. |
| A stateless server with state in Redis or Postgres | Every intent becomes a read-modify-write against a store with locking, and turn order would need transactions. A process per table gives serialisation for free and keeps the hot path in memory. |
| One process for all tables | Simpler, but one slow or crashing table would affect everyone, and it cannot spread across nodes. |
| Event sourcing with a durable log | Gives full history and replay, but needs storage and compaction; the milestones only ask for the current state to survive a node loss, which an in-memory replicated snapshot covers. |
| Raft or another consensus store for table state | Stronger guarantees on what survives a crash, at the cost of a quorum round trip on every intent. DeltaCrdt with last-writer-wins is cheaper and is safe here because only one process ever writes a given table's key. |

## 4. How it works

### Component map

![Components and the path of an intent (arrows show calls and messages).](diagrams/components.png){width=58%}

| Part | Where it lives | What it does |
|---|---|---|
| Socket and auth | `lib/roundtable_web/channels/user_socket.ex` | Verifies a signed `Phoenix.Token` and assigns `player_id` |
| Table channel | `lib/roundtable_web/channels/table_channel.ex` | Decodes JSON intents, tracks Presence, pushes `state` on join and every `delta` |
| Session facade | `lib/roundtable/session.ex` | `find_or_start`, `apply_intent`, `get_state`, and `peek_state` (reads without starting a session); hides Horde from callers |
| Spectator page | `lib/roundtable_web/live/spectator_live.ex` | Read-only LiveView at `/tables/:table_id`; subscribes to the table topic and re-reads the state on each new delta or Presence change |
| Registry and supervisor | `lib/roundtable/session/{registry,supervisor}.ex` | `Horde.Registry` and `Horde.DynamicSupervisor`, cluster-wide |
| Session server | `lib/roundtable/session/server.ex` | One GenServer per table: applies intents, takes a seq, writes the replica, broadcasts |
| Table state | `lib/roundtable/table_state.ex` | Pure state struct and `apply_intent/2`, snapshot and restore |
| Initiative ring | `lib/roundtable/initiative.ex` | Turn order on an Erlang `:queue`, rounds counted from the leader |
| Sequence counter | `src/roundtable_seq.erl`, `lib/roundtable/session/seq.ex` | `:atomics` counter per table |
| State replica | `lib/roundtable/state_replica.ex` | `DeltaCrdt.AWLWWMap` of the latest snapshot per table, synced every 100 ms |
| Telemetry | `lib/roundtable/telemetry.ex`, `lib/roundtable_web/sessions_dashboard_page.ex` | Intent latency and results, session starts and restores, a Sessions page on LiveDashboard |

### One intent

The channel turns the client's JSON into an intent tuple and calls the table's process. The process runs the pure transition. If it is accepted, the process takes the next sequence number, stores the new snapshot in the replica and broadcasts the delta on the table's PubSub topic, which reaches every channel joined to that table, including the sender's. The sender also gets a reply carrying the sequence number. A rejection or no-op gets a reply and nothing else.

![An accepted intent compared with a rejected one.](diagrams/intent.png)

Presence and the table roster are deliberately separate. Presence records who has a live connection; `TableState.players` records who is at the table. A dropped connection removes the player from Presence only, and leaving the table is an explicit `leave` intent, so a reconnect does not look like someone leaving and rejoining.

### When a node dies

![How a table survives an ungraceful node kill.](diagrams/failover.png)

`Session.Server.init/1` checks the replica before starting fresh. If a snapshot is there, it seeds the sequence counter with the snapshot's `last_seq` and rebuilds the initiative ring from the stored order and round (`Initiative.restore/2`, which picks the same leader as the live ring, ties going to the lower combatant id).

## 5. Key decisions and trade-offs

- **The process is the lock.** Serialising a table's intents through one mailbox removes every race on that table without any explicit locking. The cost is that one table's throughput is bounded by one process; a single table with thousands of writers would need a different design, but a game table has a handful.
- **Pure core, impure shell.** Keeping `TableState` and `Initiative` free of side effects made the property tests possible (a restored ring plays the same turns as the live one; turn and round always match the number of turns taken). The cost is a little plumbing: the server, not the state module, owns the sequence number and the broadcast.
- **An `:atomics` counter.** The spec asked for a real drop to Erlang, and `:atomics` gives a lock-free, strictly increasing counter that the seq property test hammers from many processes. In practice only the table's own process calls `next/1`, so a plain integer in the GenServer state would have done the same job; the counter is there for the demonstration as much as the need.
- **Asynchronous replication.** The replica is written on every accepted intent, but DeltaCrdt syncs to other nodes every 100 ms. That keeps the hot path local (the load test below measures 14 µs at p50 including the replica write), but a node killed inside that window can lose its last change or two. The restored table then reuses those sequence numbers for different deltas, so a client that saw them would need to resync from a snapshot.
- **Last-writer-wins is safe only because there is one writer.** Each table's key is written by its single live process. During a network split Horde could run the same table on both sides, and the two would then overwrite each other's snapshots; the project does not handle that case.
- **Strict input checking at the edge and in the core.** Malformed rolls, ids and payloads are rejected with a named reason (`invalid_roll`, `invalid_combatant`, `bad_initiative`, `unknown_intent`, `unknown_event`) rather than raising. This came from real bugs: a string roll once crashed a table, and a burst of them exceeded Horde's restart limit and took down every table on the node.
- **Nothing is ever cleaned up.** Sessions have no idle timeout and snapshots are never removed from the replica, so memory grows with every table ever opened. Fine for a demo and a load test that tears down after itself, not for a long-running service.

## 6. In use

The walkthrough below was run on 27 December 2026 against `mix phx.server` in the project's Docker dev image (Elixir 1.18.6, OTP 28). `docs/dossier/walkthrough.mjs` speaks the Phoenix Channels JSON protocol over a plain websocket for two players, with tokens from `mix roundtable.token amy` and `mix roundtable.token bob`. Lines are printed in the order they arrived, so a broadcast can appear before the sender's own reply.

```
amy  join table:dossier-my57pel0: ok
amy  <- state  seq=1 {"initiative":null,"table_id":"dossier-my57pel0","players":{"amy":{"meta":{}}},"last_seq":1}
amy  <- delta  seq=1 player_joined {"meta":{},"player_id":"amy"}
bob  <- state  seq=2 {"initiative":null,"table_id":"dossier-my57pel0","players":{"amy":{"meta":{}},"bob":{"meta":{}}},"last_seq":2}
bob  <- delta  seq=2 player_joined {"meta":{},"player_id":"bob"}
bob  join table:dossier-my57pel0: ok
amy  <- delta  seq=2 player_joined {"meta":{},"player_id":"bob"}

-- amy sets initiative and runs a turn --
bob  <- delta  seq=3 initiative_set {"round":1,"current":"amy","order":[{"combatant_id":"amy","roll":18},{"combatant_id":"bob","roll":18},{"combatant_id":"goblin","roll":9}]}
amy  <- delta  seq=3 initiative_set {"round":1,"current":"amy","order":[{"combatant_id":"amy","roll":18},{"combatant_id":"bob","roll":18},{"combatant_id":"goblin","roll":9}]}
amy  -> intent {"type":"set_initiative","rolls":[{"combatant_id":"amy","roll":18},{"combatant_id":"bob","roll":18},{"combatant_id":"goblin","roll":9}]}
amy     reply ok {"seq":3}
amy  -> intent {"type":"rewind_turn"}
amy     reply ok {"seq":"noop"}
amy  <- delta  seq=4 turn_advanced {"round":1,"current":"bob"}
amy  -> intent {"type":"advance_turn"}
amy     reply ok {"seq":4}
bob  <- delta  seq=4 turn_advanced {"round":1,"current":"bob"}
```

A joining client gets its own `player_joined` delta with the same number as the snapshot it has just received, which is why the README tells clients to dedupe by `seq`. The tie at 18 goes to amy (the lower id), and rewinding on the first turn of combat is a no-op that uses no sequence number.

```
-- bad input is answered, nothing is broadcast --
amy  -> intent {"type":"set_initiative","rolls":[{"combatant_id":"amy","roll":"18"}]}
amy     reply error {"reason":"invalid_roll"}
amy  -> intent {"type":"set_initiative","rolls":[{"combatant_id":null,"roll":3}]}
amy     reply error {"reason":"invalid_combatant"}
amy  -> intent {"type":"cast_fireball"}
amy     reply error {"reason":"unknown_intent"}
amy  -> chat {"text":"hello"}
amy     reply error {"reason":"unknown_event"}

-- bob drops and reconnects, then gets the snapshot --
amy  -> intent {"type":"advance_turn"}
amy     reply ok {"seq":5}
amy  <- delta  seq=5 turn_advanced {"round":1,"current":"goblin"}
amy  <- delta  seq=6 turn_advanced {"round":2,"current":"amy"}
amy  -> intent {"type":"advance_turn"}
amy     reply ok {"seq":6}
bob  join table:dossier-my57pel0: ok
bob  <- state  seq=6 {"initiative":{"round":2,"current":"amy","order":[{"combatant_id":"amy","roll":18},{"combatant_id":"bob","roll":18},{"combatant_id":"goblin","roll":9}]},"table_id":"dossier-my57pel0","players":{"amy":{"meta":{}},"bob":{"meta":{}}},"last_seq":6}
```

None of the four bad messages broadcast or used a number (the next accepted intent got 5). While bob was away the turn passed the goblin and came back to amy, so the round moved to 2. Bob's rejoin is a no-op on the roster, since he never left the table, and his snapshot at seq 6 has everything he missed.

Restoring a killed session is covered by a test rather than the three-node demo, which was not run for this dossier. From `mix test test/roundtable/session_test.exs --trace` on the same day:

```
  * test a killed session restarts and restores prior state, continuing seq (203.7ms) [L#57]
  * test crashing one table does not disturb another (57.0ms) [L#139]
  * test a burst of malformed intents on one table leaves other tables running (0.3ms) [L#122]
  ...
Finished in 0.3 seconds (0.00s async, 0.3s sync)
11 tests, 0 failures
```

The test applies two intents, kills the table's process with `Process.exit(pid, :kill)`, waits 200 ms, and checks that the restarted table still has amy, reports seq 2 and gives the next accepted intent seq 3.

The load test drives sessions directly, not over websockets, and measures memory per session and the time from `apply_intent` to the delta arriving on PubSub. `mix roundtable.loadtest 5000` in the same container (12 schedulers, 7.8 GB for the Docker VM):

```
roundtable load test
─────────────────────────────────────────────
  sessions             5000
  memory / session     9.09 KB
  broadcast latency    p50 14µs  p99 54µs  p99.9 1757µs
  latency samples      1000
  elapsed              4244 ms
─────────────────────────────────────────────
```

The p99.9 figure moves a lot between runs on one container; garbage collection pauses dominate it.

### Watching a table

On 30 December 2026, with `mix phx.server` running in the Docker dev image, `http://localhost:4000/tables/spectate-demo` first showed "No one has opened this table yet". A small websocket script then joined amy and bob, set initiative (amy 9, bob 17, a goblin 12) and advanced one turn. The page filled in without a reload; the screenshot below was taken while both players were connected. When their sockets closed, the two "online" markers went away and the rest of the page stayed as it was.

![The spectator page for table `spectate-demo` after one advance: bob, who rolled highest, has had a turn, so the goblin is up.](assets/spectator.png){width=60%}

The page does not apply deltas itself. It subscribes to the table's PubSub topic before its first read, and on each delta with a seq it has not seen it asks for the snapshot again (`Session.peek_state/1`), so it shows exactly what a reconnecting client would get. That costs one call to the table's process per accepted intent per open page, which is fine for a handful of spectators and would want a different design for hundreds.

## 7. Quality

- **Tests.** 60 example tests and 5 property tests (StreamData), all passing on 30 December 2026 in 0.8 s. They cover the initiative ring (ordering, ties, rewind on the first turn, restore), the pure state, the sequence counter under concurrency, the session (ordering, no seq on rejects and no-ops, kill and restore, isolation between tables, reading without starting a session), the channel (every rejection reason, unknown events), the spectator page (placeholder, live updates, a table restored from the replica, online markers), telemetry events and the load harness.
- **Property tests.** Concurrent `next/1` calls give exactly 1 to N with no gaps or repeats; any sequence of valid intents keeps the state well formed; advancing `size` times returns to the start; the turn and round always match the number of turns taken; a ring restored at any point plays the same turns as the live one.
- **Regression tests from real bugs.** Each fix since October (non-integer rolls crashing a table, a tied leader restored differently, rewinding the first turn, unknown channel events, non-string combatant ids) came with regression tests at the level where the bug showed up.
- **CI.** GitHub Actions runs on every push and pull request: `mix deps.get` (failing if Hex prints `VULNERABLE!` for a locked package), `mix format --check-formatted`, `mix credo --strict`, `mix compile --warnings-as-errors`, `mix test` and `mix dialyzer`. All of these passed on main on 26 December after plug moved to 1.21.0.
- **Spec coverage.** Milestones M0 to M8 are implemented, and `v0.1.0` is tagged. Of the three stretch goals, the LiveView spectator page is built; snapshots to Postgres or ETS for a cold start and CRDT merge for offline edits are not.

## 8. Status and limits

**Works:** the single-node real-time core, Channels and Presence, ordered deltas, initiative with advance and rewind, reconnect from a snapshot, cluster-wide registration with restore after a node kill, telemetry and the LiveDashboard Sessions page, the read-only spectator page, the load test, and a release image with a compose file for a three-node release cluster (not rerun for this dossier).

**Limits, as the code stands:**

- A node killed within about 100 ms of an accepted intent can lose that change, because replication to other nodes is periodic; the restored table then reuses the lost sequence numbers.
- A network split can leave the same table running on both sides, overwriting each other's snapshots. Nothing detects or merges that.
- Sessions never stop and snapshots are never deleted, so memory grows with every table ever opened.
- Everything lives in memory. If every node goes down at once, every table is gone (the cold-start stretch goal).
- Any holder of a valid token can join any table and any player at a table can set initiative or advance the turn. There are no roles, such as a game master.
- The spectator page needs no token, so anyone who can reach the server and knows a table id can watch that table.
- The table state is only players and initiative. There is no chat, dice, map or game rule beyond turn order.
- Hex advisories appear over time, so the CI dependency step can go red on main without a code change; there is no scheduled CI run to catch that early.

**Next:** an idle timeout that stops a quiet table and removes its snapshot; a cold-start store (ETS or Postgres) behind `StateReplica`; a game-master role for initiative changes (and a choice about whether spectating needs a token); a scheduled CI run.

## 9. Stack and links

- **Language and runtime:** Elixir 1.18, Erlang/OTP 28 (plus one Erlang module, `src/roundtable_seq.erl`).
- **Web:** Phoenix 1.8 Channels, Presence and PubSub on Bandit; LiveDashboard with a custom Sessions page.
- **Distribution:** Horde (registry and dynamic supervisor), DeltaCrdt (`AWLWWMap`), libcluster (Epmd) and DNSCluster.
- **Quality:** ExUnit and StreamData, Credo, Dialyzer, GitHub Actions.
- **Packaging:** Docker dev image (`Dockerfile.dev`, `make setup/server/test/check`), `mix release` image (`Dockerfile`), compose files for a three-node dev cluster and a three-node release cluster.
- **In the repository:** `README.md` (running it, the intent protocol, the cluster demo), `PROGRESS.md`, `CHANGELOG.md`, and this dossier in `docs/dossier/` (rebuild with `docs/dossier/build.sh`; the walkthrough is `docs/dossier/walkthrough.mjs`).
