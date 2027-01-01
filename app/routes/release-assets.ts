import { webArtwork } from "../server/artwork";
import { releaseMp3Response } from "../server/release-mp3-stream";
import { streamResponse } from "../server/audio-stream";
import { downloadDetails } from "../server/download-details";
import { rejectPreviewMutation } from "../server/preview";
import type { ActionFunctionArgs, LoaderFunctionArgs } from "react-router";
import { stat } from "node:fs/promises";
import { createReadStream } from "node:fs";
import { Readable } from "node:stream";
import { join } from "node:path";
import { z } from "zod";
import { db } from "../server/db";
import { releaseEvents } from "../server/schema";
import { directory, mediaArtwork, releaseAccess } from "../server/releases";
import { hash, sameOrigin } from "../server/security";
import { limitedBody } from "../server/request";
import { downloadRelease, releasePackage } from "../server/release-download";
export async function action({ request, params }: ActionFunctionArgs) {
  sameOrigin(request);
  rejectPreviewMutation(request);
  const form = await (await limitedBody(request, 8192)).formData();
  if (params.kind === "download")
    return downloadRelease(request, params.id!, form);
  if (params.kind !== "events")
    throw new Response("Not found", { status: 404 });
  const data = await releaseAccess(request, params.id!);
  if (!data.release.published || data.owner)
    return new Response(null, { status: 204 });
  const kind = z.enum(["visit", "play", "click"]).parse(form.get("kind"));
  let trackId: string | null = null;
  let detail: string | null = null;
  if (kind === "play") {
    const track = data.tracks.find(
      (t) => t.id === form.get("track") && t.original && t.playback,
    );
    if (!data.release.audioEnabled || !track)
      throw new Response("Audio unavailable", { status: 403 });
    trackId = track.id;
  }
  if (kind === "click") {
    const index = z.coerce.number().int().min(0).parse(form.get("link"));
    const link = data.release.links[index];
    if (!link) throw new Response("Link not found", { status: 404 });
    detail = `${link.label} | ${link.url}`;
  }
  await db
    .insert(releaseEvents)
    .values({
      id: z.uuid().parse(form.get("eventId")),
      releaseId: data.release.id,
      kind,
      trackId,
      detail,
    })
    .onConflictDoNothing();
  return new Response(null, { status: 204 });
}
export async function loader({ request, params }: LoaderFunctionArgs) {
  const data = await releaseAccess(request, params.id!);
  if (params.kind === "download-info") {
    const query = new URL(request.url).searchParams;
    const snapshot = releasePackage(data, query.get("track"));
    const formatDetails = () =>
      downloadDetails(
        directory(),
        snapshot.included.map(({ original }) => original!),
        snapshot.cover,
      );
    const headers = { "Cache-Control": "private, no-store" };
    if (!query.has("package"))
      return Response.json(await formatDetails(), { headers });
    const trackInfo = ({
      id,
      title,
      position,
    }: (typeof snapshot.included)[number]) => ({ id, title, position });
    return Response.json(
      {
        available: snapshot.available.map(trackInfo),
        included: snapshot.included.map(trackInfo),
        total: data.tracks.length,
        revision: snapshot.revision,
        formats: snapshot.revision
          ? await formatDetails().catch(() => null)
          : null,
      },
      { headers },
    );
  }
  if (params.kind === "cover" || params.kind === "artwork.jpg") {
    if (!data.release.cover) throw new Response("Not found", { status: 404 });
    const thumbnail = params.kind === "artwork.jpg";
    const body = thumbnail
      ? await mediaArtwork(data.release.cover)
      : await webArtwork(directory(), data.release.cover);
    return new Response(request.method === "HEAD" ? null : body, {
      headers: {
        "Content-Type": thumbnail ? "image/jpeg" : "image/webp",
        "Content-Length": String(body.length),
        "Cache-Control": "private, no-store",
        "X-Content-Type-Options": "nosniff",
      },
    });
  }
  if (params.kind !== "audio" || !data.release.audioEnabled)
    throw new Response("Audio unavailable", { status: 404 });
  const query = new URL(request.url).searchParams;
  const track = data.tracks.find((t) => t.id === query.get("track"));
  if (!track?.playback)
    throw new Response("Audio unavailable", { status: 404 });
  const revision = hash(track.playback);
  if (query.has("source") && query.get("source") !== revision)
    throw new Response("Audio changed. Reload this release.", { status: 409 });
  const streamed = await (
    track.playback.endsWith(".mp3") ? releaseMp3Response : streamResponse
  )(request, directory(), track.playback);
  if (streamed) return streamed;
  const path = join(directory(), track.playback);
  const { size } = await stat(path);
  let start = 0,
    end = size - 1,
    status = 200;
  const headers = new Headers({
    "Content-Type": track.playback.endsWith(".mp3")
      ? "audio/mpeg"
      : "audio/mp4",
    "Accept-Ranges": "bytes",
    ETag: `"${revision}"`,
    "Cache-Control": "private, no-store",
    "X-Content-Type-Options": "nosniff",
  });
  const range = request.headers.get("range");
  if (range) {
    const m = /^bytes=(\d*)-(\d*)$/.exec(range);
    if (!m || (!m[1] && !m[2]))
      return new Response(null, {
        status: 416,
        headers: { "Content-Range": `bytes */${size}` },
      });
    if (!m[1]) start = Math.max(0, size - Number(m[2]));
    else {
      start = Number(m[1]);
      if (m[2]) end = Math.min(end, Number(m[2]));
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
