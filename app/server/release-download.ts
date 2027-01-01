import {
  downloadFormats,
  type DownloadFormat,
} from "../domain/download-details";
import { releaseAudioDownload, streamDownloadZip } from "./download";
import { downloadName } from "./release-filenames";
import { stat } from "node:fs/promises";
import { join } from "node:path";
import { directory, releaseAccess } from "./releases";
import { emailSchema, releaseInfo } from "../domain/releases";
import { db } from "./db";
import { releaseEvents } from "./schema";
import { hash } from "./security";

type ReleaseAccess = Awaited<ReturnType<typeof releaseAccess>>;
type Track = ReleaseAccess["tracks"][number];

export function releasePackage(data: ReleaseAccess, selection: string | null) {
  if (
    !data.release.published ||
    !data.release.audioEnabled ||
    !data.release.cover
  )
    throw new Response("Downloads unavailable", { status: 403 });
  const available = data.tracks.filter(
    (track) => track.original && track.playback,
  );
  const included = selection
    ? available.filter(({ id }) => id === selection)
    : available;
  const revision = included.length
    ? hash(
        JSON.stringify([
          data.release.id,
          data.release.cover,
          data.release.title,
          data.artist.name,
          selection || null,
          data.tracks.length,
          included.map(({ id, title, position, original, playback }) => [
            id,
            title,
            position,
            original,
            playback,
          ]),
        ]),
      )
    : null;
  return { available, included, revision, cover: data.release.cover };
}

const packageChanged = () =>
  new Response(
    "The download package changed. Review the current tracks and try again.",
    { status: 409 },
  );

export async function downloadRelease(
  request: Request,
  id: string,
  form: FormData,
) {
  let data = await releaseAccess(request, id);
  const selection = String(form.get("track") || "");
  const snapshot = releasePackage(data, selection);
  const expectedRevision = form.get("packageRevision");
  if (expectedRevision !== null && expectedRevision !== snapshot.revision)
    throw packageChanged();
  const parsed = emailSchema.safeParse(String(form.get("email") || "").trim());
  if (!parsed.success)
    throw new Response("Enter an email address in a valid format.", {
      status: 400,
    });
  let tracks = snapshot.included;
  if (!tracks.length)
    throw new Response("No audio available for this download", { status: 404 });
  const format = String(form.get("format") || "wav") as DownloadFormat;
  if (!downloadFormats.includes(format))
    throw new Response("Download format unavailable", { status: 400 });
  const audioFiles = new Map<string, string>();
  for (const track of tracks) {
    try {
      audioFiles.set(
        track.id,
        await releaseAudioDownload(
          track.id,
          track.original!,
          directory(),
          format,
        ),
      );
    } catch (error) {
      if (error instanceof Response) throw error;
      console.error(
        "Release audio export failed",
        error instanceof Error ? error.message : error,
      );
      throw new Response("Audio could not be prepared. Please try again.", {
        status: 503,
      });
    }
  }
  // Encoding an album can take time. Recheck publication, permissions and sources.
  const current = await releaseAccess(request, id);
  const currentPackage = releasePackage(current, selection);
  if (expectedRevision !== null && expectedRevision !== currentPackage.revision)
    throw packageChanged();
  if (
    tracks.some(
      (t) =>
        !current.tracks.some(
          (c) => c.id === t.id && c.original === t.original && c.playback,
        ),
    )
  )
    throw new Response("Audio changed. Please try again.", { status: 409 });
  tracks = current.tracks.filter((t) => audioFiles.has(t.id));
  data = current;
  const trackArtist = (track: Track) =>
    track.metadata.artist?.trim() || data.artist.name;
  const folder = downloadName(
    selection
      ? `${trackArtist(tracks[0])} - ${tracks[0].title}`
      : `${data.artist.name} - ${data.release.title}`,
  );
  const files = tracks.map((t) => ({
    path: join(directory(), audioFiles.get(t.id)!),
    name: `${folder}/${downloadName(`${String(t.position).padStart(2, "0")} - ${trackArtist(t)} - ${t.title}`)}.${format === "original" ? "wav" : format}`,
  }));
  files.push({
    path: join(directory(), currentPackage.cover),
    name: `${folder}/artwork.png`,
  });
  await Promise.all(files.map((f) => stat(f.path)));
  const info = releaseInfo(
    data.release,
    data.artist.name,
    tracks,
    data.tracks.length,
    format,
  );
  await db.insert(releaseEvents).values({
    releaseId: id,
    kind: "download-started",
    trackId: selection || null,
    email: parsed.data,
    detail: `${format.toUpperCase()}\n${tracks.map((t) => `${t.position}. ${t.title}`).join("\n")}`,
  });
  return streamDownloadZip(folder, files, "release-info.txt", info);
}
