# Progress

Milestones M0 to M8 from the spec are implemented (single-node session core,
Channels and Presence, the Erlang `:atomics` sequence module, the `:queue`
initiative ring, Horde and DeltaCrdt distribution, telemetry and LiveDashboard,
the load test, and the production release). CI runs format, credo --strict,
compile with warnings as errors, the test suite and dialyzer on every push.

## Recent changes

- 2027-01-01: the flaky "crashing one table does not disturb another" test
  (noted on 30 December) pointed at a real fault. The Horde session supervisor
  kept OTP's default restart limit, 3 restarts in 5 seconds, and that limit
  counts every table on the node together. Horde runs its process supervisor
  under a `:one_for_all` parent that allows no restarts, so the fourth table
  crash inside 5 seconds shut down the session tree and restarted every table
  on the node (each reloads from the replica). That broke spec acceptance
  criterion 1.
  `Roundtable.Session.Supervisor` now allows 100 restarts in 5 seconds. A new
  session test kills ten tables in a row and checks that a bystander table
  and the supervisor keep their pids; pushed alone it failed in CI on the
  fourth kill ("** (EXIT) shutdown") and took the next test down with it
  (5 properties, 61 tests, 2 failures). The cost, now a README known limit: a
  table that crashes on every start is retried up to 100 times in 5 seconds
  before the same node-wide restart happens. The dossier's test counts (60
  tests on 30 December) were not updated in this change.
- 2026-12-30: built the spec's third stretch goal, a read-only LiveView
  spectator page at `/tables/:table_id`
  (`lib/roundtable_web/live/spectator_live.ex`). It shows the players (marked
  online while they have a channel open), the round, whose turn it is and the
  turn order, and follows the table with no reload: it subscribes to the
  table's PubSub topic, re-reads the snapshot on each delta with a new seq, and
  refreshes the online markers on Presence diffs. It reads through the new
  `Session.peek_state/1`, which returns the running session's state, else the
  replica's last snapshot, else `nil`, so opening the page for an unknown table
  shows a placeholder and starts no session. The page needs no token (README
  known limit). Nine new tests (three for `peek_state`, six for the page);
  5 properties and 60 tests pass, with format, credo, compile with warnings as
  errors and dialyzer, in the Docker dev image. Checked in a browser against
  `mix phx.server` with two websocket players. Running the session tests with
  `--repeat-until-failure` in one VM makes "crashing one table does not disturb
  another" fail now and then, on main as well: repeated kills inside five
  seconds pass Horde's restart limit (3 in 5 s) and the supervisor restarts,
  taking the other table with it. Single runs pass.
- 2026-12-27: added the project dossier in `docs/dossier/` (`dossier.md`, a
  10-page A4 PDF, three Mermaid diagrams and `build.sh`), with
  `walkthrough.mjs`, which drives a real server over the Phoenix Channels
  websocket protocol for two players (initiative with a tie, a first-turn
  rewind, four rejected messages, a reconnect). The transcript, the session
  test trace and a 5,000-session load test in the dossier were run on the
  day in the Docker dev image. `.gitignore` now ignores `/docs/*` except
  `docs/dossier/`, so the local design notes stay out. The README gained a
  Status and known limits section and a dossier link, and no longer says the
  sequence always continues without collision after a node kill: the replica
  syncs every 100 ms, so a change accepted just before the kill can be lost
  and its sequence numbers reused. No code change.
- 2026-12-25: main's CI went red again with no code change. GitHub Actions
  runs again, and the dependency step on the merge of 22 December failed
  because Hex had published EEF-CVE-2026-155471 (LOW) against plug 1.20.6:
  `Plug.Upload` wrote uploaded files to a temporary directory that every
  local user could read. `mix.lock` now has plug 1.21.0, the first fixed
  release, inside the existing ranges (phoenix wants `~> 1.14`, bandit
  `~> 1.18`, websock_adapter `~> 1.14`, phoenix_live_view `~> 1.15`). Its
  requirements (mime, plug_crypto, telemetry) are the same as 1.20.6's, so no
  other package moves. The lock line was written by hand, as there is no host
  Elixir and Docker did not answer, with both checksums read from the Hex
  registry (the same parse gives back the locked 1.20.6 checksums exactly);
  CI on the PR is the build and test check. Plug 1.21.0 also lowers the
  default body limits for the JSON and multipart parsers from 8 MB to 1 MB.
  Roundtable has no POST routes or uploads (the only HTTP route is
  `GET /`, plus the dev dashboard), so nothing it serves is affected.
- 2026-12-22: the first build of main since the Bandit update (Elixir 1.18 and
  OTP 28 in the project's Docker dev image, as there is still no host Elixir)
  compiled cleanly and passed credo, the tests and dialyzer, but `mix deps.get`
  printed `VULNERABLE!` for six locked packages, so the CI dependency step
  would have failed: phoenix 1.8.8 (five advisories, four of them HIGH, including an
  unsanitised presence key that crashes the Presence tracker and no limit on
  channel joins per connection), phoenix_live_view 1.2.3 (six, one HIGH),
  phoenix_html 4.3.0, plug 1.20.1 (also retired), plug_crypto 2.1.1 and
  lazy_html 0.1.11. `mix deps.update` on those six moved them to 1.8.19,
  1.2.18, 4.4.0, 1.20.6, 2.2.1 and 0.1.17 within the existing `mix.exs`
  ranges, plus seven transitive updates (see CHANGELOG). After the update
  `mix deps.get` reports no vulnerable or retired package, and format, credo,
  compile with warnings as errors, the tests (5 properties, 51 tests) and
  dialyzer pass. A real websocket session against `mix phx.server` (Bandit
  1.16.0) joined a table, got the snapshot and deltas, and had a string roll
  and an unknown event rejected.
- 2026-12-19: the lockfile pinned `bandit 1.12.0`, which has 16 published
  advisories (13 high, 3 medium: HTTP/1.1 and HTTP/2 memory and CPU
  exhaustion, WebSocket fragment limits, unvalidated request-target authority
  and header values), fixed between 1.12.1 and 1.14.1. `mix.lock` now has
  `bandit 1.16.0`, the latest release, with no advisories. It needs
  `hpax ~> 1.1` and `thousand_island ~> 1.6`, so those moved too (1.0.3 to
  1.1.1, 1.5.0 to 1.6.0); `mix.exs` is unchanged (`~> 1.5` already allows
  1.16). Hex prints `VULNERABLE!` for such packages during `mix deps.get` but
  still exits 0, so CI now fails that step when the word appears.
- 2026-12-10: `Initiative.build/1` accepted any value as a combatant id, so a
  `set_initiative` from the channel with `"combatant_id": null` (or `""`, a
  number, `true`, an object or a list) was applied and broadcast, and with
  mixed types the tie rule ("ties go to the lower id") compared a number with a
  string. It now rejects such rosters with `{:error, :invalid_combatant}`,
  checked before duplicates, and the channel replies `invalid_combatant`. Unit,
  `TableState` and channel tests cover it (all three failed on the old code).
  A client that used numeric combatant ids now has to send them as strings.
- 2026-11-09: the table channel had no `handle_in/3` clause for events other
  than `"intent"`, so a client that pushed any other event (a typo, or a
  `"chat"` the server does not support) crashed its own channel process, and
  Presence dropped the player until the client rejoined. Such events now get an
  error reply with the reason `unknown_event` and the channel stays up. A
  `set_initiative` whose `rolls` was missing or not a list was answered as
  `unknown_intent`, as if the type itself were unknown; it is now
  `bad_initiative`, as the README describes. Channel tests cover both, plus the
  `unknown_intent` and bad roll entry replies, which had no channel test.
- 2026-11-08: rewinding from the very first turn (round 1, leader up) used to
  step back to the last combatant while staying on round 1, so the next advance
  reported round 2 although no full round had passed. `Initiative.rewind/1` now
  leaves the ring as it is on that turn (new `Initiative.first_turn?/1`), and
  `TableState` answers the intent with `:noop`, so the session neither uses a
  sequence number nor broadcasts. A model-based property test (the turn and
  round always match the number of turns taken, with a rewind never going
  before the first) plus unit, `TableState` and session tests cover it.
- 2026-11-07: a table restored after its session died could count rounds
  differently from the live table when the top initiative roll was tied.
  `Initiative.restore/2` picked the leader with `Enum.max_by` over the rotated
  order, so with amy 18, bob 18, cat 9 and one advance it chose bob, while
  `build/1` had chosen amy (ties go to the lower combatant id). The restored
  table then stayed on round 1 when amy was up again. Both functions now use
  the same ordering key. A unit test, a property test (restore at any point,
  then play the same moves on both rings) and a `TableState` snapshot test
  cover it.
- 2026-10-06: `set_initiative` with a roll that is not an integer (a string,
  `null`, a float) raised inside the table's GenServer. The table process
  crashed, the calling channel crashed with it, and a handful of these in quick
  succession exceeded Horde's restart limit (3 in 5 seconds), which took down
  `Roundtable.Session.Supervisor` and every table on the node.
  `Initiative.build/1` now rejects such rolls with `{:error, :invalid_roll}`.
  Regression tests cover the ring, the pure state, the session and the channel.

## Known bugs

- None open in the code. The README's Known limits list design limits found
  while writing the dossier: periodic replication can lose a change accepted
  just before a node kill, splits are not handled, and idle sessions and
  their snapshots are never removed. Hex advisories appear over time, so the CI
  dependency step can go red on main without any change to the code (it did
  on 25 December, see Recent changes). A scheduled CI run would catch that
  sooner than the next push.

## Not done yet

- Spec stretch goals: snapshots to Postgres or ETS for cold start, and CRDT
  merge for offline edits. (The LiveView spectator page is done.)
