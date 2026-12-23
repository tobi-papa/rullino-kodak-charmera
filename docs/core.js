// Port of Sources/RullinoCore: reads and repairs the Charmera's files.
// No DOM here, so it also runs in Node for the tests.

const ascii = (b, from, to) => String.fromCharCode(...b.subarray(from, to));
const bytesOf = text => Uint8Array.from(text, c => c.charCodeAt(0));
const pad = (n, width = 2) => String(n).padStart(width, "0");

export function concat(...parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
}

// MARK: Dates

/** Accepts any six numbers, whatever separates them. */
export function parseDate(text) {
  const n = text.split(/[^0-9]+/).filter(Boolean).slice(0, 6).map(Number);
  if (n.length !== 6 || n[0] < 1990 || n[1] < 1 || n[1] > 12 || n[2] < 1 || n[2] > 31 || n[3] > 23 || n[4] > 59 || n[5] > 60) return null;
  return new Date(n[0], n[1] - 1, n[2], n[3], n[4], n[5]);
}

export const formatDate = d =>
  `${pad(d.getFullYear(), 4)}:${pad(d.getMonth() + 1)}:${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;

/** Sorts chronologically even when sorted by name. */
export const fileName = d => formatDate(d).replaceAll(":", "-").replace(" ", "_");

// MARK: Identity

export const HEAD_LENGTH = 128 * 1024;

/** Same key as the Mac app: the camera reuses file names, so shots are known by content. */
export async function shotKey(head, size) {
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", head));
  return Array.from(hash.subarray(0, 16), b => b.toString(16).padStart(2, "0")).join("") + "-" + size;
}

// MARK: JPEG and EXIF

/** `head` may be just the beginning of the file. */
export function exifInfo(head) {
  const { tiff } = segments(head);
  const parsed = tiff && parseTIFF(tiff);
  if (!parsed) return { date: null };
  const candidates = [0x9003, 0x9004].map(tag => parsed.exif.find(e => e.tag === tag))
    .concat(parsed.ifd0.find(e => e.tag === 0x0132)).filter(Boolean);
  for (const { value } of candidates) {
    const end = value.indexOf(0);
    const date = parseDate(ascii(value, 0, end < 0 ? value.length : end));
    if (date) return { date };
  }
  return { date: null };
}

/** Rebuilds the EXIF block from its readable tags; the compressed image is never touched. */
export function repairJPEG(b, date) {
  if (b.length <= 4 || b[0] !== 0xFF || b[1] !== 0xD8) throw new Error("not a JPEG");
  const found = segments(b);
  const parsed = found.tiff && parseTIFF(found.tiff);
  const big = parsed?.big ?? false;
  const stamp = bytesOf(formatDate(date) + "\0");
  const text = tag => ({ tag, type: 2, count: stamp.length, value: stamp });
  const long = (tag, n) => ({ tag, type: 4, count: 1, value: u32(n, big) });
  const merge = (list, added, dropped) =>
    list.filter(e => !dropped.includes(e.tag) && !added.some(a => a.tag === e.tag)).concat(added);

  // Pointers and blobs whose offsets can't survive a rebuild are dropped.
  const ifd0 = merge(parsed?.ifd0 ?? [], [text(0x0132)], [0x8769, 0x8825, 0x0201, 0x0202]);
  const exif = merge(parsed?.exif ?? [], [text(0x9003), text(0x9004),
    ...(found.size ? [long(0xA002, found.size.width), long(0xA003, found.size.height)] : [])], [0x927C, 0xA005]);

  const payload = concat(bytesOf("Exif\0\0"), buildTIFF(ifd0, exif, big));
  if (payload.length + 2 > 0xFFFF) throw new Error("EXIF too large");
  const parts = [Uint8Array.of(0xFF, 0xD8, 0xFF, 0xE1), u16(payload.length + 2, true), payload];
  let cursor = 2;
  for (const [from, to] of found.exifSegments) { parts.push(b.subarray(cursor, from)); cursor = to; }
  return concat(...parts, b.subarray(cursor));
}

function segments(b) {
  const out = { tiff: null, exifSegments: [], size: null };
  if (b.length <= 4 || b[0] !== 0xFF || b[1] !== 0xD8) return out;
  let p = 2;
  while (p + 4 <= b.length && b[p] === 0xFF) {
    const marker = b[p + 1];
    if (marker === 0xFF) { p += 1; continue; }
    if (marker === 0xDA || marker === 0xD9) break;
    const length = b[p + 2] << 8 | b[p + 3], end = p + 2 + length;
    if (length < 2 || end > b.length) break;
    if (marker === 0xE1 && length >= 8 && ascii(b, p + 4, p + 8) === "Exif") {
      out.exifSegments.push([p, end]);
      out.tiff ??= b.subarray(p + 10, end);
    }
    if (marker >= 0xC0 && marker <= 0xCF && ![0xC4, 0xC8, 0xCC].includes(marker) && length >= 7) {
      out.size = { width: b[p + 7] << 8 | b[p + 8], height: b[p + 5] << 8 | b[p + 6] };
    }
    p = end;
  }
  return out;
}

const TYPE_SIZE = { 1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8 };

function parseTIFF(t) {
  if (t.length < 14) return null;
  const order = ascii(t, 0, 2);
  if (order !== "II" && order !== "MM") return null;
  const big = order === "MM", view = new DataView(t.buffer, t.byteOffset, t.length);
  // Entries pointing outside the block are dropped, the rest is kept.
  const directory = offset => {
    const entries = [];
    if (offset < 8 || offset + 2 > t.length) return entries;
    const n = view.getUint16(offset, !big);
    for (let i = 0; i < n; i++) {
      const e = offset + 2 + i * 12;
      if (e + 12 > t.length) break;
      const type = view.getUint16(e + 2, !big), count = view.getUint32(e + 4, !big), size = (TYPE_SIZE[type] ?? 0) * count;
      if (!size) continue;
      const start = size <= 4 ? e + 8 : view.getUint32(e + 8, !big);
      if (start + size > t.length) continue;
      entries.push({ tag: view.getUint16(e, !big), type, count, value: t.slice(start, start + size) });
    }
    return entries;
  };
  const ifd0 = directory(view.getUint32(4, !big));
  const pointer = ifd0.find(e => e.tag === 0x8769 && e.value.length === 4);
  return { big, ifd0, exif: pointer ? directory(new DataView(pointer.value.buffer).getUint32(0, !big)) : [] };
}

function buildTIFF(ifd0, exif, big) {
  const directory = (entries, offset) => {
    const table = [u16(entries.length, big)], heap = [];
    let heapAt = offset + 2 + entries.length * 12 + 4;
    for (const e of [...entries].sort((a, b) => a.tag - b.tag)) {
      table.push(u16(e.tag, big), u16(e.type, big), u32(e.count, big));
      if (e.value.length <= 4) {
        table.push(e.value, new Uint8Array(4 - e.value.length));
      } else {
        const even = new Uint8Array(e.value.length + e.value.length % 2);
        even.set(e.value);
        table.push(u32(heapAt, big)); heap.push(even); heapAt += even.length;
      }
    }
    return concat(...table, new Uint8Array(4), ...heap);
  };
  const withPointer = at => [...ifd0, { tag: 0x8769, type: 4, count: 1, value: u32(at, big) }];
  const exifAt = 8 + directory(withPointer(0), 8).length;
  return concat(bytesOf(big ? "MM" : "II"), u16(42, big), u32(8, big), directory(withPointer(exifAt), 8), directory(exif, exifAt));
}

function u16(v, big = true) { return big ? Uint8Array.of(v >> 8, v) : Uint8Array.of(v, v >> 8); }
function u32(v, big = true) {
  const b = Uint8Array.of(v >>> 24, v >>> 16, v >>> 8, v);
  return big ? b : b.reverse();
}

/** Motion JPEG frames may omit the Huffman tables; a plain JPEG decoder needs them. */
export function completeJPEG(frame) {
  if (frame.length <= 4) return frame;
  let p = 2;
  while (p + 4 <= frame.length && frame[p] === 0xFF) {
    if (frame[p + 1] === 0xC4) return frame;
    if (frame[p + 1] === 0xDA) break;
    p += 2 + (frame[p + 2] << 8 | frame[p + 3]);
  }
  return concat(frame.subarray(0, 2), HUFFMAN_TABLES, frame.subarray(2));
}

export const HUFFMAN_TABLES = bytesOf(atob("/8QBogAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoLAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJCgsQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+hEAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6"));

// MARK: AVI

/**
 * Lists frames and sound of the camera's AVI (Motion JPEG + PCM).
 * `read(offset, length)` returns bytes, so long clips needn't fit in memory;
 * `size` may be cut short when only the first frame is needed.
 */
export async function parseAVI(read, size) {
  const avi = { scale: 1, rate: 30, audio: null, frames: [], sound: [] };
  let movi = null, index = null, streamType = "";
  const chunk = async at => {
    const b = await read(at, 12), v = new DataView(b.buffer, b.byteOffset, b.length);
    return { id: ascii(b, 0, 4), size: v.getUint32(4, true), kind: b.length >= 12 ? ascii(b, 8, 12) : "" };
  };

  async function walk(p, end) {
    while (p + 8 <= end) {
      const c = await chunk(p), body = p + 8;
      if (c.id === "LIST") {
        if (c.kind === "movi") movi ??= body;
        if (body + 4 <= end) await walk(body + 4, Math.min(body + c.size, end));
      } else if (body + c.size <= end) {
        if (c.id === "idx1") {
          index = { at: body, size: c.size };
        } else if (c.id === "strh" && c.size >= 28) {
          const b = await read(body, 28), v = new DataView(b.buffer, b.byteOffset, 28);
          streamType = ascii(b, 0, 4);
          const scale = v.getUint32(20, true), rate = v.getUint32(24, true);
          if (streamType === "vids" && scale > 0 && rate > 0 && rate / scale <= 240) { avi.scale = scale; avi.rate = rate; }
        } else if (c.id === "strf" && streamType === "auds" && c.size >= 16) {
          const b = await read(body, 16), v = new DataView(b.buffer, b.byteOffset, 16);
          const audio = { channels: v.getUint16(2, true), sampleRate: v.getUint32(4, true), bits: v.getUint16(14, true) };
          if (v.getUint16(0, true) === 1 && [1, 2].includes(audio.channels) && [8, 16].includes(audio.bits) && audio.sampleRate > 0) avi.audio = audio;
        } else if (/d[cb]$/.test(c.id)) {
          // An empty chunk means "repeat the previous frame".
          if (c.size > 0) avi.frames.push({ at: body, size: c.size });
          else if (avi.frames.length) avi.frames.push(avi.frames.at(-1));
        } else if (c.id.endsWith("wb") && c.size > 0) {
          avi.sound.push({ at: body, size: c.size });
        }
      }
      p = body + c.size + c.size % 2;
    }
  }

  let offset = 0;
  while (offset + 12 <= size) {
    const riff = await chunk(offset);
    if (riff.id !== "RIFF" || (offset === 0 && riff.kind !== "AVI ")) break;
    const end = offset + 8 + riff.size;
    await walk(offset + 12, Math.min(end, size));
    offset = end + end % 2;
  }

  // The camera stores about 20 real frames per second and reaches 30 by
  // listing some of them twice, in the index only. Reading just the frames
  // would give a video that runs too fast for its sound.
  if (index && movi !== null) {
    const stored = new Map(avi.frames.map(f => [f.at, f])), listed = [];
    const b = await read(index.at, index.size), v = new DataView(b.buffer, b.byteOffset, b.length);
    for (let e = 0; e + 16 <= b.length; e += 16) {
      if (ascii(b, e + 2, e + 4) !== "dc") continue;
      // Offsets count from "movi" or from the start of the file.
      const at = v.getUint32(e + 8, true) + 8, frame = stored.get(movi + at) ?? stored.get(at);
      if (!frame) { listed.length = 0; break; }
      listed.push(frame);
    }
    if (listed.length > avi.frames.length) avi.frames = listed;
  }
  if (!avi.frames.length) throw new Error("no video frames");
  return avi;
}

/** Whole samples only, as 16-bit little endian. */
export function pcm16(bytes, { channels, bits }) {
  const block = channels * bits / 8, b = bytes.subarray(0, bytes.length - bytes.length % block);
  if (bits === 16) return b;
  const out = new Uint8Array(b.length * 2);
  b.forEach((v, i) => { out[i * 2 + 1] = v - 128; });
  return out;
}

// MARK: QuickTime movie

const box = (type, ...parts) => {
  const body = concat(...parts);
  return concat(u32(body.length + 8), bytesOf(type), body);
};
const full = (type, ...parts) => box(type, u32(0), ...parts);

function isoWithZone(d) {
  const minutes = -d.getTimezoneOffset(), a = Math.abs(minutes);
  return fileName(d).replace(/_(\d+)-(\d+)-/, "T$1:$2:") + (minutes < 0 ? "-" : "+") + pad(Math.floor(a / 60)) + pad(a % 60);
}

/**
 * Wraps H.264 samples and PCM sound in a .mov, as cameras do. Keeping the sound
 * uncompressed avoids needing an AAC encoder, which Safari only has from iOS 26.
 *
 * video: { width, height, avcC, scale, rate, samples: [{ data, key }] }
 * audio: null or { channels, sampleRate, data } with 16-bit little endian data
 * Returns the parts of the file, to be joined by a Blob.
 */
export function buildMOV(video, audio, date) {
  const { samples, scale, rate } = video;
  const ftyp = box("ftyp", bytesOf("qt  "), u32(0x200), bytesOf("qt  "));
  const frameBytes = audio ? audio.channels * 2 : 0;
  const soundFrames = audio ? Math.floor(audio.data.length / frameBytes) : 0;

  // About a second of video, then its sound, and so on.
  const perChunk = Math.max(1, Math.round(rate / scale)), media = [], videoChunks = [], soundChunks = [];
  let at = ftyp.length + 8, soundAt = 0;
  const put = data => { media.push(data); at += data.length; };
  for (let i = 0; i < samples.length; i += perChunk) {
    const group = samples.slice(i, i + perChunk), last = i + perChunk >= samples.length;
    videoChunks.push({ at, count: group.length });
    group.forEach(s => put(s.data));
    const until = last ? soundFrames : Math.min(soundFrames, Math.round((i + perChunk) * scale / rate * (audio?.sampleRate ?? 0)));
    if (until > soundAt) {
      soundChunks.push({ at, count: until - soundAt });
      put(audio.data.subarray(soundAt * frameBytes, until * frameBytes));
      soundAt = until;
    }
  }
  const mediaSize = at - ftyp.length;
  if (at > 0xFFFFFFFF) throw new Error("video too long");

  const stamp = u32(Math.min(0xFFFFFFFF, Math.floor(date.getTime() / 1000) + 2082844800)); // counted from 1904
  const matrix = concat(...[0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000].map(v => u32(v)));
  const SCALE = 600, seconds = Math.max(samples.length * scale / rate, soundFrames / (audio?.sampleRate || 1));
  const zeros = n => new Uint8Array(n);

  const track = (id, units, timescale, { handler, header, entry, stts, sizes, chunks, sync, width = 0, height = 0, volume }) => {
    const stsc = [];
    chunks.forEach((c, i) => { if (c.count !== chunks[i - 1]?.count) stsc.push(u32(i + 1), u32(c.count), u32(1)); });
    return box("trak",
      box("tkhd", u32(0xF), stamp, stamp, u32(id), u32(0), u32(Math.round(units / timescale * SCALE)), zeros(8),
        u32(0), u16(volume), u16(0), matrix, u32(width * 0x10000), u32(height * 0x10000)),
      box("mdia",
        full("mdhd", stamp, stamp, u32(timescale), u32(units), u16(0x55C4), u16(0)),
        full("hdlr", bytesOf("mhlr" + handler), zeros(12), zeros(1)),
        box("minf", header,
          full("hdlr", bytesOf("dhlrurl "), zeros(12), zeros(1)),
          box("dinf", full("dref", u32(1), box("url ", u32(1)))),
          box("stbl",
            full("stsd", u32(1), entry),
            full("stts", u32(1), ...stts.map(v => u32(v))),
            ...(sync ? [full("stss", u32(sync.length), ...sync.map(v => u32(v)))] : []),
            full("stsc", u32(stsc.length / 3), ...stsc),
            full("stsz", ...sizes.map(v => u32(v))),
            full("stco", u32(chunks.length), ...chunks.map(c => u32(c.at)))))));
  };

  const tracks = [track(1, samples.length * scale, rate, {
    handler: "vide", header: box("vmhd", u32(1), zeros(8)), width: video.width, height: video.height, volume: 0,
    entry: box("avc1", zeros(6), u16(1), zeros(16), u16(video.width), u16(video.height), u32(0x480000), u32(0x480000),
      u32(0), u16(1), zeros(32), u16(24), u16(0xFFFF), box("avcC", video.avcC)),
    stts: [samples.length, scale], sizes: [0, samples.length, ...samples.map(s => s.data.length)], chunks: videoChunks,
    sync: samples.flatMap((s, i) => s.key ? [i + 1] : []),
  })];
  if (soundFrames) tracks.push(track(2, soundFrames, audio.sampleRate, {
    handler: "soun", header: full("smhd", u32(0)), volume: 0x100,
    entry: box("sowt", zeros(6), u16(1), zeros(8), u16(audio.channels), u16(16), u32(0), u16(audio.sampleRate), u16(0)),
    stts: [soundFrames, 1], sizes: [frameBytes, soundFrames], chunks: soundChunks,
  }));

  // Photos reads this one, which also carries the time zone.
  const name = "com.apple.quicktime.creationdate";
  const meta = box("meta",
    full("hdlr", u32(0), bytesOf("mdta"), zeros(12), zeros(1)),
    full("keys", u32(1), u32(name.length + 8), bytesOf("mdta" + name)),
    box("ilst", box("\0\0\0\x01", box("data", u32(1), u32(0), bytesOf(isoWithZone(date))))));

  const moov = box("moov",
    full("mvhd", stamp, stamp, u32(SCALE), u32(Math.round(seconds * SCALE)), u32(0x10000), u16(0x100), zeros(10), matrix, zeros(24), u32(tracks.length + 1)),
    ...tracks, meta);
  return [ftyp, u32(mediaSize), bytesOf("mdat"), ...media, moov];
}
