// Drives the web app in Chromium against a made-up camera card.
// node Tests/web/e2e.mjs [folder for screenshots]   (needs playwright, ffmpeg and ffprobe)
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, utimesSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { extname, join } from "node:path";
import { exifInfo } from "../../docs/core.js";

const { chromium, devices } = createRequire(import.meta.url)("playwright");
const shotsTo = process.argv[2], dir = mkdtempSync(join(tmpdir(), "rullino-")), dcim = join(dir, "DCIM");
mkdirSync(dcim);

// MARK: The card
const ffmpeg = (...args) => execFileSync("ffmpeg", ["-v", "error", "-y", ...args]);
const at = (name, date) => utimesSync(join(dcim, name), date, date);
["orange", "teal", "purple", "olive", "firebrick"].forEach((color, i) => {
  const name = `PICT000${i}.jpg`;
  ffmpeg("-f", "lavfi", "-i", `testsrc2=s=1440x1080,drawbox=c=${color}:t=fill:h=500`, "-frames:v", "1", join(dcim, name));
  at(name, new Date(2026, 4, 1 + (i >> 1), 10, i, 0));
});
writeFileSync(join(dcim, "PICT0009.jpg"), "not a photo"); at("PICT0009.jpg", new Date(2026, 4, 3, 9, 0, 0));
writeFileSync(join(dcim, "._PICT0001.jpg"), "x");

// 40 real frames for 2 s of sound, listed as 60 in the index only: like the camera's.
const video = join(dcim, "MOVI0000.avi");
ffmpeg("-f", "lavfi", "-i", "testsrc2=s=1440x1080:r=20:d=2", "-f", "lavfi", "-i", "sine=440:r=16000:d=2",
  "-c:v", "mjpeg", "-q:v", "4", "-pix_fmt", "yuvj422p", "-c:a", "pcm_s16le", "-ac", "1", "-shortest", video);
{
  const b = readFileSync(video), strh = b.indexOf("vidsMJPG"), idx = b.lastIndexOf("idx1");
  b.writeUInt32LE(1, strh + 20); b.writeUInt32LE(30, strh + 24);
  const entries = [];
  let frame = 0;
  for (let e = idx + 8; e < idx + 8 + b.readUInt32LE(idx + 4); e += 16) {
    const entry = b.subarray(e, e + 16);
    entries.push(entry);
    if (entry.toString("latin1", 2, 4) === "dc" && frame++ % 2) entries.push(entry);
  }
  const index = Buffer.concat(entries), size = Buffer.alloc(4);
  size.writeUInt32LE(index.length);
  const out = Buffer.concat([b.subarray(0, idx + 4), size, index]);
  out.writeUInt32LE(out.length - 8, 4);
  writeFileSync(video, out);
}
at("MOVI0000.avi", new Date(2026, 4, 2, 18, 30, 0));

// MARK: The page
const root = new URL("../../docs/", import.meta.url).pathname;
const types = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".webmanifest": "application/manifest+json" };
const server = createServer((q, r) => {
  const path = q.url === "/" ? "index.html" : q.url.slice(1);
  try { const body = readFileSync(join(root, path)); r.writeHead(200, { "content-type": types[extname(path)] }); r.end(body); } catch { r.writeHead(404); r.end(); }
}).listen(0);
const url = `http://localhost:${server.address().port}/`;
const browser = await chromium.launch();
const context = await browser.newContext({ ...devices["iPhone 15"], locale: "it-IT", acceptDownloads: true });
const page = await context.newPage(), errors = [];
page.on("pageerror", e => errors.push(e.message));
page.on("console", m => { if (m.type() === "error") errors.push(m.text()); });
// Stands in for the iPhone's share menu: closed the first time, accepted the second.
await page.addInitScript(() => {
  window.shares = [];
  navigator.canShare = () => true;
  navigator.share = async ({ files }) => {
    if (!navigator.userActivation.isActive) throw new DOMException("no tap", "NotAllowedError");
    window.shares.push(files);
    if (window.shares.length === 1) throw new DOMException("closed", "AbortError");
  };
});
const picture = async name => { if (shotsTo) { await page.waitForTimeout(400); await page.screenshot({ path: join(shotsTo, `${name}.png`) }); } };
const received = async (from = 1) => {
  const files = await page.evaluate(i => Promise.all((window.shares[i] ?? []).map(async f => {
    const b = new Uint8Array(await f.arrayBuffer());
    let s = ""; for (let k = 0; k < b.length; k += 32768) s += String.fromCharCode(...b.subarray(k, k + 32768));
    return { name: f.name, type: f.type, date: f.lastModified, data: btoa(s) };
  })), from);
  return files.map(f => ({ ...f, data: Buffer.from(f.data, "base64") }));
};

try {
  await page.goto(url);
  await picture("1-inizio");
  // Something is always on screen while the phone copies, and when nothing arrives.
  const tap = async button => (await Promise.all([page.waitForEvent("filechooser"), page.locator(button).click()]))[0];
  await tap("#folder");
  await page.waitForFunction(() => document.querySelector("#waiting-time").textContent === "0:01");
  assert.ok(await page.locator("#waiting-bar.unknown").isVisible()); // first time: no idea how long
  await picture("1b-attesa");
  await page.locator("#folder").dispatchEvent("cancel");
  assert.deepEqual([await page.locator("#waiting").isVisible(), await page.locator("#hint").isVisible()], [false, true]);
  assert.ok(await page.locator("#hint").evaluate(e => { const r = e.getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; }));
  await picture("1c-avviso");
  await tap("#folder");
  await tap("#waiting-files"); // straight on to single files
  assert.equal(await page.locator("#waiting-files").isVisible(), false);
  await picture("1e-attesa-file");
  await page.click("#waiting-back");
  await (await tap("#folder")).setFiles(dcim);
  await page.waitForSelector(".shot");
  assert.deepEqual([await page.locator("#waiting").isVisible(), await page.locator("#hint").isVisible()], [false, false]);
  assert.equal(await page.locator(".shot").count(), 7);
  assert.equal(await page.locator("#lost").isVisible(), false);
  await page.waitForFunction(() => document.querySelectorAll(".shot img[src]").length === 6);
  await picture("2-rullino");

  // Contact sheet
  await page.click("#sheet");
  await page.waitForSelector("#contact[open]");
  await picture("3-provino");
  await page.click("#contact [data-close]");

  // The clock was a day and an hour behind: fix the first, the others follow.
  await page.locator(".shot .open").first().click();
  await picture("4-scatto");
  await page.click("#viewer-fix");
  assert.equal(await page.inputValue("#dates-value"), "2026-05-01T10:00");
  await page.fill("#dates-value", "2026-05-02T11:00");
  await page.locator("#dates-future").check();
  await picture("5-date");
  await page.click("#dates-ok");

  await page.click("#save");
  await page.waitForSelector("#saving-share:not([hidden])", { timeout: 120_000 });
  await picture("6-pronti");
  await page.click("#saving-share"); // closed: still offered
  assert.ok(await page.locator("#saving-share").isVisible());
  await page.click("#saving-share");
  await page.waitForSelector("#message[open]");
  await picture("7-fatto");
  assert.match(await page.textContent("#message-text"), /PICT0009/); // unreadable: reported, not handed over
  await page.click("#message [data-close]");

  const files = await received();
  assert.deepEqual(files.map(f => f.name), ["2026-05-02_11-00-00.jpg", "2026-05-02_11-01-00.jpg", "2026-05-03_11-02-00.jpg",
    "2026-05-03_11-03-00.jpg", "2026-05-03_19-30-00.mov", "2026-05-04_11-04-00.jpg"]);
  assert.deepEqual(exifInfo(files[0].data).date, new Date(2026, 4, 2, 11));

  const mov = join(dir, "out.mov");
  writeFileSync(mov, files[4].data);
  const probe = JSON.parse(execFileSync("ffprobe", ["-v", "error", "-of", "json", "-count_frames", "-show_streams", "-show_format", mov]));
  const [v, a] = probe.streams;
  console.log(v.codec_name, v.profile, `${v.width}x${v.height}`, v.r_frame_rate, v.nb_read_frames, v.duration, "|", a.codec_name, a.sample_rate, a.channels, a.duration, "|", JSON.stringify(probe.format.tags));
  assert.deepEqual([v.codec_name, v.width, v.height, v.r_frame_rate, v.nb_read_frames], ["h264", 1440, 1080, "30/1", "60"]);
  assert.deepEqual([a.codec_name, a.sample_rate, a.channels], ["pcm_s16le", "16000", 1]);
  assert.ok(Math.abs(v.duration - 2) < 0.01 && Math.abs(a.duration - 2) < 0.1);
  assert.equal(new Date(probe.format.tags["com.apple.quicktime.creationdate"].replace(/(\d\d)$/, ":$1")).getTime(), new Date(2026, 4, 3, 19, 30).getTime());
  assert.equal(execFileSync("ffmpeg", ["-v", "error", "-xerror", "-i", mov, "-f", "null", "-"]).toString(), "");
  const sound = file => execFileSync("ffmpeg", ["-v", "error", "-i", file, "-map", "0:a", "-f", "s16le", "-"]);
  assert.deepEqual(sound(mov), sound(video));
  if (shotsTo) ffmpeg("-i", mov, "-vf", "select=eq(n\\,45)", "-frames:v", "1", join(shotsTo, "frame.png"));

  // Next time the page says where to start again, photos and videos apart.
  assert.equal(await page.locator("#last").isVisible(), false);
  await page.click("#back");
  assert.match(await page.textContent("#last"), /foto PICT0004\.jpg, video MOVI0000\.avi/);
  await picture("1f-ultimi");

  // The second time there is an estimate, for the folder only.
  await page.evaluate(() => { const m = JSON.parse(localStorage.rullino); if (!m.folderSeconds) throw Error("not timed"); m.folderSeconds = 2; localStorage.rullino = JSON.stringify(m); });
  await page.reload();
  await tap("#folder");
  await page.waitForFunction(() => document.querySelector("#waiting-bar i").style.width === "50%");
  assert.match(await page.textContent("#waiting-estimate"), /Stima.* 0:02/);
  await picture("1d-stima");
  await page.waitForFunction(() => document.querySelector("#waiting-bar i").style.width === "95%" && document.querySelector("#waiting-estimate").textContent.startsWith("Più"));
  await tap("#waiting-files");
  assert.ok(await page.locator("#waiting-bar.unknown").isVisible());

  // Plugged in again: only the broken one is left, and the clock fix is remembered.
  await page.reload();
  await page.setInputFiles("#folder", dcim);
  await page.waitForSelector(".shot");
  assert.equal(await page.locator(".shot").count(), 1);
  assert.ok(await page.locator("#clock").isVisible());
  await page.click("#show-all");
  assert.equal(await page.locator(".badge.done").count(), 6);

  // Cancelling a save marks nothing as saved.
  await page.click("#toggle-all"); // the new one was already selected: this deselects
  await page.click("#toggle-all");
  await page.evaluate(() => localStorage.removeItem("rullino"));
  await page.click("#save");
  await page.click("#saving-stop");
  await page.waitForSelector("#saving:not([open])", { state: "attached" });
  assert.equal(await page.evaluate(() => localStorage.getItem("rullino")), null);

  // Copies that lost their dates are noticed and ordered by name.
  const now = new Date(Date.now() + 5000);
  for (const n of ["PICT0000.jpg", "PICT0001.jpg", "PICT0002.jpg"]) at(n, now);
  await page.reload();
  await page.setInputFiles("#files", ["PICT0002.jpg", "PICT0000.jpg", "PICT0001.jpg"].map(n => join(dcim, n)));
  await page.waitForSelector("#lost:not([hidden])");
  await picture("8-senza-data");
  await page.click("#fix-lost");
  await page.fill("#dates-value", "2026-01-01T08:00");
  await page.click("#dates-ok");
  assert.equal(await page.locator("#lost").isVisible(), false);
  assert.deepEqual(await page.locator(".shot .open").evaluateAll(l => l.map(e => e.shot.name + e.shot.date.getSeconds())), ["PICT0000.jpg0", "PICT0001.jpg1", "PICT0002.jpg2"]);

  // Offline
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  server.close(); server.closeAllConnections();
  await page.reload();
  assert.ok(await page.locator("#start h1").textContent());

  assert.deepEqual(errors, []);
  console.log("ok");
} finally { await browser.close(); server.close(); }
