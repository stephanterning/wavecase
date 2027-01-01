import { createHash } from "node:crypto";
import { open, stat, type FileHandle } from "node:fs/promises";
import { join } from "node:path";
import type { StreamManifest } from "../domain/audio-stream";
import { streamManifest } from "./audio-stream";
import { streamFile } from "./storage-keys";

const waveHeaderLength = 58;

function wrapPcm({ frames, channels, sampleRate }: StreamManifest) {
  const frameBytes = channels * 4;
  const pcmLength = frames * frameBytes;
  if (!Number.isSafeInteger(pcmLength)) throw new Error("Invalid PCM length");
  if (pcmLength + waveHeaderLength - 8 <= 0xffffffff) {
    const header = Buffer.alloc(waveHeaderLength);
    header.write("RIFF", 0);
    header.writeUInt32LE(pcmLength + waveHeaderLength - 8, 4);
    header.write("WAVEfmt ", 8);
    header.writeUInt32LE(18, 16);
    header.writeUInt16LE(3, 20); // WAVE_FORMAT_IEEE_FLOAT
    header.writeUInt16LE(channels, 22);
    header.writeUInt32LE(sampleRate, 24);
    header.writeUInt32LE(sampleRate * frameBytes, 28);
    header.writeUInt16LE(frameBytes, 32);
    header.writeUInt16LE(32, 34);
    header.write("fact", 38);
    header.writeUInt32LE(4, 42);
    header.writeUInt32LE(frames, 46);
    header.write("data", 50);
    header.writeUInt32LE(pcmLength, 54);
    return { header, mime: "audio/wav", pcmLength };
  }

  // An operator may allow a track whose decoded PCM cannot fit in RIFF's
  // 32-bit chunk sizes. Core Audio Format stores the same bytes with 64-bit sizes.
  const header = Buffer.alloc(68);
  header.write("caff", 0);
  header.writeUInt16BE(1, 4);
  header.write("desc", 8);
  header.writeBigInt64BE(32n, 12);
  header.writeDoubleBE(sampleRate, 20);
  header.write("lpcm", 28);
  header.writeUInt32BE(3, 32); // IEEE float, little-endian samples
  header.writeUInt32BE(frameBytes, 36);
  header.writeUInt32BE(1, 40);
  header.writeUInt32BE(channels, 44);
  header.writeUInt32BE(32, 48);
  header.write("data", 52);
  header.writeBigInt64BE(BigInt(pcmLength) + 4n, 56);
  return { header, mime: "audio/x-caf", pcmLength };
}

function byteRange(value: string | null, length: number) {
  if (value === null) return { start: 0, end: length - 1, partial: false };
  const match = /^bytes=(\d*)-(\d*)$/.exec(value);
  if (!match || (!match[1] && !match[2])) return null;
  if (!match[1]) {
    const suffix = Number(match[2]);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) return null;
    return {
      start: Math.max(0, length - suffix),
      end: length - 1,
      partial: true,
    };
  }
  const start = Number(match[1]);
  const requestedEnd = match[2] ? Number(match[2]) : length - 1;
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(requestedEnd))
    return null;
  const end = Math.min(requestedEnd, length - 1);
  return start <= end ? { start, end, partial: true } : null;
}

function readPcmRange(
  file: FileHandle,
  header: Buffer,
  start: number,
  end: number,
) {
  let offset = start;
  return new ReadableStream<Uint8Array>({
    async pull(controller) {
      try {
        if (offset < header.length) {
          const bytes = header.subarray(
            offset,
            Math.min(end + 1, header.length),
          );
          offset += bytes.length;
          controller.enqueue(bytes);
        } else {
          const length = Math.min(64 * 1024, end - offset + 1);
          const bytes = Buffer.allocUnsafe(length);
          const { bytesRead } = await file.read(
            bytes,
            0,
            length,
            offset - header.length,
          );
          if (!bytesRead) throw new Error("Incomplete playback audio");
          offset += bytesRead;
          controller.enqueue(bytes.subarray(0, bytesRead));
        }
        if (offset > end) {
          await file.close();
          controller.close();
        }
      } catch (error) {
        await file.close().catch(() => undefined);
        controller.error(error);
      }
    },
    async cancel() {
      await file.close();
    },
  });
}

/** Only call after authorizing the current version and checking its source revision. */
export async function nativePcmResponse(
  request: Request,
  directory: string,
  key: string,
) {
  const headers = new Headers({
    "Cache-Control": "private, no-store",
    "X-Content-Type-Options": "nosniff",
  });
  try {
    await stat(join(directory, key));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT")
      return new Response("Audio unavailable", { status: 404, headers });
    throw error;
  }
  const manifest = await streamManifest(directory, key);
  if (!manifest) {
    const { queue, boss } = await import("./queue");
    await queue();
    await boss.send(
      "prepare-stream",
      { key },
      { singletonKey: key, retryLimit: 3, retryDelay: 10 },
    );
    headers.set("Retry-After", "1");
    return new Response(null, { status: 202, headers });
  }
  if (manifest.flacRate || manifest.mp3Rate)
    throw new Error("Expected continuous float playback audio");

  const { header, mime, pcmLength } = wrapPcm(manifest);
  const length = pcmLength + header.length;
  const path = join(directory, streamFile(key, "pcm"));
  let file: FileHandle | undefined;
  try {
    file = await open(path, "r");
    const info = await file.stat({ bigint: true });
    if (info.size !== BigInt(pcmLength))
      return new Response("Audio changed. Retry playback.", {
        status: 409,
        headers,
      });
    const tag = createHash("sha256")
      .update(`native-pcm-v1:${manifest.revision}:${info.ino}:${info.mtimeNs}`)
      .digest("hex");
    const etag = '"' + tag + '"';
    headers.set("Content-Type", mime);
    headers.set("Accept-Ranges", "bytes");
    headers.set("ETag", etag);
    const ifMatch = request.headers
      .get("if-match")
      ?.split(",")
      .map((value) => value.trim());
    if (ifMatch && !ifMatch.includes(etag) && !ifMatch.includes("*"))
      return new Response(null, { status: 412, headers });
    if (
      !request.headers.has("range") &&
      request.headers.get("if-none-match") === etag
    )
      return new Response(null, { status: 304, headers });
    const range = byteRange(request.headers.get("range"), length);
    if (!range) {
      headers.set("Content-Range", `bytes */${length}`);
      return new Response(null, { status: 416, headers });
    }
    if (range.partial)
      headers.set(
        "Content-Range",
        `bytes ${range.start}-${range.end}/${length}`,
      );
    headers.set("Content-Length", String(range.end - range.start + 1));
    const status = range.partial ? 206 : 200;
    if (request.method === "HEAD")
      return new Response(null, { status, headers });
    const body = readPcmRange(file, header, range.start, range.end);
    file = undefined; // The response body now owns the descriptor.
    return new Response(body, { status, headers });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT")
      return new Response("Audio unavailable", { status: 404, headers });
    throw error;
  } finally {
    await file?.close();
  }
}
