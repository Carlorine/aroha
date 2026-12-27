import assert from "node:assert/strict";
import { test } from "node:test";
import { answer, Box, LIMITS, SITE } from "./wishes.js";

const TOKEN = "secret";

function setUp({ allow = () => true, token = TOKEN } = {}) {
  const map = new Map();
  const clock = { now: Date.UTC(2026, 11, 28, 12) };
  const box = new Box({
    get: (key) => map.get(key),
    put: (key, value) => void map.set(key, value),
    delete: (key) => map.delete(key),
    list: ({ prefix, reverse }) => {
      const found = [...map].filter(([key]) => key.startsWith(prefix)).sort(([a], [b]) => (a < b ? -1 : 1));
      return reverse ? found.reverse() : found;
    },
  }, () => clock.now);
  const ask = (method, path = "/", headers = {}, body) =>
    answer(new Request(`https://wishes.aroha.win${path}`, { method, headers, body }), { allow, box, token });
  const send = (message, headers = {}) => {
    const body = typeof message === "string" ? message : JSON.stringify(message);
    return ask("POST", "/", { Origin: SITE, "Content-Length": `${Buffer.byteLength(body)}`, ...headers }, body);
  };
  return { box, clock, ask, send };
}

test("keeps a message, the newest first", async () => {
  const { box, clock, send } = setUp();
  const first = await send({ text: "  圣地巡礼\r\n地图  ", contact: "a@example.com" });
  assert.equal(first.status, 200);
  assert.equal(first.headers.get("Access-Control-Allow-Origin"), SITE);
  clock.now += 1000;
  assert.equal((await send({ text: "second" })).status, 200);
  assert.deepEqual(box.list().map(({ text, contact }) => [text, contact]), [["second", ""], ["圣地巡礼\n地图", "a@example.com"]]);
});

test("refuses what is no message", async () => {
  const { box, send } = setUp();
  for (const message of [{ text: "" }, { text: " \n " }, {}, { text: 5 }, { text: "x", contact: 5 }, null, "no json"]) {
    assert.equal((await send(message)).status, 400, JSON.stringify(message));
  }
  assert.equal((await send({ text: "x".repeat(LIMITS.text + 1) })).status, 413);
  assert.equal((await send({ text: "x", contact: "x".repeat(LIMITS.contact + 1) })).status, 413);
  assert.equal((await send({ text: "x", more: "x".repeat(LIMITS.body) })).status, 413);
  assert.equal((await send({ text: "x" }, { "Content-Length": "" })).status, 411);
  assert.deepEqual(box.list(), []);
  assert.equal((await send({ text: "字".repeat(LIMITS.text), contact: "x".repeat(LIMITS.contact) })).status, 200);
});

test("takes messages from the site only", async () => {
  const { box, ask, send } = setUp();
  assert.equal((await send({ text: "x" }, { Origin: "https://example.com" })).status, 404);
  assert.equal((await ask("OPTIONS", "/", { Origin: "https://example.com" })).status, 404);
  assert.equal((await ask("OPTIONS", "/", { Origin: SITE })).status, 204);
  assert.deepEqual(box.list(), []);
});

test("slows down one sender and stops at the limit of a day", async () => {
  const slow = setUp({ allow: () => false });
  assert.equal((await slow.send({ text: "x" })).status, 429);
  assert.deepEqual(slow.box.list(), []);

  const { box, clock, send } = setUp();
  for (let i = 0; i < LIMITS.day; i++) assert.ok(box.add({ text: "x", contact: "" }));
  assert.equal((await send({ text: "x" })).status, 503);
  clock.now += 86_400_000;
  assert.equal((await send({ text: "x" })).status, 200);
});

test("keeps no more than the total, and removing makes room", () => {
  const { box, clock } = setUp();
  for (let i = 0; i < LIMITS.total; i++) {
    if (i % LIMITS.day === 0) clock.now += 86_400_000;
    assert.ok(box.add({ text: "x", contact: "" }));
  }
  clock.now += 86_400_000;
  assert.equal(box.add({ text: "x", contact: "" }), false);
  assert.ok(box.remove(box.list()[0].id));
  assert.ok(box.add({ text: "x", contact: "" }));
});

test("drops what a program filled in, without saying so", async () => {
  const { box, send } = setUp();
  assert.equal((await send({ text: "buy", website: "https://example.com" })).status, 200);
  assert.deepEqual(box.list(), []);
});

test("takes out what could steer a terminal", async () => {
  const { box, send } = setUp();
  await send({ text: "a\u001b[2Jb\u0007\u202ec\nd 👨‍👩‍👧" });
  assert.match(box.list()[0].text, /^a\[2Jbc\nd /);
});

test("only the owner reads and removes", async () => {
  const { box, ask, send } = setUp();
  await send({ text: "x" });
  const [{ id }] = box.list(), path = `/${encodeURIComponent(id)}`;
  for (const headers of [{}, { Authorization: "Bearer wrong" }, { Authorization: TOKEN }]) {
    assert.equal((await ask("GET", "/", headers)).status, 404);
    assert.equal((await ask("DELETE", path, headers)).status, 404);
  }
  const own = { Authorization: `Bearer ${TOKEN}` };
  assert.deepEqual(await (await ask("GET", "/", own)).json(), [{ id, text: "x", contact: "" }]);
  assert.equal((await ask("DELETE", "/nothing", own)).status, 404);
  assert.equal((await ask("DELETE", path, own)).status, 200);
  assert.deepEqual(box.list(), []);

  // Before the token is set, nobody can guess it.
  const unset = setUp({ token: undefined });
  assert.equal((await unset.ask("GET", "/", { Authorization: "Bearer undefined" })).status, 404);
});
