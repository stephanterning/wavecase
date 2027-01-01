# Wavecase implemented demo workflow audit

Audit date: 2026-12-01. Read-only inspection of current working tree, specification, implementation status and tests. Tests were inspected, not run. This document distinguishes the product's functional contract from its current web presentation; none of the black/mint palette, table layout, CSS dimensions or desktop interaction affordances is essential to a native redesign.

## Scope and evidence

- Main routes: `/library`, `/tracks/:id`, `/tracks/:id/analytics`, `/s/:share`; protected delivery/action routes `/media/:id`, `/cover/:id`, `/feedback/:id`, `/tracks/:id/status`, `/s/:share/status`, `/events/:id`, `/visits/:share` (`app/routes.ts`).
- Source of truth: `docs/wavecase-specification.md`, especially Private demos. Current behavior verified in `app/routes/library.tsx`, `app/routes/track.tsx`, `app/routes/analytics.tsx`, `app/routes/share.tsx`; `app/server/demo-mutations.ts`, `access.ts`, `track-page.ts`, `demo-list.ts`, `upload.ts`; components enumerated below.
- Representative behavioral tests: `tests/demo-management.test.ts:28`, `tests/share-links.test.ts:25` and `:340`, `tests/delete-version.test.ts:30`, `tests/analytics-filters.test.ts:53`, `tests/library-favorites.test.ts`, `tests/library-sorting.test.ts`, `tests/workspace-playback.test.ts:75`, `tests/waveform-gestures.test.ts:20`, `tests/preview.test.ts:54`, `tests/downloads.test.ts`, `tests/audio-policy.test.ts`, `tests/shared-artists.test.ts`, `tests/listener-payload.test.ts`.

## Authorization and content model

An unlinked personal demo is private to its personal owner. A demo linked to an artist is private to all current accepted co-owners of that artist. The original uploader has no special continuing access. Administrators do not inherit access. All co-owners can edit/move/delete content, links, comments and analytics. Share links are bearer grants scoped to a single demo and a version boundary; they do not prove recipient identity. Listener pages need no account.

Entities: Demo (required title <=200, optional artist association/free-text name, cover, shared description <=5000); Version (user-defined name <=100, original filename, description <=5000, creation/order/upload dates, status, download permission, audio state/source revision/measurements); Share link (opaque URL ID, private label <=200, active, download permission, starting order or pinned order); Thread/Reply (version, nullable external link, body, identity, point/range); activity event; reupload request. Source files: `app/server/schema.ts`, `ownership.ts`, `access.ts`, `track-page.ts`.

Moving an artist association requires explicit access-change confirmation. All versions, internal/external discussion, shares and statistics follow the destination; existing external links continue. Removing association makes the entire retained history personal to the person making that change. Free text auto-associates only for exactly one accessible case-insensitive trimmed profile match; ambiguous/no match remains free text. `app/components/track-artist-field.tsx`, `app/server/track-artist.ts`, `demo-mutations.ts`.

## Inventory: browse/create/edit

| Function | Current behavior and required native capability |
| --- | --- |
| Browse library | One demo per row, newest version/status, artist, total version count, successful upload update date and creation date. Full row opens details; independent play and favorite controls. Empty and search-no-match states. |
| Search | Live title/artist filtering; clearable, temporary search text. Shared artist editor lists only actual profile-linked demos, with identical behavior. |
| Sort | Favorite, Name, Artist, Versions, Updated, Created; both directions. Default Updated descending then Created descending. Favorite starts favorite-first; title/artist start ascending. Preference persists on this installation/device across library and artist lists; failure of storage must not break controls. |
| Favorite | Per-account, whole-demo heart; persistent server state. Independent of navigation and playback. |
| Library play | Newest ready/playable version, skipping newer processing/failed/missing versions. Disabled with no playable version. No demo queue. |
| Create demo | Sheet/modal with optional first audio file, required title, first status (Early idea), artist profile or free text. Filename suggests title. An empty demo is valid. |
| Edit demo | Combined title, artist, description editor. Explicit Save, validation, errors stay open, dirty-change discard warning. No autosave. |
| Cover | Add/replace PNG/JPEG/WebP, max 10 MB. Remove with confirmation. Current server derives bounded JPEG. Cover belongs to demo, not each version. |
| Upload version | Required file and version name, status (latest version's status by default), description, Allow downloads. Filename suggests version name; otherwise next version number. Separate focused sheet. |
| Edit version | Name, description, four-state status, Allow downloads; original filename read-only. Link permission must also allow listener downloads. |
| Select version | Newest-upload order, independent of labels/replacements. Single version uses plain label; multiple provide selection. Opening feedback chooses its precise version. |

Evidence: `app/components/demo-list.tsx`, `owner-track-actions.tsx`, `demo-editors.tsx`, `version-player-panel.tsx`; `app/routes/library.tsx`; `app/server/demo-list.ts`, `upload.ts`, `demo-mutations.ts`.

The four creative statuses are `early idea`, `work in progress`, `to finish`, `finished`. These are distinct from processing states. New versions publish automatically after successful processing; demos have no draft/publish action. Updated means latest successful audio-upload timestamp across surviving versions; editing metadata/comments or removing audio does not alter it. Version count includes missing audio and excludes deleted versions. Latest summary can show a failed new version while Play continues to use the prior ready version.

## Audio states and integrity

UI must cover: no versions; new upload processing; ready; failed with explanation; missing audio; pending replacement while old audio remains playable; replacement failure preserving original; permission revoked; source changed; playback preparing/buffering/failure; reduced streaming fallback indication. Owners poll processing more often (currently 3 seconds); listeners poll status at 30 seconds; exact polling is not a native UI requirement.

Replace/Restore audio preserves version identity, order, share grants, comments and combined analytics. If any comments exist, exact decoded duration must match using integer source frames and sample rates (rounded time is insufficient). File processing/validation completes before source switch; failure retains current valid audio. A second replacement cannot begin while one is pending. Remove audio is inside Replace audio and requires confirmation; retains all metadata/comments/shares/statistics but disables playback/download. Missing view reserves player space with Audio unavailable and explanatory copy. No Remove all audio control exists.

Supported demo input: mono/stereo WAV, AIFF, FLAC, MP3, MP4/M4A/MOV, Matroska/WebM, Ogg, AAC, ASF/WMA, APE, WavPack, AU, CAF subject to FFmpeg decoders and configured upload limit. Preserve original bytes. Playback max independently 24 bit/48 kHz, without upsampling lower sources; no compression/limiting/trimming/normalizing stored samples. Supported lossy files avoid needless re-encoding; other supported sources become bounded WAV. Invalid, empty, unsupported, decoder failure, out-of-range/nonfinite float input must fail. Multichannel/Atmos out of scope.

Display integrated LUFS, sample peak dBFS, true peak dBTP, LRA LU and duration from playback audio; the demo measurement panel does not display sample rate/bit depth. Playback constant gain targets -16 LUFS bounded by sample/true-peak ceiling, no limiting; measurements/source/download bytes remain unchanged. Safe attenuation is allowed; unsafe/missing-measurement boosts are not.

## Playback and waveform

- Play/pause, elapsed/total, repeat, download; no volume/restart/range-loop controls in current product. Repeat preference shared across all demo/release players and persists without auto-start.
- Workspace has one active demo player across library, artist, details, analytics and other management pages. Opening another detail page alone does not interrupt it; playing another demo replaces it. Return reuses version/position/buffers. Bottom mini-player links to exact active version and offers play/pause, repeat, elapsed/total and draggable seek.
- Leaving private workspace, logout, account change, or learned access revocation stops/disposes private playback/caches. Listener share playback is page-scoped. Owner playback does not create listener activity.
- Version A/B retains playing/paused state and current position if within destination duration, else zero. Keep outgoing audible while destination prepares; failed preparation leaves old version. Switching from feedback timestamp overrides preserved position. Prepared return-version samples make switching back quick.
- Waveform: tap seeks and starts if paused. Pinch zoom centered at touch midpoint, pan while zoomed. Long press opens point feedback, hold then drag selects ordered range; pinch/cancel must not accidentally comment. Native design should expose an explicit accessible point/range alternative, because gestures are not discoverable alone. Existing keyboard arrows seek, +/- zoom; context-menu key/Shift+F10 adds point feedback.
- Web transport is two-second FLAC/PCM/MP3 parts + AudioWorklet, bounded decoded buffer, 96 MB/4096-entry session compressed cache with permission revalidation; no persistent/offline downloads or background audio promise can be inferred from that. Native implementation needs authorized streaming preserving original signal, sample-accurate A/B/repeat, bounded buffering and revocation semantics rather than copying the web engine architecture.
- Lock-screen metadata currently intentionally provides title/artist/artwork and play/pause only: no published duration/position/rate and no next/previous/seek handlers. Do not silently add lock-screen scrubbing or demo next/previous in native scope.

## Share-link management and listener flow

Owner has a full link overview immediately above feedback in current web detail: private label, Active/Disabled, downloads, version boundary, all-time listener play and download-request counts. Copy, Preview as listener, Edit, Delete; count links to analytics with link preselected. Disabled links retain history and have disabled preview.

Create link: private label, three version policies, starting/specific version selector, Allow downloads (default off). Default policy: latest published version and all future versions; cannot establish it when none is published. Policies: all ready/missing published versions; chosen start and later; one specific published version. Ready and missing versions can be boundaries. Never include processing/failed or broaden access due to missing/deleted audio. Pinned deleted-version links stay empty; onward links retain immutable numeric boundary after start deletion. Edits can preserve a deleted boundary using Deleted version (keep current limit). Edit additionally toggles Active; URL stays stable.

Listener opens newest playable authorized version. If none playable, show authorized metadata/feedback and no playback; if no visible versions, No version is available through this link. If link inactive/deleted/invalid, neutral unavailable state with Ask sender for a new link; no protected metadata. Link labels never leak to listener. Cover and rich preview metadata obey same grant and noindex. Linked public artist page may be navigable, but it never lists demos.

Active listener with no ready audio can Request reupload; save optional browser-held display name. Owner sees request's link/boundary/name and can Dismiss. Request is one per link. Owner preview remains explorable but submits nothing.

## Feedback and conversations

Threads are version-specific and internal (link null) or external to exactly one share link. Owners can start whole-version, point or range internal threads; internal includes personal unlinked demos and is visible only to current private owners. Listener starts threads within own authorized version/link. External owner replies remain in same external thread; explicit external-visibility copy appears before sending. Internal threads cannot be converted to external. Repeated replies allowed; no edit/resolution.

Owner default: selected version and all conversations; independently select all versions and conversation (all, internal only, named share link). Each owner thread states version and Internal—owners only or External—link. Thread includes name, time/range or Whole version, body, unread marker; replies identify owner. Listen here changes version and seeks; disabled for missing audio but read/reply retained. Reply targets original version/thread even if page selection changes while open.

Comment sheet: body required <=5000, listener name required <=100, optional start/end minutes:seconds with hundredths only when point/range; whole-version no time fields, replies no range editing. Must remain open on errors, close on success, retain context. Current account identity overrides owner-supplied names. Listener name stored locally, self-reported/unverified; deletion right comes from separate browser secret, not matching names/browser ID. Owner can moderate any track comment; administrator alone cannot.

Delete confirmation uses author/excerpt. Comment with later replies becomes `deleted`; final reply/unanswered opening disappears, cleaning empty deleted root. Browser unread markers and deletion secrets lost if storage cleared. No push/live notification promise; revisit page for replies.

## Demo downloads

Available only with audio. Owner bypasses share/version download flags and email, creating no listener download event. Listener requires active link + authorized version + link downloads + version downloads + supported format + valid email; all conditions rechecked after preparation. Preview does not transfer/save email. Download modal is POST; old direct GET/HEAD download rejected.

Choices: WAV default and FLAC only for recognized PCM/lossless input (16 bit/44.1 kHz); MP3 320 kbps; unchanged Original upload or legacy Stored master with resolution caveat. Lossy input offers MP3 default + original only. Format details include actual/output resolution or bitrate, estimated ZIP total MB (including artwork/overhead), FLAC size unavailable until cached. Details lookup does not prepare exports or record events. First request may prepare; repeated/concurrent exports share cache; failures yield no partial files. No normalization/compression of dynamics. Dither/resampling policy follows source specification.

Listener email explanation: address shared with demo owner and saved with request; no mailbox verification, email message, subscription, browser email storage. Every listener request resubmits email. Warning always says Pre-release version. Do not share. even if Finished.

ZIP: selected audio + optional artwork.jpg + demo-info.txt under Artist - Title - Version naming (omit absent artist). Info contains current track/version/status/upload date/format/descriptions/warning; never private URL, recipient address or owner account details. Unicode retained, unsafe names sanitized.

## Owner listening analytics

Route `/tracks/:id/analytics`, track access owner only. URL-restored Share link and Listener browser filters; stale/incompatible browser filters safely ignored. Summaries: visits, actual plays, browsers, listening duration, initiated downloads, first/latest time. Expand Activity by share link (including Disabled) and Activity by listener browser. Names, browser IDs and approximate location are observations, not verified people/devices or proof of forwarding.

Version coverage: total listening versus unique seconds reached and a full-duration heatmap. Repeated passages increase listening but not unique coverage. Versions with missing audio retain analytics. Listening sessions group per-link browser-tab session, renewed after 30 minutes idle; expandable ordered timeline exposes visit, play/start, interval, pause, seek-forward/back, version-change, ended and download. Show source version/time and ranges. Visitor context: IP, country, approximate city, device/model, OS/version, browser/version, referring origin (no private paths/queries); Unknown when absent. Geolocation only from local optional MMDB, never external request.

Downloads: link, version, optional listener name, timestamp, format (older fallback original), email (older may Not recorded), browser/context. These are initiated transfers, not complete receipt. Page currently states times are UTC.

Counting: visit independent of playback including missing audio; play only actual playback first start, whole-track repeat or another version starting. Resume, seeks, visits, preloads and paused version changes add no play. Version change recorded at restored position separately from seek. Owner excluded; raw event IDs deduplicate temporary retries. Event failures retry while alive but page closure can lose pending telemetry. Retain all analytics until explicit clear.

Delete all track statistics requires confirmation and always deletes every event across versions/links regardless active filters, including download emails. Feedback remains. There is no separate address-list UI or automatic expiry. No demo CSV export requirement.

## Destructive operations

| Operation | Confirmation and consequence |
| --- | --- |
| Remove audio | Confirmation. Remove originals/playback/pending/export files; preserve version metadata, feedback, links and analytics. |
| Delete version | Bottom of Edit version; type exact version name. Permanently delete version/files/comments/replies/version statistics and remove from totals; retain demo/cover/other versions/links/link visits/reupload requests. Last deletion leaves empty demo. Preserve pinned/onward access boundaries. |
| Delete demo | Bottom of Edit track; type exact title. Delete all versions/audio/pending/exports/cover/shares/feedback/analytics/reupload requests. |
| Delete share link | Named confirmation, no typed field. Delete link and its feedback including owner replies, statistics/reupload requests and totals; other links/demo remain. Reversible Disable is separate. |
| Delete comment | Named excerpt confirmation; placeholder or removal according to replies. |
| Delete analytics | Confirmation explicitly applies to entire track, not filter; feedback kept. |

## Preview and important limits

Owner Preview as listener uses an active share link's exact permissions and versions, hides account/edit/back controls and does not record plays/visits. Comment/download/reupload dialogs are explorable but submission reports preview-only and persists nothing. Normal owner opening published/share pages can offer Back to editing; do not confuse preview with actual listener access.

Native prototype should simulate meaningful state transitions for uploads, validation/failure, link policy, comments/replies, all deletion confirmations and preview. It must label backend/passkey/file/audio simulation as prototype behavior, not imply a functioning native player/backend. A web prototype cannot establish real iOS Dynamic Type, VoiceOver rotor behavior, system passkey/Files/Share UI, haptics, background playback, interruption/AirPods/lock-screen acceptance. Those remain native device validation work.

Documentation drift: implementation-status.md is dated 2026-10-31 and says shared track administration is out of scope despite its Available shared-artist ownership bullet and current access implementation/spec. Current spec and ownership code should win. No other material missing demo function identified in this inspection; this was not a security review or automated test execution.
