import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";
import { eq, inArray } from "drizzle-orm";
import { RouterContextProvider } from "react-router";
import { action, discovery, loader } from "../app/routes/native-api";
import { db, pool } from "../app/server/db";
import {
  comments,
  links,
  sessions,
  tracks,
  users,
  versions,
} from "../app/server/schema";
import { hash, nativeSessionId, origin, token } from "../app/server/security";
import { enabled } from "./database";

after(() => pool.end());

function native(path: string, init?: RequestInit) {
  const url = new URL(`${origin}/api/native/v1/${path}`);
  const request = new Request(url, init);
  const args = {
    request,
    context: new RouterContextProvider(),
    url,
    pattern: "/api/native/v1/*",
    params: { "*": path.split("?")[0] },
  };
  return request.method === "GET" || request.method === "HEAD"
    ? loader(args)
    : action(args);
}

test("native API discovery exposes a negotiated contract without a session", async () => {
  const result = await discovery();
  assert.equal(result.status, 200);
  assert.equal(result.headers.get("cache-control"), "private, no-store");
  const data = await result.json();
  assert.equal(data.product, "wavecase");
  assert.ok(data.apiVersions.includes(1));
  assert.ok(data.maxUploadBytes > 0);
});

test(
  "native API keeps demo mutations, assets and listener feedback scoped to their grants",
  { skip: !enabled },
  async (t) => {
    const owner = randomUUID(),
      outsider = randomUUID();
    const ownerBearer = token(),
      outsiderBearer = token(),
      webCookie = token();
    const ownerHeader = { authorization: `Bearer ${ownerBearer}` };
    const outsiderHeader = { authorization: `Bearer ${outsiderBearer}` };
    const browserHeader = { cookie: `session=${webCookie}` };
    const directory = await mkdtemp(join(tmpdir(), "wavecase-native-api-"));
    const previousDirectory = process.env.DATA_DIR;
    process.env.DATA_DIR = directory;
    const version = randomUUID();
    const share = token();
    const secondShare = token();
    t.after(async () => {
      try {
        await db.delete(comments).where(eq(comments.versionId, version));
        await db.delete(links).where(inArray(links.id, [share, secondShare]));
        await db.delete(versions).where(eq(versions.id, version));
        await db.delete(tracks).where(eq(tracks.ownerId, owner));
        await db
          .delete(sessions)
          .where(inArray(sessions.userId, [owner, outsider]));
        await db.delete(users).where(inArray(users.id, [owner, outsider]));
      } finally {
        if (previousDirectory === undefined) delete process.env.DATA_DIR;
        else process.env.DATA_DIR = previousDirectory;
        await rm(directory, { recursive: true, force: true });
      }
    });
    await db.insert(users).values([
      {
        id: owner,
        name: "Native API owner",
        email: `${owner}@example.invalid`,
      },
      {
        id: outsider,
        name: "Unrelated admin",
        email: `${outsider}@example.invalid`,
        admin: true,
      },
    ]);
    const expires = new Date(Date.now() + 600000);
    await db.insert(sessions).values([
      { id: nativeSessionId(ownerBearer), userId: owner, expires },
      { id: nativeSessionId(outsiderBearer), userId: outsider, expires },
      { id: hash(webCookie), userId: owner, expires },
    ]);
    const create = (headers: HeadersInit) =>
      native("demos", {
        method: "POST",
        headers,
        body: new URLSearchParams({ title: "First native demo" }),
      });
    assert.equal((await create(browserHeader)).status, 401);
    assert.equal(
      (await create({ ...ownerHeader, origin: "https://different.example" }))
        .status,
      403,
    );
    assert.equal(
      (await native("demos", { headers: browserHeader })).status,
      401,
    );
    const created = await create(ownerHeader);
    assert.equal(created.status, 200);
    const { location } = await created.json();
    const track = location.split("/").at(-1);
    assert.match(location, /^\/tracks\/[a-f0-9-]+$/);
    const index = await native("demos", { headers: ownerHeader });
    assert.ok(
      (await index.json()).tracks.some(
        (entry: { id: string }) => entry.id === track,
      ),
    );
    assert.equal(
      (await native(`demo/${track}`, { headers: outsiderHeader })).status,
      404,
    );
    const own = await native(`demo/${track}`, { headers: ownerHeader });
    assert.equal((await own.json()).track.title, "First native demo");

    const file = `${randomUUID()}.wav`;
    await writeFile(join(directory, file), Buffer.from([1, 2, 3, 4]));
    await db.insert(versions).values({
      id: version,
      trackId: track,
      name: "Mix",
      filename: "mix.wav",
      original: file,
      playback: file,
      state: "ready",
      duration: 10,
      metadata: { mime: "audio/wav" },
    });
    await db.insert(links).values([
      { id: share, trackId: track, label: "Private label" },
      { id: secondShare, trackId: track, label: "Another private label" },
    ]);

    const listener = await native(`share/${share}`);
    assert.equal(listener.status, 200);
    const snapshot = await listener.json();
    assert.equal(snapshot.owner, false);
    assert.equal(snapshot.versions[0].name, "Mix");
    assert.deepEqual(snapshot.links, []);
    assert.equal(snapshot.versions[0].filename, undefined);

    const protectedMedia = `media/${version}`;
    assert.equal(
      (await native(protectedMedia, { headers: outsiderHeader })).status,
      404,
    );
    const media = await native(`${protectedMedia}?share=${share}`, {
      headers: { range: "bytes=1-2" },
    });
    assert.equal(media.status, 206);
    assert.deepEqual([...new Uint8Array(await media.arrayBuffer())], [2, 3]);

    const feedback = `feedback/${version}`;
    const body = JSON.stringify({
      name: "Listener",
      body: "Only on this link",
      start: 5,
      end: null,
      secret: token(),
    });
    const posted = await native(`${feedback}?share=${share}`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body,
    });
    assert.equal(posted.status, 200);
    const ownFeedback = await native(`${feedback}?share=${share}`);
    assert.equal((await ownFeedback.json())[0].body, "Only on this link");
    const externalFeedback = await native(`${feedback}?share=${secondShare}`);
    assert.deepEqual(await externalFeedback.json(), []);
    assert.equal(
      (await native(feedback, { headers: outsiderHeader })).status,
      404,
    );

    const aggregate = `demo-feedback/${track}`;
    assert.equal((await native(`${aggregate}?share=${share}`)).status, 404);
    assert.equal(
      (await native(aggregate, { headers: outsiderHeader })).status,
      404,
    );
    const ownerFeedback = await native(aggregate, { headers: ownerHeader });
    assert.equal(ownerFeedback.status, 200);
    assert.deepEqual(
      (await ownerFeedback.json()).map(({ body }: { body: string }) => body),
      ["Only on this link"],
    );

    await db.update(links).set({ active: false }).where(eq(links.id, share));
    const revoked = await native(`${protectedMedia}?share=${share}`, {
      method: "HEAD",
      headers: { "if-none-match": media.headers.get("etag")! },
    });
    assert.equal(revoked.status, 404);
    assert.equal((await native(`${feedback}?share=${share}`)).status, 404);
  },
);
