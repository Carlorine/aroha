// How the ranking joins and compares the scores of several sites. Pure functions; docs/RATINGS.md says the same in words.

/** `max`: top of the site's own scale. `least`: fewer votes than this don't count. */
export const sources = {
  bangumi: { name: "Bangumi", url: "https://bgm.tv", max: 10, least: 50 },
  anilist: { name: "AniList", url: "https://anilist.co", max: 100, least: 100 },
  mal: { name: "MAL", url: "https://myanimelist.net", max: 10, least: 100 },
  imdb: { name: "IMDb", url: "https://www.imdb.com", max: 10, least: 100 },
};
/** The common scale is this site's, because every work is on it. */
const base = "bangumi";
/** Works that both sites must have before one can be converted into the other. */
const enough = 30;

const mean = (list) => list.reduce((sum, x) => sum + x, 0) / list.length;
const spread = (list, middle) => Math.sqrt(mean(list.map((x) => (x - middle) ** 2)));
const round = (x) => Math.round(x * 100) / 100;
/** [score, votes] of a work on a site, when enough people voted. */
const counted = (work, key) => (work.scores[key]?.[1] >= sources[key].least ? work.scores[key] : null);

// MARK: Which entries are the same work

/** Bangumi subject → its id on the other sites, only where nothing speaks against it. */
export function links(bangumiData, extLinker) {
  const found = { anilist: new Map(), mal: new Map(), imdb: new Map() };
  const doubtful = { anilist: new Set(), mal: new Set(), imdb: new Set() };
  const series = new Map(), seriesOf = new Map();
  const add = (site, subject, id) => {
    if (!subject || !id) return;
    // The two lists disagree.
    if (found[site].has(subject) && found[site].get(subject) !== id) doubtful[site].add(subject);
    else found[site].set(subject, id);
  };
  for (const { sites } of bangumiData.items) {
    const id = (site) => Number(sites.find((s) => s.site === site)?.id) || null;
    add("anilist", id("bangumi"), id("aniList"));
    add("mal", id("bangumi"), id("mal"));
  }
  for (const row of extLinker) {
    const subject = Number(row.bgm_id);
    add("anilist", subject, Number(row.anilist_id) || null);
    add("mal", subject, Number(row.mal_id) || null);
    add("imdb", subject, /^tt\d+$/.test(row.imdb_id) ? row.imdb_id : null);
    // Specials (season 0) don't make a second season.
    const show = /^tv\/\d+(?!\/season\/0)(?!\d)/.exec(row.tmdb_id ?? "")?.[0];
    if (show) {
      seriesOf.set(subject, show);
      series.set(show, (series.get(show) ?? 0) + 1);
    }
  }
  for (const [site, ids] of Object.entries(found)) {
    const owners = new Map();
    for (const id of ids.values()) owners.set(id, (owners.get(id) ?? 0) + 1);
    for (const [subject, id] of ids) {
      // One entry there for several here: its score belongs to none of them alone. IMDb rates a whole series.
      if (doubtful[site].has(subject) || owners.get(id) > 1 || (site === "imdb" && series.get(seriesOf.get(subject)) > 1)) ids.delete(subject);
    }
  }
  return found;
}

const isFilm = (type) => /^(剧场版|movie|tvmovie)$/i.test(type ?? "");
const isShow = (type) => /^(tv|tv_short|tvseries|tvminiseries)$/i.test(type ?? "");

/** Could `entry` of another site be this work? `entry`: type, and either date (2026-10-04, or without a day) or years. */
export function fits(work, entry) {
  if (isFilm(work.type) ? isShow(entry.type) : isShow(work.type) && isFilm(entry.type)) return false;
  const year = Number(work.date.slice(0, 4));
  if (entry.years) {
    const [from, to] = entry.years;
    // Still going, or went on for years: more than this one season.
    return Math.abs(from - year) <= 1 && (isFilm(entry.type) || !to || to <= year + 1);
  }
  const [y, m, d] = (entry.date ?? "").split("-").map(Number);
  if (!y || !m) return y === year;
  const days = Math.abs(Date.UTC(y, m - 1, d || 15) - Date.parse(work.date)) / 86400000;
  // Films open at festivals and in other countries first.
  return days <= (isShow(work.type) ? 75 : 200);
}

// MARK: Scores

/** What is needed to convert: how each site rates the works it shares with Bangumi. */
export function reference(works) {
  const found = {};
  const own = works.map((w) => counted(w, base)?.[0]).filter((x) => x !== undefined);
  if (own.length < enough) return found;
  const center = mean(own);
  for (const key of Object.keys(sources)) {
    const both = works.filter((w) => counted(w, base) && counted(w, key));
    if (both.length < enough) continue;
    const here = both.map((w) => w.scores[base][0]), there = both.map((w) => w.scores[key][0]);
    const a = mean(here), b = mean(there), width = spread(there, b);
    if (!(width > 0)) continue;
    const votes = both.map((w) => w.scores[key][1]).sort((x, y) => x - y);
    found[key] = { scale: key === base ? 1 : spread(here, a) / width, from: b, to: a, center, weight: votes[Math.floor(votes.length / 4)] };
  }
  return found;
}

/** `common`: each score on Bangumi's scale, few votes pulled towards the average. `total`: their mean, and `apart` the
 *  distance between the highest and the lowest, both only with two sites or more. */
export function compare(work, ref) {
  const common = {};
  for (const key of Object.keys(sources)) {
    const score = counted(work, key), r = ref[key];
    if (!score || !r) continue;
    const [value, votes] = score, converted = r.to + (value - r.from) * r.scale;
    common[key] = round((votes * converted + r.weight * r.center) / (votes + r.weight));
  }
  const all = Object.values(common);
  return all.length < 2 ? { common } : { common, total: round(mean(all)), apart: round(Math.max(...all) - Math.min(...all)) };
}
