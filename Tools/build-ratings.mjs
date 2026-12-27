// Scores of several sites for the ranking module, once a day here instead of from every user.
//
//   node Tools/build-ratings.mjs <folder> [<address of the published folder>] [--older <n>] [--from <year>]
//   node Tools/build-ratings.mjs <folder> <address> --keep   only copies what is published; fails unless that worked or
//                                                            there is nothing yet (404)
//   node Tools/build-ratings.mjs <folder> --score   compares the files in the folder again, after a change of the rule
//
// Writes index.json, one file a year and top.json. Every site stands alone: when one can't be read, its last scores stay
// with their own date. The first run reads every season since 2016. Later the current and the last season are read every
// day, of the others a few a run (`--older`). A run that was cut off is continued by the next one.
// MAL_CLIENT_ID in the environment: MAL's own interface. Without it the public Jikan is asked for the same numbers.
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { createGunzip } from "node:zlib";
import { compare, isAmong, links, match, reference, sources } from "./rating-score.mjs";
import { json, wait } from "./site-data.mjs";

const agent = "asashiki/Aroha (https://github.com/asashiki/aroha)";
const hour = 3600000, day = 24 * hour;
const seasonNames = ["winter", "spring", "summer", "fall"];
const size = { season: 120, top: 200 };

// MARK: Asking

/** One request at a time and site, with a pause after each. A site that fails is left alone for the rest of the run. */
function asker(name, pause) {
  let last = Promise.resolve(), broken = null;
  const once = async (url, options) => {
    if (broken) throw broken;
    for (let attempt = 1; ; attempt++) {
      try {
        const r = await fetch(url, { ...options, redirect: "manual", signal: AbortSignal.timeout(30000),
          headers: { "User-Agent": agent, Accept: "application/json", ...options?.headers } });
        if (r.status === 404) return null;
        // Too fast: once more, as late as the site asks for.
        if (r.status === 429 && attempt < 3) { await wait(1000 * Math.min(Number(r.headers.get("retry-after")) || 60, 120)); continue; }
        // Anything else that isn't an answer is a no. It isn't asked again.
        if (r.status < 500 && !r.ok) throw Object.assign(new Error(`HTTP ${r.status}`), { final: true });
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        return await r.json();
      } catch (e) {
        if (attempt < 3 && !e.final) { await wait(attempt * 3000); continue; }
        broken = new Error(`${name}: ${e.cause?.code ?? e.message}`);
        throw broken;
      } finally {
        await wait(pause);
      }
    }
  };
  return (url, options) => {
    const answer = last.then(() => once(url, options));
    last = answer.catch(() => {});
    return answer;
  };
}

const post = (body) => ({ method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

// MARK: Bangumi, which says what is on the list

const entities = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
const plain = (text) => text.replace(/&(?:#(\d+)|(\w+));/g, (all, code, name) => (code ? String.fromCodePoint(code) : entities[name] ?? all)).trim();
const isoDay = (y, m, d) => new Date(Date.UTC(y, m, d)).toISOString().slice(0, 10);

const askBangumi = asker("Bangumi", 700);
async function subjects(bucket) {
  const works = new Map(), limit = bucket.year ? size.season : size.top;
  // First broadcasts are often a few days early. Bangumi gives no rank to entries with too few votes.
  const { year, season } = bucket, month = (season - 1) * 3;
  const dates = year ? { air_date: [`>=${isoDay(year, month, -9)}`, `<${isoDay(year, month + 3, -9)}`] } : {};
  for (let offset = 0, total = 1; offset < Math.min(total, limit); offset += 20) {
    const page = await askBangumi(`https://api.bgm.tv/v0/search/subjects?limit=20&offset=${offset}`,
      post({ keyword: "", sort: "rank", filter: { type: [2], nsfw: false, rank: [">0"], ...dates } }));
    total = page.total;
    for (const s of page.data ?? []) {
      if (!s.date || !s.rating?.score) continue;
      const image = s.images?.common?.replace(/^http:/, "https:");
      works.set(s.id, { id: s.id, title: plain(s.name_cn || s.name), date: s.date, type: s.platform ?? "", ...(s.eps > 1 && { eps: s.eps }),
        ...(image && { image }), scores: { bangumi: [s.rating.score, s.rating.total] } });
    }
  }
  return [...works.values()];
}

// MARK: The others: (bucket, ids) → Map of id → { score, votes, type, date | years, mal }

const askAniList = asker("AniList", 2200); // 30 requests a minute
async function anilist(_, ids) {
  const found = new Map();
  const query = `query($ids:[Int]){Page(perPage:50){media(id_in:$ids,type:ANIME){
    id idMal averageScore format startDate{year month day} stats{scoreDistribution{amount}}}}}`;
  for (let i = 0; i < ids.length; i += 50) {
    const { data } = await askAniList("https://graphql.anilist.co", post({ query, variables: { ids: ids.slice(i, i + 50) } }));
    for (const m of data.Page.media) {
      const { year, month, day } = m.startDate;
      found.set(m.id, { score: m.averageScore, votes: (m.stats?.scoreDistribution ?? []).reduce((sum, x) => sum + x.amount, 0), type: m.format,
        date: [year, month, day].filter(Boolean).join("-"), mal: m.idMal });
    }
  }
  return found;
}

/** Entries that aren't on a list are asked for one by one, up to this many a season. */
const single = 40;

const askMAL = asker("MAL", 1000);
async function official(bucket, ids) {
  const found = new Map(), key = { headers: { "X-MAL-CLIENT-ID": process.env.MAL_CLIENT_ID } };
  const fields = "fields=mean,num_scoring_users,start_date,media_type", api = "https://api.myanimelist.net/v2/anime";
  const add = (a) => a && found.set(a.id, { score: a.mean, votes: a.num_scoring_users, type: a.media_type, date: a.start_date });
  const list = await askMAL(bucket.year ? `${api}/season/${bucket.year}/${seasonNames[bucket.season - 1]}?limit=500&${fields}`
    : `${api}/ranking?ranking_type=all&limit=500&${fields}`, key);
  for (const { node } of list?.data ?? []) add(node);
  for (const id of ids.filter((id) => !found.has(id)).slice(0, single)) add(await askMAL(`${api}/${id}?${fields}`, key));
  return found;
}

const askJikan = asker("Jikan", 1100); // 60 requests a minute
async function jikan(bucket, ids) {
  const found = new Map(), api = "https://api.jikan.moe/v4";
  const add = (a) => a && found.set(a.mal_id, { score: a.score, votes: a.scored_by, type: a.type, date: a.aired?.from?.slice(0, 10) });
  for (let page = 1, more = true; more && page <= 20; page++) {
    const list = await askJikan(bucket.year ? `${api}/seasons/${bucket.year}/${seasonNames[bucket.season - 1]}?page=${page}` : `${api}/top/anime?page=${page}`);
    list?.data?.forEach(add);
    more = list?.pagination?.has_next_page === true;
  }
  for (const id of ids.filter((id) => !found.has(id)).slice(0, single)) add((await askJikan(`${api}/anime/${id}`))?.data);
  return found;
}

/** IMDb's own daily files. One read covers every year. */
async function table(name, wanted, take) {
  // title.basics is over 200 MB: about six minutes on a slow line.
  const r = await fetch(`https://datasets.imdbws.com/${name}.tsv.gz`, { headers: { "User-Agent": agent }, signal: AbortSignal.timeout(900000) });
  if (!r.ok) throw new Error(`IMDb: HTTP ${r.status}`);
  const packed = Readable.fromWeb(r.body), text = createGunzip();
  packed.on("error", (e) => text.destroy(e));
  for await (const line of createInterface({ input: packed.pipe(text) })) {
    const cells = line.split("\t");
    if (wanted.has(cells[0])) take(cells);
  }
}
async function imdb(ids) {
  const found = new Map(), wanted = new Set(ids), number = (text) => (text === "\\N" ? null : Number(text));
  await table("title.ratings", wanted, ([id, score, votes]) => found.set(id, { score: Number(score), votes: Number(votes) }));
  await table("title.basics", wanted, ([id, type, , , , from, to]) => {
    if (found.has(id)) Object.assign(found.get(id), { type, years: [number(from), number(to)] });
  });
  for (const [id, entry] of found) if (!entry.years?.[0]) found.delete(id);
  return found;
}

// MARK: One season

const now = () => new Date().toISOString();

async function refresh(bucket, old, ids, log) {
  const checked = { ...old?.checked };
  let works;
  try {
    works = await subjects(bucket);
    if (works.length < (old?.works.length ?? 0) * 0.7) throw new Error(`Bangumi: only ${works.length} of ${old.works.length} works`);
    checked.bangumi = now();
  } catch (e) {
    log(bucket, e);
    if (!old) return null;
    works = old.works.map((w) => ({ ...w, scores: { bangumi: w.scores.bangumi } }));
  }
  const before = new Map((old?.works ?? []).map((w) => [w.id, w.scores]));
  const malOf = new Map();
  const readers = { anilist, mal: process.env.MAL_CLIENT_ID ? official : jikan };
  // Independent of each other, but AniList's opinion on MAL's ids comes first.
  for (const [site, read] of Object.entries(readers)) {
    let scores;
    try {
      const found = await read(bucket, works.map((w) => ids[site].get(w.id)).filter(Boolean));
      if (site === "anilist") for (const w of works) malOf.set(w.id, found.get(ids.anilist.get(w.id))?.mal);
      scores = match(works, site, ids, found, malOf);
      const had = works.filter((w) => before.get(w.id)?.[site]).length;
      if (scores.size < had * 0.7) throw new Error(`${sources[site].name}: only ${scores.size} of ${had} scores`);
      checked[site] = now();
    } catch (e) {
      log(bucket, e);
      scores = new Map(works.filter((w) => before.get(w.id)?.[site]).map((w) => [w.id, before.get(w.id)[site]]));
    }
    for (const w of works) if (scores.has(w.id)) w.scores[site] = scores.get(w.id);
  }
  for (const w of works) if (before.get(w.id)?.imdb) w.scores.imdb = before.get(w.id).imdb;
  return { checked, works };
}

// MARK: Run

const args = process.argv.slice(2);
const option = (name, standard) => (args.includes(name) ? Number(args.splice(args.indexOf(name), 2)[1]) : standard);
const flag = (name) => args.includes(name) && args.splice(args.indexOf(name), 1).length > 0;
// Four a day: every season since 1990 is read once in five weeks. The ones since 2016 are there from the start.
const older = option("--older", 4), first = option("--from", 1990), basic = Math.max(first, 2016), scoreOnly = flag("--score"), keepOnly = flag("--keep");
const [folder, published] = args;

async function save(name, content) {
  await mkdir(folder, { recursive: true });
  // Renamed into place, so a run that is cut off never leaves half a file to publish.
  await writeFile(join(folder, `${name}.tmp`), JSON.stringify(content));
  await rename(join(folder, `${name}.tmp`), join(folder, name));
}

const key = ({ year, season }) => (year ? `${year}-${season}` : "top");
const fileOf = (name) => (name === "top" ? "top" : name.split("-")[0]);

/** What there is already: online, or in the folder when no address is given. Online files are copied first, a run that
 *  fails must not take them offline. Only a missing index (404) means that there is nothing yet, anything else that
 *  can't be read ends the run. */
async function load() {
  const local = async (name) => JSON.parse(await readFile(join(folder, `${name}.json`), "utf8").catch(() => "null"));
  const read = published ? (name) => json(`${published}/${name}.json`) : local;
  const kept = new Map(), index = await read("index");
  if (!index) return { kept, updated: null };
  if (index.schema !== 1) throw new Error(`index.json in ${published ?? folder} can't be read`);
  const files = {};
  for (const name of index.files) {
    files[name] = await read(name);
    if (files[name]?.schema !== 1) throw new Error(`${name}.json is missing from ${published ?? folder}`);
    for (const [bucket, content] of Object.entries(files[name].lists)) kept.set(bucket, content);
  }
  if (published) {
    for (const [name, file] of Object.entries(files)) await save(`${name}.json`, file);
    await save("index.json", index);
  }
  return { kept, updated: index.updated };
}

/** `young`: what is there is from today, so only what a run that was cut off didn't get to. Otherwise today's seasons,
 *  what is missing since 2016 and, when nothing is, the ones that weren't read for the longest time. */
function plan(kept, young) {
  const soon = new Date(Date.now() + 10 * day), current = soon.getUTCFullYear() * 4 + Math.floor(soon.getUTCMonth() / 3);
  const at = (n) => ({ year: Math.floor(n / 4), season: (n % 4) + 1 });
  const read = (bucket) => Date.parse(kept.get(key(bucket))?.checked.bangumi ?? 0);
  const past = [];
  for (let n = current - 1; n >= first * 4; n--) past.push(at(n));
  const missing = past.filter((b) => b.year >= basic && !kept.has(key(b)));
  if (young) return [...(kept.has("top") ? [] : [{}]), ...missing];
  const last = at(current - 1), rest = missing.filter((b) => key(b) !== key(last));
  const due = past.slice(1).filter((b) => Date.now() - read(b) > 30 * day).sort((a, b) => read(a) - read(b));
  return [at(current), last, ...(Date.now() - read({}) > 7 * day ? [{}] : []), ...(rest.length ? rest : due.slice(0, older))];
}

/** Compares everything by the same rule and writes the files. */
async function finish(kept, updated, quiet = false) {
  const lists = [...kept.values()], works = lists.flatMap((l) => l.works);
  const ref = reference(Object.fromEntries([...kept].map(([name, l]) => [name, l.works])));
  const limited = [];
  for (const l of lists) {
    l.works = l.works.map(({ common, total, apart, ...w }) => {
      const { limited: by, ...result } = compare(w, ref), done = { ...w, ...result };
      if (!isAmong(done)) throw new Error(`${w.id} ${w.title}: ${done.total} is not among ${JSON.stringify(w.scores)}`);
      if (by) limited.push(by);
      return done;
    }).sort((a, b) => a.id - b.id);
  }
  const files = {};
  for (const [name, content] of kept) (files[fileOf(name)] ??= { schema: 1, lists: {} }).lists[name] = content;
  for (const [name, file] of Object.entries(files)) await save(`${name}.json`, file);
  const used = Object.entries(sources).filter(([s]) => works.some((w) => w.scores[s])).map(([id, { name, url, max }]) => ({ id, name, url, max }));
  // `lists`: how many works have a combined score.
  await save("index.json", { schema: 1, updated, sources: used, files: Object.keys(files).sort().reverse(),
    lists: Object.fromEntries([...kept].map(([name, l]) => [name, l.works.filter((w) => w.total !== undefined).length])),
    credits: "ids: bangumi-data, BangumiExtLinker (CC BY 4.0)" });
  if (quiet) return;
  const total = lists.flatMap((l) => l.works).filter((w) => w.total !== undefined).length;
  console.log(`${kept.size} lists, ${works.length} works, ${total} with a combined score, ${limited.length} of them limited by at most ${Math.max(0, ...limited)};`,
    Object.entries(ref).map(([s, { here }]) => `${s} ${here.length} shared`).join(", "));
}

const { kept, updated } = await load();
const young = published !== undefined && Date.now() - Date.parse(updated) < 20 * hour;
const buckets = scoreOnly || keepOnly ? [] : plan(kept, young);
if (scoreOnly) {
  await finish(kept, updated);
} else if (buckets.length) {
  const [data, ext] = [await json("https://unpkg.com/bangumi-data@0.3/dist/data.json"),
    await json("https://raw.githubusercontent.com/Rhilip/BangumiExtLinker/main/data/anime_map.json")];
  const ids = links(data, ext);
  const failures = new Set();
  const log = (bucket, e) => {
    failures.add(e.message);
    console.log(`::warning::${key(bucket)}: ${e.message}`);
  };

  let ratings = null;
  const rate = (list) => {
    if (!ratings) return;
    const scores = match(list.works, "imdb", ids, ratings);
    for (const w of list.works) if (scores.has(w.id)) w.scores.imdb = scores.get(w.id); else delete w.scores.imdb;
    list.checked.imdb = now();
  };
  try {
    ratings = await imdb([...ids.imdb.values()]);
    const works = [...kept.values()].flatMap((l) => l.works), had = works.filter((w) => w.scores.imdb);
    const left = match(had, "imdb", ids, ratings).size, all = new Set(had.map((w) => w.id)).size;
    if (left < all * 0.7) throw new Error(`IMDb: only ${left} of ${all} scores`);
    for (const list of kept.values()) rate(list);
  } catch (e) {
    ratings = null;
    log({}, e);
  }

  let fresh = 0;
  for (const bucket of buckets) {
    const content = await refresh(bucket, kept.get(key(bucket)), ids, log);
    if (!content?.works.length) continue;
    rate(content);
    kept.set(key(bucket), content);
    console.log(key(bucket), content.works.length, "works,", Object.keys(sources).map((s) => `${s} ${content.works.filter((w) => w.scores[s]).length}`).join(", "));
    if (Date.now() - Date.parse(content.checked.bangumi) >= hour) continue;
    fresh++;
    // At once: a run that is cut off keeps what it has read.
    await finish(kept, now(), true);
  }
  if (!fresh) throw new Error(`nothing new: ${[...failures].join("; ")}`);
  await finish(kept, now());
}
