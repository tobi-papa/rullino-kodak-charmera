// AVI to MOV in the browser: each JPEG frame is decoded and re-encoded as H.264.
import { buildMOV, completeJPEG, concat, parseAVI, pcm16 } from "./core.js";

const IN_MEMORY = 128 * 1024 * 1024;
const WINDOW = 4096;

/** Short clips are read once and kept; long ones piece by piece from the camera. */
async function reader(blob) {
  const load = async (at, length) => new Uint8Array(await blob.slice(at, at + length).arrayBuffer());
  if (blob.size <= IN_MEMORY) {
    const all = await load(0, blob.size);
    return async (at, length) => all.subarray(at, at + length);
  }
  let from = 0, cache = new Uint8Array(0);
  return async (at, length) => {
    if (length > WINDOW) return load(at, length);
    if (at < from || at + length > from + cache.length) { cache = await load(at, WINDOW); from = at; }
    return cache.subarray(at - from, at - from + length);
  };
}

const jpegBlob = frame => new Blob([completeJPEG(frame)], { type: "image/jpeg" });

/** Only the start of the file is read. */
export async function firstFrame(file) {
  const head = file.slice(0, 2 * 1024 * 1024), read = await reader(head);
  const { frames: [first] } = await parseAVI(read, head.size);
  return jpegBlob(await read(first.at, first.size));
}

// Baseline has no reordered frames, so samples can be written as they come.
const CODECS = ["avc1.42e028", "avc1.420028", "avc1.4d0028", "avc1.640028", "avc1.640033"];

async function chooseConfig(base) {
  if (typeof VideoEncoder === "undefined") throw new Error("this browser can't encode video");
  for (const codec of CODECS) {
    const config = { ...base, codec };
    try { if ((await VideoEncoder.isConfigSupported(config)).supported) return config; } catch { /* try the next */ }
  }
  throw new Error("no H.264 encoder");
}

/** Returns the parts of a .mov file. `progress` gets 0 to 1; `signal` can stop it. */
export async function convert(file, date, { progress = () => {}, signal } = {}) {
  const read = await reader(file), avi = await parseAVI(read, file.size);
  const probe = await createImageBitmap(jpegBlob(await read(avi.frames[0].at, avi.frames[0].size)));
  const width = probe.width & ~1, height = probe.height & ~1;
  probe.close();

  const config = await chooseConfig({
    width, height, bitrate: Math.max(4_000_000, width * height * 6), framerate: avi.rate / avi.scale, avc: { format: "avc" },
  });
  const samples = [];
  let avcC = null, failure = null, lastTime = -1;
  const encoder = new VideoEncoder({
    output(chunk, metadata) {
      const description = metadata?.decoderConfig?.description;
      if (description) avcC = ArrayBuffer.isView(description)
        ? new Uint8Array(description.buffer, description.byteOffset, description.byteLength).slice() : new Uint8Array(description).slice();
      if (chunk.timestamp <= lastTime) failure ??= new Error("frames out of order");
      lastTime = chunk.timestamp;
      const data = new Uint8Array(chunk.byteLength);
      chunk.copyTo(data);
      samples.push({ data, key: chunk.type === "key" });
    },
    error(error) { failure ??= error; },
  });

  let bitmap = null, shown = null;
  try {
    encoder.configure(config);
    const time = i => Math.round(i * avi.scale * 1e6 / avi.rate);
    for (const [i, frame] of avi.frames.entries()) {
      signal?.throwIfAborted();
      if (frame !== shown) {
        bitmap?.close();
        bitmap = await createImageBitmap(jpegBlob(await read(frame.at, frame.size)), 0, 0, width, height);
        shown = frame;
      }
      const picture = new VideoFrame(bitmap, { timestamp: time(i), duration: time(i + 1) - time(i) });
      encoder.encode(picture, { keyFrame: i % 60 === 0 });
      picture.close();
      while (encoder.encodeQueueSize > 6 && !failure) await new Promise(done => setTimeout(done, 2));
      if (failure) throw failure;
      progress(i / avi.frames.length);
    }
    await encoder.flush();
  } finally {
    bitmap?.close();
    if (encoder.state !== "closed") encoder.close();
  }
  if (failure) throw failure;
  if (samples.length !== avi.frames.length || !avcC) throw new Error("incomplete video");

  let audio = null;
  if (avi.audio && avi.sound.length) {
    const parts = [];
    for (const s of avi.sound) parts.push(pcm16(await read(s.at, s.size), avi.audio));
    audio = { ...avi.audio, data: concat(...parts) };
  }
  return buildMOV({ width, height, avcC, scale: avi.scale, rate: avi.rate, samples }, audio, date);
}
