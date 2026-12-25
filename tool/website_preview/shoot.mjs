// 把網站（website/）照一般視窗大小捲到每一段拍下來，看版面有沒有壞、主控台有沒有錯。
//
//   node tool/website_preview/shoot.mjs <輸出資料夾> [desktop,mobile]
//
// 自己開一個 http 伺服器與無頭 Chrome（都用這次挑的空連接埠，同一台電腦上別的預覽與
// 瀏覽器不會被接到）；每一段存成 <尺寸>-<序號>-<名稱>.png，
// 主控台的錯誤印在最後。短片在拍之前停在封面（不等它播）。
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync, mkdtempSync, readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join, dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const [outDir, sizesArg = 'desktop,mobile'] = process.argv.slice(2);
if (!outDir) {
  console.error('用法：node tool/website_preview/shoot.mjs <輸出資料夾> [desktop,mobile]');
  process.exit(1);
}
mkdirSync(outDir, { recursive: true });
const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../website');
// 各系統預設的 Chrome 與 Python；裝在別處時用環境變數 CHROME、PYTHON 指定。
const windows = process.platform === 'win32';
const chromePath = process.env.CHROME ?? {
  win32: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
  darwin: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
}[process.platform] ?? 'google-chrome';
const python = process.env.PYTHON ?? (windows ? 'python' : 'python3');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// 向系統要一個現在沒人用的連接埠。
const freePort = () => new Promise((res, rej) => {
  const probe = createServer();
  probe.on('error', rej);
  probe.listen(0, '127.0.0.1', () => { const { port } = probe.address(); probe.close(() => res(port)); });
});

const httpPort = await freePort();
const server = spawn(python, ['-I', '-m', 'http.server', String(httpPort), '--bind', '127.0.0.1', '--directory', root], { stdio: 'ignore' });
// Chrome 自己挑偵錯連接埠，寫在這次新開的設定資料夾的 DevToolsActivePort，只連這一個。
const profile = mkdtempSync(join(tmpdir(), 'nr-shoot-'));
const chrome = spawn(chromePath, ['--remote-debugging-port=0', `--user-data-dir=${profile}`, '--headless=new', '--hide-scrollbars', '--no-first-run', 'about:blank'], { stdio: 'ignore' });
// 不管正常拍完、拍到一半出錯還是下面主動停下，離開時都收掉這兩個程序。
process.on('exit', () => { chrome.kill(); server.kill(); });
const stop = (message) => { console.error(message); process.exit(1); };

async function serverReady() {
  for (let i = 0; i < 60; i++) {
    if (server.exitCode !== null) stop('網站伺服器沒起來');
    try {
      if ((await fetch(`http://127.0.0.1:${httpPort}/index.html`)).ok) return;
    } catch (_) {}
    await sleep(250);
  }
  stop('網站伺服器沒起來');
}

async function connect() {
  for (let i = 0; i < 60; i++) {
    if (chrome.exitCode !== null) stop('chrome 沒起來');
    try {
      const cdpPort = readFileSync(join(profile, 'DevToolsActivePort'), 'utf8').split('\n')[0].trim();
      const list = await (await fetch(`http://127.0.0.1:${cdpPort}/json`)).json();
      const page = list.find((t) => t.type === 'page');
      if (page) return page.webSocketDebuggerUrl;
    } catch (_) {}
    await sleep(250);
  }
  stop('chrome 沒起來');
}

await serverReady();

const ws = new WebSocket(await connect());
ws.onclose = () => stop('chrome 斷線了');
await new Promise((r) => (ws.onopen = r));
let id = 0;
const pending = new Map();
const errors = [];
ws.onmessage = (m) => {
  const d = JSON.parse(m.data);
  if (d.id && pending.has(d.id)) { pending.get(d.id)(d); pending.delete(d.id); }
  if (d.method === 'Runtime.exceptionThrown') errors.push(d.params.exceptionDetails.exception?.description ?? d.params.exceptionDetails.text);
  if (d.method === 'Log.entryAdded' && d.params.entry.level === 'error') errors.push(`${d.params.entry.text} ${d.params.entry.url ?? ''}`);
};
const send = (method, params = {}) => new Promise((res, rej) => { const i = ++id; pending.set(i, (d) => (d.error ? rej(new Error(method + ': ' + d.error.message)) : res(d.result))); ws.send(JSON.stringify({ id: i, method, params })); });
const evalJs = async (expr) => (await send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true })).result.value;

const sizes = { desktop: { width: 1440, height: 900, dpr: 1, mobile: false }, mobile: { width: 390, height: 844, dpr: 2, mobile: true } };
// 要拍的捲動位置：開頭、每個功能、書源那段、下載。
const stops = `(() => {
  const y = (e, k = 0.18) => e.getBoundingClientRect().top + scrollY - innerHeight * k;
  const out = [['hero', 0]];
  document.querySelectorAll('.feature, .source-note').forEach((e, i) => out.push([(e.querySelector('h2')?.textContent ?? 'f' + i).slice(0, 8), y(e)]));
  out.push(['download', document.documentElement.scrollHeight - innerHeight]);
  return out;
})()`;

await send('Page.enable');
await send('Runtime.enable');
await send('Log.enable');
for (const sz of sizesArg.split(',')) {
  const S = sizes[sz];
  await send('Emulation.setDeviceMetricsOverride', { width: S.width, height: S.height, deviceScaleFactor: S.dpr, mobile: S.mobile });
  await send('Page.navigate', { url: `http://127.0.0.1:${httpPort}/index.html` });
  await sleep(2500);
  const list = await evalJs(stops);
  for (const [n, [name, y]] of list.entries()) {
    await evalJs(`document.documentElement.style.scrollBehavior='auto'; scrollTo(0, ${Math.round(y)}); document.querySelectorAll('video').forEach((v) => v.pause()); 0`);
    await sleep(1300);
    const shot = await send('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(outDir, `${sz}-${String(n).padStart(2, '0')}-${name}.png`), Buffer.from(shot.data, 'base64'));
  }
  console.log('完成', sz, list.length, '張');
}
console.log(errors.length ? `主控台錯誤：\n${errors.join('\n')}` : '主控台沒有錯誤');
process.exit(0);
