import assert from "node:assert/strict";
import { mkdtemp, rm, truncate, unlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { streamChunkFrames, streamRate } from "../app/domain/audio-stream";
import { nativePcmResponse } from "../app/server/native-pcm";
import { streamFile } from "../app/server/storage-keys";

test("native Ogg playback serves the worker's float samples with exact virtual byte ranges", async () => {
  const directory = await mkdtemp(join(tmpdir(), "wavecase-native-pcm-"));
  const key = "source.ogg";
  const source = join(directory, key);
  const pcmPath = join(directory, streamFile(key, "pcm"));
  const manifestPath = join(directory, streamFile(key, "json"));
  const manifest = {
    revision: "a".repeat(64),
    frames: 3,
    channels: 2,
    sampleRate: streamRate,
    chunkFrames: streamChunkFrames,
  };
  const samples = [1.1, -0.5, 0.25, -1.2, 0.1, -0.1];
  const pcm = Buffer.alloc(samples.length * 4);
  samples.forEach((value, index) => pcm.writeFloatLE(value, index * 4));
  const request = (init?: RequestInit) =>
    nativePcmResponse(
      new Request("https://wavecase.example/api/native/v1/media/id", init),
      directory,
      key,
    );
  try {
    // These are the files the existing worker writes for continuous PCM.
    await writeFile(source, "original stays separate");
    await writeFile(pcmPath, pcm);
    await writeFile(manifestPath, JSON.stringify(manifest));

    const whole = await request();
    assert.equal(whole.status, 200);
    assert.equal(whole.headers.get("Content-Type"), "audio/wav");
    const wave = Buffer.from(await whole.arrayBuffer());
    const etag = whole.headers.get("ETag")!;
    assert.match(etag, /^"[a-f0-9]{64}"$/);
    assert.equal(wave.toString("ascii", 0, 4), "RIFF");
    assert.equal(wave.readUInt32LE(4), wave.length - 8);
    assert.equal(wave.readUInt16LE(20), 3, "IEEE float");
    assert.equal(wave.readUInt16LE(22), 2);
    assert.equal(wave.readUInt32LE(24), streamRate);
    assert.equal(wave.toString("ascii", 38, 42), "fact");
    assert.equal(wave.readUInt32LE(46), manifest.frames);
    assert.equal(wave.readUInt32LE(54), pcm.length);
    assert.deepEqual(wave.subarray(58), pcm, "no requantization or clipping");

    const head = await request({ method: "HEAD" });
    assert.equal(head.status, 200);
    assert.equal(head.body, null);
    assert.equal(head.headers.get("Accept-Ranges"), "bytes");
    assert.equal(head.headers.get("ETag"), etag);
    assert.equal(head.headers.get("Content-Length"), String(wave.length));

    for (const [range, start, end] of [
      ["bytes=0-5", 0, 5],
      ["bytes=55-70", 55, 70],
      ["bytes=73-", 73, wave.length - 1],
      ["bytes=-6", wave.length - 6, wave.length - 1],
    ] as const) {
      const part = await request({
        headers: { Range: range, "If-Match": etag },
      });
      assert.equal(part.status, 206);
      assert.equal(part.headers.get("ETag"), etag);
      assert.equal(
        part.headers.get("Content-Range"),
        `bytes ${start}-${end}/${wave.length}`,
      );
      assert.deepEqual(
        Buffer.from(await part.arrayBuffer()),
        wave.subarray(start, end + 1),
      );
    }
    const stale = await request({
      headers: { Range: "bytes=0-5", "If-Match": '"stale"' },
    });
    assert.equal(stale.status, 412);
    assert.equal(stale.body, null);
    const invalid = await request({
      headers: { Range: `bytes=${wave.length}-` },
    });
    assert.equal(invalid.status, 416);
    assert.equal(
      invalid.headers.get("Content-Range"),
      `bytes */${wave.length}`,
    );
    const incomplete = await request();
    await incomplete.body!.cancel();

    // A configured longer limit can overflow RIFF even for a modest Ogg file.
    // A sparse fixture exercises only the 64-bit envelope and range arithmetic.
    const largeFrames = 536_871_000;
    await truncate(pcmPath, largeFrames * 8);
    await writeFile(
      manifestPath,
      JSON.stringify({ ...manifest, frames: largeFrames }),
    );
    const caf = await request({ headers: { Range: "bytes=0-67" } });
    assert.equal(caf.status, 206);
    assert.equal(caf.headers.get("Content-Type"), "audio/x-caf");
    assert.equal(
      caf.headers.get("Content-Range"),
      `bytes 0-67/${largeFrames * 8 + 68}`,
    );
    const cafHeader = Buffer.from(await caf.arrayBuffer());
    assert.equal(cafHeader.toString("ascii", 0, 4), "caff");
    assert.equal(cafHeader.readBigInt64BE(56), BigInt(largeFrames * 8 + 4));

    await unlink(source);
    const removed = await request();
    assert.equal(
      removed.status,
      404,
      "an orphaned derivative is never playable",
    );
    await removed.body?.cancel();
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
