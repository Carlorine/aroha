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
/** Works that a site must share with Bangumi before its scores can be converted. */
const enough = 300;

const mean = (list) => list.reduce((sum, x) => sum + x, 0) / list.length;
const round = (x) => Math.round(x * 100) / 100;
const outOfTen = (key, value) => (value / sources[key].max) * 10;
/** [score, votes] of a work on a site, when enough people voted. */
const counted = (work, key) => (work.scores[key]?.[1] >= sources[key].least ? work.scores[key] : null);

// MARK: Which entries are the same work

/** Bangumi subject → its id on the other sites, only where nothing speaks against it. `agreed`: AniList ids that both
 *  lists name. `siblings`: when the other entries of the same series began. `rivals`: other entries with the same id. */
export function links(bangumiData, extLinker) {
  const found = { anilist: new Map(), mal: new Map(), imdb: new Map() }, agreed = new Set();
  const doubtful = { anilist: new Set(), mal: new Set(), imdb: new Set() };
  const series = new Map(), seriesOf = new Map(), seasons = new Map(), known = new Map();
  const add = (site, subject, id) => {
    if (!subject || !id) return;
    // The two lists disagree.
    if (found[site].has(subject) && found[site].get(subject) !== id) doubtful[site].add(subject);
    else found[site].set(subject, id);
  };
  for (const { sites, begin, type } of bangumiData.items) {
    const id = (site) => Number(sites.find((s) => s.site === site)?.id) || null;
    if (begin) known.set(id("bangumi"), { date: begin.slice(0, 10), type });
    add("anilist", id("bangumi"), id("aniList"));
    add("mal", id("bangumi"), id("mal"));
  }
  for (const row of extLinker) {
    const subject = Number(row.bgm_id), other = Number(row.anilist_id) || null;
    if (other && found.anilist.get(subject) === other) agreed.add(subject);
    add("anilist", subject, other);
    add("mal", subject, Number(row.mal_id) || null);
    add("imdb", subject, /^tt\d+$/.test(row.imdb_id) ? row.imdb_id : null);
    if (row.date && !known.has(subject)) known.set(subject, { date: row.date, type: row.tmdb_id?.startsWith("movie/") ? "movie" : "" });
    const show = /^tv\/\d+(?!\d)/.exec(row.tmdb_id ?? "")?.[0];
    if (!show) continue;
    seriesOf.set(subject, show);
    series.set(show, [...(series.get(show) ?? []), { subject, date: row.date }]);
    // Specials (season 0) don't make a second season.
    if (!row.tmdb_id.includes("/season/0")) seasons.set(show, (seasons.get(show) ?? 0) + 1);
  }
  const owners = {};
  for (const [site, ids] of Object.entries(found)) {
    const by = owners[site] = new Map();
    for (const [subject, id] of ids) by.set(id, [...(by.get(id) ?? []), subject]);
    for (const [subject, id] of ids) {
      // IMDb rates a whole series.
      if (doubtful[site].has(subject) || (site === "imdb" && (by.get(id).length > 1 || seasons.get(seriesOf.get(subject)) > 1))) ids.delete(subject);
    }
  }
  const siblings = (subject) => (series.get(seriesOf.get(subject)) ?? []).filter((s) => s.subject !== subject && s.date).map((s) => s.date);
  const rivals = (site, subject) => owners[site].get(found[site].get(subject)).filter((s) => s !== subject).map((s) => known.get(s));
  return { ...found, agreed, siblings, rivals };
}

const isFilm = (type) => /^(剧场版|movie|tvmovie)$/i.test(type ?? "");
const isShow = (type) => /^(tv|tv_short|tvseries|tvminiseries)$/i.test(type ?? "");

/** Could `entry` of another site be this work? `entry`: type, and either date (2026-10-04, or without a day) or years.
 *  `siblings`, only when the ids themselves prove it: then the dates may be a year apart (a first run that was cut
 *  short), unless another entry of the series is closer. */
export function fits(work, entry, siblings = null) {
  if (isFilm(work.type) ? isShow(entry.type) : isShow(work.type) && isFilm(entry.type)) return false;
  const year = Number(work.date.slice(0, 4));
  if (entry.years) {
    const [from, to] = entry.years;
    // Still going, or went on for years: more than this one season.
    return Math.abs(from - year) <= 1 && (isFilm(entry.type) || !to || to <= year + 1);
  }
  const [y, m, d] = (entry.date ?? "").split("-").map(Number);
  if (!y || !m) return y === year;
  const days = (date) => {
    const [year, month, day] = date.split("-").map(Number);
    return Math.abs(Date.UTC(y, m - 1, d || 15) - Date.UTC(year, (month || 1) - 1, day || 15)) / 86400000;
  };
  const off = days(work.date);
  // Films open at festivals and in other countries first.
  return off <= (isShow(work.type) ? 75 : 200) || (siblings !== null && off <= 370 && !siblings.some((date) => days(date) <= off));
}

/** The scores of a site for these works, by id and checked. `found`: id → entry there. `malOf`: what AniList says the
 *  MAL entry of a work is. */
export function match(works, site, ids, found, malOf) {
  const scores = new Map();
  for (const work of works) {
    const id = ids[site].get(work.id), entry = found.get(id), mal = ids.mal.get(work.id), other = malOf?.get(work.id);
    // One of the two ids is wrong, and nothing says which.
    if (!entry?.score || !entry.votes || (mal && other && mal !== other)) continue;
    const rivals = ids.rivals(site, work.id);
    const proven = !rivals.length && (site === "anilist" ? ids.agreed.has(work.id) || (mal && mal === other) : site === "mal" && id === other);
    if (!fits(work, entry, proven ? ids.siblings(work.id) : null)) continue;
    // Several entries with one id: it belongs to the only one that fits. An entry without a date fits nothing.
    if (rivals.some((rival) => rival && fits(rival, entry))) continue;
    scores.set(work.id, [entry.score, entry.votes]);
  }
  return scores;
}

// MARK: Scores

/** The value at a place (0 … 1) of a sorted list, and the place of a value: the middle of its equals. */
function valueAt(list, place) {
  const at = place * (list.length - 1), low = Math.floor(at);
  return list[low] + (list[Math.min(low + 1, list.length - 1)] - list[low]) * (at - low);
}
function placeOf(list, value) {
  let below = 0, equal = 0;
  for (const x of list) if (x < value) below++; else if (x === value) equal++;
  // Between two values that occur, or beyond them.
  return Math.min(Math.max((below + (equal - 1) / 2) / (list.length - 1), 0), 1);
}

/** What scores are compared by: for each site the scores of the works that it shares with Bangumi, out of 10, and
 *  Bangumi's scores of the same works. `lists`: name → works, as many seasons as there are. */
export function reference(lists) {
  const works = [...new Map(Object.values(lists).flat().map((w) => [w.id, w])).values()], sites = {};
  for (const key of Object.keys(sources)) {
    const both = works.filter((w) => counted(w, base) && counted(w, key));
    if (both.length < enough) continue;
    const sorted = (of) => both.map(of).sort((a, b) => a - b), votes = sorted((w) => w.scores[key][1]);
    sites[key] = { here: sorted((w) => w.scores[base][0]), there: sorted((w) => outOfTen(key, w.scores[key][0])), firm: votes[Math.floor(votes.length / 2)] };
  }
  return sites;
}

/** A score on the scale in the middle of all sites: what they give on average to a work that is as high up as this one
 *  is on its own site. */
function common(key, value, sites) {
  const own = valueAt(sites[key].here, placeOf(sites[key].there, value));
  return mean(Object.values(sites).map(({ here, there }) => valueAt(there, placeOf(here, own))));
}

/** `common`: each score on the common scale. `total`: their mean, with two sites or more, never outside of the
 *  original scores; `limited` by how much it would have been. `apart`: from the lowest to the highest, of the sites
 *  where at least as many people voted as usual. */
export function compare(work, sites) {
  const found = {}, firm = [], originals = [];
  for (const key of Object.keys(sites)) {
    const score = counted(work, key);
    if (!score) continue;
    const value = outOfTen(key, score[0]);
    originals.push(value);
    found[key] = round(common(key, value, sites));
    if (score[1] >= sites[key].firm) firm.push(found[key]);
  }
  if (originals.length < 2) return { common: found };
  const middle = mean(Object.values(found)), total = Math.min(Math.max(middle, Math.min(...originals)), Math.max(...originals));
  return { common: found, total: round(total), ...(firm.length > 1 && { apart: round(Math.max(...firm) - Math.min(...firm)) }),
    ...(Math.abs(middle - total) > 0.005 && { limited: round(Math.abs(middle - total)) }) };
}

/** Does the combined score, as it is shown, lie among the scores it is made of? */
export function isAmong(work) {
  if (work.total === undefined) return true;
  const originals = Object.keys(work.common).map((key) => outOfTen(key, work.scores[key][0])), shown = Number(work.total.toFixed(1));
  return shown >= Math.min(...originals) - 1e-9 && shown <= Math.max(...originals) + 1e-9;
}
