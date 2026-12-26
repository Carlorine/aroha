// The ratings: which entries are joined, how scores are compared, and what Tools/build-ratings.mjs publishes when a site
// fails. Offline: the real script runs in a child whose fetch is replaced.
//
//   node Examples/check-ratings.mjs
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, readFile, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { compare, fits, links, reference } from "../Tools/rating-score.mjs";

const row = (bgm_id, mal_id = "", anilist_id = "", imdb_id = "", tmdb_id = "") => ({ bgm_id: String(bgm_id), mal_id, anilist_id, imdb_id, tmdb_id });
const item = (bangumi, mal, aniList) => ({ sites: Object.entries({ bangumi, mal, aniList }).filter(([, id]) => id).map(([site, id]) => ({ site, id: String(id) })) });

// Real rows of BangumiExtLinker, December 2026.
const awkward = links({ items: [item(55770, 16498, 16498), item(415, 1, 7), item(900, 90, 91)] }, [
  row(55770, "16498", "16498", "tt2560140", "tv/1429/season/1"), // 进击的巨人
  row(118335, "25777", "20958", "tt2560140", "tv/1429/season/2"), // 第二季
  row(285666, "40028", "110277", "tt10783086", "tv/1429/season/4"), // 最终季
  row(331752, "40028", "110277", "tt14342824", "tv/1429/season/4/episode/17"), // 最终季 Part.2, with the ids of the first part
  row(554779, "61578", "191656", "tt43650242", "tv/283938/season/1"), // 学生会也有洞！
  row(3375, "7311", "7311", "tt1572781", "movie/43922"), // 凉宫春日的消失
  row(10380, "9253", "9253", "tt1910272", "tv/42509/season/1"), // 命运石之门
  row(115660, "27957", "20907", "tt9336256", "tv/42509/season/0/episode/2"), // its special
  row(415, "1", "8"),
]);
const idsOf = (subject) => ["mal", "anilist", "imdb"].map((site) => awkward[site].get(subject) ?? null);
assert.deepEqual(idsOf(55770), [16498, 16498, null], "IMDb rates the whole series, not its first season");
assert.deepEqual(idsOf(118335), [25777, 20958, null]);
assert.deepEqual(idsOf(285666), [null, null, null], "an id that two parts share belongs to neither");
assert.deepEqual(idsOf(331752), [null, null, null]);
assert.deepEqual(idsOf(554779), [61578, 191656, "tt43650242"]);
assert.deepEqual(idsOf(3375), [7311, 7311, "tt1572781"]);
assert.deepEqual(idsOf(10380), [9253, 9253, "tt1910272"], "a special doesn't make a second season");
assert.deepEqual(idsOf(415), [1, null, null], "the lists disagree on AniList");
assert.deepEqual(idsOf(900), [90, 91, null]);

const show = { type: "TV", date: "2026-10-03" }, film = { type: "剧场版", date: "2026-10-16" };
for (const [work, entry, expected] of [
  [show, { type: "TV", date: "2026-10-4" }, true],
  [show, { type: "TV", date: "2026-10" }, true],
  [show, { type: "TV", date: "2025-10-04" }, false], // the season before
  [show, { type: "TV", date: "2027-1-5" }, false], // the second part
  [show, { type: "TV", date: "2026" }, true],
  [show, { type: "Movie", date: "2026-10-03" }, false],
  [film, { type: "TV", date: "2026-10-16" }, false],
  [film, { type: "MOVIE", date: "2026-6-1" }, true], // a festival
  [{ type: "WEB", date: "2026-10-03" }, { type: "ONA", date: "2026-10-03" }, true],
  [show, { type: "tvSeries", years: [2026, null] }, true],
  [show, { type: "tvSeries", years: [2019, 2026] }, false],
  [{ type: "TV", date: "2019-04-01" }, { type: "tvSeries", years: [2019, 2024] }, false], // went on for years
  [film, { type: "movie", years: [2026, null] }, true],
]) assert.equal(fits(work, entry), expected, JSON.stringify([work, entry]));

// AniList gives everything one point more and half the distance: 5 → 65, 9 → 85.
const works = Array.from({ length: 41 }, (_, n) => ({ scores: { bangumi: [5 + n / 10, 1000], anilist: [65 + n / 2, 1000] } }));
const ref = reference(works);
assert.deepEqual(Object.keys(ref), ["bangumi", "anilist"], "MAL and IMDb have nothing to be converted by");
const same = compare(works[40], ref);
assert.equal(same.common.bangumi, same.common.anilist, "the top of one site is the top of the other");
assert.equal(same.apart, 0);
assert(same.total > 7.9 && same.total < 8.1, "as many votes as usual: half way to the average of 7");
const by = (bangumi, anilist, more) => compare({ scores: { bangumi, ...(anilist && { anilist }), ...more } }, ref);
assert(by([9, 100], [85, 100]).total < by([8, 50000], [80, 50000]).total, "a few enthusiasts don't lead");
assert.equal(by([9, 5000]).total, undefined, "one site makes no combined score");
assert.equal(by([9, 5000], [85, 99]).total, undefined, "too few votes");
assert.deepEqual(by([9, 5000], [85, 99]).common, by([9, 5000]).common, "and they aren't shown on the scale either");
assert.equal(by([9, 5000], null, { mal: [9, 5000] }).total, undefined, "a site that can't be converted is left out");
assert(by([5, 50000], [85, 50000]).apart > 3.5);
assert.deepEqual(reference(works.slice(0, 29)), {});

// Runs before the script. CASE says which sites are down and what is online.
const address = "https://aroha.invalid/data/ratings";
const hook = `
import { gzipSync } from "node:zlib";
const { down = [], online, few, partial } = JSON.parse(process.env.CASE);
globalThis.setTimeout = (done) => setImmediate(done);
const year = new Date(Date.now() + 10 * 86400000).getUTCFullYear();
const seen = [];
let listed = "";
process.on("exit", () => console.log("asked " + JSON.stringify(seen)));
const tsv = (lines) => new Response(gzipSync(lines.map((l) => l.join("\\t")).join("\\n")));
globalThis.fetch = async (url, options = {}) => {
  const host = new URL(url).host, body = options.body && JSON.parse(options.body);
  if (url.startsWith(${JSON.stringify(address)})) {
    if (online === "unreachable") throw new Error("unreachable");
    const file = online?.[url.slice(${address.length + 1})];
    return file ? Response.json(file) : new Response("", { status: 404 });
  }
  seen.push([host, options.headers?.["User-Agent"] ?? ""]);
  if (down.includes(host)) return new Response("", { status: host === "api.jikan.moe" ? 403 : 502 });
  const works = Array.from({ length: few ?? 40 }, (_, n) => n + 1);
  if (host === "unpkg.com") return Response.json({ items: [] });
  if (host === "raw.githubusercontent.com") return Response.json(works.map((n) => ({ bgm_id: String(n), mal_id: String(n + 100), anilist_id: String(n + 200), imdb_id: "tt" + n, tmdb_id: "" })));
  if (host === "api.bgm.tv") {
    const offset = Number(new URL(url).searchParams.get("offset")), date = listed = (body.filter.air_date?.[0] ?? ">=" + year + "-01-01").slice(2);
    return Response.json({ total: works.length, data: works.slice(offset, offset + 20).map((n) => ({ id: n, name: "A &amp; B " + n, date, platform: "TV", eps: 12, rating: { rank: n, score: 9 - n / 10, total: 1000 } })) });
  }
  if (host === "graphql.anilist.co") return Response.json({ data: { Page: { media: body.variables.ids.filter((id) => !partial || id < 206).map((id) =>
    ({ id, idMal: id === 203 ? 999 : id - 100, averageScore: 95 - (id - 200), format: "TV", stats: { scoreDistribution: [{ amount: 400 }, { amount: 600 }] },
      startDate: { year: id === 204 ? null : Number(listed.slice(0, 4)), month: Number(listed.slice(5, 7)), day: null } })) } } });
  if (url.includes("title.ratings")) return tsv(works.map((n) => ["tt" + n, "8.0", "5000"]));
  if (url.includes("title.basics")) return tsv(works.map((n) => ["tt" + n, "tvSeries", "", "", "0", String(year), "\\\\N", "", ""]));
  return Response.json({ data: [], pagination: { has_next_page: false } });
};`;

const script = fileURLToPath(new URL("../Tools/build-ratings.mjs", import.meta.url));
const root = await mkdtemp(join(tmpdir(), "check-ratings-"));
let count = 0;

async function run(options = {}, ...args) {
  const out = join(root, String(count++));
  const child = await new Promise((done) => execFile(process.execPath,
    ["--import", `data:text/javascript,${encodeURIComponent(hook)}`, script, out, address, "--older", "0", ...args],
    { env: { ...process.env, MAL_CLIENT_ID: "", CASE: JSON.stringify(options) }, timeout: 20000, maxBuffer: 1 << 24 },
    (error, stdout, stderr) => done({ code: error ? error.code ?? error.signal : 0, stdout, stderr })));
  const files = {};
  for (const name of await readdir(out).catch(() => [])) files[name] = JSON.parse(await readFile(join(out, name), "utf8"));
  return { ...child, files, asked: JSON.parse(/^asked (.*)$/m.exec(child.stdout)?.[1] ?? "[]") };
}
const aged = (files, hours) => {
  const copy = structuredClone(files);
  copy["index.json"].updated = new Date(Date.now() - hours * 3600000).toISOString();
  for (const [name, file] of Object.entries(copy)) {
    if (name !== "index.json") for (const list of Object.values(file.lists)) for (const site of Object.keys(list.checked)) list.checked[site] = "2026-01-02T00:00:00.000Z";
  }
  return copy;
};
const every = (files) => Object.entries(files).filter(([name]) => name !== "index.json").flatMap(([, f]) => Object.values(f.lists));

try {
  // Jikan's empty answers stand for a site that has none of these works.
  const first = await run();
  assert.equal(first.code, 0, first.stderr);
  const index = first.files["index.json"];
  assert.deepEqual(index.sources.map((s) => s.id), ["bangumi", "anilist", "imdb"]);
  assert(index.files.includes("top") && Object.keys(first.files).length === index.files.length + 1);
  const list = first.files["top.json"].lists.top, work = (id, l = list) => l.works.find((w) => w.id === id);
  assert.equal(work(1).title, "A & B 1");
  assert.deepEqual(work(1).scores, { bangumi: [8.9, 1000], anilist: [94, 1000], imdb: [8, 5000] });
  assert(work(1).total > work(5).total && work(1).apart >= 0);
  assert.equal(work(3).scores.anilist, undefined, "AniList names another MAL entry than the lists");
  assert.equal(work(4).scores.anilist, undefined, "without a date nothing says that it is this season");
  assert(first.asked.every(([, agent]) => agent.startsWith("asashiki/Aroha")));

  const fresh = await run({ online: aged(first.files, 19) });
  assert.deepEqual([fresh.code, fresh.asked], [0, []], "younger than 20 hours: nobody is asked");
  assert.deepEqual(fresh.files["top.json"], aged(first.files, 19)["top.json"]);

  const old = aged(first.files, 30);
  // One site down: its scores and its date stay, the others are new.
  const noImdb = await run({ online: old, down: ["datasets.imdbws.com"] });
  assert.equal(noImdb.code, 0, noImdb.stderr);
  for (const l of every(noImdb.files)) {
    if (l.checked.bangumi.startsWith("2026-01-02")) continue;
    assert.equal(l.checked.imdb, "2026-01-02T00:00:00.000Z");
    assert.deepEqual(work(5, l).scores.imdb, [8, 5000]);
  }
  assert.match(noImdb.stdout, /::warning::.*IMDb/);

  const noBangumi = await run({ online: old, down: ["api.bgm.tv"] });
  assert.equal(noBangumi.code, 1, "the list itself can't be read");
  assert.deepEqual(noBangumi.files, old, "what was online stays as it was");

  const shrunk = await run({ online: old, few: 12 });
  assert.equal(shrunk.code, 1, "a list that lost most of its works isn't believed");
  assert.deepEqual(shrunk.files, old);

  const refused = await run({ online: old, down: ["api.jikan.moe"] });
  assert.equal(refused.code, 0, refused.stderr);
  assert.equal(refused.asked.filter(([host]) => host === "api.jikan.moe").length, 1, "a refusal is not asked again");

  const blind = await run({ online: "unreachable" });
  assert.deepEqual([blind.code, blind.files], [1, {}], "without the published files nothing may replace them");
} finally {
  await rm(root, { recursive: true, force: true });
}
console.log("PASS ratings: joining, common scale, fallback");
