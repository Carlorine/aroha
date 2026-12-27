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
import { compare, fits, isAmong, links, match, reference } from "../Tools/rating-score.mjs";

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
assert.equal(idsOf(285666)[2], null, "two parts, one series on IMDb");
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

// The dates of 星际牛仔: Bangumi has the full run, AniList the one that was cut short.
const bebop = [{ type: "TV", date: "1998-10-23" }, { type: "TV", date: "1998-4-3" }];
assert.equal(fits(...bebop), false);
assert.equal(fits(...bebop, []), true, "the ids prove it");
assert.equal(fits(...bebop, ["1998-04"]), false, "another entry of the series is closer");
assert.equal(fits({ type: "TV", date: "1999-03-07" }, { type: "MOVIE", date: "1999-3-6" }, []), false, "数码宝贝大冒险: both lists name the film");
const proof = links({ items: [item(253, 1, 1), item(2, 5, 6)] }, [row(253, "1", "1", "", "tv/30991/season/1"), row(9, "", "", "", "tv/30991/season/0/episode/1"), row(2, "5")]);
assert.deepEqual([...proof.agreed], [253]);
assert.equal(proof.siblings(253).length, 0, "an entry without a date says nothing");

// One id for two entries: the one that fits gets the score, if it is the only one.
const dated = (id, date, anilist, tmdb) => ({ ...row(id, "", anilist, "", tmdb), date });
const twice = links({ items: [] }, [
  dated(321, "1993-08", "1096", "movie/14572"), dated(8696, "1988-04", "1096", "tv/21738/season/1"), // 机动警察
  dated(1704, "1999-10", "136", "tv/45952/season/1"), dated(559902, "", "136", "tv/45952/season/1"), // 猎人, and an empty entry
  dated(10, "2026-10", "50", "tv/1/season/1"), dated(11, "2027-01", "50", "tv/1/season/2"), // two parts, close to each other
]);
const there = new Map([[1096, { score: 80, votes: 900, type: "MOVIE", date: "1993-8-7" }], [136, { score: 84, votes: 900, type: "TV", date: "1999-10-16" }],
  [50, { score: 70, votes: 900, type: "TV", date: "2026-10-3" }]]);
const both = [[321, "1993-08-07", "剧场版"], [8696, "1988-04-25", "OVA"], [1704, "1999-10-16", "TV"], [10, "2026-10-03", "TV"], [11, "2027-01-09", "TV"]]
  .map(([id, date, type]) => ({ id, date, type }));
assert.deepEqual([...match(both, "anilist", twice, there).keys()], [321, 1704]);

// AniList gives everything one point more and half the distance: 5 → 65, 9 → 85.
const works = Array.from({ length: 401 }, (_, n) => ({ id: n, scores: { bangumi: [5 + n / 100, 1000], anilist: [65 + n / 20, 1000] } }));
const ref = reference({ a: works.slice(0, 200), b: works.slice(150) });
assert.deepEqual(Object.keys(ref), ["bangumi", "anilist"], "MAL and IMDb have nothing to be compared by");
assert.deepEqual(reference({ a: works.slice(0, 299) }), {}, "too few works to know how a site rates");
const by = (scores) => compare({ scores }, ref);
const same = by({ bangumi: [9, 1000], anilist: [85, 1000] });
assert.deepEqual([same.common.bangumi, same.common.anilist, same.total, same.apart], [8.75, 8.75, 8.75, 0], "the top of one site is the top of the other");
assert.equal(by({ bangumi: [9, 5000] }).total, undefined, "one site makes no combined score");
assert.equal(by({ bangumi: [9, 5000], anilist: [85, 1] }).total, undefined, "too few votes");
assert.equal(by({ bangumi: [9, 5000], mal: [9, 5000] }).total, undefined, "a site that can't be compared yet is left out");
assert(by({ bangumi: [5, 5000], anilist: [85, 5000] }).apart > 2.9);
assert.equal(by({ bangumi: [5, 99], anilist: [85, 5000] }).apart, undefined, "one site makes no disagreement");
// Never outside of the scores it is made of, whatever they are.
for (let a = 1; a <= 10; a += 0.7) for (let b = 10; b <= 100; b += 7) {
  const scores = { bangumi: [Math.round(a * 10) / 10, 1000], anilist: [b, 1000] };
  assert(isAmong({ scores, ...by(scores) }), JSON.stringify([scores, by(scores)]));
}
assert.equal(isAmong({ scores: { bangumi: [9.1, 1], imdb: [8.9, 1] }, common: { bangumi: 9, imdb: 9.6 }, total: 9.3 }), false);
// MAL gives two decimals: a score at the very edge is still inside.
const edge = { scores: { anilist: [69, 1848], mal: [6.61, 5691] }, common: { anilist: 6.4, mal: 6.5 } };
assert.equal(isAmong({ ...edge, total: 6.61 }), true);
assert.equal(isAmong({ ...edge, total: 6.6 }), false);
// A site that agrees with the others moves nothing.
const three = works.map((w) => ({ ...w, scores: { ...w.scores, imdb: [w.scores.bangumi[0] * 0.8 + 2, 1000] } })), all = reference({ a: three });
const shift = three.map((w) => compare(w, all).total - compare({ scores: { bangumi: w.scores.bangumi, anilist: w.scores.anilist } }, all).total);
assert(Math.abs(shift.reduce((a, b) => a + b) / shift.length) < 0.05);
const thin = compare({ scores: { bangumi: [5, 5000], anilist: [85, 5000], imdb: [10, 199] } }, all), without = compare({ scores: { bangumi: [5, 5000], anilist: [85, 5000] } }, all);
assert.deepEqual(thin, without, "a score with too few votes counts nowhere");

// Runs before the script. CASE says which sites are down and what is online.
const address = "https://aroha.invalid/data/ratings";
const hook = `
import { gzipSync } from "node:zlib";
const { down = [], online, few, stop } = JSON.parse(process.env.CASE);
globalThis.setTimeout = (done) => setImmediate(done);
const year = new Date(Date.now() + 10 * 86400000).getUTCFullYear();
const seen = [];
let listed = "", lists = 0;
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
  // Every list has works of its own: 1, 2 … of all time, 10001 … of the season that starts around January.
  const works = Array.from({ length: few ?? 200 }, (_, n) => n + 1), every = [0, 1, 2, 3, 4].flatMap((list) => works.map((n) => list * 10000 + n));
  if (host === "unpkg.com") return Response.json({ items: [] });
  if (host === "raw.githubusercontent.com") return Response.json(every.map((n) => ({ bgm_id: String(n), mal_id: n + "1", anilist_id: n + "2", imdb_id: "tt" + n, tmdb_id: "" })));
  if (host === "api.bgm.tv") {
    const offset = Number(new URL(url).searchParams.get("offset")), from = body.filter.air_date?.[0].slice(2);
    if (offset === 0 && ++lists === stop) { process.kill(process.pid, "SIGKILL"); await new Promise(() => {}); }
    const date = listed = from ?? year + "-01-01", base = from ? (Math.floor((Number(from.slice(5, 7)) % 12) / 3) + 1) * 10000 : 0;
    return Response.json({ total: works.length, data: works.slice(offset, offset + 20).map((n) => ({ id: base + n, name: "A &amp; B " + n, date, platform: "TV", eps: 12, rating: { rank: n, score: (90 - n % 40) / 10, total: 1000 } })) });
  }
  if (host === "graphql.anilist.co") return Response.json({ data: { Page: { media: body.variables.ids.map((id) =>
    ({ id, idMal: id === 32 ? 999 : id - 1, averageScore: 95 - (Math.floor(id / 10) % 40), format: "TV", stats: { scoreDistribution: [{ amount: 400 }, { amount: 600 }] },
      startDate: { year: id === 42 ? null : Number(listed.slice(0, 4)), month: Number(listed.slice(5, 7)), day: null } })) } } });
  if (url.includes("title.ratings")) return tsv(every.map((n) => ["tt" + n, "8.0", "5000"]));
  if (url.includes("title.basics")) return tsv(every.map((n) => ["tt" + n, "tvSeries", "", "", "0", String(year), "\\\\N", "", ""]));
  return Response.json({ data: [], pagination: { has_next_page: false } });
};`;

const script = fileURLToPath(new URL("../Tools/build-ratings.mjs", import.meta.url));
const root = await mkdtemp(join(tmpdir(), "check-ratings-"));
let count = 0;

/** Without `--from` only today's lists are read, not everything since 2016. */
async function run(options = {}, ...args) {
  const out = join(root, String(count++)), from = args.includes("--from") ? [] : ["--from", "2100"];
  const child = await new Promise((done) => execFile(process.execPath,
    ["--import", `data:text/javascript,${encodeURIComponent(hook)}`, script, out, address, "--older", "0", ...from, ...args],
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
  assert(work(1).total > work(5).total && work(1).total <= 9.4 && work(1).apart >= 0);
  assert(every(first.files).every((l) => l.works.every((w) => isAmong(w) && w.limited === undefined)));
  assert.equal(index.lists.top, 200, "how many have a combined score");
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
    assert.deepEqual(l.works[4].scores.imdb, [8, 5000]);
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

  // What the workflow runs first. When it fails, nothing is deployed.
  const none = await run({}, "--keep"), cutOff = await run({ online: "unreachable" }, "--keep"), copied = await run({ online: old }, "--keep");
  assert.deepEqual([none.code, none.files, none.asked], [0, {}, []], "404: no ratings yet");
  assert.deepEqual([cutOff.code, cutOff.files], [1, {}], "refused connection");
  assert.deepEqual([copied.code, copied.files, copied.asked], [0, old, []], copied.stderr);
  const { "top.json": _, ...partly } = old, holed = await run({ online: partly }, "--keep");
  assert.deepEqual([holed.code, holed.files], [1, {}], "one file is missing: all of them or none");

  // A first run that is cut off: what it has read is there, and the next one only reads the rest, on the same day too.
  const since = ["--from", String(new Date().getUTCFullYear() - 2)], names = (r) => Object.keys(r.files["index.json"].lists).sort();
  const kept = (r) => every(r.files).filter((l) => l.checked.bangumi === "2026-01-02T00:00:00.000Z").length;
  const whole = await run({}, ...since), cut = await run({ stop: 5 }, ...since);
  assert.deepEqual([whole.code, cut.code, names(cut).length], [0, "SIGKILL", 4], whole.stderr);
  assert(names(whole).length >= 10 && names(whole).includes(`${since[1]}-1`), "every season from the first year on, with --older 0");
  const again = await run({ online: aged(cut.files, 3), stop: 2 }, ...since);
  assert.deepEqual([again.code, names(again).length, kept(again)], ["SIGKILL", 5, 4], "cut off again: nothing published is lost");
  const rest = await run({ online: aged(again.files, 3) }, ...since);
  assert.deepEqual([rest.code, names(rest), kept(rest)], [0, names(whole), 5], rest.stderr);
  const quiet = await run({ online: aged(rest.files, 3) }, ...since);
  assert.deepEqual([quiet.code, quiet.asked], [0, []], "complete: nobody is asked before tomorrow");
} finally {
  await rm(root, { recursive: true, force: true });
}
console.log("PASS ratings: joining, common scale, fallback");
