# Wavecase current-function audit: catalog and public listening

Audited 2026-12-01 against the current checkout. This describes existing behavior, independently of its current visual design. Source was read; tests were inspected, not executed. Product contract: `docs/wavecase-specification.md`; implementation caveats: `docs/implementation-status.md` (its own last-written date is October 31).

## Route and surface inventory

| Surface | Current route | Existing actions |
| --- | --- | --- |
| Private artist list | `/artist-profiles` | Name-sorted artist cards; image/placeholder; release count; create artist with immutable suggested address. |
| Private artist workspace | `/artist-profiles/:id` | Profile/image/links editors; all draft and published releases; create release with selected artist; linked demo list; co-owner membership. |
| Private release list | `/releases` | Search by release title/artist, including query URL; artwork/placeholder, type and publication status; create draft. |
| Private release editor | `/releases/:id` | Artwork, metadata, service links, audio gate, publication checklist, publish/unpublish/delete, preview, track metadata/order, upload/replace/remove audio, add track. |
| Release activity | `/releases/:id?view=activity[&page=n]` | Page visits, per-track plays, per-link clicks, paginated download request history. |
| Public artist | `/artists/:artist` | Name/image/bio/service links; published discography; navigate to release. |
| Public release | `/artists/:artist/:release` | Artwork/identity/description; all tracks; play available tracks; seek; service links; release/track ZIP download; credits/songwriter navigation. |
| Songwriter listing | `/songwriter/:songwriter` | Derived name and deduplicated matching published releases across artists. |
| Artist invitation acceptance | `/artist-invitations/:invitation` | Sign in and return, explicit account confirmation, switch account, cancel, join shared workspace. |
| Protected resources and events | `/release-assets/:id/:kind`, `/artist-images/:id` | Artwork, audio incl. partial/HEAD requests, download format details, ZIP preparation, visit/play/click events. |

Route source: `app/routes.ts`. Catalog loaders/actions: `app/routes/artist-profiles.tsx`, `artist-edit.tsx`, `releases.tsx`, `release-edit.tsx`; public surfaces: `artist.tsx`, `release-page.tsx`, `songwriter.tsx`.

## Roles, ownership, and visibility

1. A personal account may create several artists. The artist creator is its membership manager. Accepted co-owners have the same music/content rights as the manager: artist editing, demo/version and release creation/editing/deletion/publication, share-link management, feedback moderation, and analytics including self-reported download emails.
2. Only the artist creator creates/revokes membership invitations and removes co-owners. Other members can leave; the creator cannot. Administrator privilege alone never grants access to other artists' drafts, private music, or analytics.
3. All artist profiles are public from creation, even with no published releases. Public profile pages never list demos or draft releases. Private artist workspaces list all releases plus every linked demo, including co-owner uploads and finished demos.
4. Draft release pages and media require current artist ownership. Published release metadata and artwork are publicly visible. A release-wide audio toggle controls both playback and downloads; visitors can still read metadata and follow service links while it is off.
5. Revocation/unpublishing must be honored by direct resource requests as well as visible controls. Public serializers do not expose private catalog internals, ownership identifiers, email records or pending audio filenames.

Source: `app/server/ownership.ts`, `app/server/releases.ts` (`ownedArtist`, `releaseAccess`, `publicRelease`), `app/server/artist-members.ts`.

## Artist functions

### Creation and addresses

- Required artist name, trimmed, 1–200 characters. Suggested lowercase hyphenated slug; user can set a meaningful alternative at creation. Globally unique artist slug. Address preview `/artists/<slug>`. Invalid/duplicate addresses report errors while retaining the form.
- Renaming a profile never changes its address or linked demo relationship.

### Workspace and editing

- Name, image or initial placeholder, biography (max 5000 characters), private preview link, release discography, linked demo list, Co-owners, external Links.
- Name/bio editor, image upload editor and link editor save separately. Saving profile fields preserves links; saving links preserves profile metadata.
- Accepted artist images: PNG/JPEG/WebP, up to 10 MB. Stored normalized PNG; cached WebP derivative no larger than 1000 px without upscaling for UI. Existing image can be replaced. There is no existing image-remove action.
- Links use separate Name and URL fields, can be added/removed in the scoped editor, max 30. Label required, max 100; HTTP(S) URL required, max 2000. Links appear publicly and open externally without referrer leakage.
- Release cards include draft/published state. Add release carries selected artist. Linked Work in progress list shares library search, favorite/sort/newest-version summaries and play controls; playback uses the workspace player.
- No artist-delete action exists in the current UI/backend.

### Co-owner invitation and membership

- Manager creates a single-use link with optional label (max 200); blank label becomes `Co-owner invitation`. It expires after seven days. User copies and personally sends the link; Wavecase does not email it or enumerate registered accounts.
- Invitation explanation discloses full existing/future access and editing/deletion/analytics rights. Pending rows have copy and immediate revoke; expired rows disappear on the open page at expiry. Successful acceptance replaces invitation with a member on reload.
- Member removal requires confirmation explaining loss of private access and retention of uploads/comments. Leaving has the same retention implication. Membership manager marker is visible.
- Invitation opening alone grants no access and never consumes it. Signed-out users sign in and return. Confirmation shows artist plus current account name/email; user may connect, use another account, or cancel. Changed session yields a fresh-account confirmation error. Existing members/managers see Already connected and cannot consume the invitation. Expired/revoked/consumed links are unavailable. Atomic consumption prevents two acceptances.

Source: `app/components/artist-coowners.tsx`, `app/routes/artist-invitation.tsx`, `app/server/artist-members.ts`.

## Release functions

### Create, list, publish, and remove

- Creation requires accessible primary artist, required title (max 200), type Single/EP/Album, and suggested editable-at-creation slug. Slug unique within artist; proposed immutable public address shown. Without artists, creation directs user to create one first.
- New release is a private draft. Release list includes shared artists and drafts; sorted by creation newest first; live title/artist search. There are deliberately no extra status/artist filter controls in the current release list.
- Publication requires artwork and at least one named track. Audio, release date, all credits, and service links are optional. Checklist shows artwork, track list and optional audio toggle. Publish is disabled until artwork and track exist, with server checks too.
- Saves of published releases take effect immediately. Unpublish confirmation explains immediate loss of public page/download access. Republishing retains the same URL.
- Permanent release deletion confirmation lists release/tracks/artwork/audio/activity and immediate public-page/download unavailability if published. Artist remains.
- Release identity has cover, title, linked artist, draft/published status, type and date. Details and Activity are separate views.

### Release metadata and links

- Editable: title, type, description, release date, genre. Expandable infrequent fields: label, catalog number, UPC, copyright, phonographic copyright and credits. Text metadata max 5000; date validates a real ISO date.
- Service/shop links use the same named HTTP(S) rows. Current public release UI recognizes nine service hostnames: Spotify, Deezer, SoundCloud, Amazon Music, Qobuz, YouTube, Apple Music, Tidal and TikTok. Amazon storefront links need `/music/player/`. Unknown services keep their supplied text label.
- One setting `Enable playback and email-gated downloads together` governs both functions, including direct resource access.
- Artwork upload/replacement accepts PNG/JPEG/WebP up to 10 MB. No release-artwork-remove action exists. No current primary-artist reassignment or slug editor exists.

### Track list and masters

- All tracks remain visible even without audio. Collapsed private rows summarize track number/name and `No audio`, `Processing audio…` or `Audio ready`.
- Add track requires title and appends after the largest current position. Track edit fields: position (1–999), title, artist, guests, version designation; expandable ISRC, songwriters, producers, credits; explicit switch. Changing to an occupied position swaps the other track into the former position.
- A track's audio is independent of every demo/version. No demo-to-release conversion exists.
- Upload master / Replace master accepts mono/stereo PCM WAV; 24-bit/48 kHz is preferred, not mandatory. Retains actual original bytes/tags/resolution. Shows actual bit depth/sample rate; lower/different source resolution is accurately disclosed.
- Pending replacement preserves current valid audio until successful processing; further upload disabled while processing. Failures show error, remove failed pending data and retain previous master/playback.
- Playback is generated LAME MP3 320 kbps quality 2, shared with MP3 downloads. Normalization uses measurements of decoded playback. Existing AAC migrates in background while old playback stays available. A measurement-wait state says Preparing playback and can leave eligible downloads available.
- Remove audio confirmation deletes master and downloads but keeps track metadata; on a published page visitors immediately see the track without audio. The code has no individual release-track deletion action. Audio removal can cancel a pending replacement.

Source: `app/components/release-editors.tsx`, `app/server/release-editor.ts`, `app/server/release-audio.ts`, `app/server/release-worker.ts`, `app/domain/releases.ts`.

## Editor interaction contract

- Scoped dialogs mount current values each time; explicit Save/Cancel, no autosave. Cancel on dirty fields asks to discard. Errors keep editor open. Successful save closes it and restores trigger focus. Saving one section preserves edits elsewhere.
- Navigation with unsaved edits requires confirmation. Preview shows saved data; dirty editors offer Save and preview / Preview saved version / Cancel. Save-and-preview stops if any save fails and reports which section.
- Owner preview uses listener interface without account/edit/return controls and records no analytics. Comment/download dialogs remain explorable but submission reports no request or saved email. Draft preview stays private and cannot download. Preview never publishes. Normal published owner views can show Back to editing.

Source: `app/components/editing.tsx`, `app/server/preview.ts`, `tests/preview.test.ts`.

## Public listening and discovery

- Public artist: name/image/bio/external links and only published releases, newest by release date (creation-date fallback). Empty discography has `No published releases yet.` Artist may exist before release publication.
- Public release: artwork, type/date/title, linked primary artist, description, ordered complete track list, optional service/shop links, download and expandable release/track credits. Guest/explicit labels appear at track level. A single-track heading adds distinct co-artists as plain text and guests using featuring; album guests are not promoted to release-wide credits.
- Track rows identify actual original format when available; otherwise say Audio not available here. Measurement-wait controls are disabled and say Preparing playback. All metadata-only tracks remain listed.
- Songwriter credits are split on comma/semicolon/newline; complete names normalize case/diacritics/punctuation/whitespace to generated slugs. Clicking a songwriter lists each matching published release once across artists, titled Artist - Release. Credit edits/unpublishing update results. No matches returns 404. There is no separate songwriter management or identity verification; normalized name collisions may combine people.
- Public release pages provide canonical URLs, descriptive/cover metadata and structured MusicAlbum/recording data; drafts use noindex. Browser-public branding does not lead to owner login.

## Public playback

- One controller persists queue/position across public artist, release and songwriter navigation including back/forward. Selecting another track replaces queue with that track and remaining playable/measured release tracks. Pause/resume preserves it; automatic next skips tracks without available audio by leaving them out of the queue. An actual playback failure stops with error instead of silently skipping.
- At end, retain last metadata; Play restarts the originally selected queue from its first selected track. Repeat track loops selected track and counts a new play on each loop; seek and pause/resume do not add plays. Repeat preference is device-local.
- Mini player appears after selection on all public music pages: artwork play/pause, title navigation to queued release, plain artist, position/seek and repeat. Media Session metadata: track title, track-artist or primary-artist fallback, release title as album and fitted/padded 512x512 JPEG cover. Remote navigation and paused behavior have tests.
- Dragging seek previews a position and commits one seek on release; cancellation discards preview; keyboard/accessibility changes seek immediately. Playback/buffering continue during drag. Space toggles once while held with native form/dialog/editing exclusions.
- Navigating to management/accounts/demos disposes the public player; reload starts empty. Newly learned revocation stops affected buffered playback. Native iOS should preserve these permission and queue semantics while using AVPlayer/Now Playing rather than duplicating web internals.

Source: `app/components/release-player.tsx`, `release-playback.ts`, `release-seek.tsx`, `media-session.ts`, `app/routes/public-music.tsx`; tests `tests/release-playback.test.ts`, `media-session.test.ts`, `space-toggle.test.ts`.

## Release downloads

- Modal chooses all available tracks or one available track; displays exact included count/names relative to complete metadata track list. Partial packages disclosed before request and in package info.
- Requires published release, enabled audio, artwork and ready original/playback, for owners too. Every request requires syntactically valid self-reported email, including owner's. Explain shared with release owners and stored with request; no verification, outgoing email or subscription; never persist email in local/browser storage.
- Mutually exclusive WAV (default), FLAC, MP3 or Original. WAV/FLAC use compatible 16-bit/44.1 kHz export with resample-before-final-quantization, triangular dither only when needed; FLAC exact same samples. MP3 reuses 320 kbps playback. Original retains unchanged WAV resolution/tags/bytes. No normalization/compression of download dynamics. First conversion may take time; show preparation, retryable failures and changed-source/unavailable outcomes.
- Size/format details may be loading/unavailable, WAV/MP3 estimated until prepared, FLAC known after preparation. Every ZIP contains selected audio, `artwork.png` (normalized up to 2000 px) and `release-info.txt` with metadata, credits, included-track disclosure and actual formats.
- Whole package named Artist - Release; single track Artist - Track; audio entries retain release track numbers and track artist fallback. Sanitize/bound names while preserving readable Unicode. ZIP streams rather than buffering entire album.
- Recheck publication/gate/source identity after encoding: unpublish/removal cannot leak newly prepared files; audio changed gives retry outcome. Replacement/removal invalidates caches.

Source: `app/components/download-dialog.tsx`, `app/routes/release-page.tsx`, `app/server/release-download.ts`, `app/server/download-details.ts`, `app/server/audio-exports.ts`, `app/routes/release-assets.ts`.

## Release activity

- Private artist co-owners only. Counts: release-page visits, per-track actual playback starts, per-service-link clicks, download requests. Excludes signed-in owners' visits/plays/clicks; owner download requests are recorded. Event IDs deduplicate retries. Pause/resume does not create plays; replay after end does.
- Download rows: time, email and selected format/included tracks. Newest first, 50/request page with newer/older controls. Explicitly states email is self-reported and request does not prove complete transfer.
- No release listening heatmap/timeline, artist-page visit count, CSV export, retention/deletion UI or automatic expiry exists. Do not copy private-demo analytics controls into release activity.

Source: `app/routes/release-edit.tsx`, `app/components/release-activity.tsx`, `app/routes/release-assets.ts`, `app/server/release-download.ts`.

## Verified scope gaps and acceptance boundaries

- Not implemented: artist deletion; artist/release image removal; individual release-track deletion; changing a release's primary artist; post-creation slug editing/redirects; demo conversion to release; songwriter administration; offline library/download state; mailing lists; web push. Avoid representing any of these as existing requirements.
- Real native passkey enrollment/recovery, iPhone uploads, true sound quality, background/locked playback, interruptions, AirPods and memory/network behavior still need physical-device acceptance. A browser prototype cannot establish native compliance or audio quality.
- Code inspected is more reliable for exact available actions than the old `implementation-status.md` phrase "shared track administration outside scope"; shared artist content administration is explicitly implemented and tested.
- Representative test coverage inspected: `tests/releases.test.ts` (owner/public/audio/download isolation, exact originals/ZIPs), `release-editor.test.ts` (save/date validation/add/order), `shared-artists.test.ts` (membership and content isolation), `songwriters.test.ts` (normalization/dedup/publication), `artwork.test.ts` (derivatives), `release-artists.test.ts` (credits), `release-services.test.ts` (nine services), `release-playback.test.ts` (queue/repeat/errors/revocation), `preview.test.ts` (safe owner preview). Database-backed cases require configured test DB and may otherwise skip; no tests were run in this audit.
