// The message box for feature requests on aroha.win: what it takes, what it keeps and who may read it.
// Runs in worker.js on Cloudflare and in the tests on Node. Nothing here may log.

export const SITE = "https://aroha.win";

export const LIMITS = {
  text: 1000, // characters, as the page counts them
  contact: 100,
  body: 16_384, // bytes of a request
  day: 200, // messages from everybody together
  total: 5000,
};

/**
 * `allow()` says whether this sender may send now, `box` is a `Box` or a stub of one. Without a `token` nobody can read.
 */
export async function answer(request, { allow, box, token }) {
  const { pathname } = new URL(request.url);
  if (request.method === "GET" || request.method === "DELETE") {
    if (!(await isOwner(request, token))) return reply(404);
    if (request.method === "GET") return pathname === "/" ? reply(200, await box.list()) : reply(404);
    return reply((await box.remove(decodeURIComponent(pathname.slice(1)))) ? 200 : 404);
  }

  if (pathname !== "/" || request.headers.get("Origin") !== SITE) return reply(404);
  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: { ...CORS, "Access-Control-Allow-Methods": "POST", "Access-Control-Allow-Headers": "Content-Type", "Access-Control-Max-Age": "86400" } });
  }
  if (request.method !== "POST") return reply(405);
  if (!(await allow())) return reply(429);
  const size = Number(request.headers.get("Content-Length"));
  if (!(size > 0)) return reply(411);
  if (size > LIMITS.body) return reply(413);

  let sent;
  try {
    sent = await request.json();
  } catch {
    return reply(400);
  }
  const text = clean(sent?.text), contact = clean(sent?.contact ?? "");
  if (!text || contact === null) return reply(400);
  if (text.length > LIMITS.text || contact.length > LIMITS.contact) return reply(413);
  // People don't see this field. Whoever fills it in is told that all went well.
  if (sent.website) return reply(200);
  return reply((await box.add({ text, contact })) ? 200 : 503);
}

const CORS = { "Access-Control-Allow-Origin": SITE, Vary: "Origin" };

function reply(status, body = { ok: status === 200 }) {
  return Response.json(body, { status, headers: { ...CORS, "Cache-Control": "no-store" } });
}

/** Without control characters, which could steer the terminal the messages are read in. null: not a text. */
function clean(value) {
  if (typeof value !== "string") return null;
  return value.replace(/\r\n?/g, "\n").replace(/[^\P{C}\n]/gu, "").trim();
}

async function isOwner(request, token) {
  if (!token) return false;
  // Digests, so that the time the comparison takes says nothing about the token.
  const [given, own] = await Promise.all([request.headers.get("Authorization") ?? "", `Bearer ${token}`].map(digest));
  return given === own;
}

async function digest(text) {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text))).join();
}

/** Keeps the messages in `kv`, the synchronous storage of a Durable Object. */
export class Box {
  constructor(kv, now = Date.now) {
    this.kv = kv;
    this.now = now;
  }

  /** false: enough for today, or altogether. */
  add({ text, contact }) {
    const at = new Date(this.now()).toISOString(), day = at.slice(0, 10);
    const before = this.kv.get("count") ?? { day, today: 0, total: 0 };
    const today = before.day === day ? before.today : 0;
    if (today >= LIMITS.day || before.total >= LIMITS.total) return false;
    this.kv.put(`wish:${at}-${crypto.randomUUID().slice(0, 8)}`, { text, contact });
    this.kv.put("count", { day, today: today + 1, total: before.total + 1 });
    return true;
  }

  /** The newest first. */
  list() {
    return [...this.kv.list({ prefix: "wish:", reverse: true })].map(([key, wish]) => ({ id: key.slice(5), ...wish }));
  }

  remove(id) {
    if (!this.kv.delete(`wish:${id}`)) return false;
    const count = this.kv.get("count");
    this.kv.put("count", { ...count, total: count.total - 1 });
    return true;
  }
}
