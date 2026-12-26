// 自动追番：安装、启停和播放由 Aroha 负责，这里是选字幕组的规则、数据和页面。
// 集号只有一种：Bangumi 这个条目里的第几集（ep）。文件名里的 SxxEyy、notDownload 和 library.watched 都是它。
const SCHEDULE = "https://aroha.win/data/schedule.json";
const CHAPTERS = "https://api.bgm.tv/v0/episodes";
const MINUTE = 60000, DAY = 1440 * MINUTE;

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const subjectOf = (sub) => Number(/subject\/(\d+)/.exec(sub.bgmUrl)?.[1]) || 0;
const folderOf = (title, season) => `${title}/Season ${season}`.normalize("NFC");
const withoutYear = (title) => title.replace(/ ?\((19|20)\d{2}\)$/, "");
const withoutSeason = (title) => title.replace(/ ?(第 ?[一二三四五六七八九十\d]+ ?[季期]|Season ?\d+|\d+(st|nd|rd|th) Season)$/i, "") || title;

/** 能直接给用户看的原因。其他错误只进日志。 */
class Reason extends Error {}

// ———— 规则：选哪个字幕组 ————

const SOURCES = [{ id: "anibt", type: "ani-bt" }, { id: "ag", type: "anime-garden" }, { id: "mikan", type: "mikan" }];
/** 超过这么多集的番不补前面的。 */
const LONG = 100;

// 这几条会原样交给 ani-rss，要同时是合法的 Java 正则。
const SIMPLIFIED = "简|簡|[Cc][Hh][Ss]|(?<![A-Za-z])GB(?![A-Za-z])";
const HD = "1080";
// ani-rss 默认的 \d-\d 会挡掉「Ranma 1-2」，这里只挡真的范围：01-12、01～12。
const PACK = "\\d-E?\\d{2}(?!\\d|[Bb]it)|\\d ?[~～] ?\\d|合集";
const EXCLUDE = ["[47][28]0[Pp]", PACK, "特别篇"];
const patterns = new Map([SIMPLIFIED, HD, ...EXCLUDE].map((rule) => [rule, new RegExp(rule)]));
const matches = (rule, title) => patterns.get(rule).test(title);
const CHINESE = /繁|[Cc][Hh][Tt]|BIG5|中文|中字|[双雙][语語]/;
// 照抄 ani-rss 4.1.3 的 RenameUtil.REG_STR，才能和它读出同样的集号。
const NUMBER = /(.*|\[.*])(( - |Vol |[Ee][Pp]?)\d+(\.5)?( ?\(\d+\))?|【\d+(\.5)?】|\[\d+(\.5)?( ?\(\d+\))?( ?[vV]\d)?( ?END)?( ?完)?( ?FIN)?]|第\d+(\.5)?[话話集]( - END)?|^\[TOC].* \d+|^六四位元字幕组.*★\d+(\.5)?★)/;

function numberIn(title) {
  const found = /\d+(\.5)?/.exec(NUMBER.exec(title.trim().replace(/\[[A-Z\d]{8}]$/, "").trim())?.[2] ?? "");
  return found && !found[1] ? Number(found[0]) : null;
}

const time = (text) => new Date((text ?? "").replace(" ", "T")).getTime() || Date.now();

const HASH = "\\[[A-Z\\d]{8}]\\s*$"; // 标题末尾的校验码，ani-rss 读集号前会去掉
/** NUMBER 里集号的几种写法，`n` 是对数字的要求。 */
const token = (n) => `(?:(?: - |Vol |[Ee][Pp]?)${n}|【${n}(?:\\.5)?】|\\[${n}(?:\\.5)?(?: ?\\(\\d+\\))?(?: ?[vV]\\d)?(?: ?END)?(?: ?完)?(?: ?FIN)?]|第${n}(?:\\.5)?[话話集])`;

/** 能用来挡集号的总集数，0 是不知道。长篇每周加章节，章节和总集数对不上的还没填全，都不能信。 */
const limitOf = (total, chapters) => total <= LONG && chapters.length === total ? total : 0;

/**
 * 挡掉不属于这部番的集号：多出来的第 0 集，和超过总集数 `total` 的。也要是合法的 Java 正则。
 * ani-rss 按读到几集来数，写进 notDownload 的也算，多读到一个就会提前一集停。所以要让它读不到。
 */
function strangers(total, offset) {
  const own = total ? Array.from({ length: total }, (_, i) => i + 1 - offset).join("|") : offset > 0 ? "\\d+" : "[1-9]\\d*";
  const other = `(?!0*(?:${own})(?!\\d))\\d+`;
  // 和 ani-rss 一样只看标题里最后一个集号。
  return `^(?:(?:(?!${HASH}).)*?(?!${HASH})${token(other)}|(?:\\[TOC]|六四位元字幕组)\\D*${other})(?:(?!${HASH}|${token("\\d+")}).)*(?:${HASH}|$)`;
}

/**
 * 字幕组的集号加多少才是 Bangumi 的集号（ep），说不准就是 null。
 * 字幕组可能按 ep 数，也可能按 sort 数（接着上一季，或者从 0 开始）。每一集都要在播出之后才发布，恰好一种数法说得通才用。
 * 有的番网上比 Bangumi 写的日期早一两周播，所以从 1 数起的都说不通时，再放宽到四周，但要有证据，见 isOut。
 * 把前半季当成后半季会差得更多。
 */
function offsetFor(found, { chapters, eps }) {
  const earliest = new Map(); // 同一集发过几次的，看最早一次：只要有一次早得不对，就是混了别的编号
  for (const { number, at } of found) earliest.set(number, Math.min(at, earliest.get(number) ?? Infinity));
  const aired = new Map(chapters.map((c) => [c.ep, c.aired])), first = Math.min(...earliest.keys());
  const later = chapters.filter((c) => Math.max(c.ep, c.sort) >= first), shifts = new Set(later.map((c) => c.sort - c.ep));
  const total = Math.max(eps ?? 0, ...aired.keys()) || Infinity, hasZero = chapters.some((c) => c.sort === 0);
  const isRight = (epOf, days) => {
    let count = 0;
    return [...earliest].every(([number, at]) => {
      const ep = epOf(number);
      // 多出来的特别篇。Bangumi 自己有第 0 集时就不是特别篇。
      if (!(ep >= 1)) return number === 0 && !hasZero;
      if (ep > total) return ep <= total + 2;
      count++;
      // 不知道播出日期时，只相信从 1 数起的。
      return aired.get(ep) ? at > aired.get(ep) - days * DAY : earliest.has(1);
    }) && count > 0;
  };
  // 两种数法只差一集时，和早一周放出分不开，光看日期不够。
  const end = limitOf(eps, chapters), hasEnd = end > 0 && earliest.has(end);
  // Bangumi 从第 0 集数起：要有第 0 集，或者有最后一集（13 集的番是 12 还是 13）才能定。
  if (hasZero && !earliest.has(0) && !hasEnd) return null;
  // Bangumi 从 1 数起，资源里却有第 0 集：可能就是第 1 集。比 01 晚、早十天以上，或者最后一集也有了，才是特别篇。
  if (!hasZero && earliest.has(0) && !hasEnd && isRight((number) => number + 1, Infinity)) {
    const gap = earliest.get(1) - earliest.get(0);
    if (!earliest.has(1) || (gap > -DAY && gap < 10 * DAY)) return null;
  }
  /**
   * 早很多天的，可能真的早播，也可能编号整体多一（一小时的首播算成 01 和 02），两种的日期一模一样。能证明是真的早播，有两种情况：
   * 一、最新一集刚发布，Bangumi 上这一集已经有不少评论，下一集还没有。编号多一的，这时评论还停在前一集。
   *    发布两天以后就不算：番真的早播、编号又多一时，慢几天的字幕组会等到下一集也有评论。前五集不算：可能提前放映过。
   * 二、整部播完，又没有多出一集。编号多一的，这时该有下一个编号了。
   */
  const isOut = (epOf) => {
    // 同一个编号隔了快一周又发一次，可能混着两种编号。
    if (found.some(({ number, at }) => at > earliest.get(number) + 5 * DAY)) return false;
    const newest = Math.max(...earliest.keys()), ep = epOf(newest), date = aired.get(ep), talk = (n) => chapters.find((c) => c.ep === n)?.talk;
    const before = chapters.filter((c) => c.ep < ep && c.ep >= ep - 5).map((c) => c.talk).sort((a, b) => a - b);
    const enough = Math.max(5, before[before.length >> 1] / 2);
    if (!before.length || !date || !(talk(ep) >= enough)) return false;
    if (Date.now() < date) return before.length === 5 && Date.now() < earliest.get(newest) + 2 * DAY && talk(ep + 1) < enough;
    // 编号多一的话，这个字幕组最慢的一次用了多久。中间停播过一周的，不算它慢。
    const slowest = Math.max(...[...earliest].map(([number, at]) => Math.min(at - (aired.get(epOf(number) - 1) ?? at), at - (aired.get(epOf(number)) ?? at) + 7 * DAY)));
    return ep === Math.max(...aired.keys()) && Date.now() > date + Math.max(2 * DAY, slowest + DAY);
  };
  const known = [...new Set([0, ...(shifts.size === 1 ? shifts : [])])];
  for (const days of earliest.has(1) ? [2, 28] : [2]) {
    // sort 中间断开（比如把第 6.5 集也算进去）时，按 sort 数的字幕组没法用一个数换算。
    if (shifts.size > 1 && isRight((number) => later.find((c) => c.sort === number)?.ep, days)) return null;
    const fits = known.filter((shift) => isRight((number) => number - shift, days));
    if (!fits.length) continue;
    const [shift] = fits, extra = end > 0 && earliest.get(end + shift + 1);
    // 最后一集播出以后还有下一个编号，也像是整体多一。更早就有的是别的东西，不管它。
    if (fits.length > 1 || (extra && !(extra < aired.get(end) - 2 * DAY)) || (days > 2 && !isOut((number) => number - shift))) return null;
    return 0 - shift;
  }
  return null;
}

/** 有哪些集、缺哪些集。`whole` 为 false：手上只是最近的一部分。 */
function measure(option, found, offset, watched, total, whole) {
  const episodes = [...new Set(found.map((f) => f.number + offset))].filter((n) => n > 0 && n <= (total || Infinity)).sort((a, b) => a - b);
  const last = episodes.at(-1), missing = [];
  for (let n = whole ? 1 : episodes[0]; last <= LONG && n < last; n++) if (!episodes.includes(n) && !watched.has(n)) missing.push(n);
  Object.assign(option, { offset, episodes, last, missing });
}

/** 一个字幕组能不能用。返回候选，或者 "pack"、"unclear"、null。 */
function assess(source, group, show) {
  const numbered = group.items.filter(({ title }) => !EXCLUDE.some((rule) => matches(rule, title)) && numberIn(title) !== null);
  if (!numbered.length) return group.items.some(({ title }) => matches(PACK, title)) ? "pack" : null;
  let items = numbered;
  const match = [];
  for (const rule of [SIMPLIFIED, HD]) {
    const left = items.filter(({ title }) => matches(rule, title));
    if (left.length) { items = left; match.push(rule); }
  }
  const found = items.map(({ title, publishedAt }) => ({ number: numberIn(title), at: time(publishedAt) }));
  const offset = offsetFor(found, show);
  if (offset === null) return "unclear";
  const language = match.includes(SIMPLIFIED) ? 0 : items.some(({ title }) => CHINESE.test(title)) ? 1 : 2;
  const option = { source, group, match, language, updated: time(group.lastUpdatedAt), checked: false };
  measure(option, found, offset, show.watched, limitOf(show.eps, show.chapters), source.id !== "mikan"); // 蜜柑只列最近 15 条
  return option.episodes.length ? option : null;
}

/** 越小越好：简体、有 1080p、不缺集、没有停更是 0。停更：比最新的落后两成以上，长篇是落后两集以上。 */
const price = (option, newest) => [0, 1, 4][option.language] + (option.match.includes(HD) ? 0 : 0.5)
  + (option.missing.length ? 2 : 0) + (newest - option.last > (newest > LONG ? 2 : Math.max(1, newest * 0.2)) ? 2 : 0);

let limitedUntil = 0; // AniBT 请求太密会拒绝约一分钟

const ask = (name, body) => aroha.service.call(name, { body, timeout: 10 });

async function groupsFrom(source, show) {
  const groups = async (id) => (await ask("rssSource/groups", { source, id: String(id) })) ?? [];
  if (source !== "mikan") return groups(show.id);
  // 蜜柑只能按名字找，打开以后再核对条目编号。
  const { weeks } = await ask("rssSource/list", { source, text: withoutSeason(show.title) });
  const pages = weeks.flatMap((week) => week.items).sort((a, b) => (b.title === show.title) - (a.title === show.title));
  for (const page of pages.slice(0, 3)) {
    const list = await groups(page.id);
    if (list.some((group) => Number(group.bgmId) === show.id)) return list;
  }
  return [];
}

/** 依次问三个来源。标题看着最好的先预览，预览和标题说的不一样就重新排。 */
async function choose(show, draft) {
  let options = [], reached = false, failed = false, pack = false, unclear = false, tries = 0;
  const failures = {};
  const trouble = (source, e) => {
    aroha.log(`${show.id} ${source}`, e);
    failed = true;
    failures[source] = (failures[source] ?? 0) + 1;
    const isLimited = source === "anibt" && /\b429\b/.test(e.message);
    if (isLimited) limitedUntil = Date.now() + MINUTE;
    // 可能只是这个字幕组的打不开，第二次还不行就不再问这个网站了。
    if (isLimited || failures[source] > 1) options = options.filter((o) => o.checked || o.source.id !== source);
  };
  const best = async (limit) => {
    while (options.length) {
      const newest = Math.max(...options.map((o) => o.last));
      options.sort((a, b) => price(a, newest) - price(b, newest) || a.missing.length - b.missing.length || b.updated - a.updated);
      const [option] = options;
      if (price(option, newest) > limit) return null;
      if (option.checked) return option;
      if (++tries > 10) { options = options.filter((o) => o.checked); continue; }
      const ani = await draft(option);
      try {
        const { items } = await aroha.service.call("previewAni", { body: subscription(ani, option), timeout: 60 });
        const found = items.map((item) => ({ number: item.episode - option.offset, at: time(item.pubDate) }));
        if (found.length && offsetFor(found, show) === option.offset) {
          measure(option, found, option.offset, show.watched, limitOf(ani.totalEpisodeNumber, show.chapters), true);
          option.checked = true;
          continue;
        }
        if (found.length) unclear = true;
      } catch (e) { trouble(option.source.id, e); }
      options = options.filter((o) => o !== option);
    }
    return null;
  };
  for (const source of SOURCES) {
    if (source.id === "anibt" && Date.now() < limitedUntil) { failed = true; continue; }
    try {
      for (const group of await groupsFrom(source.id, show)) {
        const option = assess(source, group, show);
        if (option === "pack") pack = true;
        else if (option === "unclear") unclear = true;
        else if (option) options.push(option);
      }
      reached = true;
    } catch (e) { trouble(source.id, e); }
    const found = await best(0.5);
    if (found) return found;
  }
  const found = await best(Infinity);
  if (found) return found;
  throw new Reason(isUpcoming(show) ? "还没开播，播出后再来订阅" : unclear ? (show.isBlind ? "暂时连不上 Bangumi，请稍后再试" : "集数对不上，暂时不能自动下载")
    : pack ? "只有整季合集，暂不支持" : !reached || failed ? "暂时连不上资源网站，请稍后再试" : "暂时没有可用的资源");
}

const subscription = (ani, { source, group, match, offset }) =>
  ({ ...ani, url: group.rss, subgroup: group.name, type: source.type, match, exclude: EXCLUDE, offset });

// ———— 规则：订阅一部番 ————

/** 文件夹名。太长的话，ani-rss 会把文件名末尾的集号截掉。 */
const cleanTitle = (title, length = 50) => [...title.replaceAll("1/2", "½").replace(/\$\{|[/\\:*?"<>|\p{Cc}]/gu, " ").replace(/ {2,}/g, " ").trim().replace(/^\.+/, "")]
  .slice(0, length).join("").trim();

/** 半条订阅会让整个列表打不开，所以缺一样都不提交。 */
const isComplete = (ani) => ["id", "title", "url", "subgroup", "type", "bgmUrl", "releaseDate"].every((key) => typeof ani[key] === "string" && ani[key])
  && ["season", "offset", "totalEpisodeNumber", "currentEpisodeNumber"].every((key) => Number.isInteger(ani[key]))
  && ["enable", "ova", "omit", "downloadNew", "globalExclude", "customDownloadPath", "customEpisode", "customRenameTemplateEnable"].every((key) => typeof ani[key] === "boolean")
  && ["match", "exclude", "notDownload", "standbyRssList"].every((key) => Array.isArray(ani[key]));

/** 订阅列表。没有编号的坏记录会让它打不开，`repair` 时先删掉再读。只修 Aroha 自己的，用户自己的 ani-rss 不动。 */
async function subscriptions(repair) {
  const read = async () => (await aroha.service.call("listAni")).weekList.flatMap((week) => week.items);
  try { return await read(); } catch (e) {
    if (!repair) throw e;
    aroha.log("订阅列表打不开，删掉坏记录", e);
    await aroha.service.call("deleteAni", { body: [null] }).catch(() => {});
    return read();
  }
}

/** null：两次都没读到。 */
async function chaptersOf(subject) {
  const page = async (offset) => {
    const r = await aroha.fetch(`${CHAPTERS}?subject_id=${subject}&type=0&limit=200&offset=${offset}`);
    if (r.status !== 200) throw new Error(`章节 ${r.status}`);
    return JSON.parse(r.text);
  };
  for (let turn = 1; turn <= 2; turn++) {
    try {
      const { data, total } = await page(0);
      if (total > 200) data.push(...(await page(Math.max(200, total - 200))).data);
      return data.filter((c) => c.ep > 0).map((c) => ({ ep: c.ep, sort: c.sort, aired: Date.parse(c.airdate) || null, talk: c.comment ?? 0 }));
    } catch (e) { aroha.log(`${subject} 读不到章节`, e); }
  }
  return null;
}

/** 返回要告诉用户的话，没有就是 ""。 */
async function subscribe(show) {
  const [subs, listed, seen, files] = await Promise.all([subscriptions(service.own), chaptersOf(show.id), aroha.library.watched([show.id]),
    service.own ? aroha.service.files().then(shelve) : new Map()]);
  const chapters = listed ?? []; // 没有章节时，只用从 1 数起的字幕组
  if (subs.some((sub) => subjectOf(sub) === show.id)) return "";
  const watched = new Set(seen[show.id]), owners = service.own ? remember(subs) : {};

  let ani = null;
  const draft = async ({ source, group }) => {
    if (ani) return ani;
    const bgmUrl = `https://bgm.tv/subject/${show.id}`;
    try {
      ani = await aroha.service.call("rssToAni", { body: { url: group.rss, type: source.type, bgmUrl, subgroup: group.name, enable: true }, timeout: 90 });
    } catch (e) {
      aroha.log(`${show.id} 资料`, e);
      throw new Reason("暂时读不到这部番的资料，请稍后再试");
    }
    if (ani?.ova) throw new Reason("暂不支持剧场版和 OVA");
    if (!ani || subjectOf(ani) !== show.id) throw new Reason("暂时读不到这部番的资料，请稍后再试");
    // ani-rss 不认识「第2期」。
    const season = ani.season > 1 ? ani.season : Number(/第 ?(\d+) ?[季期]/.exec(`${show.title} ${ani.jpTitle}`)?.[1]) || ani.season;
    // 一个文件夹只属于一个条目：同一季分两次播出时番名和季都一样，混在一起会把看过的集记到另一部上。
    const isFree = (title) => {
      const folder = folderOf(title, season);
      return !subs.some((sub) => folderOf(sub.title, sub.season) === folder) && (reserved.get(folder) ?? show.id) === show.id
        && (owners[folder] ? owners[folder].subject === show.id : !files.has(folder));
    };
    // 退订过又回来的，接着用原来的文件夹。
    const suffix = `/Season ${season}`, before = Object.keys(owners).find((folder) => owners[folder].subject === show.id && folder.endsWith(suffix));
    const titles = [before?.slice(0, -suffix.length), cleanTitle(ani.title), cleanTitle(show.title), `${cleanTitle(show.title, 40)} ${show.id}`];
    // 集数资料可能还没填全，按少的算会提前停。
    ani = { ...ani, season, title: titles.find((title) => title && isFree(title)) ?? titles.at(-1), totalEpisodeNumber: Math.max(ani.totalEpisodeNumber, show.eps ?? 0) };
    reserved.set(folderOf(ani.title, season), show.id);
    return ani;
  };

  const option = await choose({ ...show, chapters, watched, isBlind: !listed }, draft);
  const old = option.last > LONG ? option.episodes.filter((n) => n < option.last) : [];
  // 退订会清掉下载记录，已经在文件夹里的集不能再下一遍。
  const kept = [...files.get(folderOf(ani.title, ani.season))?.keys() ?? []], never = sorted([...watched, ...kept, ...old]);
  const total = limitOf(ani.totalEpisodeNumber, chapters), plan = { never, got: sorted(kept), doubt: [], known: option.episodes, at: Date.now(), woke: 0 };
  const ready = { ...subscription(ani, option), exclude: [...EXCLUDE, strangers(total, option.offset)], enable: true, currentEpisodeNumber: option.episodes.length,
    notDownload: service.own ? [HELD, ...decide({ ...plan, watched, files: kept, downloading: [], total }).hold] : never };
  if (!isComplete(ready)) throw new Reason("暂时读不到这部番的资料，请稍后再试");
  try { await aroha.service.call("addAni", { body: ready, timeout: 30 }); } catch (e) {
    aroha.log(`${show.id} 添加`, e);
    // 也可能其实加上了，只是没等到答复。
    if (!(await subscriptions(service.own)).some((sub) => subjectOf(sub) === show.id)) throw new Reason("没有添加成功，请稍后再试");
  }
  version++; // 正在读的列表里还没有它
  if (service.own) {
    remember([ready]);
    notePlan(ready.id, plan);
  }

  const { language, missing, last } = option;
  return [
    language === 1 && "暂时只有繁体字幕", language === 2 && "可能没有中文字幕",
    old.length > 0 && `从第 ${last} 集开始下载`,
    missing.length > 0 && (missing.length > 5 ? `有 ${missing.length} 集暂时没有资源` : `第 ${missing.join("、")} 集暂时没有资源`),
  ].filter(Boolean).join("，");
}

// ———— 规则：先下哪几集 ————

/** 每部番最多存几集没看的。 */
const STOCK = 3;
/** 不知道一共几集时，往后多扣住这么多集。 */
const MARGIN = 60;
/** 多久重新看一次有哪些资源。没看清或没看成的，过半小时再看。 */
const RECHECK = 6 * 60 * MINUTE, RETRY = 30 * MINUTE;
/** 写在 notDownload 里，表示其中有先扣住、以后还要下的集。不是整数，ani-rss 和 Aroha 都不会当成一集。 */
const HELD = -0.5;

const sorted = (numbers) => [...new Set(numbers)].sort((a, b) => a - b);
const isSame = (a, b) => JSON.stringify(a) === JSON.stringify(b);

/**
 * 只用 Aroha 自己装的 ani-rss 时才这样做。`open` 是现在可以下的集，`hold` 写进 notDownload。
 * ani-rss 跳过 notDownload 里的集时不留记录，拿出来就会下载。
 * `got` 有过文件的，删了也不再下；`never` 订阅时就不要的；`known` 有资源的；`total` 总集数，0 是说不准。`next` 是还想要的，按集数排。
 */
function decide({ watched, files, downloading, got, never, known, total }) {
  const seen = new Set(watched), here = new Set(files), busy = new Set(downloading), found = new Set(known), skipped = new Set([...seen, ...here, ...got, ...never]);
  const last = Math.max(0, ...known, ...files, ...downloading), end = total || last + MARGIN;
  // 长篇只有最近的集有资源，前面的不用列。
  const first = last > LONG ? Math.min(...known, ...files, ...downloading) : 1;
  const all = Array.from({ length: Math.max(0, end - first + 1) }, (_, i) => first + i);
  const taken = [...new Set([...here, ...busy])].filter((n) => !seen.has(n)).length;
  // 中间缺资源的集不占位置，等有了资源再说。
  const next = all.filter((n) => !skipped.has(n) && !busy.has(n) && (found.has(n) || n > last)), room = Math.max(0, STOCK - taken);
  const open = [...busy, ...next.slice(0, room)], isOpen = new Set(open);
  // 没查过有哪些资源时，不知道缺哪几集。
  const gaps = known.length ? all.filter((n) => n < last && !skipped.has(n) && !busy.has(n) && !found.has(n)) : [];
  return { open, hold: sorted([...all, ...never]).filter((n) => !isOpen.has(n)), next, room, last, gaps };
}

/** 只有这个脚本会改这几项，读一次就够了。 */
const stored = new Map();
const setting = (key) => {
  if (!stored.has(key)) stored.set(key, aroha.settings.get(key));
  return stored.get(key);
};
const store = (key, value) => {
  stored.set(key, value);
  aroha.settings.set(key, value);
};

const plans = () => setting("plans") ?? {};
function notePlan(id, plan) {
  const { [id]: before, ...others } = plans();
  if (!isSame(before, plan)) store("plans", plan ? { ...others, [id]: plan } : others);
}

// ———— 数据 ————

let service = { state: "starting", own: true };
let subs = [], tasks = [], downloads = [], followed = [], watched = null, files = new Map();
let schedule = null; // { at, shows: Map }
let shownFor = null; // 上面这些是谁的：Aroha 装的（true）还是用户自己的 ani-rss（false），null 是还没有
let isCertain = false; // 文件和下载都读到了，才能决定下哪几集
let progress = null; // 上次读到的下载，用来看有没有变化
let timer = 0, lookUntil = 0;
let version = 0, loading = null; // 列表在读的时候变了，`version` 就加一，读完要重读
let emptyAt = 0; // 从什么时候起文件忽然一个也没有了
const asked = new Map(); // 条目 → 上次问看过哪些集的时间
const started = new Set(); // 见过的下载

/** 自己的每个文件夹属于哪个条目。先到先得，退订以后也记着。 */
function remember(list) {
  const before = setting("folders") ?? {}, owners = { ...before };
  for (const sub of list) {
    const folder = folderOf(sub.title, sub.season), subject = subjectOf(sub), owner = before[folder];
    if (!owner || owner.subject === subject) owners[folder] = { subject, title: schedule?.shows.get(subject)?.title ?? owner?.title ?? "" };
  }
  if (!isSame(owners, before)) store("folders", owners);
  return owners;
}

const ownerOf = (sub) => setting("folders")?.[folderOf(sub.title, sub.season)];
/** 能信的总集数，0 是说不准。 */
const totalOf = ({ totalEpisodeNumber: total, offset, exclude }) => total > 0 && total <= LONG && exclude.includes(strangers(total, offset)) ? total : 0;
/** 这部番下载好的集：集号 → 文件。文件夹属于别的条目时一集也不算，下载时会挡掉的集号也不算。 */
function filesOf(sub) {
  if (ownerOf(sub)?.subject !== subjectOf(sub)) return new Map();
  const found = files.get(folderOf(sub.title, sub.season)) ?? new Map(), total = totalOf(sub);
  return total ? new Map([...found].filter(([episode]) => episode <= total)) : found;
}

/** 在这里按过「暂停」的订阅。ani-rss 下完也会自己关掉订阅，只看开关分不出来。 */
const pausedHere = () => setting("paused") ?? [];
function notePause(id, value) {
  const before = pausedHere();
  if (before.includes(id) !== value) store("paused", value ? [...before, id] : before.filter((one) => one !== id));
}

/** 「番名/Season 2/[字幕组] 番名 S02E05.mkv」→ 文件夹 → 集号 → 文件。还没改好名字的先不算。遇到同名文件时，应用会改成「… S02E05 (2).mkv」。 */
function shelve(list) {
  const shelf = new Map();
  for (const file of list) {
    const parts = file.path.normalize("NFC").split("/"), name = / S(\d+)E(\d+)(?: \(\d+\))?\.[^.]+$/.exec(parts.at(-1));
    const [season, episode] = [Number(name?.[1]), Number(name?.[2])], folder = parts.slice(-3, -1).join("/");
    if (parts.length < 3 || !(episode > 0) || parts.at(-2) !== `Season ${season}`) continue;
    if (!shelf.has(folder)) shelf.set(folder, new Map());
    const same = shelf.get(folder).get(episode);
    if (!same || file.date > same.date) shelf.get(folder).set(episode, { ...file, season, episode });
  }
  return shelf;
}

async function readSchedule(age) {
  if (schedule && Date.now() - schedule.at < age) return;
  try {
    const r = await aroha.fetch(SCHEDULE);
    if (r.status !== 200) throw new Error(`HTTP ${r.status}`);
    schedule = { at: Date.now(), shows: new Map(JSON.parse(r.text).shows.map((show) => [show.id, show])) };
  } catch (e) { aroha.log("时间表打不开", e); }
}

async function readTasks() {
  tasks = (await aroha.service.call("torrentsInfos")) ?? [];
  downloads = tasks.filter((task) => !(task.progress >= 100));
  for (const { hash } of downloads) started.add(hash);
}

/** 有新的下载、下完了或者改好了名字，就返回 true。 */
async function readDownloads() {
  const before = progress;
  await readTasks();
  progress = tasks.map((task) => [task.hash, task.name, task.progress >= 100].join()).join("\n");
  if (before === null || progress === before) return false;
  // 下完以后要过一会儿才改好名字，那时才能列进「可以看了」。
  lookUntil = Math.max(lookUntil, Date.now() + 2 * MINUTE);
  return true;
}

const quietly = (work, fallback) => work.catch((e) => { aroha.log("读取", e); return fallback; });

/** 订阅、文件和下载。同时只有一次在读，谁要都等同一次。 */
const load = () => loading ??= read().finally(() => { loading = null; });
/** 正在读的可能已经旧了，要读到现在的。 */
const reload = () => { version++; return load(); };

async function read() {
  for (;;) {
    const before = version, { own } = service;
    recall(own); // 这次没读的先用存着的，不然会被空的盖掉
    const [list, shelf, change] = await Promise.all([
      subscriptions(own).catch((e) => { aroha.log("订阅列表", e); throw new Error("订阅列表暂时打不开，请稍后再试"); }),
      own ? quietly(aroha.service.files().then(shelve), null) : new Map(), quietly(readDownloads())]);
    if (before !== version || own !== service.own) continue;
    // 硬盘刚拔掉时也是一个文件都没有。过一分多钟还是这样才信。
    const isEmpty = own && shelf?.size === 0 && files.size > 0;
    emptyAt = isEmpty ? emptyAt || Date.now() : 0;
    const isGone = isEmpty && Date.now() - emptyAt <= MINUTE;
    if (isGone) tickIn(75000);
    [subs, files, shownFor] = [list, isGone ? files : shelf ?? files, own];
    isCertain = own && !!shelf && !isGone && change !== undefined;
    // 已经退订的不用再记着。用户自己的 ani-rss，在别处打开了的也不用。有计划的是 Aroha 装的那一边的。
    const paused = pausedHere(), still = paused.filter((id) => working.has(id) || (!own && plans()[id]) || subs.some((sub) => sub.id === id && (own || !sub.enable)));
    if (still.length < paused.length) store("paused", still);
    if (own) {
      remember(subs);
      for (const id of Object.keys(plans())) if (!subs.some((sub) => sub.id === id)) notePlan(id);
    }
    return;
  }
}

/** 问这些条目看过哪些集。登录了 Bangumi 时，每个条目隔 5 分钟以上再问，就是一次网络请求。 */
async function askWatched(subjects) {
  for (const some of chunks(subjects, 200)) {
    const found = await aroha.library.watched(some);
    watched ??= new Map();
    for (const subject of some) {
      watched.set(subject, new Set(found[subject]));
      asked.set(subject, Date.now());
    }
  }
}

let justPlayed = []; // 刚播完的

/** 播完的是哪些条目。媒体库里的只能按名字对。 */
function playedSubjects(played) {
  const plain = (title) => withoutSeason(withoutYear(title ?? ""));
  const isIt = (sub, item) => item.serverId === "aroha-downloads" ? item.id.split("-")[0] === `bgm${subjectOf(sub)}`
    : [sub.title, nameOf(sub)].map(plain).includes(plain(item.seriesTitle ?? item.title));
  return new Set(subs.filter((sub) => played.some((item) => isIt(sub, item))).map(subjectOf));
}

/** 页面关着时只问用得着的：刚播完的，和还扣着集、看完就要放出下一集的。后一种一小时最多问一次。 */
function subjectsToAsk(items) {
  const played = playedSubjects(items);
  return subs.filter((sub) => {
    const subject = subjectOf(sub), plan = plans()[sub.id];
    if (!watched?.has(subject) || played.has(subject)) return true;
    if (Date.now() - (asked.get(subject) ?? 0) < 60 * MINUTE) return false;
    if (!plan) return true;
    const { next, room, last } = outlook(sub, plan), left = next.filter((n) => n <= Math.max(sub.totalEpisodeNumber || Infinity, last));
    return left.length > 0 && (room === 0 || left.filter((n) => n <= last).length > room);
  }).map(subjectOf);
}

/** 在看的番和时间表，不用等程序启动。 */
async function readShows() {
  const [following] = await Promise.all([quietly(aroha.library.following(), followed), readSchedule(60 * MINUTE)]);
  // 应用刚启动时可能还没读到在看的番。
  if (following.length || service.state === "running") followed = following;
}

/** 全部读一遍。页面没开着时给出刚播完的 `played`，只读决定下哪几集要用的。 */
async function gather(played) {
  await Promise.all([load(), played ? readSchedule(RECHECK) : readShows()]);
  if (service.own) {
    remember(subs); // 番名在时间表里
    const subjects = played ? subjectsToAsk(played) : subs.map(subjectOf);
    await quietly(askWatched([...new Set(subjects)].filter(Boolean)));
  }
  keep();
}

// ———— 上次的内容 ————

let kept = null;

/** 存下页面要用的，下次打开时程序还没启动好也能先显示。写成文字：设置里不能有 null。 */
function keep() {
  if (shownFor === null) return;
  const subjects = new Set(subs.map(subjectOf));
  const text = JSON.stringify({ own: shownFor, followed, watched: watched && [...watched].filter(([subject]) => subjects.has(subject)).map(([subject, seen]) => [subject, [...seen]]),
    subs: subs.map(({ id, title, season, bgmUrl, image, enable, totalEpisodeNumber, currentEpisodeNumber, notDownload, offset, exclude }) =>
      ({ id, title, season, bgmUrl, image, enable, totalEpisodeNumber, currentEpisodeNumber, notDownload, offset, exclude })),
    files: subs.map((sub) => folderOf(sub.title, sub.season)).filter((folder) => files.has(folder)).map((folder) => [folder, [...files.get(folder)]]),
    shows: schedule && [...schedule.shows.values()].map(({ id, title, image, watchers, eps, airings }) => ({ id, title, image, watchers, eps, airings: airings.slice(0, 1) })) });
  if (text === kept) return;
  kept = text;
  aroha.settings.set("last", text);
}

/** 手上有没有 `own` 这一边的内容，没有就取上次存的。 */
function recall(own) {
  if (shownFor === own) return true;
  const text = aroha.settings.get("last"), last = text ? JSON.parse(text) : null;
  if (last?.own !== own) return false;
  kept = text;
  [subs, followed, shownFor] = [last.subs, last.followed, own];
  watched = last.watched && new Map(last.watched.map(([subject, seen]) => [subject, new Set(seen)]));
  files = new Map(last.files.map(([folder, list]) => [folder, new Map(list)]));
  schedule ??= last.shows && { at: 0, shows: new Map(last.shows.map((show) => [show.id, show])) };
  return true;
}

// ———— 每部番先存几集 ————

const episodeOf = (task) => Number(/ S\d+E(\d+)(?!\d|\.5)/.exec(task.name)?.[1]) || null;
const tasksOf = (sub) => tasks.filter((task) => subOf(task) === sub);
/** 正在下的集，和下完了还没改好名字的集。做种会留在列表里，文件被删掉的不算。 */
function busyIn(sub, got) {
  const here = filesOf(sub);
  return sorted(tasksOf(sub).filter((task) => !(task.progress >= 100 && got.includes(episodeOf(task)))).map(episodeOf).filter((n) => n && !here.has(n)));
}
const outlook = (sub, plan, total = totalOf(sub)) =>
  decide({ ...plan, watched: watched?.get(subjectOf(sub)) ?? [], files: [...filesOf(sub).keys()], downloading: busyIn(sub, plan.got), total });

let passing = null, isStale = false;
const retryAt = new Map(); // 订阅 → 看资源没看成，什么时候再试
const sureUntil = new Map(); // 条目 → 看过哪些集刚确认过，到什么时候为止都算数

const isLost = (sub) => !plans()[sub.id] && sub.notDownload.includes(HELD); // 计划丢了：分不清哪些是扣住的
const planOf = (sub) => plans()[sub.id] ?? { never: isLost(sub) ? [] : sorted(sub.notDownload), got: [], doubt: [], known: [], at: 0, woke: 0 };
const needsLook = (sub) => isLost(sub) || (Date.now() - planOf(sub).at >= RECHECK && outlook(sub, planOf(sub)).room > 0);
const canLook = (sub) => !(retryAt.get(sub.id) > Date.now());

/** 给每部番算一遍。一次只有一个在算，中途又读到新内容就从头再算。 */
function pass() {
  isStale = true;
  passing ??= (async () => {
    const failures = new Map(); // 网站 → 这一遍里失败了几次
    while (isStale) {
      isStale = false;
      const unsure = [], isSlow = (sub) => needsLook(sub) && canLook(sub);
      // 不用上网看资源的先算完，看完一集就不用等别的番。
      const [slow, quick] = [subs.filter(isSlow), subs.filter((sub) => !isSlow(sub))];
      for (const { id } of [...quick, ...slow]) {
        if (unsure.length && slow.some((sub) => sub.id === id)) break;
        if (!isCertain || aroha.service.status().state !== "running") return;
        const subject = await adjust(id, failures).catch((e) => aroha.log(`${id} 安排下载`, e));
        if (subject) unsure.push(subject);
        if (isStale) break;
      }
      if (!unsure.length || isStale) continue;
      // Bangumi 上的记录两秒内没到，应用就先按本机的回答。过一会儿再问一次，那时才是全的。
      await askWatched(unsure);
      await sleep(10000);
      await askWatched(unsure);
      for (const subject of unsure) sureUntil.set(subject, Date.now() + 5 * MINUTE);
      isStale = true;
    }
  })().catch((e) => aroha.log("安排下载", e)).finally(() => {
    passing = null;
    keep();
    if (shown?.isOpen) shown.redraw();
  });
  return passing;
}

/** 看一次有哪些资源，返回新的计划。null：中途退订了。 */
async function lookUp(before, plan, current) {
  const { items } = await aroha.service.call("previewAni", { body: before, timeout: 60 });
  // 看的时候 ani-rss 可能正好开始下一集。
  await readTasks();
  const sub = current();
  if (!sub) return null;
  const own = tasksOf(sub).map(episodeOf), here = filesOf(sub), total = totalOf(sub);
  const found = items.filter(({ episode }) => Number.isInteger(episode) && episode > 0 && (!total || episode <= total)), known = sorted(found.map((item) => item.episode));
  // 磁力链接要等一会儿才知道是第几集，这时分不清哪些没在下。
  const isClear = own.every(Boolean);
  // 记着下过，却没有文件也没在下，多半是用户删掉了。但记录比下载早写几秒，所以隔一阵再看还是这样才算。看过的和早就有过的不用管。
  const settled = new Set([...here.keys(), ...own, ...plan.got, ...watched.get(subjectOf(sub)) ?? []]);
  const missing = isClear ? found.filter((item) => item.hasDownloaded && !settled.has(item.episode)).map((item) => item.episode) : [];
  const doubt = missing.filter((n) => !plan.doubt.includes(n)), next = { ...plan, known, doubt, got: [...plan.got, ...missing.filter((n) => plan.doubt.includes(n))],
    at: Date.now() - (isClear && !doubt.length ? 0 : RECHECK - RETRY) };
  if (isLost(sub)) {
    if (!known.length) throw new Error("计划丢了，又没有资源可以对照");
    // 长篇跳过的是最早那个文件之前的，后面扣住的还要下。
    const start = Math.min(known.at(-1), ...here.keys(), ...own.filter(Boolean));
    if (known.at(-1) > LONG) next.never = sorted(sub.notDownload).filter((n) => n !== HELD && n < start);
  }
  return next;
}

/** 返回条目编号：要放出一集，但看过哪些集还没确认。 */
async function adjust(id, failures) {
  const current = () => working.has(id) ? null : subs.find((sub) => sub.id === id);
  let sub = current();
  const subject = sub && subjectOf(sub);
  if (!sub || !watched?.has(subject)) return;
  let plan = planOf(sub);
  if (needsLook(sub)) {
    const site = sub.url.split("/")[2], failed = failures.get(site) ?? 0;
    let looked = null;
    if (canLook(sub) && failed < 2) {
      try { looked = await lookUp(sub, plan, current); } catch (e) {
        aroha.log(`${id} 有哪些集`, e);
        failures.set(site, failed + 1);
        retryAt.set(id, Date.now() + RETRY);
      }
    }
    sub = current();
    // 还没有计划，又不知道哪些下载过，先不动。
    if (!sub || (!looked && !plans()[id])) return;
    plan = looked ?? plan;
  }
  plan = { ...plan, got: sorted([...plan.got, ...filesOf(sub).keys()]) };

  const eps = schedule?.shows.get(subject)?.eps ?? 0, { totalEpisodeNumber: total, offset, exclude } = sub, change = {};
  if (eps > total) {
    const before = totalOf(sub) && strangers(total, offset);
    Object.assign(change, { totalEpisodeNumber: eps, exclude: exclude.map((rule) => rule === before ? strangers(eps <= LONG ? eps : 0, offset) : rule) });
  }
  const { open, hold, last } = outlook(sub, plan, totalOf({ ...sub, ...change })), isHeld = new Set(hold), notDownload = [HELD, ...hold];
  if (!isSame(sorted(sub.notDownload), notDownload)) change.notDownload = notDownload;
  const isPaused = pausedHere().includes(id), have = new Set(tasksOf(sub).map(episodeOf));
  const isReleased = sub.notDownload.some((n) => n !== HELD && !isHeld.has(n) && open.includes(n));
  if (isReleased && !(sureUntil.get(subject) > Date.now())) {
    notePlan(id, plan);
    return subject;
  }
  // 扣住的集 ani-rss 也算数，数满了会关掉订阅，所以放出一集就要重新打开。
  // 也可能放出时它正好在检查，检查完又关掉了，所以过半小时再试。
  const isAsleep = !sub.enable && (eps > total || (open.some((n) => n <= Math.max(total, last) && !have.has(n)) && Date.now() - plan.woke >= RETRY));
  const wakes = !isPaused && (isReleased || isAsleep);
  if (wakes) plan.woke = Date.now();
  notePlan(id, plan); // 先记下：改完订阅再记，中间退出就分不清哪些是扣住的了
  if (wakes || Object.keys(change).length) {
    // 不改开关时不带 enable：读列表以后用户可能刚点了暂停。
    await aroha.service.call("setAni", { body: { ...sub, ...change, enable: wakes ? true : undefined } });
    Object.assign(sub, change, wakes && { enable: true });
  }
  if (wakes) {
    lookUntil = Date.now() + 2 * MINUTE;
    // 正在检查别的番时会拒绝，过一会儿它自己也会查。
    await aroha.service.call("refreshAni", { body: { id } }).catch(() => {});
  } else if (isPaused && sub.enable) {
    await aroha.service.call("batchEnable", { query: { value: false }, body: [id] });
    sub.enable = false;
  }
}

let clock = 0;

/** 页面关着时也要做：看完一集，补下一集。 */
async function tick() {
  let wait = 10 * MINUTE;
  try {
    const now = aroha.service.status();
    if (now.state === "starting" || now.state === "installing") wait = 15000;
    else if (now.state === "running" && now.own) {
      const played = [...justPlayed];
      service = now;
      wait = 75000; // 没读成或没读清楚，过一会儿再读
      await gather(shown?.isOpen ? null : played);
      if (isCertain) wait = 10 * MINUTE;
      justPlayed = justPlayed.filter((item) => !played.includes(item));
      await pass();
      if (justPlayed.length) wait = 5000; // 这中间又播完了一集
    }
  } catch (e) { aroha.log("安排下载", e); }
  tickIn(wait);
}

function tickIn(ms) {
  clearTimeout(clock);
  clock = setTimeout(tick, ms);
}

// ———— 每部番的样子 ————

const isUpcoming = ({ airings: [next] }) => next?.episode === 1 && Date.parse(next.at ?? next.date) > Date.now();

function nameOf(sub) {
  const subject = subjectOf(sub);
  return (schedule?.shows.get(subject)?.title || followed.find((work) => work.subject === subject)?.title || (service.own && ownerOf(sub)?.title)
    || withoutYear(sub.title) + (sub.season > 1 ? ` 第${"零一二三四五六七八九十"[sub.season] ?? ` ${sub.season} `}季` : "")).slice(0, 100);
}

const imageOf = (sub) => schedule?.shows.get(subjectOf(sub))?.image || sub.image?.replace("/r/800/", "/r/400/") || null;

function subOf(task) {
  const folder = (task.savePath ?? task.downloadDir ?? "").normalize("NFC").split("/").slice(-2).join("/");
  return subs.find((sub) => folderOf(sub.title, sub.season) === folder)
    ?? subs.find((sub) => task.name.includes(`${withoutYear(sub.title)} S${String(sub.season).padStart(2, "0")}E`));
}

const isDownloading = (sub) => downloads.some((task) => subOf(task) === sub);
/** 还在排队的。Transmission 只看 `status`，排队时它的 `state` 也写着 downloading。 */
const isQueued = (task) => task.status === 3 || task.state === "queuedDL";

/** ani-rss 在最后一集加入下载时就停掉订阅，扣住的集也算在内。所以停着的不一定是用户暂停的，也不一定下完了。 */
function stateOf(sub) {
  if (sub.enable) return "on";
  if (pausedHere().includes(sub.id)) return "paused";
  const { totalEpisodeNumber: total, currentEpisodeNumber: count } = sub, plan = service.own && plans()[sub.id];
  if (plan) {
    const { next, last } = outlook(sub, plan);
    if (next.some((n) => n <= Math.max(total, last))) return "on";
  } else {
    // 在别处暂停的按集数猜。
    const skipped = new Set(sub.notDownload.filter((n) => n >= 1 && n <= total));
    if (!total || (count < total && skipped.size < total)) return "paused";
  }
  return isDownloading(sub) ? "ending" : "done";
}

function countOf(sub) {
  const total = sub.totalEpisodeNumber, plan = service.own && plans()[sub.id];
  const { next, gaps, last } = plan ? outlook(sub, plan) : { next: [], gaps: [], last: Math.max(0, ...sub.notDownload, ...filesOf(sub).keys()) };
  const latest = Math.max(sub.currentEpisodeNumber, last);
  if (!latest) return total ? `共 ${total} 集` : "等第一集";
  if (latest < total || !total) return total ? `第 ${latest} / ${total} 集` : `第 ${latest} 集`;
  // 最后一集都有了，只剩前面几集一直没有资源。
  const isWaiting = gaps.length > 0 && total <= LONG && !next.some((n) => n <= total) && !isDownloading(sub);
  return isWaiting ? `共 ${total} 集，还缺 ${gaps.length} 集` : `第 ${latest} / ${Math.max(total, latest)} 集`;
}

// ———— 页面 ————

const POSTER = 138, GAP = 18;
let shown = null; // 打开过的页面
let selected = null, showsOthers = true, isChecking = false;
const working = new Set(); // 正在暂停、继续或退订的订阅
const jobs = new Map(); // 条目 → "queued"、"busy"，或者失败的原因
const LANES = 2; // 同时订阅几部。再多会被资源网站限制，只有一条的话，一部很慢就挡住后面所有的
const line = []; // 等着订阅的
let running = 0;
const reserved = new Map(); // 正在订阅的番选好的文件夹 → 条目

const text = (value, style, tone, more) => ({ type: "text", text: value, style, tone, ...more });
const chunks = (list, size) => Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, (i + 1) * size));
const section = (title, gap, rows) => ({ type: "column", gap: 16, children: [text(title, "heading"), { type: "column", gap, children: rows }] });

/** 有下载或正在检查新集时每 3 秒读一次，没有就每分钟看一眼。离开页面就停。 */
function follow(page) {
  clearTimeout(timer);
  if (service.state !== "running") return;
  timer = setTimeout(async () => {
    if (!page.isOpen) return;
    try {
      if (!(await readDownloads())) page.redraw();
      else {
        await reload();
        page.redraw();
        pass();
      }
    } catch (e) { aroha.log("下载进度", e); }
    follow(page);
  }, downloads.length || isChecking || Date.now() < lookUntil ? 3000 : MINUTE);
}

async function open(page) {
  shown = page;
  service = aroha.service.status();
  const { state, own } = service, isRunning = state === "running";
  const hasContent = (isRunning || state === "starting") && recall(own);
  if (hasContent || !isRunning) page.show(() => view(page));
  if (isRunning) {
    try { await gather(); } finally { follow(page); }
    page.show(() => view(page));
    pass();
  } else if (hasContent) {
    await readShows();
    page.redraw();
  }
}

async function refresh(page) {
  if (page.isOpen) await open(page);
}

/** 程序还在启动时点的，等它启动好再做。 */
async function ready() {
  for (;;) {
    const now = aroha.service.status();
    if (now.state === "running") { service = now; return; }
    if (now.state !== "starting") throw new Reason("自动追番没有启动，请稍后再试");
    await sleep(500);
  }
}

function onSubscribe(page, show) {
  if (["queued", "busy"].includes(jobs.get(show.id))) return;
  jobs.set(show.id, "queued");
  line.push(show);
  while (running < LANES && line.length) subscribeNext(page);
  page.redraw();
}

async function subscribeNext(page) {
  const show = line.shift();
  running++;
  jobs.set(show.id, "busy");
  try {
    await ready();
    const note = await subscribe(show);
    if (note) aroha.toast(`已订阅「${show.title}」，${note}`);
    lookUntil = Date.now() + 2 * MINUTE;
    await refresh(page).catch((e) => aroha.log("读取", e));
    jobs.delete(show.id);
  } catch (e) {
    aroha.log(`订阅 ${show.id}`, e);
    const reason = e instanceof Reason ? e.message : "没有成功，请稍后再试";
    jobs.set(show.id, reason);
    // 卡片这时可能已经滚出去了。
    aroha.toast(`没有订阅「${show.title}」：${reason}`);
    for (const [folder, subject] of reserved) if (subject === show.id) reserved.delete(folder);
  }
  running--;
  if (line.length) subscribeNext(page);
  page.redraw();
}

/** 到新的列表显示出来为止都算处理中，不能再点。 */
async function onChange(page, sub, problem, work) {
  if (working.has(sub.id)) return;
  working.add(sub.id);
  page.redraw();
  try {
    try {
      await ready();
      await work();
      version++; // 正在读的列表还是改之前的
    } catch (e) {
      aroha.log(sub.title, e);
      throw new Error(problem);
    }
    selected = null;
    await refresh(page);
  } finally {
    working.delete(sub.id);
    page.redraw();
    pass();
  }
}

const enable = (page, sub, value) => onChange(page, sub, value ? "没有继续成功，请稍后再试" : "没有暂停成功，请稍后再试", async () => {
  await aroha.service.call("batchEnable", { query: { value }, body: [sub.id] });
  notePause(sub.id, !value);
  if (!value) return;
  lookUntil = Date.now() + 2 * MINUTE;
  // 正在检查别的番时会拒绝，过一会儿它自己也会查。
  await aroha.service.call("refreshAni", { body: { id: sub.id } }).catch(() => {});
});
const unsubscribe = (page, sub) => onChange(page, sub, "没有退订成功，请稍后再试", async () => {
  await aroha.service.call("deleteAni", { body: [sub.id] }).catch((e) => {
    if (!e.message.includes("订阅不存在")) throw e;
  });
  subs = subs.filter(({ id }) => id !== sub.id);
  notePause(sub.id, false);
  notePlan(sub.id);
  keep();
});

async function checkNow(page) {
  const before = new Set(started);
  isChecking = true;
  page.redraw();
  follow(page);
  try {
    // 已经在检查时会拒绝，那就等那一次。
    await aroha.service.call("refreshAll").catch((e) => aroha.log("检查新集", e));
    do await sleep(2000); while (page.isOpen && (await aroha.service.call("rssStatus"))?.running);
  } finally {
    isChecking = false;
    page.redraw();
  }
  if (!page.isOpen) return;
  await open(page);
  if (started.size === before.size) aroha.toast("暂时没有新集");
}

/** 每部番一行：最早没看过的那一集。 */
function readyRows() {
  if (!watched) return [];
  return subs.map((sub) => {
    const seen = watched.get(subjectOf(sub));
    const left = seen ? [...filesOf(sub).values()].filter((file) => !seen.has(file.episode)) : [];
    return { sub, left: left.sort((a, b) => a.episode - b.episode), date: Math.max(...left.map((file) => file.date)) };
  }).filter(({ left }) => left.length).sort((a, b) => b.date - a.date).map(({ sub, left: [file, ...more] }) => {
    const name = nameOf(sub), { path, season, episode } = file;
    const play = () => aroha.service.play({ path, subject: subjectOf(sub), title: withoutSeason(name), season, episode });
    return { type: "row", gap: 14, grow: true, label: `播放 ${name} 第 ${episode} 集`, onTap: play, children: [
      { type: "poster", image: imageOf(sub), width: 44 },
      { type: "column", gap: 8, grow: true, children: [
        text(name, "label", "primary", { bold: true, lines: 1 }),
        text(`第 ${episode} 集${more.length ? `，后面还有 ${more.length} 集` : ""}`, "small", "tertiary")] },
      { type: "button", style: "plain", symbol: "play.fill", label: "播放", onTap: play }] };
  });
}

function subscribedCard(page, sub, width) {
  const isOpen = selected === sub.id, state = stateOf(sub), name = nameOf(sub);
  const action = (title, run) => text(title, "small", "secondary", { bold: true, onTap: run });
  return { type: "column", gap: 9, width, children: [
    { type: "poster", image: imageOf(sub), width, badge: { paused: "已暂停", done: "已下完" }[state], dim: state === "paused" && !isOpen, label: name, onTap: () => {
      selected = isOpen ? null : sub.id;
      page.redraw();
    } },
    { type: "column", gap: 3, children: [
      text(name, "label", "primary", { lines: 1 }),
      working.has(sub.id) ? text("处理中", "small", "tertiary")
        : !isOpen ? text(countOf(sub), "small", "tertiary")
        : { type: "row", gap: 12, children: [
          state === "on" && action("暂停", () => enable(page, sub, false)), state === "paused" && action("继续", () => enable(page, sub, true)),
          action("退订", () => unsubscribe(page, sub))] }] }] };
}

function availableCard(page, show, width) {
  const job = jobs.get(show.id), waiting = { queued: "排队中", busy: "处理中" }[job], press = waiting ? undefined : () => onSubscribe(page, show);
  return { type: "column", gap: 9, width, children: [
    { type: "poster", image: show.image, width, label: show.title, onTap: press },
    text(show.title, "label", "primary", { lines: 1 }),
    waiting ? { type: "button", style: "plain", title: waiting, busy: true }
      : { type: "button", title: "订阅", symbol: "plus", label: `订阅 ${show.title}`, onTap: press },
    job && !waiting && text(job, "small", "secondary", { lines: 3 })] };
}

/** 封面平分整行，最后一行不满时也一样大。 */
function posterRows(page, items, card) {
  const columns = Math.max(1, Math.round((page.width + GAP) / (POSTER + GAP))), width = Math.floor(((page.width + GAP) / columns - GAP) * 100) / 100;
  return chunks(items, columns).map((row) => ({ type: "row", gap: GAP, align: "top", children: row.map((item) => card(page, item, width)) }));
}

function pairs(page, rows) {
  const columns = page.width >= 760 ? 2 : 1;
  return chunks(rows, columns).map((row) => ({
    type: "row", gap: 48, align: "top", children: [...row, row.length < columns && { type: "column", grow: true, children: [] }] }));
}

function setup() {
  const { state, own, done, total, message, notice } = service, symbol = "arrow.down.circle";
  if (state === "none") {
    return { type: "empty", symbol, title: "自动追番", text: "要下载约 115 MB", children: [
      { type: "button", title: "开始使用", onTap: () => aroha.service.install() },
      { type: "button", style: "plain", title: "我已经有 ani-rss", onTap: () => aroha.service.connect() },
      notice && text(notice, "small", "tertiary")] };
  }
  if (state === "failed") {
    return { type: "empty", symbol: "exclamationmark.circle", title: message ?? "出了点问题，请再试一次", children: [
      { type: "button", title: own && done >= total ? "重新启动" : "再试一次", onTap: () => aroha.service.restart() }] };
  }
  const isLoading = state === "installing" && !(total > 0 && done >= total);
  return { type: "empty", symbol, title: "正在准备", text: !isLoading ? "快好了" : total ? `已下载 ${done} MB，共 ${total} MB` : "马上开始下载", children: [
    state === "installing" && { type: "progress", width: 320, value: total ? done / total : 0, track: true }] };
}

function view(page) {
  const isRunning = service.state === "running";
  if (shownFor !== service.own || !(isRunning || service.state === "starting")) return setup();
  const have = new Set(subs.map(subjectOf)), order = { on: 0, ending: 0, paused: 1, done: 2 };
  const inOrder = subs.map((sub) => [order[stateOf(sub)], sub]).sort(([a], [b]) => a - b).map(([, sub]) => sub);
  const ready = readyRows(), count = isRunning ? downloads.filter((task) => !isQueued(task) && subOf(task)).length : 0;
  // 只列还在播的，播完的番不用等新一集。
  const shows = [...schedule?.shows.values() ?? []].filter((show) => !have.has(show.id));
  const wanted = followed.map((work) => shows.find((show) => show.id === work.subject)).filter(Boolean);
  const others = shows.filter((show) => !wanted.includes(show) && !isUpcoming(show)).sort((a, b) => b.watchers - a.watchers);
  return [
    { type: "column", gap: 6, children: [
      { type: "row", gap: 14, children: [
        subs.length > 0 && text([`${subs.length} 部番`, count > 0 && `${count} 集在下载`].filter(Boolean).join(" · "), "body", "secondary", { lines: 1 }), { type: "spacer" },
        service.own && { type: "button", style: "plain", symbol: "folder", label: "打开下载文件夹", onTap: () => aroha.service.openFolder() },
        subs.length > 0 && { type: "button", style: "plain", symbol: "arrow.clockwise", label: "现在就检查新集", busy: isChecking, disabled: !isRunning, onTap: () => checkNow(page) }] },
      service.notice && text(service.notice, "label", "secondary")] },
    ready.length > 0 && section("可以看了", 18, pairs(page, ready)),
    subs.length > 0 && section("已订阅", 22, posterRows(page, inOrder, subscribedCard)),
    wanted.length > 0 && section("在追，还没订阅", 22, posterRows(page, wanted, availableCard)),
    others.length > 0 && { type: "button", style: "more", title: "其他正在播出的番", symbol: showsOthers ? "chevron.up" : "chevron.down", onTap: () => {
      showsOthers = !showsOthers;
      page.redraw();
    } },
    // 每行单独一个零件，滚到了才加载海报。
    others.length > 0 && showsOthers && posterRows(page, others, availableCard),
    !schedule && text("正在播出的番暂时读不到，按 ⌘R 再试", "small", "tertiary"),
  ];
}

aroha.pages.add({ id: "auto", title: "自动追番", symbol: "arrow.down.circle" }, open);
aroha.onPlayback((event) => {
  if (event.type !== "ended" || !event.item || !aroha.service.status().own) return;
  justPlayed.push(event.item);
  tickIn(5000);
});
tickIn(15000);
