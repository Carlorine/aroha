// 字幕翻译。时间永远取自原字幕，AI 只按编号交回文字，对不上的重新问，还不行就留原文。
const TRACK = "translated";
/** 改了提示词或分批办法就加一，旧的结果不再使用。 */
const VERSION = 2;
const WORKERS = 3, FIRST = 6, BATCH = 30, SPARE = 5, BATCH_CHARS = 2400, BEFORE = 6, AFTER = 3;
/** 中文和日文一行放得下的字数，和一次最多问几个反复出现的词。 */
const LINE = 20, TERMS = 6;
/** 系统翻译又快又不花钱，一次多给些。 */
const SYSTEM_FIRST = 20, SYSTEM_BATCH = 100;
const COMMENTS = 1500, COMMENT_BATCH = 60;
/** 连续这么多次回答一行都用不上，就是模型不合适，不再花钱。 */
const USELESS = 6;

const TARGETS = [
  ["zh-Hans", "简体中文", "Simplified Chinese (简体中文)"], ["zh-Hant", "繁体中文", "Traditional Chinese (繁體中文)"],
  ["en", "英语", "English"], ["ja", "日语", "Japanese (日本語)"], ["ko", "韩语", "Korean (한국어)"],
  ["fr", "法语", "French"], ["de", "德语", "German"], ["es", "西班牙语", "Spanish"], ["pt", "葡萄牙语", "Portuguese"],
  ["it", "意大利语", "Italian"], ["ru", "俄语", "Russian"], ["vi", "越南语", "Vietnamese"], ["th", "泰语", "Thai"],
  ["id", "印尼语", "Indonesian"],
].map(([value, label, name]) => ({ value, label, name }));

const RULES = (target) => `You translate film and series subtitles into ${target.name}.

The user sends a JSON object:
- "title": what is being watched.
- "names": names and terms with the translation already used. Always use the same one.
- "terms": words that come back in this film, each with a line it is used in. May be missing.
- "earlier": lines from elsewhere in the film that share words with these, with their translation. Where the words are the same, use the same wording. May be missing.
- "before", "after": neighbouring lines, only for context. Never translate or return them.
- "lines": the lines to translate, by number.

Answer with one JSON object and nothing else:
{"lines": {"12": "translation of line 12", "13": "…"}, "names": {"original name": "translation"}}

Meaning:
- Read "before", "lines" and "after" as one conversation first, and be clear about who speaks to whom. Then translate.
- Many languages leave out who acts. Work it out from particles, verb forms and the lines around it. Whoever is marked as the object is acted on and never acts: 「君を待っていた」 is "I was waiting for you", not "you were waiting". When nobody else is named, feelings, intentions and possible deeds are the speaker's own.
- Several lines are often one sentence, also when no "…" shows it. Translate them so that they read on as one sentence, but keep in each line only what that line says. A line that only leads into the next one must still do so.
- Short replies and set phrases mean what fits this moment: agreeing, giving in, refusing and mocking are different things.
- When a phrase has several meanings, decide from the scene which one is meant, and word the translation so that only this one is understood.
- Where only the picture could tell, choose neutral wording. Add nothing that the original doesn't say. A number keeps its role.

Form:
- Return every number of "lines" exactly once, with the translation of that line only. Never merge, split, move or skip lines. When a sentence runs over several lines, spread its translation over the same lines.
- Write as people talk, short enough to read at a glance, in the tone of the speaker. Keep forms of address, jokes and swearing at the same strength.
- Keep "\\n" only where the translation needs a second line, and only between phrases.
- Songs: translate the meaning. Sound effects and speaker labels in brackets: translate and keep the brackets.
- No notes, explanations or romanisation.
- "names": every one of "terms" with the one translation to use in the whole film, also when it isn't in these lines, except for everyday words. And people, places and special terms that appear in these lines for the first time. Leave it empty when there are none.`;

const COMMENT_RULES = (target) => `You translate viewers' short comments on a video into ${target.name}.

The user sends {"title": "…", "lines": {"1": "…"}}. Answer with one JSON object and nothing else: {"lines": {"1": "translation"}}.
Return every number exactly once. Translate slang and memes by what a viewer would say, as short as the original. No notes.`;

let film = null;
let job = null;
let page = null;
let comments = null;
let chosen = null;
let problem = "";
/** 每次开始和换片都加一，晚到的结果认得出自己过期了。 */
let round = 0;
/** 还有几条弹幕要译，null 是还没数。 */
let left = null;

const setting = (key, fallback) => aroha.settings.get(key) ?? fallback;
/** `key` 分得清是谁译的：系统翻译和 AI 的译文各存各的，互不顶替。 */
const way = (to, system) => ({ ...to, system, key: system ? to.value + ":system" : to.value });
const target = () => way(TARGETS.find((t) => t.value === setting("target")) ?? TARGETS[0], aroha.ai.status().translate === true);
const targetOf = (key) => TARGETS.flatMap((to) => [way(to, false), way(to, true)]).find((to) => to.key === key);
const bilingual = () => setting("bilingual", false) === true;
const withComments = () => setting("comments", false) === true;
const redraw = () => { if (page?.isOpen) page.redraw(); };

/** 53 位散列，只用来认出同一份内容。 */
function hash(text) {
  let a = 0xdeadbeef, b = 0x41c6ce57;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    a = Math.imul(a ^ c, 2654435761);
    b = Math.imul(b ^ c, 1597334677);
  }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
  return (4294967296 * (2097151 & b) + (a >>> 0)).toString(36);
}

const count = (text, pattern) => (text.match(pattern) ?? []).length;
const letters = (text) => count(text, /\p{L}/gu);
const HAN = /\p{Script=Han}/gu, KANA = /[\p{Script=Hiragana}\p{Script=Katakana}]/gu, HANGUL = /\p{Script=Hangul}/gu;

/** 这段文字明显不是目标语言。拿不准时算是。 */
function foreign(text, language) {
  const all = letters(text);
  if (!all) return false;
  const han = count(text, HAN), kana = count(text, KANA), hangul = count(text, HANGUL), asian = han + kana + hangul;
  // 片名、人名和 OK 之类可以原样留下，整句外文不行。
  const sentence = text.split(/\s+/).filter((word) => letters(word) > 1).length >= 4;
  if (language.startsWith("zh")) return kana + hangul > all * 0.25 || (asian === 0 && sentence);
  if (language === "ja") return hangul > all * 0.25 || (asian === 0 && sentence) || (kana === 0 && han > 12);
  if (language === "ko") return han + kana > all * 0.4 || (hangul === 0 && sentence);
  return asian > all * 0.25;
}

/** 从回答里取出对象。有的模型会加代码框或前后加一句话。 */
function parse(text) {
  const from = text.indexOf("{"), to = text.lastIndexOf("}");
  if (from < 0 || to <= from) return null;
  try { return JSON.parse(text.slice(from, to + 1)); } catch { return null; }
}

/**
 * 核对一批回答。`source` 是 [[编号, 原文]]。`alone` 是各不相干的，比如弹幕，不看旁边的。
 * 交回能用的，和要重新问的编号。少了一行时，它的意思多半并进了旁边的行，所以旁边的也重新问。
 */
function check(source, answer, language, alone = false) {
  const lines = answer?.lines && typeof answer.lines === "object" ? answer.lines : {};
  const texts = source.map(([number]) => typeof lines[number] === "string" ? lines[number].replace(/\\n/g, "\n").trim() : "");
  const bad = new Set();
  source.forEach(([, original], i) => {
    const text = texts[i];
    if (!text) {
      for (const near of alone ? [i] : [i - 1, i, i + 1]) if (source[near]) bad.add(near);
      return;
    }
    const twice = !alone && i > 0 && text === texts[i - 1] && original !== source[i - 1][1] && letters(text) > 3;
    if (twice) { bad.add(i - 1); bad.add(i); }
    const same = text === original && original.split(/\s+/).length >= 4 && !language.startsWith("zh");
    if (same || foreign(text, language) || text.length > original.length * 4 + 24) bad.add(i);
  });
  const good = [], again = [];
  source.forEach(([number], i) => bad.has(i) ? again.push(number) : good.push([number, texts[i]]));
  return { good, again };
}

// MARK: 前后一致

/** 出现两次以上、多半要固定译法的词，配一句用到它的原文。像名字的在前，不然会被常用词挤掉。 */
function recurring(cues) {
  const found = new Map();
  for (const { text } of cues) {
    // 片假名和连着它的汉字，三个字以上的汉字词。有空格的语言：句子中间大写的词，和连着的两个长词。
    const japanese = /[\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text);
    const names = japanese ? [...text.match(/[\p{Script=Katakana}ー]{2,}/gu) ?? [], ...(text.match(/[\p{Script=Katakana}ー\p{Script=Han}]{4,}/gu) ?? []).filter((word) => count(word, KANA))]
      : text.match(/(?<=\p{Ll},? )\p{Lu}\p{Ll}{2,}/gu) ?? [];
    const others = japanese ? text.match(/\p{Script=Han}{3,}/gu) ?? []
      : [...text.toLowerCase().matchAll(/(?=(?<!\p{L})(\p{L}{5,} \p{L}{5,})(?!\p{L}))/gu)].map((m) => m[1]);
    for (const word of new Set([...names, ...others])) {
      const known = found.get(word);
      if (known) known.count += 1; else found.set(word, { count: 1, text, isName: names.includes(word) });
    }
  }
  return [...found].filter(([, { count }]) => count > 1)
    .sort((a, b) => b[1].isName - a[1].isName || b[1].count * b[0].length - a[1].count * a[0].length).map(([word, { text }]) => [word, text]);
}

/** 只比文字，不管标点。短句在不同场合意思不同，不要求一样，所以是空的。 */
function wording(text) {
  const bare = text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
  return bare.length + count(bare, HAN) + count(bare, KANA) + count(bare, HANGUL) >= 14 ? bare : "";
}
const mark = (text) => text.trim().match(/(?:[?？]|…|\.{2,}|[!！]|[.。]|)$/u)[0].replace(/\.{2,}/, "…").replace("？", "?").replace("！", "!").replace("。", ".");

/** 另一处同样的长句已经有译文就用它，只换句末的标点。没有就用 `fresh`。 */
function echo(work, i, fresh) {
  const mine = mark(work.cues[i].text);
  for (const j of work.same.get(wording(work.cues[i].text)) ?? []) {
    const text = work.done[j], other = mark(work.cues[j].text);
    if (j === i || text === undefined || text === work.cues[j].text) continue;
    if (other === mine) return text;
    if (/[?…]/.test(mine + other)) continue;
    const end = { "!": "！", ".": "。" }[mine] ?? "";
    return text.replace(/[.。!！]+$/u, "") + (/^(zh|ja)/.test(work.target.value) ? end : mine);
  }
  return fresh;
}

/** 有相同字句的别处的译文。 */
function earlier(work, list) {
  const found = {};
  for (const i of list) {
    const mine = work.words[i];
    if (!mine) continue;
    for (let j = 0; j < work.cues.length && Object.keys(found).length < 8; j++) {
      const other = work.words[j];
      if (other && work.done[j] !== undefined && (mine.includes(other) || other.includes(mine))) found[work.cues[j].text] = work.done[j];
    }
  }
  return Object.keys(found).length ? found : undefined;
}

/** 中文和日文一行放得下就不换行，放不下时在靠中间的标点后面换。各说各的两行不动。 */
function fold(text, language) {
  const parts = text.split(/\s*\n\s*/);
  if (!/^(zh|ja)/.test(language) || parts.some((part) => /^[-–—・♪(（[【]/u.test(part))) return text;
  const whole = parts.reduce((all, part) => all + (/[\x21-\x7E]$/.test(all) && /^[\x21-\x7E]/.test(part) ? " " : "") + part);
  const width = (s) => s.length - count(s, /[\x00-\x7F]/g) / 2;
  if (width(whole) <= LINE) return whole;
  const ends = [...whole.matchAll(/[，。！？；、…,.!?;]+[”’」』）)]*/gu)].map((m) => m.index + m[0].length)
    .filter((at) => width(whole.slice(0, at)) >= 5 && width(whole.slice(at)) >= 5);
  if (!ends.length) return whole;
  const at = ends.reduce((best, one) => Math.abs(one - whole.length / 2) < Math.abs(best - whole.length / 2) ? one : best);
  return whole.slice(0, at) + "\n" + whole.slice(at).trim();
}

const canceled = (work) => work.stopped || work.film !== aroha.player.film;
class Stopped extends Error {}

/** 问一次。拒绝这段内容和写得不对都算没有回答，其他错误往上抛。 */
async function ask(work, rules, content) {
  if (canceled(work)) throw new Stopped();
  let reply = null;
  try {
    const { text } = await aroha.ai.chat({
      messages: [{ role: "system", content: rules }, { role: "user", content: JSON.stringify(content) }], json: true, timeout: 150,
    });
    reply = parse(text);
  } catch (error) {
    if (canceled(work)) throw new Stopped();
    if (!String(error.message).includes("没有接受这段内容")) throw error;
    work.refusal = error.message;
  }
  if (canceled(work)) throw new Stopped();
  return reply;
}

/** 交给系统翻译，一句对一句。`sample` 用来认原文是什么语言。 */
async function askSystem(work, texts, sample) {
  if (canceled(work)) throw new Stopped();
  try {
    const reply = await aroha.ai.translate({ texts, to: work.target.value, sample: sample.slice(0, 4000) });
    if (canceled(work)) throw new Stopped();
    return reply;
  } catch (error) {
    if (canceled(work)) throw new Stopped();
    throw error;
  }
}

function judge(work, good) {
  work.useless = good ? 0 : work.useless + 1;
  if (work.useless >= USELESS) throw new Error(work.refusal || "这个模型没有按要求回答，换一个对话模型试试");
}

// MARK: 字幕

/** 从正在看的地方往后找没译的，后面都译完了再回到开头。在停顿久的地方断开，一句话就不会分到两批，只差几行就完的一起带上。 */
function pick(work) {
  const free = (i) => work.done[i] === undefined && !work.busy.has(i);
  const at = aroha.player.position;
  let from = work.cues.findIndex((cue, i) => cue.end >= at && free(i));
  if (from < 0) from = work.cues.findIndex((_, i) => free(i));
  if (from < 0) return [];
  const { system } = work.target, list = [];
  const size = work.begun ? (system ? SYSTEM_BATCH : BATCH) : system ? SYSTEM_FIRST : FIRST;
  work.begun = true;
  for (let i = from, room = system ? BATCH_CHARS * 4 : BATCH_CHARS; i < work.cues.length && list.length < size && free(i); i++) {
    room -= work.cues[i].text.length;
    if (room < 0 && list.length) break;
    list.push(i);
  }
  const { cues } = work, tail = [];
  for (let i = list[list.length - 1] + 1; i < cues.length && free(i) && tail.length <= SPARE; i++) tail.push(i);
  if (tail.length <= SPARE) return [...list, ...tail];
  const pause = (i) => cues[i + 1].start - cues[i].end;
  const end = list.slice(-Math.ceil(list.length / 3)).reduce((best, i) => pause(i) >= pause(best) ? i : best);
  return list.slice(0, list.indexOf(end) + 1);
}

/** 系统翻译不看上下文。一句分成两行的先接起来，两个人各说一行的分开译。 */
async function translateWithSystem(work, list) {
  const parts = list.map((i) => {
    const lines = work.cues[i].text.split(/\s*\n\s*/);
    return lines.every((line) => /^[-–—・]/u.test(line)) ? lines : [lines.join(" ")];
  });
  const { texts, from } = await askSystem(work, parts.flat(), work.cues.map((cue) => cue.text).join("\n"));
  if (from === work.target.value) throw new Error(`字幕已经是${work.target.label}`);
  let at = 0;
  list.forEach((i, n) => {
    const text = texts.slice(at, at += parts[n].length).join("\n").trim();
    if (!text) work.kept += 1;
    work.done[i] = text ? fold(text, work.target.value) : work.cues[i].text;
  });
  publish(work);
}

async function translate(work, list, tries = 0) {
  if (work.target.system) return translateWithSystem(work, list);
  const cues = work.cues, first = list[0], last = list[list.length - 1], lead = Math.min(BEFORE, first);
  const told = (i) => work.done[i] === undefined ? cues[i].text : `${cues[i].text} → ${work.done[i]}`;
  const around = cues.slice(first - lead, last + AFTER + 1).map((cue) => cue.text).join("\n").toLowerCase();
  // 第一批把整部片子里最常见的一起定下来，以后只问这几行里还没问过的。
  const open = work.terms.filter(([word]) => !Object.hasOwn(work.names, word) && (!work.asked || around.includes(word.toLowerCase()))).slice(0, TERMS);
  // 不在这几行里又没得到译法的，等用到时再问一次。
  work.terms = work.terms.filter((term) => !open.includes(term) || !around.includes(term[0].toLowerCase()));
  work.asked = true;
  const content = {
    title: work.title,
    names: Object.fromEntries(Object.entries(work.names).filter(([name]) => around.includes(name.toLowerCase()))),
    terms: open.length ? Object.fromEntries(open) : undefined,
    earlier: earlier(work, list),
    before: Array.from({ length: lead }, (_, i) => told(first - lead + i)),
    lines: Object.fromEntries(list.map((i) => [i + 1, cues[i].text])),
    after: cues.slice(last + 1, last + 1 + AFTER).map((cue) => cue.text),
  };
  const answer = await ask(work, RULES(work.target), content);
  const { good, again } = check(list.map((i) => [i + 1, cues[i].text]), answer, work.target.value);
  for (const [number, text] of good) {
    const i = number - 1;
    work.done[i] = echo(work, i, fold(text, work.target.value));
    for (const j of work.same.get(work.words[i]) ?? []) {
      const same = work.done[j] === undefined && !work.busy.has(j) ? echo(work, j) : undefined;
      if (same !== undefined) work.done[j] = same;
    }
  }
  for (const [name, text] of Object.entries(answer?.names ?? {})) {
    if (typeof text === "string" && text && name.length <= 40 && text.length <= 40 && !Object.hasOwn(work.names, name)
      && Object.keys(work.names).length < 200) work.names[name] = text;
  }
  judge(work, good.length);
  if (good.length) publish(work);
  if (!again.length) return;
  if (list.length === 1) {
    if (tries < 1) return translate(work, list, tries + 1);
    // 问了几次都不行，这一行留原文。
    work.done[first] = cues[first].text;
    work.kept += 1;
    return;
  }
  const size = Math.max(1, Math.floor(list.length / 3)), rest = again.map((number) => number - 1);
  while (rest.length) {
    // 只把挨着的放在一起，不然上下文会乱。
    let n = 1;
    while (n < size && n < rest.length && rest[n] === rest[n - 1] + 1) n += 1;
    await translate(work, rest.splice(0, n));
  }
}

const lineCount = (work) => work.cues.reduce((n, _, i) => n + (work.done[i] !== undefined ? 1 : 0), 0);
/** 重新翻译时，新的还没到就先用旧的。 */
const lineOf = (work, i) => work.done[i] ?? work.old?.[i];

/** 中文和日文字幕句末不写句号。显示时才去掉，以前存下的也一样。 */
const shown = (text, { target }) => /^(zh|ja)/.test(target.value) ? text.replace(/(?<!。)。$/u, "") : text;

/** 还没译到的地方先放原文，拖到哪里都有字幕看。取消以后也能改显示，所以只看是不是同一部片子。 */
function publish(work) {
  if (work.film !== aroha.player.film) return;
  const both = bilingual();
  const cues = work.cues.map(({ start, end, text }, i) => {
    const done = lineOf(work, i);
    return done === undefined || done === text ? { start, end, text } : { start, end, text: shown(done, work), note: both ? text.replace(/\n/g, " ") : undefined };
  });
  aroha.subtitles.add({
    id: TRACK, title: `${work.target.label} · ${both ? "双语" : work.target.system ? "系统翻译" : "AI 翻译"}`, language: work.target.value, cues, select: work.select,
  });
  work.select = undefined;
  work.shown = true;
  redraw();
}

const recordKey = (id) => `film:${VERSION}:` + hash(id);
/** 影片只记最近一份译完的，和它显示在哪里。 */
const remember = (work) => aroha.cache.set(recordKey(work.film), { result: resultKey(work), target: work.target.key, slot: work.slot });
const resultKey = (work) => `text:${VERSION}:${hash(work.film)}:${work.print}:${work.target.key}`;

/** 存下译到哪里，重开时接着用。 */
async function save(work) {
  try {
    const { cues, names, kept, print, origin } = work, done = { ...work.old, ...work.done };
    const finished = cues.every((_, i) => done[i] !== undefined);
    await aroha.cache.set(resultKey(work), { cues: cues.map((c) => [c.start, c.end, c.text]), done, names, kept, finished, print, origin });
    if (finished) await remember(work);
  } catch (error) { aroha.log("cache: " + error.message); }
}

const makeWork = (id, to) => ({
  film: id, target: to, title: aroha.player.title ?? "", cues: [], done: {}, old: null, names: {}, kept: 0, finished: false,
  busy: new Set(), useless: 0, refusal: "", begun: false, stopped: false, running: false, shown: false, source: null, origin: "", print: "",
  slot: "off", terms: [], words: [], same: new Map(), asked: false,
});

function fill(work, stored) {
  work.cues = stored.cues.map(([start, end, text]) => ({ start, end, text }));
  const { done, names, kept, finished, print, origin } = stored;
  Object.assign(work, { done: { ...done }, names: { ...names }, kept, finished, print, origin });
}

/** `before` 是这部片子上一次的翻译。`again` 是用户要求重新翻译。 */
async function translateSubtitle(work, before, again) {
  // 影片里的字幕要读几分钟，停不下来。取消了就不等它。
  const canceling = new Promise((_, no) => { work.quit = () => no(new Stopped()); });
  const { cues } = await Promise.race([aroha.subtitles.read(work.source), canceling]);
  if (canceled(work)) throw new Stopped();
  work.cues = cues.filter((cue) => cue.text.trim());
  if (!work.cues.length) throw new Error("这条字幕里没有文字");
  work.print = hash(work.cues.map((cue) => `${cue.start} ${cue.text}`).join("\n"));
  const known = before?.target.key === work.target.key ? before : null;
  // 原字幕多出了几行，比如还在识别的，只译新的。
  const redo = again && known?.print === work.print;
  const stored = redo ? undefined : await aroha.cache.get(resultKey(work));
  if (canceled(work)) throw new Stopped();
  if (redo) work.old = known.done;
  else if (stored) fill(work, stored);
  else if (known) {
    const lines = new Map(known.cues.map((cue, i) => [`${cue.start} ${cue.text}`, known.done[i] === cue.text ? undefined : known.done[i]]));
    work.cues.forEach((cue, i) => { const text = lines.get(`${cue.start} ${cue.text}`); if (text !== undefined) work.done[i] = text; });
    work.names = { ...known.names };
  }
  // 只有符号的行不用问。
  work.cues.forEach((cue, i) => { if (!letters(cue.text)) work.done[i] ??= cue.text; });
  work.terms = recurring(work.cues);
  work.words = work.cues.map((cue) => wording(cue.text));
  work.words.forEach((words, i) => { if (words) work.same.set(words, [...work.same.get(words) ?? [], i]); });
  if (stored) publish(work);
  let failure = null;
  const step = async () => {
    const list = failure ? [] : pick(work);
    list.forEach((i) => work.busy.add(i));
    try {
      if (list.length) { await translate(work, list); await save(work); }
      redraw();
    } catch (error) { failure ??= error; } finally { list.forEach((i) => work.busy.delete(i)); }
    return list.length > 0;
  };
  // 第一批短，先等它定下人名。几批一起开始的话，同一个人会有几种译名。
  if (!Object.keys(work.names).length) await step();
  await Promise.all(Array.from({ length: WORKERS }, async () => { while (await step()); }));
  if (work.old) Object.assign(work, { done: { ...work.old, ...work.done }, old: null });
  work.finished = lineCount(work) === work.cues.length;
  if (work.finished) publish(work);
  await save(work);
  if (failure) throw failure;
}

// MARK: 弹幕

/** 不用译的：没有字，笑声和刷屏，本来就是目标语言。 */
function plain(text, language) {
  const bare = text.replace(/[\s\p{P}\p{S}\d]/gu, "");
  if (!letters(bare) || /^(.)\1*$/u.test(bare) || /^[哈呵嘿啊草艹wWｗhH]+$/u.test(bare)) return true;
  const han = count(bare, HAN), kana = count(bare, KANA), hangul = count(bare, HANGUL);
  if (language.startsWith("zh")) return han > 0 && !kana && !hangul;
  if (language === "ja") return kana > 0;
  if (language === "ko") return hangul > 0;
  return language === "en" && /^[\x00-\x7F]+$/.test(bare);
}

/** 每种语言各存各的，换了语言不会拿错。 */
const commentKey = (id, to) => `comments:${VERSION}:${hash(id)}:${to.key}`;

function showComments() {
  if (comments?.film !== aroha.player.film || !Object.keys(comments.done).length) return;
  aroha.danmaku.replace(Object.fromEntries(Object.entries(comments.done).map(([text, done]) => [text, shown(done, comments)])));
}

/** 要译的弹幕，出现多的在前。 */
const wanted = (to) => aroha.danmaku.texts()
  .filter(({ text }) => text.length <= 100 && !plain(text, to.value))
  .sort((a, b) => b.count - a.count).slice(0, COMMENTS).map(({ text }) => text);
const isDone = (work, text) => Object.hasOwn(work.done, text) || work.failed.includes(text);

function missing() {
  if (!withComments()) return 0;
  const known = comments?.target.key === target().key ? comments : null;
  left ??= wanted(target()).filter((text) => !known || !isDone(known, text)).length;
  return left;
}

const makeComments = (id, to, stored) => Object.assign(makeWork(id, to), { done: { ...stored?.done }, failed: [...stored?.failed ?? []] });

/** 以前译成现在这种语言的弹幕直接放上，不发请求。 */
async function recall() {
  const id = aroha.player.film, to = target(), own = round;
  if (!id || !withComments()) return;
  if (comments?.target.key !== to.key) {
    const stored = await aroha.cache.get(commentKey(id, to));
    if (own !== round || !withComments() || target().key !== to.key) return;
    if (stored) comments = makeComments(id, to, stored);
  }
  if (comments?.target.key === to.key) showComments();
  left = null;
  redraw();
}

async function translateComments(work, again) {
  const stored = await aroha.cache.get(commentKey(work.film, work.target));
  if (canceled(work)) throw new Stopped();
  Object.assign(work, { done: { ...stored?.done }, failed: again ? [] : [...stored?.failed ?? []] });
  showComments();
  const list = wanted(work.target).filter((text) => again || !isDone(work, text)), batches = [];
  for (let from = 0; from < list.length; from += COMMENT_BATCH) batches.push(list.slice(from, from + COMMENT_BATCH));
  work.total = list.length;
  for (let texts; (texts = batches.shift());) {
    const batch = texts.map((text, i) => [i + 1, text]);
    const answer = work.target.system
      ? { lines: Object.fromEntries((await askSystem(work, texts, texts.join("\n"))).texts.map((text, i) => [i + 1, text])) }
      : await ask(work, COMMENT_RULES(work.target), { title: work.title, lines: Object.fromEntries(batch) });
    const { good, again: bad } = check(batch, answer, work.target.value, true);
    if (!work.target.system) judge(work, good.length);
    // 一条不合适会让整批被拒绝，分开再问。
    if (!answer && texts.length > 8) {
      const half = Math.ceil(texts.length / 2);
      batches.unshift(texts.slice(0, half), texts.slice(half));
      continue;
    }
    for (const [number, text] of good) work.done[texts[number - 1]] = text.replace(/\s*\n\s*/g, " ");
    // 没译好的留原文，不再问。
    work.failed.push(...bad.map((number) => texts[number - 1]).filter((text) => !isDone(work, text)));
    work.count += texts.length;
    showComments();
    redraw();
    await aroha.cache.set(commentKey(work.film, work.target), { done: work.done, failed: work.failed })
      .catch((error) => aroha.log("cache: " + error.message));
  }
}

// MARK: 开始、取消、换片

const isRunning = () => job?.running === true || comments?.running === true;
/** 换过轨道编号也认得出是同一条字幕。 */
const originOf = (track) => [track.title, track.language, track.external].join("|");

/** `source` 是要翻译的字幕，null 就只译弹幕。 */
async function start(source, again) {
  const id = aroha.player.film, to = target();
  if (isRunning() || !id) return;
  problem = "";
  film = id;
  const own = ++round, tasks = [], works = [], before = job;
  if (source) {
    chosen = source.id;
    job = Object.assign(makeWork(id, to), { source: source.id, origin: originOf(source), running: true, ...place() });
    works.push(job);
    tasks.push(translateSubtitle(job, before, again));
  }
  if (withComments()) {
    comments = Object.assign(makeComments(id, to), { running: true, count: 0, total: 0 });
    works.push(comments);
    tasks.push(translateComments(comments, again));
  }
  redraw();
  const results = await Promise.allSettled(tasks);
  for (const work of works) work.running = false;
  if (own !== round) return;
  // 还没有东西可放就停了，画面上仍是上一次的。
  if (source && !job.shown && before?.shown) job = before;
  left = null;
  const failed = results.map((r) => r.reason).find((reason) => reason && !(reason instanceof Stopped));
  if (failed) problem = failed.message || "没有翻译完，请再试一次";
  redraw();
}

function stop() {
  if (!isRunning()) return;
  for (const work of [job, comments]) if (work) { work.stopped = true; work.quit?.(); }
  aroha.ai.cancel();
}

const ownTrack = () => aroha.subtitles.list().find((track) => track.own === TRACK);
const slotOf = (track) => track.selected ? "primary" : track.secondary ? "secondary" : "off";

/** 用户点了翻译就要看到它，已经显示着的留在原处。 */
function place() {
  const own = ownTrack(), slot = own ? slotOf(own) : "off";
  return slot === "off" ? { slot: "primary", select: "primary" } : { slot };
}

let settling = 0;
/** 记住用户把译文放在哪里、有没有关掉。换片和停用时轨道会消失，那不是用户关的，所以等它停下来，还在列表里才算。 */
function watchSlot() {
  clearTimeout(settling);
  const own = round;
  settling = setTimeout(async () => {
    const track = own === round && ownTrack();
    if (!track || !job?.shown || job.slot === slotOf(track)) return;
    job.slot = slotOf(track);
    if (job.finished) await remember(job).catch((error) => aroha.log("cache: " + error.message));
  }, 500);
}

function leave() {
  stop();
  round += 1;
  film = null; job = null; comments = null; chosen = null; left = null; problem = "";
}

/** 以前译完过的直接放回上次的位置，不发请求。上次关掉了就只列在轨道里。 */
async function restore() {
  const id = aroha.player.film;
  if (!id || id === film) return;
  leave();
  film = id;
  const own = round;
  await recall();
  const record = await aroha.cache.get(recordKey(id));
  const to = record && targetOf(record.target), stored = to && await aroha.cache.get(record.result);
  if (own !== round || !stored?.finished) return;
  job = makeWork(id, to);
  fill(job, stored);
  job.slot = record.slot;
  if (job.slot !== "off") job.select = job.slot;
  publish(job);
}

aroha.onPlayback((event) => {
  if (event.type === "willLoad" || event.type === "ended") leave();
  else if (event.type === "started") restore();
});

aroha.subtitles.onChange(() => { watchSlot(); redraw(); });

// 弹幕比字幕晚到，换一个来源也会重新来过。
aroha.danmaku.onChange(() => { left = null; recall(); redraw(); });

// MARK: 面板

const note = (value) => ({ type: "text", text: value, style: "small", tone: "secondary" });

function progress() {
  const all = job?.running ? job.cues.length : 0, done = all && lineCount(job);
  const words = job?.running && !all ? "正在读取字幕" : done < all ? `已翻译 ${done} / ${all} 句` : comments?.running ? "正在翻译弹幕" : "正在保存";
  const value = done < all || !comments?.running ? done / (all || 1) : comments.count / (comments.total || 1);
  return [
    { type: "progress", value, track: true, label: words },
    { type: "row", children: [
      note(words), { type: "spacer" },
      { type: "button", title: "取消", style: "more", symbol: "xmark", onTap: () => { stop(); redraw(); } },
    ] },
  ];
}

function view() {
  const { chat, translate: system } = aroha.ai.status();
  if (!chat && !system) return note("未填写翻译模型（设置 → AI 服务）");
  const list = aroha.subtitles.list().filter((track) => track.own !== TRACK), usable = list.filter((track) => track.text);
  // 译文放上去以后，原来的字幕就不是选中的了，所以先找译文是从哪条来的。
  const isSource = (track) => job.source === null ? job.origin === originOf(track) : job.source === track.id;
  const source = usable.find((track) => track.id === chosen) ?? (job && usable.find(isSource)) ?? usable.find((track) => track.selected) ?? usable[0];
  const running = isRunning(), to = target();
  const mine = !running && source && job?.cues.length > 0 && job.target.key === to.key && isSource(source);
  const isFinished = mine && job.finished, onlyComments = !running && (!source || isFinished) && missing() > 0;
  const title = onlyComments ? "翻译弹幕" : isFinished ? "重新翻译" : mine && lineCount(job) ? "继续翻译" : "翻译";
  return { type: "column", gap: 12, children: [
    list.length ? {
      type: "select", title: "字幕", disabled: running, selected: source ? String(source.id) : "",
      options: list.map((track) => ({ value: String(track.id), label: track.title || `字幕 ${track.id}`, disabled: !track.text })),
      onChange: (value) => {
        const track = list.find((one) => String(one.id) === value);
        if (track?.text) { chosen = track.id; problem = ""; }
        redraw();
      },
    } : note("没有字幕"),
    list.length > 0 && !source && note("只有图片字幕，无法翻译"),
    { type: "select", title: "翻译成", disabled: running, selected: to.value, options: TARGETS.map(({ value, label }) => ({ value, label })),
      onChange: (value) => { aroha.settings.set("target", value); problem = ""; left = null; recall(); redraw(); } },
    { type: "switch", title: "双语", text: "原文在上", on: bilingual(),
      onChange: (on) => { aroha.settings.set("bilingual", on); if (job?.shown) publish(job); redraw(); } },
    running ? progress() : { type: "button", title, symbol: "character.bubble", disabled: !source && !onlyComments,
      onTap: () => { start(onlyComments ? null : source, isFinished && !onlyComments); } },
    problem ? note(problem) : isFinished && job.kept > 0 && note(`${job.kept} 句未译`),
    { type: "divider" },
    { type: "switch", title: "同时翻译弹幕", on: withComments(), disabled: running,
      onChange: (on) => {
        aroha.settings.set("comments", on);
        left = null;
        if (on) recall(); else aroha.danmaku.replace(null);
        redraw();
      } },
  ] };
}

aroha.subtitles.panel({ title: "翻译" }, (panel) => {
  page = panel;
  panel.show(view);
  // 模块在播放途中才打开时，没有「开始播放」可等。
  return restore();
});
