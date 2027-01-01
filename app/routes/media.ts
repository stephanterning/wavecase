import { streamResponse } from "../server/audio-stream";
import { nativePcmResponse } from "../server/native-pcm";
import { demoWavAvailable } from "../server/download";
import { downloadDetails } from "../server/download-details";
import { rejectPreviewMutation } from "../server/preview";
import { createReadStream } from "node:fs";
import { stat } from "node:fs/promises";
import { join } from "node:path";
import { Readable } from "node:stream";
import type { ActionFunctionArgs, LoaderFunctionArgs } from "react-router";
import { downloadDemo } from "../server/demo-download";
import { hash, sameOrigin } from "../server/security";
import { limitedBody } from "../server/request";
import { versionAccess } from "../server/access";
import { dataDir } from "../server/config";
export function loader(args: LoaderFunctionArgs) {
  return loadMedia(args, false);
}

export function nativeLoader(args: LoaderFunctionArgs) {
  return loadMedia(args, true);
}

async function loadMedia(
  { request, params }: LoaderFunctionArgs,
  native: boolean,
) {
  const query = new URL(request.url).searchParams;
  const { version, owner, link, track } = await versionAccess(
    request,
    params.id!,
    query.get("share") || undefined,
  );
  if (query.has("download-info")) {
    if (!owner && !(link?.download && version.download))
      throw new Response("Download unavailable", { status: 403 });
    if (!version.original || version.state !== "ready")
      throw new Response("Audio unavailable", { status: 404 });
    return Response.json(
      await downloadDetails(
        dataDir(),
        [version.original],
        track.cover,
        version.metadata?.audioPolicy !== 2,
        await demoWavAvailable(version, dataDir()),
      ),
      { headers: { "Cache-Control": "private, no-store" } },
    );
  }
  const download = query.has("download");
  if (download && !owner && !(link?.download && version.download))
    throw new Response("Download unavailable", { status: 403 });
  if (download)
    throw new Response("Use the download dialog to request a ZIP.", {
      status: 405,
      headers: { Allow: "POST" },
    });
  const file = version.playback;
  if (!file || version.state !== "ready")
    throw new Response("Audio file missing", { status: 404 });
  const expectedSource = query.get("source");
  if (
    expectedSource !== null &&
    (!version.original || expectedSource !== hash(version.original))
  )
    throw new Response(
      "Audio has changed. Reload this version and try again.",
      { status: 409 },
    );
  const directory = dataDir();
  if (
    native &&
    version.metadata?.mime === "audio/ogg" &&
    !query.has("stream")
  ) {
    if (expectedSource === null)
      throw new Response("The current source revision is required.", {
        status: 400,
      });
    return nativePcmResponse(request, directory, file);
  }
  const streamed = await streamResponse(request, directory, file);
  if (streamed) return streamed;
  const path = join(directory, file);
  const { size } = await stat(path);
  const headers = new Headers({
    "Content-Type": String(version.metadata?.mime || "audio/wav"),
    "Accept-Ranges": "bytes",
    "Cache-Control": "private, no-cache",
    "X-Content-Type-Options": "nosniff",
  });
  const sourceTag =
    native && version.original ? hash(version.original) : version.original;
  const etag = '"' + sourceTag + ":playback:" + size + '"';
  headers.set("ETag", etag);
  // Authorization runs before conditional responses so cached bytes never bypass a revoked link.
  if (
    !request.headers.has("range") &&
    request.headers.get("if-none-match") === etag
  )
    return new Response(null, { status: 304, headers });
  let start = 0,
    end = size - 1,
    status = 200;
  const range = request.headers.get("range");
  if (range) {
    const match = /^bytes=(\d*)-(\d*)$/.exec(range);
    if (!match || (!match[1] && !match[2]))
      return new Response(null, {
        status: 416,
        headers: { "Content-Range": `bytes */${size}` },
      });
    if (!match[1]) start = Math.max(0, size - Number(match[2]));
    else {
      start = Number(match[1]);
      if (match[2]) end = Math.min(end, Number(match[2]));
    }
    if (start > end || start >= size)
      return new Response(null, {
        status: 416,
        headers: { "Content-Range": `bytes */${size}` },
      });
    status = 206;
    headers.set("Content-Range", `bytes ${start}-${end}/${size}`);
  }
  headers.set("Content-Length", String(end - start + 1));
  return new Response(
    request.method === "HEAD"
      ? null
      : (Readable.toWeb(
          createReadStream(path, { start, end }),
        ) as ReadableStream),
    { status, headers },
  );
}

export async function action({ request, params }: ActionFunctionArgs) {
  sameOrigin(request);
  rejectPreviewMutation(request);
  const form = await (await limitedBody(request, 8192)).formData();
  return downloadDemo(request, params.id!, form);
}
