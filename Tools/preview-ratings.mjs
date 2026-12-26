// Shows ratings that aren't published yet in an app on this Mac: puts them where the module keeps what it has read.
//
//   node Tools/preview-ratings.mjs <folder of build-ratings.mjs> [<caches folder>]
//
// They count as new for 30 days. To go back, delete the folder that is printed.
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

const [folder, caches = join(homedir(), "Library/Caches/Aroha/Modules")] = process.argv.slice(2);
// The same names as ScriptCache.swift.
const out = join(caches, "aroha.ratings.cache"), at = Date.now() + 30 * 86400000;
const read = async (name) => JSON.parse(await readFile(join(folder, `${name}.json`), "utf8"));
await mkdir(out, { recursive: true });
for (const name of ["index", ...(await read("index")).files]) {
  await writeFile(join(out, `${createHash("sha256").update(name).digest("hex")}.json`), JSON.stringify({ at, data: await read(name) }));
}
console.log(out);
