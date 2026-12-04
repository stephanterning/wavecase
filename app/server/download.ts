import { Readable } from "node:stream";
import { eq } from "drizzle-orm";
import { ZipFile } from "yazl";
import { removeAudioFiles } from "./audio-files";
import { db } from "./db";
import { zipDisposition } from "./release-filenames";
import { releaseTracks, versions } from "./schema";
import type { DownloadFormat } from "../domain/download-details";
import {
  encodeMp3,
  encodeWav,
  encodeFlac,
  probeDownload,
} from "./audio-exports";
export {
  encodeMp3,
  encodeWav,
  encodeFlac,
  probeDownload,
} from "./audio-exports";

export async function streamDownloadZip(
  folder: string,
  files: { path: string; name: string }[],
  infoFilename: string,
  info: string,
) {
  const zip = new ZipFile();
  const output = zip.outputStream as Readable;
  zip.on("error", (error) => output.destroy(error));
  for (const file of files)
    zip.addFile(file.path, file.name, { compress: false });
  const infoEntry = `${folder}/${infoFilename}`;
  zip.addBuffer(Buffer.from(info), infoEntry, { compress: false });

  const headers = new Headers({
    "Content-Type": "application/zip",
    "Content-Disposition": zipDisposition(folder),
    "Cache-Control": "private, no-store",
    "X-Content-Type-Options": "nosniff",
  });
  // yazl 3.3.1's size estimate can count a ZIP64 end record once the central
  // directory reaches 64 KiB, even when it won't write one. Bound the estimate
  // with the maximum entry overhead (fixed header, timestamp and ZIP64 fields).
  const maximumDirectorySize = [
    ...files.map((file) => file.name),
    infoEntry,
  ].reduce((size, name) => size + 83 + Buffer.byteLength(name), 0);
  if (maximumDirectorySize < 0xffff) {
    const bytes = await new Promise<number>((resolve, reject) => {
      output.once("error", reject);
      zip.end(undefined, (length = -1) => resolve(length));
    });
    if (Number.isSafeInteger(bytes) && bytes > 0)
      headers.set("Content-Length", String(bytes));
  } else {
    zip.end();
  }
  return new Response(Readable.toWeb(output) as ReadableStream, { headers });
}

function encodeDownload(
  directory: string,
  original: string,
  format: DownloadFormat,
) {
  if (format === "original") return Promise.resolve(original);
  if (format === "wav") return encodeWav(directory, original);
  if (format === "flac") return encodeFlac(directory, original);
  return encodeMp3(directory, original);
}

export async function demoWavAvailable(
  version: {
    original: string | null;
    metadata: Record<string, unknown> | null;
  },
  directory: string,
) {
  if (!version.original) return false;
  if (Number(version.metadata?.audioPolicy) >= 2)
    return version.metadata?.wavDownload === true;
  return (await probeDownload(directory, version.original)).plan.wavDownload;
}

const changed = () =>
  new Response("Audio changed. Please try again.", { status: 409 });

// Encoding holds no row lock. Replacement and removal delete an upload's files
// after committing, so an export finished for a superseded upload is removed here.
async function encodeCurrent(
  directory: string,
  original: string,
  format: DownloadFormat,
  current: () => Promise<string | null | undefined>,
) {
  try {
    const file = await encodeDownload(directory, original, format);
    if ((await current()) === original) return file;
  } catch (error) {
    if ((await current()) === original) throw error;
  }
  await removeAudioFiles(directory, [original]);
  throw changed();
}

export async function releaseAudioDownload(
  trackId: string,
  original: string,
  directory: string,
  format: DownloadFormat,
) {
  const track = () =>
    db.query.releaseTracks.findFirst({ where: eq(releaseTracks.id, trackId) });
  const current = await track();
  if (current?.original !== original || !current.playback) throw changed();
  return encodeCurrent(
    directory,
    original,
    format,
    async () => (await track())?.original,
  );
}

export async function demoAudioDownload(
  versionId: string,
  original: string,
  directory: string,
  format: DownloadFormat,
) {
  const version = () =>
    db.query.versions.findFirst({ where: eq(versions.id, versionId) });
  const current = await version();
  if (current?.original !== original || current.state !== "ready")
    throw changed();
  if (format === "wav" || format === "flac") {
    if (!(await demoWavAvailable(current, directory)))
      throw new Response("Download format unavailable", { status: 400 });
  }
  return encodeCurrent(
    directory,
    original,
    format,
    async () => (await version())?.original,
  );
}
