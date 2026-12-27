import { execFileSync } from "node:child_process";
import { copyFile, mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { db, pool } from "../../app/server/db";
import {
  artists,
  comments,
  links,
  releases,
  releaseTracks,
  sessions,
  trackFavorites,
  tracks,
  users,
  versions,
} from "../../app/server/schema";
import { dataDir } from "../../app/server/config";
import { nativeSessionId, token } from "../../app/server/security";

const databaseName = new URL(process.env.DATABASE_URL || "").pathname;
if (databaseName !== "/wavecase_acceptance")
  throw new Error(
    "The simulator fixture requires its own wavecase_acceptance DB.",
  );

function wav(seconds: number, frequency: number) {
  const rate = 44100;
  const samples = Math.floor(seconds * rate);
  const bytes = Buffer.alloc(44 + samples * 2);
  bytes.write("RIFF", 0);
  bytes.writeUInt32LE(bytes.length - 8, 4);
  bytes.write("WAVEfmt ", 8);
  bytes.writeUInt32LE(16, 16);
  bytes.writeUInt16LE(1, 20);
  bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(rate, 24);
  bytes.writeUInt32LE(rate * 2, 28);
  bytes.writeUInt16LE(2, 32);
  bytes.writeUInt16LE(16, 34);
  bytes.write("data", 36);
  bytes.writeUInt32LE(samples * 2, 40);
  for (let frame = 0; frame < samples; frame++)
    bytes.writeInt16LE(
      Math.round(Math.sin((frame * frequency * 2 * Math.PI) / rate) * 2000),
      44 + frame * 2,
    );
  return bytes;
}

const [output, icon] = process.argv.slice(2);
if (!output || !icon) throw new Error("Pass fixture JSON and artwork paths.");
const directory = dataDir();
try {
  await mkdir(directory, { recursive: true });
  const [owner] = await db
    .insert(users)
    .values({
      name: "Wavecase Test Owner",
      email: "wavecase-owner@example.invalid",
      admin: true,
    })
    .returning();
  const bearer = token();
  await db.insert(sessions).values({
    id: nativeSessionId(bearer),
    userId: owner.id,
    expires: new Date(Date.now() + 4 * 60 * 60 * 1000),
  });
  const [artist] = await db
    .insert(artists)
    .values({ ownerId: owner.id, name: "Signal Garden", slug: "signal-garden" })
    .returning();
  // The earlier-created favorite has the more recent upload.
  const [demo, idle, earlierUpload] = await db
    .insert(tracks)
    .values([
      {
        ownerId: owner.id,
        artistId: artist.id,
        title: "Test Transmission",
        artist: artist.name,
        createdAt: new Date("2025-01-01T10:00:00Z"),
      },
      { ownerId: owner.id, title: "Empty Draft" },
      {
        ownerId: owner.id,
        artistId: artist.id,
        title: "Earlier Upload",
        createdAt: new Date("2025-01-02T10:00:00Z"),
      },
    ])
    .returning();
  await db.insert(trackFavorites).values([
    { userId: owner.id, trackId: demo.id },
    { userId: owner.id, trackId: earlierUpload.id },
  ]);
  await db.insert(versions).values({
    trackId: earlierUpload.id,
    name: "Old Mix",
    filename: "old.wav",
    state: "missing",
    uploadedAt: new Date("2025-01-03T10:00:00Z"),
  });
  const demoVersions = [];
  for (const [index, name, frequency] of [
    [1, "First Mix", 220],
    [2, "Second Mix", 330],
  ] as const) {
    const file = `qa-demo-${index}.wav`;
    // Keep playback active through the native menu's XCTest idle waits.
    const duration = 240;
    await writeFile(join(directory, file), wav(duration, frequency));
    const [version] = await db
      .insert(versions)
      .values({
        trackId: demo.id,
        name,
        filename: file,
        original: file,
        playback: file,
        duration,
        state: "ready",
        status: "work in progress",
        download: true,
        uploadedAt: new Date(),
        metadata: {
          mime: "audio/wav",
          lufs: -27,
          peak: -24,
          truePeak: -24,
          lra: 0,
        },
        peaks: Array.from(
          { length: 160 },
          (_, i) => 0.15 + 0.7 * Math.abs(Math.sin(i * 0.21)),
        ),
      })
      .returning();
    demoVersions.push(version);
  }
  await db.insert(versions).values({
    trackId: demo.id,
    name: "Missing Mix",
    filename: "missing.wav",
    state: "missing",
    status: "work in progress",
  });

  const share = token();
  const unavailable = token();
  await db.insert(links).values([
    {
      id: share,
      trackId: demo.id,
      label: "QA private share label",
      pinnedOrder: demoVersions[0].position,
      download: true,
    },
    {
      id: unavailable,
      trackId: demo.id,
      label: "Disabled share",
      active: false,
    },
  ]);
  await db.insert(comments).values([
    {
      versionId: demoVersions[0].id,
      linkId: share,
      name: "Fixture Listener",
      body: "Public feedback fixture",
      start: 5,
    },
    {
      versionId: demoVersions[1].id,
      name: owner.name,
      owner: true,
      authorId: owner.id,
      body: "Private feedback fixture",
    },
  ]);

  const artwork = "qa-release.png";
  await copyFile(icon, join(directory, artwork));
  const [release] = await db
    .insert(releases)
    .values({
      artistId: artist.id,
      title: "Signals in Sequence",
      slug: "signals-in-sequence",
      kind: "ep",
      cover: artwork,
      published: true,
      audioEnabled: true,
    })
    .returning();
  for (const [position, title, frequency] of [
    [1, "Opening Signal", 440],
    [2, "Closing Signal", 550],
  ] as const) {
    const original = `qa-release-${position}.wav`;
    const playback = `qa-release-${position}.mp3`;
    await writeFile(join(directory, original), wav(7, frequency));
    execFileSync("ffmpeg", [
      "-nostdin",
      "-v",
      "error",
      "-y",
      "-i",
      join(directory, original),
      "-c:a",
      "libmp3lame",
      "-b:a",
      "320k",
      join(directory, playback),
    ]);
    await db.insert(releaseTracks).values({
      releaseId: release.id,
      title,
      position,
      original,
      playback,
      duration: 7,
      sampleRate: 44100,
      bitDepth: 16,
      audioMeasurements: { lufs: -27, peak: -24, truePeak: -24 },
    });
  }
  await db
    .insert(releaseTracks)
    .values({ releaseId: release.id, title: "Credits Only", position: 3 });

  await writeFile(
    output,
    JSON.stringify({
      bearer,
      demo: demo.id,
      idle: idle.id,
      share,
      unavailable,
      release: `/artists/${artist.slug}/${release.slug}`,
    }),
    { mode: 0o600 },
  );
} finally {
  await pool.end();
}
