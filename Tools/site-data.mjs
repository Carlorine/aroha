// Files that are built once a day and only live on aroha.win. Shared by build-schedule.mjs and build-ratings.mjs.
import { mkdir, rename, writeFile } from "node:fs/promises";
import { dirname } from "node:path";

const agent = "asashiki/Aroha (https://github.com/asashiki/aroha)";
const hour = 3600000, day = 24 * hour;

export const wait = (ms) => new Promise((done) => setTimeout(done, ms));

/** null for a 404: Bangumi hides some entries from visitors. */
export async function json(url) {
  for (let attempt = 1; ; attempt++) {
    try {
      const r = await fetch(url, { headers: { "User-Agent": agent, Accept: "application/json" }, signal: AbortSignal.timeout(60000) });
      if (r.status === 404) return null;
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      return await r.json();
    } catch (e) {
      if (attempt === 3) throw new Error(`${url}: ${e.message}`);
      await wait(attempt * 2000);
    }
  }
}

/** Writes what `build(previous)` makes to `out`. The file at `published` is kept while it is younger than 20 hours, and
 *  up to 8 days when the build fails. After that the run fails too, and the file still stays. */
export async function publish(out, published, build) {
  const previous = published ? await json(published).catch(() => null) : null;
  const age = previous?.schema === 1 ? Date.now() - Date.parse(previous.updated) : Infinity;
  // Renamed into place, so a run that is cut off never leaves half a file to publish.
  async function save(content) {
    await mkdir(dirname(out), { recursive: true });
    await writeFile(`${out}.tmp`, JSON.stringify(content));
    await rename(`${out}.tmp`, out);
  }
  // Before building: a run that fails or runs out of time must not take the published file offline.
  if (previous) await save(previous);
  if (age < 20 * hour) return;
  try {
    await save({ schema: 1, updated: new Date().toISOString(), ...(await build(previous)) });
  } catch (e) {
    if (!(age < 8 * day)) throw e;
    console.log(`::warning::kept the file from ${previous.updated}: ${e.message}`);
  }
}
