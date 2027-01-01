# Wavecase iOS requirements and interaction specification

Status: research-backed prototype specification, 2026-12-01. Language: English, following the repository product contract.

This specification inventories the Wavecase functions present in the supplied checkout, then defines a proposed native iOS presentation. It deliberately starts from the music-sharing workflows and Apple platform conventions rather than the application's existing colors, forms, navigation or page layouts.

## 1. Evidence, terminology and limits

- **Current** means supported by the current product specification and inspected source. This work inspected routes, loaders/actions, domain/server logic, components and representative behavioral tests. It did not execute a production installation or establish runtime/device acceptance.
- **Native adaptation** means a new presentation or integration proposal for iOS. It does not imply the corresponding native API, associated domain, authenticated transport or application already exists.
- **Prototype** means a browser-based interaction simulation using synthetic local data. System passkeys, Files, Photos, sharing, encoding, download transfer and audio are reviewable simulations, not working operating-system services or a live Wavecase connection.
- **Owner** includes every accepted current co-owner of the relevant artist, or the personal owner of an unlinked demo. **Membership manager** is the artist creator. **Administrator** administers the installation; this is not music ownership.
- **Demo** is private work in progress with independent versions, share links and feedback. **Release** is a separately managed public single, EP or album. The two audio collections are independent.
- **Listener** has a bearer share link or visits public music and needs no account. A listener name and download email are self-reported, not verified identity.
- Stable requirement IDs below support design review and native implementation. `coverage.json` provides addressable prototype flows/states; it is a navigation inventory, not evidence that native acceptance has passed.
- Primary contract: [product and technical specification](../../docs/wavecase-specification.md). Supporting evidence: [demo audit](research/wavecase-audit-demos.md), [catalog audit](research/wavecase-audit-catalog.md), [identity audit](research/wavecase-audit-accounts.md).
- The implementation-status document describes itself as dated 2026-10-31. Its phrase placing shared track administration outside scope is stale: the current specification, ownership logic and shared-artist tests implement full co-owner content rights. Use current source and the product contract for this boundary.

## 2. Confirmed design direction and unresolved engineering

| ID | Classification | Requirement or decision |
| --- | --- | --- |
| NAT-01 | User decision | A music link on a properly associated domain should automatically open the installed iOS app where platform behavior permits. An unassociated installation opens on the web and offers an explicit Open in App handoff. Web listening remains usable without the app; no listener account is introduced. |
| NAT-02 | User decision | The app must connect to any self-hosted Wavecase installation by server URL, rather than a single bundled installation. |
| NAT-03 | New native flow | Introduce an installation connection screen because a distributed app cannot assume the web application's current origin. Explain which installation is active before authentication and in Account. |
| NAT-04 | Confirmed platform constraint | Associated-domain functionality needs matching application entitlement and website association. Direct native passkey requests require the relying-party domain's webcredentials association. Entering an arbitrary server URL cannot by itself establish these associations. See [Supporting associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) and [Supporting passkeys](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys). |
| NAT-05 | Open feasibility | Define a versioned native API/session contract, error format, upload transport and server-compatibility check. The current repository exposes React Router loaders/actions and cookie sessions, not an implemented native client API. |
| NAT-06 | Proposed architecture | Model the active installation as a scoped session; credentials, authorization, artist memberships and media caches must not cross installations. The current product does not supply a native multi-server account switcher. |
| NAT-07 | User decision; new integration | For an arbitrary installation without native credential association, use system web authentication on that installation, then return to the app through a secure handoff. Associated installations may use direct native passkeys. This agreed presentation still requires a new production callback/token API and device verification; the existing web session is not an implemented native token flow. |
| NAT-08 | New native integration | Use system AuthenticationServices passkey presentation, Files import, Photos picker, activity/share sheet and system download/export destinations when their platform contracts fit. Browser renditions in this prototype are explanatory simulations. |
| NAT-09 | Scope | Preserve functional requirements while replacing web-specific layout/hover/keyboard affordances with native equivalents. Existing black/mint styling and web table structure are not requirements for this redesign. |
| NAT-15 | Open engineering | Design the web-auth callback with explicit installation/origin and requesting-session binding, single-use short-lived authorization exchange, redirect validation and replay protection. Define app session/token issuance, secure storage, expiry/revocation and logout. Do not send an existing session credential through a reusable open URL or claim this API is present in the current repository. |
| NAT-16 | User decision | Require iOS/iPadOS 26 or later. Prioritize iPhone while supporting iPad and iPhone Duo structurally from the start. Adapt to scene space, size classes, safe/reserved regions and resizing; preserve navigation, selection, edits and playback through layout changes. Wide-screen refinements can follow the core workflow. |
| NAT-17 | User decision | Start distribution through TestFlight using the owner's existing paid Apple Developer membership, with App Store distribution intended later. Obtain signing configuration when preparing signed device/distribution builds; never commit signing secrets. |
| NAT-18 | User decision | Full Lock Screen, Control Center and headset playback integration is a core native requirement. Publish duration/position and implement seeking; the web player's deliberately restricted Media Session behavior does not carry over to native playback. See PLAY-09. |
| NAT-19 | Delivery policy | Deploy server support first, then test/distribute the app. Version the API contract independently of app/server release numbers. Preserve compatible older clients after server updates; capability checks distinguish missing optional support from an incompatible API. Do not require synchronous updates across all installations and App Store clients. |

## 3. Native information architecture

Use a SwiftUI `TabView` with four stable top-level destinations: **Home**, **Demos**, **Releases**, **Artists**. Compact navigation uses independent `NavigationStack`s; wider scenes can use native sidebar and `NavigationSplitView` presentations with the same destination/selection state. Resizing or folding must not create a second player or lose the current task. Keep Account behind a clearly labeled avatar in the navigation bar. Administrators reach Installation settings from Account. Do not mix public listener navigation into owner management controls.

| Destination | Primary content | Deeper views |
| --- | --- | --- |
| Home | Latest feedback, recent music, quick creation actions, compact period-scoped activity and current inventory | Exact demo version/thread; release editor; creation sheets |
| Demos | Searchable native list with play, artwork, name/artist, latest version/status, favorite | Demo player, Versions, Feedback/thread, Share links, Listening activity, edit/upload sheets |
| Releases | Searchable native list of drafts and published releases | Release editor, tracks/masters, publication checklist, Activity, public preview |
| Artists | Name-sorted native list of accessible artists | Artist workspace, profile/image/links, releases, linked demos, co-owners |
| Account | Personal identity, passkeys, active server, sign out | Installation settings for administrators, account invitations, eligible account recovery |
| Listener music | Link-specific demo or public artist/release/songwriter stack | Version/feedback/download; public queue/Now Playing; no mandatory sign-in |

`NAT-10`: Display the shared workspace mini-player above the tab bar. Expand it into Now Playing without losing the underlying navigation context. Keep it tied to actual active content, not merely the detail page currently open.
`NAT-11`: Use large titles in top-level lists, compact navigation titles in detail views, native searchable fields, grouped forms and menus. Put frequent primary actions in the toolbar; use a menu for less frequent contextual actions.
`NAT-12`: Use sheets for focused create/edit/comment/download flows, a dedicated navigation view for analytical drill-down, and confirmation alerts/dialogs for destructive decisions. Dirty form cancellation requires a discard decision.
`NAT-13`: Use semantic system colors and SF text styles, system blue as the initial tint, system materials where appropriate, and real artwork as the content accent. Light and dark appearance are platform states, not alternate product brands.
`NAT-14`: Use SF Symbols in an actual iOS implementation. The prototype approximates familiar symbol semantics with inline vector icons and must not be mistaken for pixel-perfect system rendering.

## 4. Data entities and invariants

| Entity | Required fields/relationships | Critical invariant |
| --- | --- | --- |
| Installation | URL/origin, registration policy, operator audio limits | Every request and session remains scoped to the current installation. |
| Account | ID, display name, email, administrator/disabled flags | Personal identity; email unverified; no password. |
| Passkey | Credential, account, added/last-used dates | One account may have several; never remove its last credential. |
| Session | Account, expiry, server binding | Current web sessions last 30 days; disablement invalidates authorization. |
| Account invitation | Single-use token, expiry, used/revoked state | Seven days; consumed only after successful account creation. |
| Recovery grant | Target account, token, expiry/used state | Fifteen minutes; replaces old passkeys and sessions after success. |
| Artist | Creator/manager, immutable slug, name, biography, image, external links | Public profile; membership is the shared workspace boundary. |
| Artist membership/invitation | Artist, account or pending token, optional label, expiry | Equal content rights; invitation acceptance requires explicit account confirmation. |
| Demo | Title, artist profile or free text, description, cover, personal owner | Linked access follows current artist membership exclusively. |
| Favorite | Account and demo | Personal preference, not shared artist metadata. |
| Version | Demo, order, name, description, filename, status, download flag, audio state/source | Order follows new uploads; replacement retains identity and order. |
| Audio source | Original bytes, playback master, source revision, exact frames/rate, measurements | Publish validated replacement atomically; preserve current valid source on failure. |
| Share link | Demo, label, active/download flags, start-order or pinned-order | URL possession grants only its version policy; missing/deleted audio never broadens it. |
| Thread/reply | Version, nullable external link, body, author/secret, point/range | Internal and each external-link conversation remain isolated. |
| Demo event/session | Link, browser/tab session, kind, version/positions, context, stable event ID | Observations, not verified identity or proof of transfer completion. |
| Reupload request | Demo/link, optional saved name | Retained until dismissed; separate from audio restoration itself. |
| Release | Primary artist, immutable slug, type, metadata, cover, publication/audio flags | Draft/public visibility and release-wide audio gate enforce direct delivery too. |
| Release track | Release, position, title, artists/credits, explicit flag, independent WAV master | Not a demo version; no conversion relationship exists. |
| Release event/download | Release/track/link, timestamp, format/email/included tracks | Owner downloads recorded; owner visits/plays/clicks excluded. |
| Songwriter listing | Derived normalized credit name and published releases | Generated projection; no separate managed or verified songwriter identity. |

Source: `app/server/schema.ts`, `ownership.ts`, `access.ts`, `releases.ts`, `artist-members.ts`; `app/domain/share-links.ts`, `versions.ts`, `songwriters.ts`.

## 5. Permissions and privacy

| ID | Actor | Allowed access |
| --- | --- | --- |
| PER-01 | Personal owner | Own unlinked demos, versions, links, internal/external feedback and analytics. |
| PER-02 | Artist co-owner/manager | All current/future artist profile, demos, releases, publishing/deletion, moderation and analytics including download emails, regardless of original uploader. |
| PER-03 | Membership manager | Co-owner invitations, revoke pending invitation, remove another member. Cannot leave own artist. |
| PER-04 | Ordinary co-owner | All content rights, plus leave own membership. Cannot invite/remove others. |
| PER-05 | Administrator | Registration policy, account invitations, other-account disablement/recovery. No implicit access to others' private music or statistics. |
| PER-06 | Demo listener | Active share link's visible published/missing versions, cover, feedback for that link; permitted downloads with email. No owner labels, choices, internal feedback or analytics. |
| PER-07 | Public visitor | Public artists and published releases/songwriter listings; playback/download only under release gate and readiness. No drafts/private statistics. |
| PER-08 | Previewing owner | Listener presentation under saved current permissions; no telemetry or persistent comment/download/reupload side effects. Preview never publishes. |
| PER-09 | Revoked/disabled account | Private access ends, including previously authenticated sessions; retained material/comments are not deleted by membership removal or disablement. |

`PER-10`: Recheck grants on direct, partial, conditional and cached-media validation requests; hidden buttons alone are insufficient. Learned revocation stops playback and discards affected buffers/caches. Already delivered bytes cannot be recalled.
`PER-11`: Do not leak protected title/artwork/artist/metadata through unavailable-link states, public serialization, social preview, referrers or guessed asset URLs.
`PER-12`: External navigation must avoid private URL referrer leakage. Record only referring origin in analytics, not paths/query strings. Optional location uses operator local MMDB, not an external geolocation request.
`PER-13`: Listener email appears only to current owners in the corresponding download activity, remains out of download URLs/ZIP metadata/browser storage, and implies no verification, outgoing message or subscription.

## 6. Identity, connection and account requirements

| ID | Current behavior or native adaptation | Required interaction/validation |
| --- | --- | --- |
| ACC-01 | New native connection | Enter installation URL; show active server identity before sign-in. Connection/incompatible/unreachable states are prototype proposals pending API contract. |
| ACC-02 | Current bootstrap | First completed setup creates administrator atomically and chooses open registration; default invitation-only. Concurrent loser sees setup completed. |
| ACC-03 | Current registration | Required trimmed display name 1–100, unique syntactically valid email <=254 lowercased/unverified, verified passkey enrollment. No password. |
| ACC-04 | Current account invitation | Seven-day single-use/revocable link. Invalid supplied invite fails even with open registration. Failed/cancelled passkey ceremony must not consume it. |
| ACC-05 | Current sign-in | Passkey only; waiting, cancelled, failed and retry states. Unknown/removed credential suggests another passkey or administrator recovery; disabled account cannot sign in. |
| ACC-06 | Native integration | Use system passkey presentation for associated installations and system web authentication for arbitrary unassociated installations. Preserve challenge/account/origin binding; current web challenge expiry is five minutes. Secure app-session handoff is new work under NAT-15. |
| ACC-07 | Current recovery | Landing shows target name/email. Eligible link single-use, fifteen minutes; success replaces all old passkeys/sessions and signs in. Expired/used fails without reset. |
| ACC-08 | Current profile | Edit name/email explicitly; duplicate email error keeps current data unchanged; old recorded comment names remain as recorded. |
| ACC-09 | Current passkeys | List credential ordinal, partial ID, added/last-used dates including unknown dates; add passkey after verified ceremony tied to current account. |
| ACC-10 | Current removal | Confirm credential removal; block final credential with Add another passkey first explanation. No passkey renaming. |
| ACC-11 | Current sign-out | End session and clear/dispose private playback/cache. Invitation account-switch round trip retains intended destination. |
| ACC-12 | Scope | No account deletion, password reset, email magic link, session/device list, remote sign-out-all, role editor or user data export. |

Source: `app/routes/home.tsx`, `auth.ts`, `account.tsx`, `logout.ts`; `app/server/auth.ts`, `security.ts`; `tests/auth.test.ts`, `account-administration.test.ts`.

## 7. Home and workspace requirements

`HOM-01`: Home contains current counts of accessible demos, artists, published releases and drafts. These do not change with activity period.
`HOM-02`: Period is rolling 7 days, 30 days default or all time; update immediately. Current web period is URL state, not an account preference. Invalid value defaults to 30 days.
`HOM-03`: Show up to five latest nondeleted listener comments/replies in period, newest first: title, exact version, name, date and excerpt <=180 characters. Owner comments excluded. Open exact version/thread.
`HOM-04`: Recent music combines five newest demo/release creations across all time; artist creation is not included. Empty state supports first creation.
`HOM-05`: Quick actions use the same New demo/New release/New artist flows as lists. A release requires an accessible artist; offer artist creation if none exists.
`HOM-06`: Demo activity counts listener plays, received nondeleted listener feedback, initiated downloads and currently active links. Active links are current, not period scoped.
`HOM-07`: Release activity counts release-page visits, plays, initiated downloads and external clicks. Exclude owner visits/plays/clicks; include owner release downloads.
`HOM-08`: Scope all queries, including administrators', to personal/shared accessible music. Explain event counts without claiming verified people or complete transfers.

Source: `app/routes/dashboard.tsx`, `app/server/dashboard.ts`, `tests/dashboard.test.ts`.

## 8. Demo library and metadata requirements

| ID | Required behavior |
| --- | --- |
| DEM-01 | Browse one item per accessible demo, title/artist, cover/placeholder, newest version/status, count, updated and created date. Native rows replace the web table without dropping this information; details/menu may carry secondary dates. |
| DEM-02 | Live title/artist search with clear control, temporary text and distinct no-content/no-match states. |
| DEM-03 | Sort Favorite, Name, Artist, Versions, Updated, Created in both directions. Default Updated descending then Created descending. Persist device/installation preference across library and artist lists; storage failure leaves current controls usable. |
| DEM-04 | Personal persistent heart favorite independent of row navigation/play. Favorite sort begins favorites first; title/artist ascending. |
| DEM-05 | Row play selects newest ready/playable version, ignoring newer failed/processing/missing sources. Disabled when none playable; does not navigate or create a queue. |
| DEM-06 | New demo: optional first audio, required title <=200, status Early idea by default, artist selection or free text. Filename suggests title. A demo without versions is valid. |
| DEM-07 | Edit title, artist and description <=5000 in one explicit-save form. Empty descriptions need not occupy visual space. |
| DEM-08 | Artist name auto-links only for exactly one accessible trimmed/case-insensitive match. Profile rename preserves relationship; free-text ambiguity remains unlinked. |
| DEM-09 | Move/detach artist requires explicit confirmation of access change and retained versions/discussions/links/feedback/statistics. External links continue. Detaching makes personal to the person making change. |
| DEM-10 | Add/replace cover PNG/JPEG/WebP <=10 MB. Remove with confirmation. Demo cover is shared by versions; server derives bounded JPEG. |
| DEM-11 | Updated is latest successful audio-upload timestamp across surviving versions, including replacements/restores; metadata/feedback/removal do not change it. Pending/failed replacement retains previous timestamp. |
| DEM-12 | Version count includes missing audio, excludes deleted versions. Latest summary may be failed while Play uses prior ready version. Empty demo has zero/unknown update date. |

Source: `app/routes/library.tsx`, `track.tsx`; `app/components/demo-list.tsx`, `track-artist-field.tsx`, `demo-editors.tsx`; `app/server/demo-list.ts`, `track-artist.ts`.

## 9. Version, upload and audio integrity requirements

`VER-01`: Versions have required name <=100, description <=5000, upload timestamp, original filename, download permission and one creative status: Early idea, Work in progress, To finish, Finished. These statuses are independent of processing state.
`VER-02`: Upload a new version with audio, name, status, optional description, downloads toggle. Suggest name from filename/next number; inherit newest version status, otherwise Early idea.
`VER-03`: New-upload order defines version order, never label or processing completion/replacement. Processing success makes a version playable automatically; demos have no draft/publish step.
`VER-04`: Multiple versions expose selection; one version still displays its name. Opening a feedback timestamp selects its exact version and position.
`VER-05`: Edit version combines name/description/status/download flag and read-only wrapping original filename. Listener downloads require both version and share permission.
`VER-06`: Replace/restore retains identity/order/grants/comments/analytics. If comments exist, match exact decoded duration using integer frame/rate comparison. Current valid audio stays usable until validated replacement publication.
`VER-07`: Pending replacement disallows concurrent replacement and shows processing. Failed replacement exposes retryable error while retaining valid source; no successful-upload timestamp update until success.
`VER-08`: Remove audio requires confirmation from replacement workflow, deleting originals/playback/pending/export caches while retaining metadata/feedback/shares/statistics. Missing version remains navigable/readable/replyable.
`VER-09`: Missing view says Audio unavailable and explains temporary unavailability; disabled seek/download. Failed processing and initial processing have their own explanation, not a misleading missing label.
`VER-10`: Active listener with no ready audio can Request reupload using optional saved name. Owner sees requesting link/boundary/name and can dismiss; request does not restore audio itself.
`AUD-01`: Accept mono/stereo supported WAV, AIFF, FLAC, MP3, MP4/M4A/MOV, Matroska/WebM, Ogg, AAC, ASF/WMA, APE, WavPack, AU, CAF subject to installed decoders and configured limits. Invalid/empty/unsupported/nonfinite or out-of-PCM-range float samples fail clearly.
`AUD-02`: Preserve new uploaded original bytes. Playback ceiling independently 24 bit/48 kHz, no upsampling lower source resolution; dither above-24-bit reduction; no source normalization, compression, downmixing or trimming.
`AUD-03`: PCM/lossless uses suitable unchanged WAV or converted WAV; compatible lossy avoids re-encoding; converting lossy to WAV does not unlock lossless download choices.
`AUD-04`: Generate waveform, duration, integrated LUFS, sample peak dBFS, true peak dBTP and LRA. Demo metrics show these, not source bit depth/sample rate; download details separately disclose format.
`AUD-05`: Playback targets -16 LUFS with constant gain bounded by 0 dBFS/0 dBTP and 0.01 dB true-peak headroom; missing measurements/silence/below-gate cannot cause unsafe boost. No limiter/compression. Downloads and measurements unchanged.

Source: `app/components/owner-track-actions.tsx`, `version-player-panel.tsx`, `demo-editors.tsx`; `app/server/upload.ts`, `demo-mutations.ts`, audio/worker/export modules; `tests/version-upload.test.ts`, `audio-policy.test.ts`, `audio-exports.test.ts`.

## 10. Playback, waveform and Now Playing requirements

| ID | Required behavior and native interpretation |
| --- | --- |
| PLAY-01 | Play/pause, elapsed/total, repeat and download. Shared device-local repeat preference across demos/releases; restoring it does not auto-play. No offline/persistent media library. |
| PLAY-02 | One private workspace demo player persists across private navigation. Opening another demo is passive until Play; returning reuses exact active version/position. Mini-player links to it and seeks. |
| PLAY-03 | Version A/B retains playing/paused state and current position if it fits, otherwise zero. Keep outgoing audible while destination prepares; failed destination preserves old audio. Feedback timestamps override preserved position. |
| PLAY-04 | Custom waveform supports tap-to-seek/start, pinch zoom and pan. Long press point/hold-drag range selection has explicit accessible alternatives in Add comment so gestures are not the only route. Cancellation/pinch must never add accidental comment. |
| PLAY-05 | Seek dragging previews one target and commits on release; cancellation discards preview. Assistive/keyboard adjustments seek immediately. Playback/buffering continue during drag. |
| PLAY-06 | Public release controller retains queue/position across artist, release and songwriter pages/back navigation. Selecting a track replaces queue with it plus remaining playable/measured release tracks. Metadata-only tracks are not queued. |
| PLAY-07 | Auto-advance public queue; repeat loops current track. At final end retain metadata; Play restarts original selected queue. Playback error stops visibly rather than silently skipping. No automatic demo queue. |
| PLAY-08 | Leaving workspace/public music context disposes its corresponding player. Logout/account change/learned revocation clears private caches. Full reload starts public player empty. |
| PLAY-09 | Native decision: expose accurate metadata, duration, elapsed time and playback state through system Now Playing. Support play/pause, position changes and forward/backward seeking. Enable previous/next only for actual destinations in a release queue; do not invent a demo queue or map these commands to version changes. Integrate supported remote repeat commands with repeat-one/off. Synchronize remote commands with app playback, waveform and feedback context. iOS determines the visible system layout. The current web Media Session remains deliberately limited to metadata and play/pause. |
| PLAY-10 | Actual iOS uses AVFoundation/audio session and appropriate remote-command integration after engineering validation. A basic AVPlayer choice alone does not establish sample-accurate A/B, seamless repeat or protected streaming parity. |
| PLAY-11 | Web internals currently use two-second FLAC/PCM/MP3 parts, bounded decoded windows, 96 MB/4096-entry session compressed cache and authorization HEAD revalidation. Native engine may differ while preserving bounded memory, fidelity, grant checks and gap-free timing. |
| PLAY-12 | Real-device acceptance includes locked/background fetching, interruptions, route changes/AirPods, network loss/recovery, six-minute memory/buffering, exact version alignment, repeat boundaries and control-center state. Prototype animation proves none of these. |

Source: `app/components/demo-playback.ts`, `workspace-playback.ts`, `release-playback.ts`, `mini-player.tsx`, `media-session.ts`, `waveform-gestures.ts`, `compressed-audio-cache.ts`; tests in corresponding files.

## 11. Share links and listener demo requirements

`SHR-01`: Overview lists every link's private label, active state, downloads, version boundary and all-time play/download-request counts. Copy, listener preview, edit, delete; counts open link-filtered activity.
`SHR-02`: Create with required private label <=200, Allow downloads default off, and policy All versions / Starting version and future versions / Specific version only. Default onward from latest published; fail creation of that boundary when no published version exists.
`SHR-03`: Only ready/missing published versions qualify as boundaries. Missing/restored/replaced source never broadens grants. Specific link stays pinned after new uploads, rename or removal.
`SHR-04`: Pinned deleted-version link shows no version forever unless explicitly reconfigured. Onward deleted-start boundary retains numeric position and never reveals earlier versions; edit can keep deleted boundary.
`SHR-05`: Edit label/boundary/download/active state without URL change. Disable reversible and retains history. Disabled preview unavailable; re-enable restores only current permission scope.
`SHR-06`: Listener opens newest authorized playable version, otherwise authorized metadata/feedback without playback. No authorized versions produces an explicit empty state. Link labels and owner artist choices never appear.
`SHR-07`: Invalid/inactive/deleted link returns neutral Ask sender for a new link without protected metadata. Active share metadata/cover previews are authorized and noindex.
`SHR-08`: Owner listener preview obeys exact link permissions, hides account/edit/back controls and records no visits/plays. Comment/download/reupload interactions explain that nothing was submitted/saved.
`SHR-09`: Native share uses system activity view for link distribution. This does not email an invitation automatically; the user selects where to send it. Possession, not chosen share recipient, grants access.

Source: `app/components/share-links.tsx`, `reupload-requests.tsx`; `app/domain/share-links.ts`; `app/routes/share.tsx`; `app/server/share-links.ts`, `track-page.ts`, `preview.ts`.

## 12. Feedback and discussion requirements

| ID | Required behavior |
| --- | --- |
| FDB-01 | Thread belongs to exact version and either internal owners-only discussion or one external share link. Replies inherit original visibility; conversion between internal/external is unsupported. |
| FDB-02 | Owner can start whole-version, timestamp or range internal thread including personal demos. Listener starts only within authorized version/link. |
| FDB-03 | Owner filters selected/all versions independently from all/internal/named-link conversations. Default selected version/all conversations. Labels explicitly identify internal versus external audience. |
| FDB-04 | Thread displays author, point/range or Whole version, body, replies and browser-local unread indication. Listen here selects original version/seeks; unavailable audio disables seeking only. |
| FDB-05 | Comment/reply sheet retains selected version/thread while open, closes only on success, leaves errors editable. Required trimmed body <=5000; listener name 1–100. Point/range fields use minutes:seconds with optional hundredths and valid ordered bounds. |
| FDB-06 | Authenticated comments use account identity/display name. External owner reply states visibility to that share link before submission; new owner threads remain internal. |
| FDB-07 | Listener name reused locally and unverified. Separate browser-held secret grants own-comment deletion; matching name/browser analytics ID does not. Lost storage cannot restore rights on another device. |
| FDB-08 | Current owners may moderate any demo comment; administrator alone may not. Confirm deletion with author/excerpt. Later replies preserve deleted placeholder; final/unanswered comment disappears. |
| FDB-09 | No comment editing/resolution, push or live-reply notification promise. Browser unread markers require revisit and may be lost with storage. |

Source: `app/components/feedback.tsx`, `comment-dialog.tsx`; `app/routes/feedback.ts`; `tests/listener-payload.test.ts`, `shared-artists.test.ts`, `waveform-gestures.test.ts`.

## 13. Demo download requirements

`DLD-01`: Available audio plus owner access, or active grant + visible version + both link/version permission + eligible format + syntactically valid email. Server rechecks after export preparation. Demo owner bypasses email/permission flags and creates no listener download event.
`DLD-02`: Modal uses POST. Direct GET/HEAD download does not deliver files. Every listener request resubmits email; never save it in browser storage or URL.
`DLD-03`: PCM/lossless offers WAV default and FLAC 16-bit/44.1 kHz, MP3 320 kbps and unchanged original. Lossy input offers MP3 default/original only. Legacy Original may instead be Stored master with explicit unrecoverable-resolution caveat.
`DLD-04`: Show estimated total decimal MB with at most one decimal, artwork/ZIP/metadata allowance; actual or output format, bitrate/rate/depth as appropriate. FLAC size unknown until prepared; details lookup does not prepare/export/record activity. Loading/unavailable details remain intelligible.
`DLD-05`: WAV/FLAC resample before final quantization, TPDF dither only when needed; FLAC encodes exact WAV samples. Suitable 16-bit/44.1 kHz WAV unchanged. MP3 LAME constant 320 kbps quality 2; 44.1/48 kHz retained, lower source uses 32 kHz compatibility. No dynamics normalization.
`DLD-06`: First format request prepares/caches by upload identity; concurrent requests share work; failure exposes no partial export; replacement/removal clears cached exports.
`DLD-07`: Always warn Pre-release version. Do not share., including Finished. ZIP contains selected audio, optional artwork.jpg and demo-info.txt under Artist - Title - Version naming, readable/sanitized Unicode.
`DLD-08`: Info includes current artist/title/version/status/upload date/format/descriptions/warning, never private URL, email or owner account detail. Explain address shared/stored with request, no verification/email/subscription.
`DLD-09`: Preview download submits nothing. Native exporter should use platform destination presentation after real ZIP preparation; prototype offers a clearly marked simulation.

Source: `app/components/download.tsx`, `download-dialog.tsx`; `app/routes/media.ts`; `app/server/demo-download.ts`, `download.ts`, `download-details.ts`, `audio-exports.ts`.

## 14. Demo analytics requirements

`ANA-01`: Owner-only Listening activity with share-link and listener-browser filters restored from URL/current navigation state. Invalid/stale filters never reveal other music; changing link clears incompatible browser selection.
`ANA-02`: Summaries: visits, actual plays, browser count, listening duration, initiated downloads, first/latest activity. Expand link/browser breakdowns including disabled links. Names/IDs/location are not verified people/devices or proof of forwarding.
`ANA-03`: Play counts actual first start, whole-track repeat or another version starting. Resume, seeks, visits/preloads and paused switches do not add plays. Record visit even with missing audio; authenticated owners excluded.
`ANA-04`: Record version change separately at restored position, not as seek; actual subsequent playback is its own start. Capture played intervals even from authorized cached media; retain raw events.
`ANA-05`: Per-version total listening, unique coverage and heatmap; repeats increase listening but not unique seconds. Replacement combines history. Missing audio retains history.
`ANA-06`: Expand per-link browser-tab sessions, renewed after 30 minutes idle; ordered visit/start/interval/pause/seek/version-change/end/download timeline. Native charts need textual summaries and inspectable values, not color alone.
`ANA-07`: Visitor context: IP, country/approximate city, device/model, OS/version, browser/version, referring origin; Unknown when absent. Existing analytics page explains UTC timestamps.
`ANA-08`: Download rows include link, version, name, time, chosen format, email and browser/context; legacy fields may be absent. Count initiated transfers, not complete receipt.
`ANA-09`: Stable event IDs deduplicate retries; temporary telemetry errors retry while page alive, termination may lose pending events. No identity/accuracy guarantee beyond observed events.
`ANA-10`: Confirm Delete all track statistics applies to every version/link regardless filter and removes download emails/events; feedback remains. No separate address list/automatic expiry/CSV export.

Source: `app/routes/analytics.tsx`, `events.ts`, `visits.ts`; `app/domain/activity.ts`, `listening.ts`; `app/components/telemetry.ts`; `tests/analytics-filters.test.ts`, `playback-events.test.ts`.

## 15. Artist and shared workspace requirements

`ART-01`: Name-sorted artist list with image/placeholder and release count. New artist name 1–200, suggested editable-at-creation globally unique lowercase hyphenated slug and proposed stable public URL. Validation/collision leaves form open.
`ART-02`: Artist profile public immediately, including empty discography. Private workspace shows image/name/bio, every draft/published release, linked demos, co-owners and links; public page never lists demos/drafts.
`ART-03`: Independently save name/biography <=5000, image and links without overwriting other sections. Renames never change slug or demo association.
`ART-04`: PNG/JPEG/WebP image <=10 MB; retained normalized artwork with cached <=1000-px WebP UI derivative, no upscaling. Replace available; no existing image-remove or artist-delete action.
`ART-05`: Up to 30 named external links, label required <=100, HTTP(S) URL <=2000; separate name/URL fields, add/remove rows, no private referrer leakage.
`ART-06`: Manager marked in member list. Invite co-owner optional label <=200/default Co-owner invitation, disclose equal existing/future content/publication/deletion/statistics rights and seven-day lifetime. Copy link; Wavecase does not email/enumerate accounts.
`ART-07`: Pending invitation copy/immediate revoke, accessible expiry; expired pending rows disappear without reload. Accepted becomes member on next load. Manager removes member with access-loss/retained-upload/comment confirmation; ordinary member leaves; manager cannot leave.
`ART-08`: Opening artist invite grants/consumes nothing. Sign-in returns to confirmation naming artist and current account name/email. Connect, Use another account, Cancel; session change requires fresh confirmation.
`ART-09`: Expired/revoked/consumed invite unavailable. Existing member/creator sees Already connected and does not consume. Single atomic acceptance creates membership once. Closed registration may require separate account invitation before sign-in/join.

Source: `app/routes/artist-profiles.tsx`, `artist-edit.tsx`, `artist-invitation.tsx`; `app/components/artist-coowners.tsx`; `app/server/artist-members.ts`, `ownership.ts`; `tests/shared-artists.test.ts`.

## 16. Release management and metadata requirements

| ID | Required behavior |
| --- | --- |
| REL-01 | List accessible drafts/published releases, newest creation first, artwork/placeholder/type/status; title/artist search. No separate status/artist filters. Whole item opens editor. |
| REL-02 | Create private draft with accessible primary artist, required title <=200, Single/EP/Album and editable-at-creation unique slug within artist. Show proposed immutable public URL. No current artist reassignment/slug editing. |
| REL-03 | Editor identity/artwork before ordered collapsed track rows; separate Activity destination. Contextual metadata/artwork/track/master forms, frequent actions in toolbar, infrequent credits expandable. |
| REL-04 | Release metadata: title, type, description, release date, genre, label, catalog number, UPC/EAN, credits, copyright and phonographic notice. Text max 5000; real ISO date validation. |
| REL-05 | Service/shop links use named HTTP(S) rows. Recognize Spotify, Deezer, SoundCloud, Amazon Music, Qobuz, YouTube, Apple Music, Tidal, TikTok; Amazon requires /music/player/ path. Others display supplied label. |
| REL-06 | Artwork PNG/JPEG/WebP <=10 MB; replace supported, no existing remove. Retain full artwork for ZIP; UI WebP <=1000 without upscaling. |
| REL-07 | Add track requires title and appends after highest order. Edit title, position 1–999, artist, guests, version designation, ISRC, songwriters, producers, credits, explicit marking. Occupied position swaps old positions. No individual track-delete action. |
| REL-08 | Audio optional on every track; all metadata tracks remain visible. Release-wide Enable playback and downloads controls both including direct requests. Demos/versions never alter releases. |
| REL-09 | Upload/replace mono/stereo PCM WAV, preferred 24 bit/48 kHz but retain supported original resolution/bytes/tags; show actual format. Pending replacement keeps current valid audio; errors preserve it. Remove audio confirms and retains track metadata. |
| REL-10 | Generate LAME MP3 playback 320 kbps quality 2, shared with MP3 downloads; normalize by decoded MP3 measurements. Legacy AAC upgrades in background preserving usable playback until ready. Missing measurements show Preparing playback, eligible downloads may remain. |
| REL-11 | Publication requires artwork and at least one named track; audio/date/credits optional. Checklist and server enforce. Published saves affect public immediately. Unpublish confirms immediate public/media removal; republish retains URL. |
| REL-12 | Release deletion confirms permanent release/tracks/artwork/audio/exports/activity deletion and immediate public/download loss; artist stays. |

Source: `app/routes/releases.tsx`, `release-edit.tsx`; `app/components/release-editors.tsx`; `app/server/release-editor.ts`, `release-audio.ts`, `release-worker.ts`; `tests/release-editor.test.ts`, `releases.test.ts`.

## 17. Public artist, release and songwriter requirements

`PUB-01`: Public artist displays name/image/biography/external links and only published releases newest by release date, creation fallback. Empty state No published releases yet remains valid public profile.
`PUB-02`: Public release shows artwork/title/type/date/linked primary artist/description, full ordered tracks, service links and expandable release/track credits. Metadata-only and audio-disabled releases remain useful.
`PUB-03`: Single-track heading keeps primary artist first, distinct co-artists plain text and featuring for guests. Multi-track guests/credits stay within their track, not release-wide identity. Explicit label where applicable.
`PUB-04`: Show actual original format when available; missing audio says Audio not available here, preparation distinguished from permanent absence. Only ready/measured permitted audio plays.
`PUB-05`: Songwriter names split comma/semicolon/newline, normalize whitespace/case/diacritics/punctuation to generated listing. Deduplicate each matching published release across artists, titled Artist - Release. Credit edits/unpublish update immediately; zero matches is unavailable. No verified identity/admin UI; collisions may combine credits.
`PUB-06`: Canonical/share metadata and structured MusicAlbum/recording data for public pages; private draft preview noindex. Browser-public branding does not lead listener to account login.
`PUB-07`: Published owner view may offer Back to editing; explicit listener preview hides owner controls, uses saved data and performs no event/download submission. Draft preview stays private and cannot download.
`PUB-08`: Public player/queue follows PLAY-06/07. Associated music domains use automatic Universal Links; other installations retain web listening plus explicit Open in App, following NAT-01. Handoff validation and source-URL parsing remain new implementation work.

Source: `app/routes/artist.tsx`, `release-page.tsx`, `songwriter.tsx`, `public-music.tsx`; `app/domain/songwriters.ts`, `release-services.ts`; `tests/songwriters.test.ts`, `release-artists.test.ts`.

## 18. Release downloads and activity requirements

`RDL-01`: ZIP download requires published release, enabled audio, artwork and ready sources, even for owners. Every request including owner needs valid self-reported email and disclosure; no browser email persistence/mail/subscription.
`RDL-02`: Choose complete available release or one available track; disclose exact included track names/count and partial package relative to full metadata list. WAV default/FLAC/MP3/Original mutually exclusive; format/size lookup and preparation states follow DLD-04/05/06.
`RDL-03`: Original preserves unchanged WAV bytes/tags/resolution. MP3 reuses playback file, legacy on-demand possible. Recheck publication/gate/source identity after encoding; changed source requires retry, no newly leaked prepared file.
`RDL-04`: Stream ZIP with selected audio, normalized artwork.png <=2000 px and release-info.txt containing metadata/credits/actual formats/partial disclosure. Whole Artist - Release, individual Artist - Track; numbered audio entries preserve release position and artist fallback. Sanitize bounds, preserve Unicode.
`RAN-01`: Activity owner/co-owner only: release-page visits, per-track actual starts, per-service-link clicks, initiated download requests. Exclude owner visits/plays/clicks, include owner downloads. Stable IDs deduplicate; resume adds no play, replay after end does.
`RAN-02`: Newest-first download history shows timestamp, self-reported email, format/included tracks; pagination 50 per page with older/newer. Explain initiated transfer, not verified receipt.
`RAN-03`: No detailed release listening heatmap/session timeline, artist visit count, CSV, clear/retention UI or automatic expiry. Do not copy demo analytics into release activity.

Source: `app/components/release-activity.tsx`, `download-dialog.tsx`; `app/server/release-download.ts`, `download-details.ts`, `audio-exports.ts`; `app/routes/release-assets.ts`.

## 19. Installation administration requirements

`ADM-01`: Administrator-only Installation settings with explicit open-registration toggle/save. Authorization enforced by server, not just route visibility.
`ADM-02`: Create seven-day account invitation and copy link; list used/expiry/revocation state and revoke. Distinguish from artist membership invites and external music share links.
`ADM-03`: Accounts show name/email/disabled status; enable/disable other accounts. Cannot disable self. Disablement blocks existing sessions and retains content/memberships; no role promotion editor.
`ADM-04`: After independently verifying identity, administrator creates fifteen-minute recovery link for enabled non-administrator; app never sends it. Administrator recovery requires operator command, shown as guidance rather than app reset feature.
`ADM-05`: Current admin UI can offer recovery to another administrator because its loader omits role; server rejects it. Native presentation should hide ineligible action and explain operator recovery, preserving server enforcement.
`ADM-06`: Upload/duration limits, GeoIP, storage, HTTPS/proxy, backups and deployment are operator configuration, not invented app settings. Current defaults: 256 MiB audio upload, 7200 seconds duration, separate 10 MiB artwork. GET /health checks database, not worker progress.

Source: `app/routes/admin.tsx`, `app/server/config.ts`, `auth.ts`; `docs/operations.md`; `tests/account-administration.test.ts`.

## 20. Editor, destructive and error-state contract

`EDT-01`: Fresh saved values when opening a scoped editor, explicit Save/Cancel and saved/unsaved status; no autosave. Section saves preserve independent edits and omitted fields.
`EDT-02`: Dirty cancel/navigation asks to discard. Error keeps form/context open, success closes and restores focus. Preview while dirty offers Save and preview / Preview saved version / Cancel; failed save blocks preview.
`DEL-01`: Delete demo from Edit track requires exact typed title and explains all versions/files/artwork/links/feedback/statistics/reupload requests disappear permanently.
`DEL-02`: Delete version from Edit version requires exact typed name; deletes its files/comments/version activity. Retain demo/cover/other versions/links/link visits/reupload requests; last version may leave empty demo; preserve grant boundaries.
`DEL-03`: Delete share link named confirmation deletes its feedback including owner replies, statistics/reupload requests and totals. Other links/demo stay. Disable remains reversible alternative.
`DEL-04`: Distinguish remove audio, delete version, delete demo, delete link and clear statistics with specific consequence text; do not collapse into generic Delete.
`ERR-01`: Every async primary flow needs pending/cancel/retry/failure, unavailable and authorization-changed outcomes. Show validation near relevant field and preserve entered values/context.
`ERR-02`: Connectivity failure cannot be treated as permission grant or successful save. No unsaved/offline mutation queue is specified by current product.

## 21. Apple HIG mapping and native implementation proposal

The following links were researched against Apple's current public Human Interface Guidelines. They inform the proposal; a browser approximation cannot prove full HIG or accessibility compliance.

| Apple guidance | Proposed native application |
| --- | --- |
| [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) | Four stable labeled tabs, independent navigation stacks; no context-dependent hiding of primary destinations. |
| [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) | SwiftUI List/Form/Section, disclosure navigation and contextual actions; metadata hierarchy instead of horizontal desktop tables. |
| [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) | Focused edit/upload/comment/download tasks, clear cancellation/save, appropriate detents and keyboard behavior. |
| [Materials](https://developer.apple.com/design/human-interface-guidelines/materials) | System bar/mini-player materials where content remains readable; avoid a hand-painted glass layer over every row. |
| [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) | Dynamic Type, VoiceOver labels/values/actions, minimum 44-point primary targets, contrast, reduced motion/transparency and explicit waveform alternatives. |
| [Typography](https://developer.apple.com/design/human-interface-guidelines/typography) | SF semantic text styles, readable body, scalable hierarchy and wrapping titles/names rather than clipped essential values. |
| [Menus](https://developer.apple.com/design/human-interface-guidelines/menus) | Sort/version/context actions; no hidden-only path for frequent critical task; destructive wording remains explicit. |
| [Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts) | Specific irreversible consequences, safe cancel, typed destructive requirements where product requires; avoid routine success alerts. |
| [Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields) | Native searchable fields on Demos/Releases, immediate scoped results and clear no-match explanation. |
| [Activity views](https://developer.apple.com/design/human-interface-guidelines/activity-views) | Share music/account/member invitation links using system sheet; receiving user choice does not change underlying bearer authorization. |
| [Playing audio](https://developer.apple.com/design/human-interface-guidelines/playing-audio) | Dedicated audio session, interruption/route handling, persistent understandable playback and remote controls after device validation. |
| [Charts](https://developer.apple.com/design/human-interface-guidelines/charts) | Swift Charts for owner summaries/coverage where suitable; accessible textual values and drill-down alongside heatmap/timeline. |

`A11Y-01`: VoiceOver order follows title, identity, selected version, player, feedback; announce state changes without repeatedly interrupting playback. Every icon action has meaningful label, selected/toggle state and disabled explanation.
`A11Y-02`: At accessibility text sizes, rows/forms grow and wrap, content scrolls above mini-player/keyboard, and primary save/cancel remain reachable. No essential information conveyed by color alone.
`A11Y-03`: Provide named waveform time/selection controls and adjustable seek alternative. Do not require long press, precise drag or hover to comment/replace audio.
`A11Y-04`: Support reduced motion, increased contrast, dark/light modes, safe areas, orientation and assistive/hardware keyboard input. Validate on real iOS rather than assuming CSS emulation is equivalent.
`A11Y-05`: Respect semantic system controls and platform localization in native implementation. Product interface remains English per repository contract; use real user calendar/timezone presentation only with explicit UTC disclosure where analytics requires it.

## 22. Route traceability and prototype acceptance

| Current web surface | Prototype route(s) | Main requirement groups |
| --- | --- | --- |
| Installation/new native entry; `/` authentication | connect, signin, register, setup, recovery | NAT, ACC |
| `/dashboard` | home | HOM |
| `/library`; `/tracks/:id` | demos, demo, nowPlaying | DEM, VER, AUD, PLAY |
| Demo share management; `/s/:share` | links, listenerDemo, downloadPreview | SHR, DLD, PER |
| Demo feedback; `/feedback/:id` | demo, thread | FDB |
| `/tracks/:id/analytics` | demoActivity, visitor | ANA |
| `/artist-profiles`; `/artist-profiles/:id` | artists, artist | ART, PER |
| `/artist-invitations/:invitation` | artistInvite | ART, ACC |
| `/releases`; `/releases/:id` | releases, release, releaseActivity | REL, RDL, RAN |
| `/artists/:artist`; `/artists/:artist/:release` | publicArtist, publicRelease | PUB, PLAY, RDL |
| `/songwriter/:songwriter` | songwriter | PUB |
| `/account`; `/admin` | account, passkeys, admin, adminAccount | ACC, ADM |
| Unavailable links/content | unavailable | PER, SHR, ART, ERR |

Prototype acceptance: every route above is reachable through normal app navigation or the reviewer scenario explorer; important sheets perform synthetic state changes or explicit validation. Cover owner/co-owner/listener/administrator, draft/published/audio-disabled, empty/search-no-match, processing/failed/missing/replacement, link policies, internal/external threads, invitation/recovery expiry, last-passkey guard, typed deletion and safe listener preview.

The reviewer rail identifies simulation boundaries and provides reset/appearance/scenario controls outside product UI. Synthetic changes must never be reported as a live server mutation, sent email, genuine passkey ceremony, real encoded download or audio playback. Native application development and deployment remain future work.

### State model and review evidence

`coverage.json` is the candidate scenario inventory for the prototype reviewer. A listed route/state is a required review target, not a claim that the corresponding state is implemented or tested. Route existence, view rendering, interactive behavior and native acceptance are separate levels of evidence. The final prototype verification should state which levels were actually checked.

| State family | Required distinctions | Preservation rule |
| --- | --- | --- |
| Installation entry | Disconnected, reachable, unreachable, incompatible, authentication unavailable | Never show connection success for a failed or incompatible host. |
| Passkey ceremony | Ready, waiting, cancelled, failed, unknown credential, disabled account | Failed enrollment does not consume invitation or replace existing credentials. |
| Invitations | Valid pending, expired, used, revoked, already connected, account changed | Opening alone does not grant access or consume artist invitation. |
| Recovery | Valid target, expired, used, ineligible/disabled target | Only completed verified ceremony replaces credentials/sessions. |
| Lists | Populated, empty, search with no match | Empty search must not imply deleted content. |
| Demo version | No versions, processing, ready, failed, missing | Version metadata/history remains even when no audio is playable. |
| Replacement | Preparing alongside valid old audio, success, failure, duration mismatch | Existing valid source and identity remain until atomic validated switch. |
| Share grant | Active, disabled, deleted target, no visible versions, pinned, onward, all | Missing/deleted audio does not relax boundary. |
| Discussion | Internal, own-link external, external owner reply, deleted placeholder | Replies keep original version and audience. |
| Audio playback | Paused, starting, playing, buffering, failed, ended, revoked | Failed destination preparation does not destroy valid outgoing demo source. |
| Release | Draft incomplete, draft eligible, published, unpublished, audio disabled | Metadata publication and audio availability are separate states. |
| Release track | Metadata only, processing initial source, ready, preparing measurements, pending replacement failure | Track metadata persists, original valid source preserved on failed replacement. |
| Downloads | Not permitted, details loading/unavailable, export preparing, ready, source changed, failed | Permission/source identity checked again after preparation. |
| Statistics | No events, filters, legacy missing fields, unavailable context | Events cannot be reinterpreted as verified people or transfer completion. |
| Deletion | Cancelled, confirmation incomplete, confirmed irreversible result | Scope-specific consequences; typed demo/version names enforced. |
| Form | Clean, dirty, submitting, validation/server error, saved | Values/context retained on failure; no implicit autosave. |

Review a complete owner task from server connection through passkey entry, artist creation, demo upload, version comparison, feedback, external sharing and activity. Review a release task from draft creation through artwork, track metadata/master, optional audio, preview, publication and download activity. Review a listener task from a link without authentication through permitted playback, point/range comment, reply and email-gated download. Review manager/admin tasks separately, confirming that installation privileges never grant another owner's private music access.

## 23. Explicit exclusions and remaining decisions

- No web push, folders/projects, read-only co-owner roles, comment editing/resolution, selected-range loop, Atmos, demo-to-release conversion, mailing list, post-creation slug change/redirect or verified listener identity.
- No artist deletion, artist/release artwork removal, individual release-track deletion, release artist reassignment, passkey rename, account deletion, session management, user bulk export or offline library invented by this design.
- No release heatmap/session timeline, artist-page analytics, CSV export, release-statistics deletion/retention UI or automatic expiry.
- A listener account is not introduced. Public artist pages do not become a private demo-discovery catalog. Membership does not become an administrator privilege.
- Native integration work: implement associated-domain setup where available, arbitrary-host system web-auth and explicit Open in App handoffs, server/API compatibility and secure callback/session transport; choose an audio engine preserving A/B/fidelity semantics and the full system-control requirement in PLAY-09.
- Before acceptance: test real passkey setup/login/recovery, Files uploads including large originals, accessibility text/VoiceOver, background/locked audio, interruptions/AirPods, source replacement/revocation during buffering/export, and representative network/memory conditions. Static source inspection and prototype clicks are insufficient evidence for these requirements.

## 24. Native implementation sequence

This is the delivery plan following the confirmed decisions, not a record of completed native work. The complete functional inventory above remains the final scope.

1. **Foundation and contract.** Create the universal SwiftUI application for iOS/iPadOS 26+, with installation-scoped configuration, adaptive navigation and explicit connection/error states. Define the first native API, capability discovery and secure authentication/session exchange using existing server domain/authorization logic. Add server support before a client build depends on it. Use a separate test installation and synthetic fixtures for destructive and access-control cases.
2. **Prove real audio early.** Validate protected streaming, bounded buffers, normalization, position-preserving A/B, repeat, remote seeking, queue commands, background refill and interruptions on a physical iPhone. Choose AVFoundation components based on measured behavior rather than committing to an engine solely from the prototype. Define repeat and queue behavior consistently across in-app and system controls.
3. **First complete workflow.** Connect/sign in, browse real demos, open a selected version, play/compare, submit point/range or whole-version feedback, and create/open a share link. Cover owner and account-free listener grants and errors. Test small/large text and compact/regular scene sizes while building each screen.
4. **Expand to the full product.** Deliver uploads/replacements/downloads and activity, then artist/co-owner workflows, release management/public listening, account and installation administration. Keep each increment connected to the existing permission and data-integrity requirements; intermediate deliveries are not full functional parity.
5. **Distribution and acceptance.** Iterate with signed TestFlight builds, compatibility tests and physical-device evidence. Check iPad resizing and Duo open/close state preservation before claiming those devices supported; refine their richer layouts after the iPhone workflow. App Store submission follows the same tested server/API contract.

Technical work that does not require another product decision includes the concrete API schemas/error format, credential storage, upload transport, cache ownership, audio-engine feasibility and build/test setup. The owner supplies final signing/team/bundle configuration when needed for signed builds; App Store credentials do not belong in source control.
