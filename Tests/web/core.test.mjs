// node --test Tests/web/core.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import * as core from "../../docs/core.js";

const text = s => Uint8Array.from(s, c => c.charCodeAt(0));
const le16 = v => Uint8Array.of(v, v >> 8), le32 = v => Uint8Array.of(v, v >> 8, v >> 16, v >> 24);
const picture = core.concat(Uint8Array.of(0xFF, 0xC0, 0, 17, 8, 1080 >> 8, 1080 & 255, 1440 >> 8, 1440 & 255), new Uint8Array(10),
  Uint8Array.of(0xFF, 0xDA, 0, 2, 1, 2, 3, 4, 0xFF, 0xD9));

/** A JPEG with the camera's bad date, wrong size and a MakerNote pointing nowhere. */
function charmera(date) {
  const entry = (tag, type, count, value) => core.concat(le16(tag), le16(type), le32(count), le32(value));
  const make = text("KODAK\0"), stamp = text(date + "\0"), exifAt = 38, heap = exifAt + 54;
  const tiff = core.concat(text("II"), le16(42), le32(8),
    le16(2), entry(0x010F, 2, make.length, heap), entry(0x8769, 4, 1, exifAt), le32(0),
    le16(4), entry(0x9003, 2, stamp.length, heap + 6), entry(0x927C, 7, 5000, 0xFFFFFF), entry(0xA002, 4, 1, 640), entry(0xA003, 4, 1, 480), le32(0),
    make, stamp);
  const n = tiff.length + 8;
  return core.concat(Uint8Array.of(0xFF, 0xD8, 0xFF, 0xE1, n >> 8, n), text("Exif\0\0"), tiff, picture);
}

test("repairs the date without touching the image", () => {
  const broken = charmera("2026:03:03:12:16:29"), { date } = core.exifInfo(broken);
  assert.deepEqual(date, new Date(2026, 2, 3, 12, 16, 29));
  const fixed = core.repairJPEG(broken, date);
  assert.deepEqual(fixed.slice(-picture.length), picture);
  const latin = Buffer.from(fixed).toString("latin1");
  assert.ok(latin.includes("2026:03:03 12:16:29") && latin.includes("KODAK") && !latin.includes("2026:03:03:12"));
  assert.deepEqual(core.exifInfo(fixed).date, date);
});

test("adds a date to a photo without EXIF", () => {
  const date = new Date(2025, 2, 9, 8, 7, 6);
  const plain = core.concat(Uint8Array.of(0xFF, 0xD8), picture);
  assert.equal(core.exifInfo(plain).date, null);
  assert.deepEqual(core.exifInfo(core.repairJPEG(plain, date)).date, date);
  assert.equal(core.fileName(date), "2025-03-09_08-07-06");
});

test("garbage is handled", async () => {
  assert.equal(core.parseDate("0000:00:00:00:00:00"), null);
  assert.throws(() => core.repairJPEG(Uint8Array.of(1, 2, 3, 4, 5), new Date()));
  const whole = charmera("2026:03:03:12:16:29");
  for (let cut = 0; cut <= whole.length; cut++) core.exifInfo(whole.subarray(0, cut));
  const junk = text("RIFF\0\0\0\0AVI ....");
  await assert.rejects(core.parseAVI(async (a, n) => junk.subarray(a, a + n), junk.length));
});

test("frames repeated only in the index are kept", async () => {
  const chunk = (id, body) => core.concat(text(id), le32(body.length), body);
  const movi = core.concat(text("movi"), chunk("00dc", Uint8Array.of(1, 2, 3, 4)), chunk("00dc", Uint8Array.of(5, 6, 7, 8)));
  const index = core.concat(...[4, 16, 16].flatMap(at => [text("00dc"), le32(16), le32(at), le32(4)]));
  const avi = chunk("RIFF", core.concat(text("AVI "), chunk("LIST", movi), chunk("idx1", index)));
  const { frames } = await core.parseAVI(async (a, n) => avi.subarray(a, a + n), avi.length);
  assert.equal(frames.length, 3);
  assert.equal(frames[1], frames[2]);
});

test("missing Huffman tables are restored", () => {
  assert.equal(core.completeJPEG(Uint8Array.of(0xFF, 0xD8, 0xFF, 0xDA, 0, 2)).length, 6 + core.HUFFMAN_TABLES.length);
});

test("8-bit sound becomes signed 16-bit", () => {
  assert.deepEqual([...core.pcm16(Uint8Array.of(128, 255, 0), { channels: 1, bits: 8 })], [0, 0, 0, 127, 0, 128]);
});
