import type { ActionFunctionArgs, LoaderFunctionArgs } from "react-router";
import { z } from "zod";
import * as artwork from "./cover";
import * as artistImage from "./artist-image";
import * as analytics from "./analytics";
import * as dashboard from "./dashboard";
import * as events from "./events";
import * as feedback from "./feedback";
import * as library from "./library";
import * as media from "./media";
import * as share from "./share";
import * as status from "./track-status";
import * as track from "./track";
import * as visits from "./visits";
import { maxUploadBytes } from "../server/config";
import { appleAppID } from "../server/associated-domains";
import { nativeCatalog } from "../server/native-catalog";
import { nativeRequest } from "../server/native-auth";
import { requireUser } from "../server/security";

function json(value: unknown, status = 200) {
  return Response.json(value, {
    status,
    headers: { "Cache-Control": "private, no-store" },
  });
}

function mediaMetadata(value: Record<string, unknown> | null) {
  const numericKeys = ["lufs", "peak", "truePeak", "lra"] as const;
  return Object.fromEntries(
    numericKeys.flatMap((key) =>
      typeof value?.[key] === "number" && Number.isFinite(value[key])
        ? [[key, value[key]]]
        : [],
    ),
  );
}

async function demos(args: LoaderFunctionArgs) {
  const data = await library.loader(args);
  return {
    tracks: data.tracks.map(
      ({
        id,
        title,
        artist,
        artistId,
        cover,
        favorite,
        versionCount,
        updatedAt,
        createdAt,
        latestVersion,
        latestStatus,
        latestState,
      }) => ({
        id,
        title,
        artist,
        artistId,
        cover,
        favorite,
        versionCount,
        updatedAt,
        createdAt,
        latestVersion,
        latestStatus,
        latestState,
      }),
    ),
    artists: data.artists,
    availableSources: data.availableSources,
    playable: data.playable.map((v) => ({
      ...v,
      metadata: mediaMetadata(v.metadata),
    })),
  };
}

async function demo(args: LoaderFunctionArgs) {
  const data = await track.loader(args);
  return {
    ...data,
    versions: data.versions.map((v) => ({
      ...v,
      metadata: mediaMetadata(v.metadata),
    })),
  };
}

async function activity(args: LoaderFunctionArgs) {
  const { track: item, links, versions, events } = await analytics.loader(args);
  return { track: { id: item.id, title: item.title }, links, versions, events };
}

async function me({ request }: LoaderFunctionArgs) {
  const { id, name, email, admin } = await requireUser(request);
  return { id, name, email, admin };
}

type Endpoint = {
  get?: (args: LoaderFunctionArgs) => unknown | Promise<unknown>;
  post?: (args: ActionFunctionArgs) => unknown | Promise<unknown>;
};

const endpoints: Record<string, Endpoint> = {
  ...nativeCatalog,
  me: { get: me },
  home: { get: dashboard.loader },
  demos: { get: demos, post: library.action },
  demo: { get: demo, post: track.action },
  share: { get: demo, post: share.action },
  "demo-status": { get: status.loader },
  "share-status": { get: status.loader },
  activity: { get: activity },
  artwork: { get: artwork.loader },
  "artist-image": { get: artistImage.loader },
  media: { get: media.nativeLoader, post: media.action },
  feedback: { get: feedback.loader, post: feedback.action },
  "demo-feedback": { get: feedback.nativeDemoFeedback },
  events: { post: events.action },
  visits: { post: visits.action },
};

const parameterNames: Record<string, string[]> = {
  me: [],
  home: [],
  demos: [],
  demo: ["id"],
  share: ["share"],
  "demo-status": ["id"],
  "share-status": ["share"],
  activity: ["id"],
  artwork: ["id"],
  "artist-image": ["id"],
  media: ["id"],
  feedback: ["id"],
  "demo-feedback": ["id"],
  events: ["id"],
  visits: ["share"],
  artists: [],
  artist: ["id"],
  releases: [],
  release: ["id"],
  "public-artist": ["artist"],
  "public-release": ["artist", "release"],
  songwriter: ["songwriter"],
  "release-assets": ["id", "kind"],
  "artist-invitation": ["invitation"],
  account: [],
  admin: [],
};

const pathPart = /^[\p{L}\p{M}\p{N}_. -]{1,256}$/u;

async function responseFor(value: unknown): Promise<Response> {
  if (value instanceof Response) {
    if (value.status >= 300 && value.status < 400 && value.status !== 304) {
      const location = value.headers.get("Location");
      if (!location?.startsWith("/") || location.startsWith("//"))
        return json({ error: "Unexpected server response." }, 502);
      return json({ ok: true, location });
    }
    return value;
  }
  if (typeof value === "object" && value !== null) {
    if (
      "type" in value &&
      value.type === "DataWithResponseInit" &&
      "data" in value
    ) {
      const init = "init" in value ? (value.init as ResponseInit | null) : null;
      return json(value.data, init?.status ?? 200);
    }
    if ("error" in value && typeof value.error === "string")
      return json(value, 400);
    return json({ ok: true, ...value });
  }
  return json({ ok: true });
}

async function handle(args: LoaderFunctionArgs | ActionFunctionArgs) {
  const { request } = args;
  const [route, ...values] = (args.params["*"] || "").split("/");
  try {
    if (
      !Object.hasOwn(parameterNames, route) ||
      !Object.hasOwn(endpoints, route)
    )
      return json({ error: "Not found." }, 404);
    const names = parameterNames[route];
    if (
      names.length !== values.length ||
      values.some(
        (value, i) =>
          value === "." ||
          value === ".." ||
          (names[i] === "id"
            ? !z.uuid().safeParse(value).success
            : !pathPart.test(value)),
      )
    )
      return json({ error: "Not found." }, 404);
    const isRead = request.method === "GET" || request.method === "HEAD";
    const method = isRead ? "get" : "post";
    const endpoint = endpoints[route];
    const handler = endpoint[method];
    if (!handler || (!isRead && request.method !== "POST"))
      return new Response(null, {
        status: 405,
        headers: {
          Allow: [endpoint.get && "GET, HEAD", endpoint.post && "POST"]
            .filter(Boolean)
            .join(", "),
        },
      });
    const params = Object.fromEntries(
      names.map((name, i) => [name, values[i]]),
    );
    const native = await nativeRequest(request);
    return await responseFor(
      await handler({ ...args, params, request: native }),
    );
  } catch (error) {
    if (error instanceof Response) {
      const body =
        error.status >= 500
          ? "Wavecase could not complete the request."
          : (await error.text()).slice(0, 1000);
      return json(
        { error: body || "The request was unsuccessful." },
        error.status,
      );
    }
    if (error instanceof z.ZodError)
      return json({ error: "Check the entered values and try again." }, 400);
    console.error("Native API request failed", {
      route,
      method: request.method,
      error: error instanceof Error ? error.name : "Unknown",
    });
    return json({ error: "Wavecase could not complete the request." }, 500);
  }
}

export const loader = handle;
export const action = handle;

export function discovery() {
  return json({
    product: "wavecase",
    apiVersions: [1],
    capabilities: [
      "passkey-web",
      "demos",
      "releases",
      "artists",
      ...(appleAppID() ? ["passkey-native"] : []),
    ],
    maxUploadBytes: maxUploadBytes(),
  });
}
