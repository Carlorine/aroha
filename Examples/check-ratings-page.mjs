// The page of the ratings module: what it shows first, without a connection, and in which order. Offline, with a made-up
// `aroha`.
//
//   node Examples/check-ratings-page.mjs
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../modules/ratings.arohaplugin/main.js", import.meta.url), "utf8");
const types = /static let types = \[([^\]]+)\]/s.exec(await readFile(new URL("../Sources/ArohaDesign/PageParts.swift", import.meta.url), "utf8"))[1].match(/\w+/g);

const sites = [{ id: "bangumi", name: "Bangumi", url: "https://bgm.tv", max: 10 }, { id: "anilist", name: "AniList", url: "https://anilist.co", max: 100 },
  { id: "imdb", name: "IMDb", url: "https://www.imdb.com", max: 10 }];
const work = (id, more) => ({ id, title: `作品 ${id}`, date: "2026-10-03", type: "TV", eps: 12, image: `https://lain.bgm.tv/${id}.jpg`,
  scores: { bangumi: [7, 1000], anilist: [80, 12000] }, common: { bangumi: 7.4, anilist: 7.8 }, total: 7.6, apart: 0.4, ...more });
const autumn = [
  work(1), work(2, { total: 8.2 }), work(3, { total: 7.9, apart: 2.1, common: { bangumi: 6.2, anilist: 8.3 }, scores: { bangumi: [5.5, 1000], anilist: [88, 265000] } }),
  work(4, { total: 7.1, apart: undefined, scores: { bangumi: [7.9, 100], anilist: [70, 500] } }),
  work(5, { total: undefined, apart: undefined, scores: { bangumi: [9.9, 60] }, common: { bangumi: 9.4 } }), work(6, { total: 7.0 })];
const files = {
  index: { schema: 1, updated: "2026-12-26T00:00:00.000Z", sources: sites, files: ["top", "2027", "2026", "2025"], lists: { "2027-1": 1, "2026-4": 80, "2026-3": 90, "2025-4": 70, top: 200 } },
  2026: { schema: 1, lists: { "2026-4": { checked: {}, works: autumn }, "2026-3": { checked: {}, works: [work(7, { date: "2025-12-31" }),
    work(8, { total: 8, scores: { bangumi: [7, 1000], anilist: [80, 12000], imdb: [8.8, 104] } })] } } },
  2025: { schema: 1, lists: { "2025-4": { checked: {}, works: [] } } },
  top: { schema: 1, lists: { top: { checked: {}, works: Array.from({ length: 200 }, (_, n) => work(n + 1, { total: 9 - n / 100,
    scores: { bangumi: [7, 1000], anilist: [80, 12000], imdb: [8, 4000] }, common: { bangumi: 7, anilist: 7, imdb: 7 } })) } } },
};

const flat = (list) => [list].flat(Infinity).filter((p) => p && typeof p === "object" && types.includes(p.type));
const parts = (list) => flat(list).flatMap((p) => [p, ...parts(p.children ?? [])]);

/** The module as it starts. `online` false: aroha.win doesn't answer. */
function start({ online = true, cache = {}, settings = {}, width = 1000 } = {}) {
  let open;
  const app = { asked: [], shown: [], opened: [], cache, online, now: [] };
  const page = { width, isOpen: true, show(draw) { app.draw = draw; app.now = flat(draw()); app.shown.push(app.now); }, redraw() { app.now = flat(app.draw()); }, scrollTo() {} };
  const aroha = {
    manifest: { version: "1.0.0" }, log() {}, open: (target) => app.opened.push(target),
    settings: { get: (key) => settings[key], set: (key, value) => { settings[key] = value; } },
    cache: { get: async (key) => structuredClone(app.cache[key]), set: async (key, value) => { app.cache[key] = structuredClone(value); } },
    pages: { add: (_, f) => { open = f; } },
    fetch: async (url) => {
      const name = /([^/]+)\.json$/.exec(url)[1];
      app.asked.push(name);
      if (!app.online) throw new Error("offline");
      return files[name] ? { status: 200, text: JSON.stringify(files[name]), headers: {} } : { status: 404, text: "", headers: {} };
    },
  };
  vm.runInNewContext(source, { aroha, setTimeout, clearTimeout });
  return Object.assign(app, {
    open: (options = {}) => open(page, options),
    words: () => parts(app.now).map((p) => p.text ?? p.title).filter(Boolean),
    ranked: () => parts(app.now).filter((p) => p.onTap && p.label?.startsWith("第")).map((p) => Number(/作品 (\d+)/.exec(p.label)[1])),
    picker: (n) => parts(app.now).filter((p) => p.type === "picker")[n],
    button: (label) => parts(app.now).find((p) => p.label === label || p.title === label),
  });
}

const first = start();
await first.open();
assert(first.words().includes("2026 年秋季"), "the running season, not the one with a single rated work");
assert.deepEqual(first.ranked(), [2, 3, 1, 4, 6], "by the combined score, without the work that has none");
assert.deepEqual(first.asked, ["index", "2026"], "only what is shown");
assert(first.words().includes("1000 人") && first.words().includes("26 万 人") === false && first.words().includes("27 万 人"), "votes are said to be votes");
assert(!parts(first.now).some((p) => p.type === "scale"), "no line outside of 分歧");
assert(!first.words().includes("IMDb") || first.words().filter((w) => w === "IMDb").length <= 2, "a site without any score has no column");

await first.picker(1).onChange("bangumi");
assert.deepEqual(first.ranked().slice(0, 2), [5, 4], "Bangumi's own order, by its own scores");
await first.picker(1).onChange("apart");
assert.deepEqual(first.ranked().slice(0, 1), [3]);
assert(!first.ranked().includes(5), "one site makes no disagreement");
assert(first.words().includes("换算后差距") && first.words().includes("2.1"));
assert.deepEqual([...parts(first.now).find((p) => p.type === "scale").labels], ["Bangumi", "AniList"]);
assert.deepEqual([...parts(first.now).find((p) => p.type === "scale").hints], ["Bangumi 5.5", "AniList 88"], "each dot says whose it is");
await first.picker(1).onChange("imdb");
assert(first.words().includes("IMDb 还没有足够的评分"));

await first.picker(1).onChange("total");
await first.button("往前").onTap();
assert.deepEqual([first.words().includes("2026 年夏季"), first.ranked()], [true, [8, 7]]);
assert(first.words().some((w) => w.includes("2025 年 12 月 31 日")), "a date in another year says so");
const thin = parts(first.now).find((p) => p.text === "8.8");
assert.deepEqual([thin.dim, thin.label], [true, "评分人数太少，未计入"]);
assert(parts(first.now).some((p) => p.onTap && p.label?.includes("IMDb 8.8，104 人，评分人数太少，未计入")));
await first.picker(0).onChange("year");
assert.deepEqual(first.ranked().slice(0, 2), [2, 8], "both seasons of the year in one list");
assert.equal(new Set(first.ranked()).size, first.ranked().length);
first.button("打开 AniList").onTap();
assert.equal(first.opened[0].url, "https://anilist.co");

// After a restart: what is kept comes first, and nobody is asked while it is young.
const again = start({ cache: first.cache });
await again.open();
assert.deepEqual([again.asked, again.ranked()], [[], [2, 3, 1, 4, 6]]);

// Old data and no connection.
const old = structuredClone(first.cache);
for (const entry of Object.values(old)) entry.at -= 30 * 86400000;
const offline = start({ cache: old, online: false });
await offline.open();
assert.deepEqual(offline.shown.length >= 2 && offline.ranked(), [2, 3, 1, 4, 6]);
assert(offline.words().some((w) => w.includes("暂时连不上 aroha.win")));
assert(!parts(offline.now).some((p) => p.busy), "nothing keeps turning");

// Nothing at all, then a second try.
const empty = start({ online: false });
await empty.open();
assert(empty.words().includes("暂时连不上 aroha.win") && !parts(empty.now).some((p) => p.busy));
empty.online = true;
await empty.button("重试").onTap();
assert.equal(empty.ranked()[0], 2);

// The app refuses more than 3000 parts, also with one more site than today.
const long = start({ settings: { mode: "top", sort: "apart" } });
await long.open();
while (long.button("还有 40 部")) long.button("还有 40 部").onTap();
assert.equal(long.ranked().length, 80);
const total = parts(long.now).reduce((sum, p) => sum + 1 + (p.values?.length ?? 0) + (p.labels?.length ?? 0) + (p.hints?.length ?? 0) + (p.options?.length ?? 0), 0);
assert(total < 2500, `${total} parts`);

const narrow = start({ width: 480 });
await narrow.open();
assert(narrow.words().includes("AniList 70") && narrow.words().includes("500 人"), "score and votes also from the fourth on");
console.log("PASS ratings page");
