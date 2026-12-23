import { exifInfo, fileName, HEAD_LENGTH, repairJPEG, shotKey } from "./core.js";
import { language, t } from "./strings.js";
import { convert, firstFrame } from "./video.js";

const $ = id => document.getElementById(id);
const GROUP_FILES = 40, GROUP_BYTES = 250 * 1024 * 1024; // of originals: keeps memory in check
const SHEET_LIMIT = 36;

// MARK: Memory across visits

const memory = Object.assign({ done: [], dates: {}, offset: 0, folderSeconds: 0, last: {} }, (() => {
  try { return JSON.parse(localStorage.getItem("rullino")) ?? {}; } catch { return {}; }
})());
const done = new Set(memory.done);
function remember() {
  memory.done = [...done];
  try { localStorage.setItem("rullino", JSON.stringify(memory)); } catch { /* private browsing: just forget */ }
}

// MARK: Waiting for the files

// Safari closes its picker at once, then copies the whole choice to the phone
// and only at the end tells the page. If one file can't be copied, a folder
// arrives empty or not at all. So this screen is up from the first tap.
//
// Safari doesn't say how far the copy is. A folder is always copied whole, so
// the time it took last time is a fair guess; otherwise the bar just moves.
const clock = seconds => `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
let ticking = null, awake = null;
function startWaiting(folder) {
  const usual = folder ? memory.folderSeconds : 0;
  const tick = () => {
    const seconds = Math.floor((Date.now() - pickedAt) / 1000);
    $("waiting-time").textContent = clock(seconds);
    if (!usual) return;
    $("waiting-bar").firstChild.style.width = `${Math.min(95, seconds / usual * 100)}%`;
    $("waiting-estimate").textContent = t(seconds > usual ? "waitingLonger" : "waitingUsual", { time: clock(usual) });
  };
  $("waiting-bar").classList.toggle("unknown", !usual);
  $("waiting-bar").firstChild.style.width = "";
  $("waiting-estimate").textContent = "";
  $("waiting-text").textContent = t(folder ? "waitingText" : "waitingFiles");
  $("waiting-files").hidden = !folder;
  stopWaiting();
  tick();
  ticking = setInterval(tick, 1000);
  $("hint").hidden = true;
  $("waiting").hidden = false;
  awake = navigator.wakeLock?.request("screen").catch(() => null);
}
function stopWaiting() {
  clearInterval(ticking);
  $("waiting").hidden = true;
  awake?.then(lock => lock?.release());
  awake = null;
}
function nothingArrived() {
  $("hint").hidden = false;
  $("hint").scrollIntoView({ block: "center" });
}

// MARK: Where to start again

/** Photos and videos are numbered separately, so each has its own last one. */
function noteLast(saved) {
  for (const { kind, name, date, lost } of saved) {
    const time = lost ? null : +date, before = memory.last[kind];
    if (!before?.date || !time || time >= before.date) memory.last[kind] = { name, date: time };
  }
}
function showLast() {
  const { photo, video } = memory.last;
  const list = [photo && t("lastPhoto", photo), video && t("lastVideo", video)].filter(Boolean).join(", ");
  $("last").hidden = !list;
  $("last").textContent = t("last", { list });
}

// MARK: Reading

/** { key, name, kind, file, date, lost, selected, thumb } sorted by date. */
let shots = [];
let onlyNew = true;
let pickedAt = Date.now();

const byName = (a, b) => a.name.localeCompare(b.name, undefined, { numeric: true });
const sortShots = () => shots.sort((a, b) => a.date - b.date || byName(a, b));
const visible = () => onlyNew ? shots.filter(s => !done.has(s.key)) : shots;
const selected = () => visible().filter(s => s.selected);

async function readShots(files) {
  const wanted = files.filter(f => /\.(jpe?g|avi)$/i.test(f.name) && !f.name.startsWith(".") && f.size > 0);
  if (!wanted.length) { if (files.length) say(t("nothing")); else nothingArrived(); return; }
  $("reading").hidden = false;
  const found = new Map();
  let unreadable = 0;
  for (const [i, file] of wanted.entries()) {
    $("reading-text").textContent = t("reading", { i: i + 1, n: wanted.length });
    $("reading-bar").value = i / wanted.length;
    try {
      const head = new Uint8Array(await file.slice(0, HEAD_LENGTH).arrayBuffer());
      const kind = /avi$/i.test(file.name) ? "video" : "photo", key = await shotKey(head, file.size);
      // The date inside videos is always 2010-06-29, so only the file's own date is useful.
      const inside = kind === "photo" ? exifInfo(head).date : null;
      // A file "modified" after the picker opened is a copy that lost its date.
      const lost = !inside && file.lastModified >= pickedAt;
      found.set(key, { key, kind, file, name: file.name, lost, date: inside ?? new Date(file.lastModified), selected: !done.has(key) });
    } catch { unreadable++; }
  }
  $("reading").hidden = true;

  shots = [...found.values()];
  // Without dates the names still give the order: keep it, one second apart.
  const start = Math.floor(pickedAt / 1000) * 1000;
  shots.filter(s => s.lost).sort(byName).forEach((s, i) => { s.date = new Date(start + i * 1000); });
  for (const s of shots) {
    if (memory.dates[s.key]) { s.date = new Date(memory.dates[s.key]); s.lost = false; }
    else if (!s.lost) s.date = new Date(+s.date + memory.offset);
  }
  sortShots();
  if (unreadable) say(t("unreadable", { n: unreadable }));
  if (!shots.length) return;
  onlyNew = true;
  $("start").hidden = true;
  $("roll").hidden = false;
  scrollTo(0, 0);
  render();
}

// MARK: Thumbnails, one at a time and only when on screen

const queue = [];
let drawing = false;
const watcher = new IntersectionObserver(entries => {
  for (const { isIntersecting, target } of entries) {
    if (!isIntersecting) continue;
    watcher.unobserve(target);
    queue.push(target);
  }
  drawQueue();
}, { rootMargin: "400px" });

async function drawQueue() {
  if (drawing) return;
  drawing = true;
  while (queue.length) {
    const button = queue.shift(), image = button.firstChild;
    if (!button.isConnected) continue;
    try { image.src = await thumbnail(button.shot); image.hidden = false; } catch { /* stays black */ }
  }
  drawing = false;
}

const picture = shot => shot.kind === "photo" ? shot.file : firstFrame(shot.file);

async function thumbnail(shot) {
  if (shot.thumb) return shot.thumb;
  const bitmap = await createImageBitmap(await picture(shot));
  const canvas = document.createElement("canvas");
  canvas.width = 400;
  canvas.height = Math.round(400 * bitmap.height / bitmap.width);
  canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  bitmap.close();
  return shot.thumb = URL.createObjectURL(await toBlob(canvas, "image/jpeg", 0.8));
}

const toBlob = (canvas, type, quality) =>
  new Promise((resolve, reject) => canvas.toBlob(b => b ? resolve(b) : reject(new Error("no image")), type, quality));

// MARK: The roll

function element(tag, className, text) {
  const e = document.createElement(tag);
  if (className) e.className = className;
  if (text) e.textContent = text;
  return e;
}

function render() {
  const list = visible(), grid = $("grid");
  watcher.disconnect();
  queue.length = 0;
  grid.replaceChildren();
  let day = null, group = null;
  for (const shot of list) {
    const title = shot.lost ? t("undated") : shot.date.toLocaleDateString(language, { weekday: "long", day: "numeric", month: "long", year: "numeric" });
    if (title !== day) {
      day = title;
      group = element("div", "day");
      grid.append(element("h2", "", title), group);
    }
    group.append(cell(shot));
  }
  if (!list.length) grid.append(element("p", "empty", t(onlyNew ? "noNew" : "noShots")));

  $("show-new").textContent = t("new", { n: shots.filter(s => !done.has(s.key)).length });
  $("show-all").textContent = t("all", { n: shots.length });
  $("show-new").setAttribute("aria-pressed", onlyNew);
  $("show-all").setAttribute("aria-pressed", !onlyNew);
  $("lost").hidden = !list.some(s => s.lost);
  $("clock").hidden = !memory.offset;
  renderSelection();
}

function renderSelection() {
  const n = selected().length;
  $("save").textContent = n ? t("save", { n }) : t("saveNone");
  $("save").disabled = $("sheet").disabled = !n;
  $("toggle-all").textContent = t(n ? "selectNone" : "selectAll");
}

function cell(shot) {
  const box = element("div", "shot"), open = element("button", "open"), pick = element("button", "pick"), image = element("img");
  const mark = () => { box.classList.toggle("on", shot.selected); pick.setAttribute("aria-pressed", shot.selected); };
  image.alt = "";
  image.hidden = true;
  open.shot = shot;
  open.append(image);
  open.setAttribute("aria-label", t("open", { name: shot.name }));
  open.onclick = () => view(shot);
  pick.setAttribute("aria-label", t("pick", { name: shot.name }));
  pick.onclick = () => { shot.selected = !shot.selected; mark(); renderSelection(); };
  box.append(open);
  if (shot.kind === "video") box.append(element("span", "badge", t("video")));
  if (done.has(shot.key)) box.append(element("span", "badge done", t("done")));
  box.append(pick);
  mark();
  if (shot.thumb) { image.src = shot.thumb; image.hidden = false; } else watcher.observe(open);
  return box;
}

// MARK: One shot

let viewing = null, viewingURL = null;
async function view(shot) {
  viewing = shot;
  $("viewer-date").textContent = shot.lost ? t("undated") : shot.date.toLocaleString(language, { dateStyle: "full", timeStyle: "medium" });
  $("viewer-note").textContent = shot.kind === "video" ? t("videoNote") : "";
  $("viewer-image").removeAttribute("src");
  $("viewer").showModal();
  try {
    const blob = await picture(shot);
    if (viewing !== shot) return;
    viewingURL = URL.createObjectURL(blob);
    $("viewer-image").src = viewingURL;
  } catch { /* stays black */ }
}
$("viewer").onclose = () => { viewing = null; if (viewingURL) URL.revokeObjectURL(viewingURL); viewingURL = null; };

// MARK: Dates

let reference = null;
function askDate(shot) {
  reference = shot;
  $("dates-text").textContent = t("datesText", { name: shot.name });
  $("dates-value").value = fileName(shot.date).replace(/_(\d+)-(\d+)-/, "T$1:$2:");
  $("dates-others").checked = true;
  $("dates-future").checked = false;
  // A lost date says nothing about the camera's clock.
  $("dates-future").parentElement.hidden = shot.lost;
  $("dates").showModal();
}

$("dates-ok").onclick = () => {
  const date = new Date($("dates-value").value);
  if (isNaN(date)) return;
  const shift = date - reference.date, lost = reference.lost, future = !lost && $("dates-future").checked;
  // Shots that kept their date and shots that lost it are wrong for different reasons.
  const moving = $("dates-others").checked ? shots.filter(s => s.lost === lost) : [reference];
  if (future) {
    // Pin what is not being shifted, then use the new offset for future shots.
    for (const s of shots) if (!s.lost && !moving.includes(s)) memory.dates[s.key] = +s.date;
    memory.offset += shift;
  }
  for (const s of moving) {
    s.date = new Date(+s.date + shift);
    s.lost = false;
    memory.dates[s.key] = +s.date;
  }
  remember();
  sortShots();
  $("dates").close();
  render();
};

// MARK: Saving

let stop = null, handOver = null;

async function prepare(shot, progress, signal) {
  const named = (parts, extension, type) => new File(parts, `${fileName(shot.date)}.${extension}`, { type, lastModified: +shot.date });
  if (shot.kind === "video") return named(await convert(shot.file, shot.date, { progress, signal }), "mov", "video/quicktime");
  const original = new Uint8Array(await shot.file.arrayBuffer());
  const readable = async bytes => { (await createImageBitmap(new Blob([bytes], { type: "image/jpeg" }))).close(); return bytes; };
  let bytes;
  try { bytes = await readable(repairJPEG(original, shot.date)); }
  catch { bytes = await readable(original); } // one broken file could make Photos refuse the whole group
  return named([bytes], "jpg", "image/jpeg");
}

/** The camera can take two shots in a second: give each its own name. */
function uniqueNames(files) {
  const used = new Set();
  return files.map(file => {
    let name = file.name;
    for (let n = 2; used.has(name); n++) name = file.name.replace(/(\.\w+)$/, `-${n}$1`);
    used.add(name);
    return name === file.name ? file : new File([file], name, { type: file.type, lastModified: file.lastModified });
  });
}

function groups(list) {
  const result = [];
  let bytes = Infinity;
  for (const shot of list) {
    if (bytes + shot.file.size > GROUP_BYTES || result.at(-1).length >= GROUP_FILES) { result.push([]); bytes = 0; }
    result.at(-1).push(shot);
    bytes += shot.file.size;
  }
  return result;
}

const canShare = files => Boolean(navigator.canShare?.({ files }));

function download(files) {
  for (const file of files) {
    const link = element("a");
    link.href = URL.createObjectURL(file);
    link.download = file.name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 60_000);
  }
}

/** Waits for a tap: iOS only opens its share menu right after one. False if the user gives up. */
function offer(files, signal) {
  return new Promise(resolve => {
    const share = canShare(files), button = $("saving-share");
    button.textContent = t(share ? "shareN" : "downloadN", { n: files.length });
    button.hidden = false;
    signal.addEventListener("abort", () => resolve(false), { once: true });
    handOver = async () => {
      button.disabled = true;
      try {
        if (share) await navigator.share({ files }); else download(files);
        resolve(true);
      } catch (error) {
        // Closing the menu leaves the files ready for another try.
        if (error.name !== "AbortError") say(t("shareFailed", { error: error.message }));
      } finally { button.disabled = false; }
    };
  });
}

async function save() {
  const list = selected(), parts = groups(list), controller = new AbortController(), { signal } = controller;
  let index = 0, handed = 0;
  const failures = [];
  stop = () => controller.abort();
  const lock = await navigator.wakeLock?.request("screen").catch(() => null);
  const bar = $("saving-bar");
  $("saving").showModal();
  try {
    for (const [part, group] of parts.entries()) {
      $("saving-title").textContent = t("preparing");
      $("saving-share").hidden = true;
      bar.hidden = false;
      const ready = [], files = [];
      for (const shot of group) {
        const at = index++, progress = p => { bar.value = (at + p) / list.length; };
        progress(0);
        $("saving-text").textContent = t("preparingText", { i: index, n: list.length });
        try {
          files.push(await prepare(shot, progress, signal));
          ready.push(shot);
        } catch (error) {
          if (!signal.aborted) failures.push(`${shot.name}: ${error.message}`);
        }
        if (signal.aborted) return;
      }
      if (!files.length) continue;
      bar.hidden = true;
      $("saving-title").textContent = t("ready");
      $("saving-text").textContent = parts.length > 1 ? t("readyPart", { part: part + 1, parts: parts.length }) : t("readyText");
      if (!await offer(uniqueNames(files), signal)) return;
      for (const shot of ready) { done.add(shot.key); shot.selected = false; }
      noteLast(ready);
      handed += ready.length;
      remember();
    }
  } finally {
    $("saving").close();
    lock?.release();
    stop = handOver = null;
    render();
    const lines = [];
    if (handed) lines.push(t("finished", { n: handed }));
    if (failures.length) lines.push(t("failed", { n: failures.length }), ...failures.slice(0, 5));
    if (lines.length) say(lines.join("\n\n"));
  }
}

// MARK: Contact sheet: strips of six frames on black film

let sheetFile = null, sheetURL = null;
async function contactSheet() {
  const all = selected(), list = all.slice(0, SHEET_LIMIT);
  const FRAME = 200, STRIP = 1260, HEIGHT = 208, GAP = 18, EDGE = 30, rows = Math.ceil(list.length / 6);
  const canvas = document.createElement("canvas"), c = canvas.getContext("2d");
  canvas.width = (STRIP + EDGE * 2) * 2;
  canvas.height = (rows * (HEIGHT + GAP) - GAP + EDGE * 2) * 2;
  c.scale(2, 2);
  c.fillStyle = "#fff";
  c.fillRect(0, 0, canvas.width, canvas.height);
  for (let row = 0; row < rows; row++) {
    const top = EDGE + row * (HEIGHT + GAP);
    c.fillStyle = "#141211";
    c.fillRect(EDGE, top, STRIP, HEIGHT);
    c.fillStyle = "#fff";
    for (let i = 0; i < 45; i++) for (const y of [top + 6, top + HEIGHT - 15]) {
      c.beginPath(); c.roundRect(EDGE + 7 + i * 28, y, 14, 9, 2); c.fill();
    }
    for (const [i, shot] of list.slice(row * 6, row * 6 + 6).entries()) {
      const x = EDGE + 10 + i * (FRAME + 8), y = top + 20;
      c.fillStyle = "#000";
      c.fillRect(x, y, FRAME, 150);
      try {
        const image = new Image();
        image.src = await thumbnail(shot);
        await image.decode();
        const scale = Math.min(FRAME / image.width, 150 / image.height), w = image.width * scale, h = image.height * scale;
        c.drawImage(image, x + (FRAME - w) / 2, y + (150 - h) / 2, w, h);
      } catch { /* stays black */ }
      c.fillStyle = "#ffbd29";
      c.font = "600 10px ui-monospace, Menlo, monospace";
      c.textAlign = "left";
      c.fillText(row * 6 + i + 1, x, y + 163);
      c.textAlign = "right";
      if (!shot.lost) c.fillText(shot.date.toLocaleDateString(language, { day: "2-digit", month: "2-digit", year: "2-digit" }), x + FRAME, y + 163);
    }
  }
  sheetFile = new File([await toBlob(canvas, "image/png")], `${t("sheet")}.png`, { type: "image/png" });
  sheetURL = URL.createObjectURL(sheetFile);
  $("contact-image").src = sheetURL;
  $("contact").showModal();
  if (all.length > SHEET_LIMIT) say(t("sheetLimit", { n: SHEET_LIMIT }));
}
$("contact").onclose = () => { URL.revokeObjectURL(sheetURL); sheetFile = sheetURL = null; };

// MARK: Wiring

function say(text) {
  $("message-text").textContent = text;
  if (!$("message").open) $("message").showModal();
}

document.documentElement.lang = language;
document.title = t("title");
for (const e of document.querySelectorAll("[data-t]")) e.textContent = t(e.dataset.t);
for (const e of document.querySelectorAll("[data-close]")) e.onclick = () => e.closest("dialog").close();
$("install").hidden = !/iPhone|iPad/.test(navigator.userAgent) || navigator.standalone === true;

for (const id of ["folder", "files"]) {
  const input = $(id);
  // Emptied only now: until then the page may need its hold on the files.
  input.onclick = () => { pickedAt = Date.now(); input.value = ""; startWaiting(id === "folder"); };
  input.onchange = () => {
    stopWaiting();
    if (id === "folder" && input.files.length) { memory.folderSeconds = Math.max(1, Math.round((Date.now() - pickedAt) / 1000)); remember(); }
    readShots([...input.files]);
  };
  input.oncancel = () => { stopWaiting(); nothingArrived(); };
}
$("waiting-back").onclick = stopWaiting; // shots that arrive later are still shown
$("back").onclick = () => {
  for (const s of shots) if (s.thumb) URL.revokeObjectURL(s.thumb);
  shots = [];
  showLast();
  $("roll").hidden = true;
  $("start").hidden = false;
};
$("show-new").onclick = () => { onlyNew = true; render(); };
$("show-all").onclick = () => { onlyNew = false; render(); };
$("toggle-all").onclick = () => {
  const on = !selected().length;
  for (const s of visible()) s.selected = on;
  render();
};
$("clear-clock").onclick = () => {
  for (const s of shots) if (!s.lost) memory.dates[s.key] = +s.date;
  memory.offset = 0;
  remember();
  render();
};
$("fix-lost").onclick = () => askDate(shots.find(s => s.lost));
$("viewer-fix").onclick = () => { const shot = viewing; $("viewer").close(); askDate(shot); };
$("save").onclick = save;
$("saving-share").onclick = () => handOver?.();
$("saving-stop").onclick = () => stop?.();
$("saving").oncancel = event => { event.preventDefault(); stop?.(); };
$("sheet").onclick = () => contactSheet().catch(error => say(error.message));
$("contact-share").onclick = async () => {
  if (!canShare([sheetFile])) return download([sheetFile]);
  try { await navigator.share({ files: [sheetFile] }); } catch (error) {
    if (error.name !== "AbortError") say(t("shareFailed", { error: error.message }));
  }
};

showLast();
navigator.storage?.persist?.().catch(() => {});
navigator.serviceWorker?.register("sw.js").catch(() => {});
