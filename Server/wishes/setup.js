// For whoever runs the message box of aroha.win:
//   node setup.js list | remove <id> | deploy | token
// The account is the one in ../watch/.env, with the wrangler profile aroha-watch. The token to read with is in the macOS
// keychain (service aroha-wishes). It is not printed, written to a file or given to a program as an argument.
import { spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { parseEnv } from "node:util";

const ADDRESS = "https://wishes.aroha.win/";
const HERE = import.meta.dirname;

const [name, ...options] = process.argv.slice(2);
const step = { list, remove, deploy, token }[name];
if (!step) stop("用法：node setup.js list、remove <编号>、deploy 或 token");
await step();

async function list() {
  const wishes = await (await ask("GET", "")).json();
  console.log(wishes.length ? `共 ${wishes.length} 条留言，新的在前。` : "还没有留言。");
  for (const { id, text, contact } of wishes) {
    console.log(`\n${new Date(id.slice(0, 24)).toLocaleString("zh-CN")}  ${id}\n${text}${contact ? `\n联系方式：${contact}` : ""}`);
  }
}

async function remove() {
  if (!options[0]) stop("请写上编号，编号在 list 里。");
  await ask("DELETE", encodeURIComponent(options[0]));
  console.log("已删除。");
}

function deploy() {
  if (!wrangler(["deploy", ...options])) stop("没有完成。请看上面的报错。");
}

/** Makes a new token. The old one stops working. */
function token() {
  const value = randomBytes(32).toString("hex");
  spawnSync("security", ["-i"], { input: `add-generic-password -U -s aroha-wishes -a READ_TOKEN -w ${value}\n` });
  if (saved() !== value) stop("钥匙串没有存好，已停下，服务器上的没有改。");
  if (!wrangler(["secret", "put", "READ_TOKEN"], value)) stop("服务器上没有设好，请再执行一次。");
}

async function ask(method, path) {
  const value = saved() || stop("钥匙串里没有密钥，请先执行 node setup.js token。");
  const response = await fetch(ADDRESS + path, { method, headers: { Authorization: `Bearer ${value}` } });
  return response.ok ? response : stop(`没有成功，服务器回答 ${response.status}。`);
}

function saved() {
  return spawnSync("security", ["find-generic-password", "-s", "aroha-wishes", "-a", "READ_TOKEN", "-w"], { encoding: "utf8" }).stdout?.trim();
}

function wrangler(args, input) {
  const account = parseEnv(readFileSync(`${HERE}/../watch/.env`, "utf8")).CLOUDFLARE_ACCOUNT_ID;
  if (!/^[0-9a-f]{32}$/.test(account)) stop("../watch/.env 里的账号 ID 不对，已停下。");
  const { status } = spawnSync("npx", ["wrangler@4.177.0", ...args, "--profile", "aroha-watch"], {
    cwd: HERE,
    env: { ...process.env, CLOUDFLARE_ACCOUNT_ID: account },
    input,
    stdio: [input ? "pipe" : "inherit", "inherit", "inherit"],
  });
  return status === 0;
}

function stop(why) {
  console.error(why);
  process.exit(1);
}
