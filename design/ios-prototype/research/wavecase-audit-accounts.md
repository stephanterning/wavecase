# Wavecase current-function audit: identity, shared ownership, dashboard and administration

Audit date: 2026-12-01. Static source and test inspection of the supplied checkout. No production code was changed; database/browser/device tests were not run for this audit. The product contract is `docs/wavecase-specification.md`; implemented behavior was checked in routes, server functions, components and meaningful behavior tests. The implementation-status document is dated October 31, 2026 and can lag the source.

## Scope and inventory

| Area | Current route / service | Required visible actions and states |
| --- | --- | --- |
| Initial setup | `/`, `/auth/register-options`, `/auth/register-verify` | Display name, email, optional Allow open registration, Create account with passkey, waiting for passkey, cancel/failure/retry, setup already completed |
| Sign in | `/`, `/auth/login-options`, `/auth/login-verify` | Sign in with passkey, waiting for passkey, retry/error, unknown or removed passkey guidance, disabled account |
| Account creation | `/?invitation=…`, or open registration | Valid invitation notice, required name/email, native passkey enrollment, switch between Create account / Sign in; invalid/used/revoked/expired invitation notice |
| Account recovery | `/?recovery=…` | Show target display name/email, explain replacement of every old passkey and session, Replace passkeys, expired/already-used notice |
| Personal account | `/account` | Edit display name/email and save; saved/error state; list passkeys with partial credential ID, added/last-used dates; Add passkey; confirm removal; last remaining passkey disabled with explanation |
| Sign out / switch account | POST `/logout` | Log out; stop/clear workspace playback; invitation switch-account round trip preserves intended invitation |
| Dashboard | `/dashboard?period=7|30|all` | Period selector (30 default), current inventory, Add new track / Add release / Add artist, five latest feedback items, five newest demos/releases, separate demo/release metrics and empty states |
| Artist connection invitation | `/artist-invitations/:invitation` | Sign in and return, explicit account confirmation with name/email, full shared access explanation, Connect artist, Use another account, Cancel; already-connected and unavailable states |
| Shared ownership | Artist editor `/artist-profiles/:id` | Member list and manager marker; manager creates labeled invitation, copies or immediately revokes pending link, removes member after confirmation; ordinary member leaves after confirmation |
| Installation administration | `/admin` | Open-registration setting and Save; create/revoke account invitation; account list; disable/enable another account; generate recovery link for eligible non-admin |

## Identity and enrollment requirements

1. Wavecase uses passkeys exclusively. There is no password, password reset, email magic link or emailed verification code. Name is trimmed and required (1–100 characters); email is syntactically valid, at most 254 characters, lowercased, unique, and unverified. Profile edits use the same validation. New comment identity uses the current display name; old comments are retained as recorded.
2. The first completed enrollment creates an administrator and installation settings atomically. Concurrent bootstrap attempts cannot create another administrator; a losing attempt receives `Setup has already completed` (409). The initial administrator chooses open registration; default is invitation-only.
3. Account invitations are separate from artist/co-owner invitations. Account invitations are seven-day single-use links, revocable by an administrator. A supplied account invitation must be valid even when open registration is allowed. It is consumed only when verified account creation succeeds. Display name/email input and an unsuccessful/cancelled passkey ceremony must not consume it.
4. Passkey ceremonies require user verification and discoverable/resident credentials. The existing browser uses SimpleWebAuthn; the actual iOS implementation should use AuthenticationServices and the system passkey presentation, not reproduce Face ID screens as application UI. Server challenges expire after five minutes. Passkey origin/relying-party binding comes from the installation `APP_URL`.
5. Authentication is not an implicit authorization upgrade: administrators can administer accounts but have no special access to private music, internal discussions, feedback or statistics.
6. A sign-in ceremony for an unknown/removed credential explains that it no longer belongs to a Wavecase account, recommends another passkey or administrator recovery, and calls the supported platform credential-forgetting signal. Other authentication failures remain retryable. Disabled accounts cannot sign in or use existing sessions.
7. Sessions currently expire after 30 days. Sign out removes the current session and cookie. The source has no user-facing active-session list, remote sign-out-all action, account-deletion flow or account data export.

Sources: `app/routes/home.tsx:12`, `app/routes/home.tsx:57`, `app/server/auth.ts:24`, `app/server/auth.ts:60`, `app/server/auth.ts:145`, `app/server/auth.ts:219`, `app/server/security.ts:36`, `app/server/security.ts:57`, `tests/auth.test.ts`, `tests/account-administration.test.ts`.

## Recovery and account management

- Recovery link creation is an administrator task following human identity verification; the application does not verify identity or deliver email. Non-administrator recovery links last 15 minutes and are single-use. The landing screen names the intended account before enrollment. Success replaces every existing passkey and all existing sessions, then establishes a new session.
- Administrators cannot issue recovery links for administrator or disabled accounts through `/admin`. Administrator recovery requires the operator command in `docs/operations.md:25`: `docker compose exec web npm run recover -- administrator@example.com`. The native app should explain this boundary rather than invent a reset-password flow.
- Personal Profile edits save explicitly. Duplicate email returns `Another account already uses this email address.` Invalid fields leave the existing profile unchanged.
- The passkey list is sorted by creation date, with ordinal labels (`Passkey 1`), partial credential ID, added date and last-use date. Historical unknown dates are supported. Passkeys cannot be renamed in the current product. Adding one runs a new verified ceremony tied to the currently signed-in account; account change during enrollment must fail.
- Removing a passkey requires confirmation explaining loss of sign-in ability and irreversible removal. The last passkey cannot be removed, enforced by server transaction as well as disabled UI; tell the user to add another first. Removing another account's credential cannot affect it.

Sources: `app/routes/account.tsx:17`, `app/routes/account.tsx:32`, `app/routes/account.tsx:99`, `app/routes/admin.tsx:47`, `app/routes/home.tsx:100`, `app/server/auth.ts:149`, `tests/account-administration.test.ts`.

## Artist co-ownership and invitation acceptance

### Access model

- An artist is a shared workspace; the creator is its membership manager. Every accepted co-owner has equal content rights over existing and future profile, demo, version, release, link, feedback, discussion and statistics data, including download email addresses. Membership management alone is restricted to the creator.
- No read-only/editor roles exist. Artist co-ownership is unrelated to system-administrator status. Membership in Artist A never gives access to Artist B or unlinked personal demos.
- A linked demo derives access exclusively from its current artist membership. Its original uploader has no retained special right after removal/leaving. Uploaded music and existing comments remain with the artist. Moving/detaching demos requires explicit access-change confirmation; the demo audit covers those editors.

### Manager controls

1. The artist editor lists the manager with a marker and every accepted co-owner by display name. It does not expose a directory of registered accounts or invite by email.
2. Invite co-owner opens a focused form explaining full content/publication/deletion/statistics access, seven-day lifetime, sign-in/account confirmation and possession-based acceptance. The label is optional, trimmed, at most 200 characters; blank defaults to `Co-owner invitation`.
3. Creating the single-use invitation closes the form and inserts a pending row. Pending rows have Copy invitation link and immediate Revoke/Delete invitation actions. Relative expiry is visible through accessible tooltip text; pending links disappear at expiry without requiring reload. Server responses omit expired invitations. Acceptance replaces the pending link with a member on the next load.
4. Remove co-owner is confirmed: private access is lost; uploads and comments stay. The manager cannot remove themself/leave the artist. A non-manager gets a Leave artist confirmation for their own membership and cannot invite/revoke/remove others.

### Recipient acceptance

1. Opening a valid artist invitation grants nothing and does not consume it. A signed-out recipient goes to sign-in and returns to the same invitation. On closed registration the screen explains that a separate account invitation from an administrator is required before accepting artist membership.
2. The confirmation shows artist name and the current account's display name and email. It explicitly explains equal rights over all existing/future material, then offers Connect artist to this account, Use another account and Cancel.
3. Use another account signs out and preserves this destination. Cancel goes to Dashboard. If account identity changed between render and submission, show a conflict and require fresh confirmation; never connect the wrong account silently.
4. Acceptance atomically consumes the link and creates one membership, then opens the artist editor. Expired/revoked/consumed links show unavailable. If creator or an existing co-owner opens it, show Artist already connected, Open artist, Use another account and Cancel; the invitation remains usable for someone else.

Sources: `app/server/ownership.ts`, `app/server/artist-members.ts:13`, `app/server/artist-members.ts:29`, `app/server/artist-members.ts:62`, `app/routes/artist-invitation.tsx:26`, `app/routes/artist-invitation.tsx:37`, `app/routes/artist-invitation.tsx:55`, `app/components/artist-coowners.tsx:22`, `app/routes/artist-edit.tsx:31`, `tests/shared-artists.test.ts:64`, `tests/shared-artists.test.ts:406`.

## Dashboard behavior

- Authenticated root entry goes to Dashboard. Current inventory counts accessible demos, artists, published releases and drafts regardless of selected period.
- Period is rolling Last 7 days, Last 30 days (default) or All time; changes apply immediately. Invalid values fall back to 30. The current web implementation stores it in the URL rather than an account preference.
- Quick actions launch the same new-track, new-release and new-artist modal flows as the main lists.
- Latest feedback: at most five nondeleted listener comments/replies in the selected period, newest first. Show demo title, exact version, listener name, date/time and body excerpt (180 characters). Owner comments are excluded. Open the relevant version and feedback context.
- Recently added: combined five newest demo/release creations across all time (not only the chosen period), linked to private editors. Artist creations are not in this feed. Empty state invites the first addition.
- Demo activity: recorded play events, received listener comments/replies, initiated download requests, active share links now. The active-link number is current rather than period scoped. Owner demo downloads are excluded.
- Release activity: page visits, actual playback starts, initiated download requests, external-link clicks. Owner visits/plays/clicks excluded; owner download requests included.
- Every inventory/activity query is scoped to the user's personal demos and accepted shared artists, including when the user is an administrator. Counts are recorded events rather than verified people/completed transfers. The native design must preserve these distinctions instead of conflating demo/release/download statistics.

Sources: `app/routes/dashboard.tsx:14`, `app/routes/dashboard.tsx:40`, `app/server/dashboard.ts:14`, `tests/dashboard.test.ts:35`.

## Installation settings and operational boundaries

- Administrator-only `/admin`, server-enforced 403 for other accounts. Allow open registration is an explicit setting with Save settings.
- Create account invitation returns a link; the application does not send it. The list includes used invitations and expiry dates and offers revoke. Artist membership invitations belong in the artist UI and are a different collection.
- Accounts show name/email and disabled state. Administrator can disable or enable other accounts, but cannot disable their own account. Disabling prevents existing sessions from authorizing requests; it does not delete content or memberships. There is no role editor or promote-to-admin UI.
- Generate recovery link applies only to enabled non-administrators. Recovery is an action distinct from re-enabling an account.
- Audio size/duration limits, GeoIP data, storage, server addresses, HTTPS, backup/restore and deployment are operator configuration, not app settings. Defaults are 256 MiB uploads, 7,200-second audio duration and separate 10 MiB artwork. `GET /health` checks database connectivity, not worker progress.
- There is no user-facing account/library bulk export, CSV analytics export, installation backup, notification settings, push registration, offline downloads library, session/device management or account deletion in the current product. Audio ZIP download/export functions are content-specific and covered by the demo/catalog audits.

Sources: `app/routes/admin.tsx:16`, `app/routes/admin.tsx:26`, `app/routes/admin.tsx:42`, `app/routes/admin.tsx:92`, `app/server/config.ts`, `docs/operations.md:5`, `docs/operations.md:25`, `docs/operations.md:39`, `tests/account-administration.test.ts`.

## Existing implementation discrepancies and native-design decisions

1. Current `/admin` account loader does not include `admin`, and its UI offers Create recovery link for any other enabled account; the server rejects administrator targets. Native design should show that action only for eligible non-administrators, and show server recovery guidance for admins. This is a visible UI discrepancy, not an authorization hole.
2. Native server connection/onboarding is a new presentation requirement: the web installation already knows its origin, whereas a distributed self-hosted iOS client needs a selected installation URL (and Associated Domains/passkey relying-party configuration). The current repository does not implement a native token/API contract, multi-server switcher, or app-to-site associated-domain setup. A prototype may simulate connection but should identify it as a new native flow/technical decision.
3. There is no production native app and no proof of native/iPhone passkey/recovery acceptance from this inspection. `docs/implementation-status.md` explicitly requires real-device passkey, background playback and interruption checks. Do not equate browser emulation with verified iOS behavior.
4. Keep registration invitations, artist co-owner invitations and external listener share links distinct in navigation and wording. They have different purposes, authentication, lifetime and access scope.
5. A complete prototype should include owner, co-owner, administrator and unsigned listener entry states; both open/closed registration; initial setup; expired/used invitation/recovery; account identity conflict; last-passkey guard; member removal/leave and disabled account. These can be reached through a scenario explorer rather than forcing every error through the main happy path.
