import type { ActionFunctionArgs, LoaderFunctionArgs } from "react-router";
import {
  action as updateAccount,
  loader as readAccount,
} from "../routes/account";
import { action as updateAdmin, loader as readAdmin } from "../routes/admin";
import {
  action as updateArtist,
  loader as readArtist,
} from "../routes/artist-edit";
import {
  action as acceptInvitation,
  loader as readInvitation,
} from "../routes/artist-invitation";
import {
  action as createArtist,
  loader as listArtists,
} from "../routes/artist-profiles";
import { loader as readPublicArtist } from "../routes/artist";
import {
  action as updateReleaseAsset,
  loader as readReleaseAsset,
} from "../routes/release-assets";
import {
  action as updateRelease,
  loader as readRelease,
} from "../routes/release-edit";
import {
  action as createRelease,
  loader as listReleases,
} from "../routes/releases";
import { loader as readSongwriter } from "../routes/songwriter";
import { releasePath } from "../domain/releases";
import { getReleaseService } from "../domain/release-services";
import type { DemoListData } from "./demo-list";
import { isPreview } from "./preview";
import { publicRelease, releaseAccessByPath } from "./releases";
import type { artists, releases, releaseTracks, users } from "./schema";
import { hash, origin, requireUser } from "./security";

type Endpoint = {
  get?: (args: LoaderFunctionArgs) => unknown | Promise<unknown>;
  post?: (args: ActionFunctionArgs) => unknown | Promise<unknown>;
};

function artistSummary(artist: typeof artists.$inferSelect) {
  return {
    id: artist.id,
    name: artist.name,
    slug: artist.slug,
    image: Boolean(artist.image),
  };
}

function releaseSummary(release: typeof releases.$inferSelect) {
  return {
    id: release.id,
    artistId: release.artistId,
    title: release.title,
    slug: release.slug,
    kind: release.kind,
    cover: Boolean(release.cover),
    published: release.published,
    releaseDate: release.metadata.releaseDate ?? null,
    createdAt: release.createdAt,
  };
}

function releaseTrack(track: typeof releaseTracks.$inferSelect) {
  return {
    id: track.id,
    title: track.title,
    position: track.position,
    metadata: track.metadata,
    duration: track.duration,
    sampleRate: track.sampleRate,
    bitDepth: track.bitDepth,
    available: Boolean(track.original && track.playback),
    processing: Boolean(track.pendingOriginal),
    error: track.error,
    revision: track.playback ? hash(track.playback) : null,
  };
}

function userProfile(
  user: Pick<typeof users.$inferSelect, "id" | "name" | "email" | "admin">,
) {
  return { id: user.id, name: user.name, email: user.email, admin: user.admin };
}

function nativeLinks(links: { label: string; url: string }[]) {
  return links.map(({ label, url }) => ({
    label,
    url,
    service: getReleaseService(url),
  }));
}

export function nativeDemoListing(data: DemoListData) {
  return {
    tracks: data.tracks.map((track) => ({
      id: track.id,
      artistId: track.artistId,
      title: track.title,
      artist: track.artist,
      cover: track.cover,
      favorite: track.favorite,
      versionCount: track.versionCount,
      updatedAt: track.updatedAt,
      createdAt: track.createdAt,
      latestVersion: track.latestVersion,
      latestStatus: track.latestStatus,
      latestState: track.latestState,
    })),
    playable: data.playable.map((version) => ({
      id: version.id,
      trackId: version.trackId,
      name: version.name,
      duration: version.duration,
      revision: version.revision,
      metadata: {
        lufs: version.metadata?.lufs ?? null,
        peak: version.metadata?.peak ?? null,
        truePeak: version.metadata?.truePeak ?? null,
      },
    })),
    availableSources: data.availableSources,
  };
}

// Reuse existing scoped reads and mutations. These projections are the native
// contract and must not expose web loader data or filesystem keys by default.
export const nativeCatalog = {
  artists: { get: listArtists, post: createArtist },
  artist: {
    async get(args) {
      const data = await readArtist(args);
      return {
        artist: {
          ...artistSummary(data.artist),
          bio: data.artist.bio,
          links: nativeLinks(data.artist.links),
        },
        demos: nativeDemoListing(data.demos),
        releases: data.releases.map(releaseSummary),
        membershipManager: data.membershipManager,
        manager: data.manager,
        members: data.members,
        invitations: data.invitations.map(({ id, label, expires }) => ({
          id,
          label,
          expires,
          url: `${origin}/artist-invitations/${id}`,
        })),
      };
    },
    post: updateArtist,
  },
  "artist-invitation": {
    async get(args) {
      await requireUser(args.request);
      return readInvitation(args);
    },
    async post(args) {
      await requireUser(args.request);
      return acceptInvitation(args);
    },
  },
  releases: {
    async get(args) {
      const data = await listReleases(args);
      return {
        artists: data.artists.map(artistSummary),
        releases: data.releases.map(({ release, artist }) => ({
          release: releaseSummary(release),
          artist: artistSummary(artist),
        })),
      };
    },
    post: createRelease,
  },
  release: {
    async get(args) {
      const data = await readRelease(args);
      return {
        artist: artistSummary(data.artist),
        release: {
          ...releaseSummary(data.release),
          description: data.release.description,
          metadata: data.release.metadata,
          links: nativeLinks(data.release.links),
          audioEnabled: data.release.audioEnabled,
        },
        tracks: data.tracks.map(releaseTrack),
        stats: data.stats,
        page: Math.floor(data.page),
        downloads: data.downloads.map(({ id, email, detail, createdAt }) => ({
          id,
          email,
          detail,
          createdAt,
        })),
      };
    },
    post: updateRelease,
  },
  "public-artist": {
    async get(args) {
      const data = await readPublicArtist(args);
      return {
        ...data,
        artist: { ...data.artist, links: nativeLinks(data.artist.links) },
        releases: data.releases.map(releaseSummary),
      };
    },
  },
  "public-release": {
    async get({ request, params }) {
      const data = await releaseAccessByPath(
        request,
        params.artist!,
        params.release!,
      );
      const { release, artist, tracks, owner } = publicRelease(data);
      return {
        release: {
          ...release,
          links: nativeLinks(release.links),
          cover: Boolean(data.release.cover),
        },
        artist,
        tracks: tracks.map((track, i) => ({
          ...track,
          revision:
            track.available && data.tracks[i].playback
              ? hash(data.tracks[i].playback!)
              : null,
        })),
        owner,
        preview: isPreview(request),
        canonical: origin + releasePath(artist, release),
      };
    },
  },
  songwriter: { get: readSongwriter },
  "release-assets": { get: readReleaseAsset, post: updateReleaseAsset },
  account: {
    async get(args) {
      const { user, keys } = await readAccount(args);
      return { user: userProfile(user), keys };
    },
    post: updateAccount,
  },
  admin: {
    async get(args) {
      const data = await readAdmin(args);
      return {
        user: userProfile(data.user),
        openRegistration: data.settings?.openRegistration ?? false,
        users: data.users,
        invitations: data.invitations,
      };
    },
    post: updateAdmin,
  },
} satisfies Record<string, Endpoint>;
