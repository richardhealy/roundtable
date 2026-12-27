// Drives a real roundtable server over the Phoenix Channels websocket
// protocol (JSON v2 frames: [join_ref, ref, topic, event, payload]) and prints
// what each client sees. Used for section 6 of the dossier.
//
//   node docs/dossier/walkthrough.mjs <amy-token> <bob-token> [ws-url]
//
// Tokens come from `docker compose run --rm app mix roundtable.token <name>`.
// Needs Node 22 or later (global WebSocket).

const [amyToken, bobToken, base = "ws://localhost:4000/socket/websocket"] = process.argv.slice(2);
if (!amyToken || !bobToken) {
  console.error("usage: node walkthrough.mjs <amy-token> <bob-token> [ws-url]");
  process.exit(2);
}

const topic = `table:dossier-${Date.now().toString(36)}`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function client(name, token) {
  const ws = new WebSocket(`${base}?token=${encodeURIComponent(token)}&vsn=2.0.0`);
  let ref = 0;
  const pending = new Map();
  const log = (line) => console.log(`${name.padEnd(4)} ${line}`);

  ws.addEventListener("message", (msg) => {
    const [, r, , event, payload] = JSON.parse(msg.data);
    if (event === "phx_reply" && pending.has(r)) {
      pending.get(r)(payload);
      pending.delete(r);
      return;
    }
    if (event === "presence_state" || event === "presence_diff") return;
    if (event === "state") log(`<- state  seq=${payload.seq} ${JSON.stringify(payload.state)}`);
    else if (event === "delta") log(`<- delta  seq=${payload.seq} ${payload.type} ${JSON.stringify(payload.payload)}`);
    else log(`<- ${event} ${JSON.stringify(payload)}`);
  });

  const send = (event, payload) =>
    new Promise((resolve) => {
      const r = String(++ref);
      pending.set(r, resolve);
      ws.send(JSON.stringify(["1", r, topic, event, payload]));
    });

  return {
    open: () => new Promise((resolve, reject) => {
      ws.addEventListener("open", resolve, { once: true });
      ws.addEventListener("error", reject, { once: true });
    }),
    join: async () => {
      const reply = await send("phx_join", {});
      log(`join ${topic}: ${reply.status}`);
    },
    push: async (event, payload) => {
      const reply = await send(event, payload);
      log(`-> ${event} ${JSON.stringify(payload)}`);
      log(`   reply ${reply.status} ${JSON.stringify(reply.response)}`);
    },
    close: () => ws.close(),
  };
}

const amy = client("amy", amyToken);
await amy.open();
await amy.join();
await sleep(200);

let bob = client("bob", bobToken);
await bob.open();
await bob.join();
await sleep(200);

console.log("\n-- amy sets initiative and runs a turn --");
await amy.push("intent", {
  type: "set_initiative",
  rolls: [
    { combatant_id: "amy", roll: 18 },
    { combatant_id: "bob", roll: 18 },
    { combatant_id: "goblin", roll: 9 },
  ],
});
await sleep(200);
await amy.push("intent", { type: "rewind_turn" });
await amy.push("intent", { type: "advance_turn" });
await sleep(200);

console.log("\n-- bad input is answered, nothing is broadcast --");
await amy.push("intent", { type: "set_initiative", rolls: [{ combatant_id: "amy", roll: "18" }] });
await amy.push("intent", { type: "set_initiative", rolls: [{ combatant_id: null, roll: 3 }] });
await amy.push("intent", { type: "cast_fireball" });
await amy.push("chat", { text: "hello" });
await sleep(200);

console.log("\n-- bob drops and reconnects, then gets the snapshot --");
bob.close();
await sleep(300);
await amy.push("intent", { type: "advance_turn" });
await amy.push("intent", { type: "advance_turn" });
await sleep(200);
bob = client("bob", bobToken);
await bob.open();
await bob.join();
await sleep(300);

amy.close();
bob.close();
