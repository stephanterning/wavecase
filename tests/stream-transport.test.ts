import { test, type TestContext } from "node:test";
import assert from "node:assert/strict";
import { compressedAudioCache } from "../app/components/compressed-audio-cache";
import { BufferedAudio } from "../app/components/buffered-audio";
import { ReleasePlayback } from "../app/components/release-playback";
import type { StreamManifest } from "../app/domain/audio-stream";

const manifest: StreamManifest = {
  revision: "a".repeat(64),
  frames: 48_000,
  channels: 1,
  sampleRate: 48_000,
  chunkFrames: 96_000,
};
const tick = () => new Promise<void>((resolve) => setImmediate(resolve));
class Node {
  onprocessorerror?: () => void;
  port = {
    onmessage: null as null | ((event: { data: object }) => void),
    commands: [] as {
      index?: number;
      indices?: number[];
      type: string;
      playing?: boolean;
      generation?: number;
      frame?: number;
    }[],
    postMessage: (message: {
      type: string;
      playing?: boolean;
      generation?: number;
      frame?: number;
    }) => {
      this.port.commands.push(message);
      if (message.type === "seek")
        queueMicrotask(() =>
          this.port.onmessage?.({
            data: {
              generation: message.generation,
              frame: message.frame,
              playing: message.playing,
              waiting: false,
              ended: false,
              loops: 0,
              clock: 0,
            },
          }),
        );
    },
  };
  gain = {
    value: 1,
    setValueAtTime() {},
    cancelScheduledValues() {},
    linearRampToValueAtTime() {},
  };
  connect() {}
  disconnect() {}
}
function fixture(t: TestContext) {
  const previous = Object.getOwnPropertyDescriptor(globalThis, "window");
  Object.defineProperty(globalThis, "window", {
    configurable: true,
    value: { location: { href: "https://example.test/" } },
  });
  t.after(() => {
    if (previous) Object.defineProperty(globalThis, "window", previous);
    else Reflect.deleteProperty(globalThis, "window");
  });
  const context = Object.assign(new EventTarget(), {
    state: "running",
    currentTime: 0,
    createGain: () => new Node(),
    destination: {},
  }) as unknown as AudioContext;
  const nodes: Node[] = [];
  const audio = new BufferedAudio(context, async () => {
    const node = new Node();
    nodes.push(node);
    return node as unknown as AudioWorkletNode;
  });
  t.after(() => {
    audio.destroy();
    compressedAudioCache.clear();
  });
  return { audio, nodes, context };
}

test("pause during initial transfer prevents a delayed automatic start", async (t) => {
  const { audio, nodes } = fixture(t);
  let finish: (() => void) | undefined;
  t.mock.method(globalThis, "fetch", async (input: RequestInfo | URL) => {
    if (String(input).includes("stream=manifest"))
      return Response.json(manifest);
    return new Promise<Response>((resolve) => {
      finish = () => resolve(new Response(new ArrayBuffer(48_000 * 4)));
    });
  });
  audio.src = "/audio";
  const play = audio.play();
  while (!finish) await tick();
  audio.pause();
  finish();
  await play;
  await tick();
  assert.equal(audio.paused, true);
  assert.equal(audio.readyState, 4);
  assert.ok(
    nodes[0].port.commands
      .filter((message) => message.type === "seek")
      .every((message) => !message.playing),
  );
});

test("replacing a pending transfer aborts it and a stale failure cannot poison the new source", async (t) => {
  const { audio, nodes } = fixture(t);
  let firstSignal: AbortSignal | undefined;
  t.mock.method(
    globalThis,
    "fetch",
    async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input).includes("stream=manifest"))
        return Response.json(manifest);
      if (String(input).includes("/first?")) {
        firstSignal = init!.signal!;
        return new Promise<Response>((_resolve, reject) =>
          firstSignal!.addEventListener(
            "abort",
            () => reject(firstSignal!.reason),
            { once: true },
          ),
        );
      }
      return new Response(new ArrayBuffer(48_000 * 4));
    },
  );
  audio.src = "/first";
  const first = audio.play();
  while (!firstSignal) await tick();
  audio.src = "/second";
  await audio.play();
  await first;
  await tick();
  assert.equal(firstSignal.aborted, true);
  assert.equal(audio.error, null);
  assert.equal(audio.paused, false);
  assert.equal(audio.readyState, 4);
  assert.ok(
    nodes[0].port.commands.some((message) => message.type === "dispose"),
  );
  assert.ok(
    nodes[1].port.commands.some(
      (message) => message.type === "seek" && message.playing,
    ),
  );
});

test("revoked or malformed parts fail closed and release the audio output", async (t) => {
  const { audio, nodes } = fixture(t);
  t.mock.method(globalThis, "fetch", async (input: RequestInfo | URL) =>
    String(input).includes("stream=manifest")
      ? Response.json(manifest)
      : new Response(null, { status: 404 }),
  );
  audio.src = "/audio";
  await assert.rejects(audio.play());
  await tick();
  assert.equal(audio.paused, true);
  assert.ok(audio.error);
  assert.ok(
    nodes[0].port.commands.some((message) => message.type === "dispose"),
  );
});

test("returning to a seek target starts a fresh transfer while its aborted fetch settles", async (t) => {
  const { audio } = fixture(t);
  let settle: (() => void) | undefined;
  let attempts = 0;
  t.mock.method(
    globalThis,
    "fetch",
    async (input: RequestInfo | URL, init?: RequestInit) => {
      const part = new URL(String(input)).searchParams.get("stream");
      if (part === "manifest")
        return Response.json({ ...manifest, frames: 120 * 48_000 });
      if (part === "20" && ++attempts === 1)
        return new Promise<Response>((_, reject) => {
          settle = () => reject(init!.signal!.reason);
        });
      return new Response(new ArrayBuffer(96_000 * 4));
    },
  );
  audio.src = "/audio";
  await tick();
  audio.currentTime = 40;
  await tick();
  audio.currentTime = 90;
  await tick();
  audio.currentTime = 40;
  await tick();
  settle!();
  await tick();
  assert.equal(attempts, 2);
  assert.equal(audio.seeking, false);
  assert.equal(audio.currentTime, 40);
  assert.equal(audio.error, null);
});

test("compressed reuse revalidates access, keeps decoder input intact and isolates grants and revisions", async (t) => {
  const { audio, context } = fixture(t);
  let revision = manifest.revision,
    denied = false;
  let gets = 0,
    heads = 0,
    decodes = 0;
  Object.assign(context, {
    decodeAudioData: async (bytes: ArrayBuffer) => {
      decodes++;
      assert.equal(bytes.byteLength, 1);
      structuredClone(bytes, { transfer: [bytes] });
      return {
        sampleRate: 48_000,
        numberOfChannels: 1,
        length: 48_000,
        getChannelData: () => new Float32Array(48_000),
      };
    },
  });
  t.mock.method(
    globalThis,
    "fetch",
    async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input).includes("stream=manifest"))
        return Response.json({
          ...manifest,
          revision,
          flacRate: 48_000,
          flacSamples: 48_000,
        });
      if (init?.method === "HEAD") {
        heads++;
        return new Response(null, { status: denied ? 404 : 200 });
      }
      gets++;
      return new Response(new Uint8Array([7]));
    },
  );
  const ready = async () => {
    for (let i = 0; i < 200 && !audio.error && audio.readyState < 4; i++)
      await tick();
    assert.equal(audio.readyState, 4);
    assert.equal(audio.error, null);
  };
  audio.src = "/audio?share=one";
  await ready();
  assert.equal(gets, 1);
  audio.load();
  await ready();
  assert.equal(gets, 1);
  assert.equal(heads, 1);
  assert.equal(decodes, 2);
  audio.src = "/audio?share=two";
  await ready();
  assert.equal(gets, 2);
  revision = "b".repeat(64);
  audio.src = "/audio?share=one";
  await ready();
  assert.equal(gets, 3);
  denied = true;
  audio.src = "https://example.test/audio?share=one";
  for (let i = 0; i < 200 && !audio.error; i++) await tick();
  assert.ok(audio.error);
  assert.equal(decodes, 4, "denied cached bytes are never decoded");
  assert.equal(
    compressedAudioCache.byteLength,
    1,
    "all cached revisions of the affected source are removed",
  );
});

test("uncompressed PCM never enters the compressed cache", async (t) => {
  const { audio } = fixture(t);
  let gets = 0;
  t.mock.method(globalThis, "fetch", async (input: RequestInfo | URL) => {
    if (String(input).includes("stream=manifest"))
      return Response.json(manifest);
    gets++;
    return new Response(new ArrayBuffer(48_000 * 4));
  });
  audio.src = "/pcm";
  for (let i = 0; i < 10 && audio.readyState < 4; i++) await tick();
  audio.load();
  for (let i = 0; i < 10 && audio.readyState < 4; i++) await tick();
  assert.equal(gets, 2);
  assert.equal(compressedAudioCache.byteLength, 0);
});

const longTrack = { ...manifest, frames: 250 * 48_000 };
const partBytes = () => new Response(new ArrayBuffer(96_000 * 4));

test("an isolated 503 during refill preserves buffered playback and retries the same part", async (t) => {
  const { audio, nodes } = fixture(t);
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let attempts = 0;
  t.mock.method(globalThis, "fetch", async (url: string) => {
    const part = new URL(url).searchParams.get("stream");
    if (part === "manifest") return Response.json(longTrack);
    if (part === "10" && ++attempts === 1)
      return new Response(null, { status: 503 });
    return partBytes();
  });
  audio.src = "/demo";
  await audio.play();
  await tick();
  assert.equal(attempts, 1);
  assert.equal(audio.paused, false);
  assert.equal(audio.error, null);
  t.mock.timers.tick(250);
  await tick();
  assert.equal(attempts, 2);
  assert.equal(audio.paused, false);
  assert.equal(nodes.length, 1);
  assert.equal(
    nodes[0].port.commands.filter((x) => x.type === "chunk").length,
    11,
  );
});

test("repeat prepares the next twenty seconds after the tail and keeps the decoded window bounded", async (t) => {
  const { audio, nodes } = fixture(t);
  const parts: number[] = [];
  t.mock.method(globalThis, "fetch", async (url: string) => {
    const part = new URL(url).searchParams.get("stream");
    if (part === "manifest") return Response.json(longTrack);
    parts.push(Number(part));
    return partBytes();
  });
  audio.src = "/demo";
  audio.loop = true;
  await audio.play();
  await tick();
  audio.currentTime = 234;
  await tick();
  parts.length = 0;
  const port = nodes[0].port;
  const generation = port.commands.findLast(
    (c) => c.type === "seek",
  )!.generation;
  for (let second = 236; second < 250; second += 2) {
    port.onmessage?.({
      data: {
        generation,
        frame: second * 48000,
        playing: true,
        clock: 0,
        loops: 0,
      },
    });
    await tick();
  }
  assert.deepEqual(parts, [3, 4, 5, 6, 7, 8, 9]);
  const live = new Set<number>();
  for (const command of port.commands) {
    if (command.type === "chunk") live.add(command.index!);
    if (command.type === "evict")
      for (const i of command.indices!) live.delete(i);
    assert.ok(live.size <= 18);
  }
  assert.ok(live.has(124));
  for (let i = 0; i < 10; i++) assert.ok(live.has(i));
  port.onmessage?.({
    data: { generation, frame: 128, playing: true, clock: 0, loops: 1 },
  });
  await tick();
  assert.equal(audio.currentTime, 128 / 48000);
  assert.equal(audio.paused, false);
  assert.equal(parts.at(-1), 10);
});

test("network retries respect source cancellation and stop immediately on revision mismatch", async (t) => {
  const { audio } = fixture(t);
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const calls: string[] = [];
  t.mock.method(globalThis, "fetch", async (url: string) => {
    const { pathname, searchParams } = new URL(url);
    if (searchParams.get("stream") === "manifest")
      return Response.json(manifest);
    calls.push(pathname);
    if (pathname === "/old") throw new TypeError("Network error");
    return new Response(null, { status: 409 });
  });
  audio.src = "/old";
  await tick();
  audio.src = "/changed";
  await tick();
  t.mock.timers.tick(30000);
  await tick();
  assert.deepEqual(calls, ["/old", "/changed"]);
  assert.ok(audio.error);
});

test("background suspension freezes progress and foreground recovery respects Pause", async (t) => {
  const page = Object.assign(new EventTarget(), { visibilityState: "hidden" });
  Object.defineProperty(globalThis, "document", {
    configurable: true,
    value: page,
  });
  t.after(() => {
    Reflect.deleteProperty(globalThis, "document");
  });
  const { audio, context, nodes } = fixture(t);
  let resumes = 0,
    waiting = 0,
    playing = 0;
  Object.assign(context, {
    resume: async () => {
      resumes++;
    },
  });
  t.mock.method(globalThis, "fetch", async (url: string) =>
    url.includes("manifest") ? Response.json(longTrack) : partBytes(),
  );
  audio.src = "/demo";
  await audio.play();
  await tick();
  audio.addEventListener("waiting", () => waiting++);
  audio.addEventListener("playing", () => playing++);
  const suspend = () => {
    Object.assign(context, { state: "suspended" });
    context.dispatchEvent(new Event("statechange"));
  };
  Object.assign(context, { currentTime: 3 });
  suspend();
  assert.equal(waiting, 1);
  assert.equal(resumes, 0);
  page.visibilityState = "visible";
  page.dispatchEvent(new Event("visibilitychange"));
  assert.equal(resumes, 1);
  Object.assign(context, { state: "running" });
  context.dispatchEvent(new Event("statechange"));
  assert.equal(playing, 0);
  const port = nodes[0].port;
  const generation = port.commands.findLast(
    (c) => c.type === "seek",
  )!.generation;
  port.onmessage?.({
    data: { generation, frame: 3 * 48000, playing: true, clock: 3, loops: 0 },
  });
  assert.equal(playing, 1);
  page.visibilityState = "hidden";
  suspend();
  audio.pause();
  page.visibilityState = "visible";
  page.dispatchEvent(new Event("visibilitychange"));
  assert.equal(resumes, 1);
  assert.equal(audio.paused, true);
});

test("release retry after an output failure resumes the track without counting a new play", async (t) => {
  const { audio, nodes } = fixture(t);
  t.mock.method(globalThis, "fetch", async (url: string) =>
    url.includes("manifest") ? Response.json(longTrack) : partBytes(),
  );
  let plays = 0;
  const playback = new ReleasePlayback(
    (media) => media.play(),
    () => plays++,
  );
  const detach = playback.attach(audio);
  playback.start(
    {
      releaseId: "release",
      url: "/release",
      title: "Release",
      artwork: null,
      countPlays: true,
      tracks: [
        { id: "one", title: "One", artist: "Artist", duration: 250, gainDb: 0 },
      ],
    },
    "one",
  );
  await tick();
  playback.seek(32);
  await tick();
  nodes[0].onprocessorerror?.();
  assert.equal(playback.getSnapshot().status, "error");
  await playback.play();
  await tick();
  assert.equal(nodes.length, 2);
  assert.equal(playback.getSnapshot().status, "playing");
  assert.equal(audio.currentTime, 32);
  assert.equal(plays, 1);
  detach();
});

test("a persistent outage ends the retry cycle and leaves the player ready for manual retry", async (t) => {
  const { audio } = fixture(t);
  t.mock.timers.enable({ apis: ["setTimeout"] });
  let now = 0,
    requests = 0;
  t.mock.method(performance, "now", () => now);
  t.mock.method(globalThis, "fetch", async () => {
    requests++;
    return new Response(null, { status: 503 });
  });
  audio.src = "/demo";
  await tick();
  for (now = 250; now <= 30_000; now += 250) {
    t.mock.timers.tick(250);
    await tick();
  }
  assert.ok(requests > 1 && requests < 12);
  assert.ok(audio.error);
  assert.equal(audio.paused, true);
  t.mock.method(globalThis, "fetch", async (url: string) =>
    url.includes("manifest") ? Response.json(longTrack) : partBytes(),
  );
  await audio.play();
  await tick();
  assert.equal(audio.error, null);
  assert.equal(audio.paused, false);
});
