# Changelog

## 2027-01-01

### Fixed

- The session supervisor kept OTP's default restart limit (3 restarts in 5
  seconds, counted across every table), so the fourth table crash inside 5
  seconds shut down the Horde session tree and restarted every table on the
  node. `Roundtable.Session.Supervisor` now passes `max_restarts: 100` and
  `max_seconds: 5`. New test: ten tables killed in a row leave a bystander
  table and the supervisor running. This should also stop the occasional
  failure of "crashing one table does not disturb another" under
  `--repeat-until-failure` (not rerun that way: no local Elixir this time).

### Documentation

- README: the isolation claim now covers many crashes at once, and a known
  limit for a table that crashes on every start.

## 2026-12-30

### Added

- Read-only LiveView spectator page at `/tables/:table_id`
  (`RoundtableWeb.SpectatorLive`): players with online markers, round, whose
  turn it is and the turn order, updated live from the table's PubSub topic and
  Presence. It needs no token and starts no session for a table no one has
  joined.
- `Roundtable.Session.peek_state/1`: a table's `{snapshot, seq}` from the
  running session or the replica, or `nil`, without starting a session.

### Documentation

- README: "Watch a table in the browser", the spectator page in the status
  section and layout, and a known limit (spectating needs no token).
- Dossier: spectator page in the component map, a "Watching a table" section
  with a screenshot, updated test counts, spec coverage, limits and next steps
  (now 11 pages).

## 2026-12-27

### Documentation

- Added the project dossier: `docs/dossier/dossier.md` and
  `docs/dossier/roundtable-dossier.pdf` (rebuild with
  `docs/dossier/build.sh`), with Mermaid sources and images for the component
  map, one intent and node failover, and `docs/dossier/walkthrough.mjs`, a
  two-player websocket client whose output appears in the dossier.
- README: Status and known limits section and a link to the dossier. The
  distribution section now says the replica syncs every 100 ms, so a change
  accepted just before an ungraceful kill can be lost.
- `.gitignore`: `/docs/` became `/docs/*` with an exception for
  `docs/dossier/`.

## 2026-12-25

### Security

- plug moves from 1.20.6 to 1.21.0 in `mix.lock`. Hex published
  EEF-CVE-2026-155471 (LOW) against 1.20.6: `Plug.Upload` wrote uploaded files
  to a temporary directory that every local user could read. The advisory made
  the CI dependency step fail on main. No other locked package changes.
  1.21.0 also lowers the default JSON and multipart body limits from 8 MB to
  1 MB; roundtable takes no request bodies, so this has no effect here.

## 2026-12-22

### Security

- Six locked packages had published advisories, so `mix deps.get` printed
  `VULNERABLE!` and the CI dependency step added on 19 December failed on
  main. They move within the existing `mix.exs` ranges: phoenix 1.8.8 to
  1.8.19 (five advisories, four HIGH, among them an unsanitised presence key
  that crashes the Presence tracker and no limit on channel joins per
  connection), phoenix_live_view 1.2.3 to 1.2.18 (six, one HIGH), phoenix_html 4.3.0
  to 4.4.0, plug 1.20.1 to 1.20.6 (1.20.1 was also retired), plug_crypto 2.1.1
  to 2.2.1 and lazy_html 0.1.11 to 0.1.17 (test only). The new versions also
  pull in phoenix_pubsub 2.4.1, phoenix_template 1.1.0, websock_adapter 0.7.2,
  websock 0.5.4, telemetry 1.4.3, elixir_make 0.10.1 and fine 0.2.0.

## 2026-12-19

### Security

- Bandit, the HTTP server under the endpoint, moves from 1.12.0 to 1.16.0
  (with hpax 1.1.1 and thousand_island 1.6.0, which it requires). 1.12.0 has
  16 published advisories, most of them unauthenticated memory or CPU
  exhaustion over HTTP/1.1, HTTP/2 or WebSocket.

### Changed

- CI fails the dependency step when `mix deps.get` reports a locked package
  with a security advisory, instead of printing the warning and carrying on.

## 2026-12-10

### Fixed

- A `set_initiative` intent whose `combatant_id` is not a non-empty string
  (`null`, `""`, a number, `true`, an object or a list) is rejected with
  `invalid_combatant` instead of being accepted. Before this, such ids went
  into the turn order and were broadcast to every player, the "ties go to the
  lower id" rule compared values of different types (a number always sorted
  before a string), and two `null` ids were reported as `duplicate_combatant`.

## 2026-11-09

### Fixed

- A message on any channel event other than `"intent"` no longer crashes the
  player's channel process. It gets an error reply with the reason
  `unknown_event`, and the player stays in Presence.
- A `set_initiative` intent whose `rolls` is missing or not a list is rejected
  with `bad_initiative` instead of `unknown_intent`.

## 2026-11-08

### Fixed

- Rewinding on the very first turn of combat (round 1, with the leader up) no
  longer moves the turn to the last combatant. Before this, the next advance
  reported round 2 although no full round had passed. The rewind is now a
  no-op: the channel replies `{"seq": "noop"}` and nothing is broadcast.

## 2026-11-07

### Fixed

- A table restored from the cluster replica now picks the same initiative
  leader as the live table when the top roll is tied, so both bump the round
  on the same turn. Before this, `Initiative.restore/2` took the first
  highest roll in rotation order instead of breaking the tie by combatant id
  as `build/1` does, and the restored table's round counter fell one behind.

## 2026-10-06

### Fixed

- A `set_initiative` intent with a roll that is not an integer no longer
  crashes the table's session process. `Initiative.build/1` returns
  `{:error, :invalid_roll}` and the channel replies with that reason. Before
  this, repeated bad rolls could exhaust the Horde supervisor's restart limit
  and stop every table on the node.

### Added

- PROGRESS.md with current status and known bugs, and this changelog.
- README lists the reasons a rejected intent can come back with.

## v0.1.0 (2026-06-27)

- Milestones M0 to M8: session core, Channels and Presence, `:atomics`
  sequence numbers, `:queue` initiative ring, Horde and DeltaCrdt
  distribution with node-kill survival, telemetry and LiveDashboard, load
  test, `mix release` and Docker images.
