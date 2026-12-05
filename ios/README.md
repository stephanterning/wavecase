# Wavecase for iPhone and iPad

Open `Wavecase.xcodeproj` and select the shared Wavecase scheme. The target runs on iOS and iPadOS 26 or later and supports compact and regular layouts. The app uses the server address entered on the device. Run an updated, disposable Wavecase installation for development and test data.

## Simulator and device builds

Use Xcode 26.1 or later to build the app. The standard iOS simulator runtime supports routine iPhone and iPad checks. For Duo verification, use a compatible Xcode release and install the device-specific runtime in Xcode Settings under Components. Build without signing for simulator verification:

```sh
xcodebuild -project ios/Wavecase.xcodeproj -scheme Wavecase \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Reuse the project's Derived Data directory across routine builds and tests. Keep signed TestFlight archives separately so their debug symbols remain available.

Select a simulator in Xcode and run the app to test interactions. Use an HTTPS test installation with valid trust for passkeys and protected audio. Device-specific playback behavior, including the lock screen, Bluetooth, audio interruptions and background transfers, requires a physical iPhone. Check compact iPhone, resizable iPad and iPhone Duo with the same test data, including retaining the selected demo/version and current playback while resizing.

### Isolated QA builds

Choose an existing scratch directory and set `git config --local wavecase.iosQaRoot /path/to/QA` once per clone. The setting is shared by its worktrees. `WAVECASE_IOS_QA_ROOT` can override it for one run or when building a source export.

```sh
./ios/qa-build.sh build -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

The helper also accepts `test` and `build-for-testing`. Each invocation prints its run directory and puts Derived Data, the result bundle, and build scratch files there. Use `./ios/qa-build.sh dir` to allocate scratch space for fixtures, media, or a separate tool. A missing configured directory or unmounted external volume stops the run before it builds. Keep the results you need and remove completed scratch runs when you no longer need them.

### Automated simulator flows

The shared scheme includes `WavecaseUITests`. The connection-screen check runs without a server. The remaining cases use generated data with the standard app, API, database and HTTPS transport. From the repository root, set `DATABASE_URL` to a new disposable PostgreSQL database named `wavecase_acceptance` and `DATA_DIR` to a disposable empty media directory. Use the same values for migration, the seed and the server. FFmpeg must be available on `PATH`.

```sh
npm run db:migrate
./node_modules/.bin/tsx tests/simulator/seed.ts /tmp/wavecase-fixture.json \
  ios/Wavecase/Assets.xcassets/AppIcon.appiconset/Wavecase.png
```

Build and run the server with `APP_URL` set to the HTTPS loopback URL served by your local TLS proxy. Trust its development CA in the dedicated simulator's keychain. Add the same URL to the generated fixture and pass the fixture to the XCTest runner:

```sh
export TEST_RUNNER_WAVECASE_FIXTURE="$(jq --arg origin 'https://localhost:39138' \
  '. + {origin: $origin}' /tmp/wavecase-fixture.json)"
xcodebuild -project ios/Wavecase.xcodeproj -scheme Wavecase \
  -destination 'id=SIMULATOR_UDID' -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- test
```

Use the fixture only on loopback. Its temporary bearer bootstraps the owner flows in Debug simulator builds, while listener tests use share links without a session. The fixture file contains that bearer. Delete it and dispose of the database and media after testing.

### Device acceptance before distribution

- On a signed build, sign in with a passkey on both an associated host and a separate installation. Check Universal Links from another app and the explicit Open in Wavecase action on the unassociated site. Open a shared demo without signing in.
- On a physical iPhone, verify the Lock Screen, Control Center and AirPods while playing a demo and a public release. Check displayed position and metadata, play/pause, seek, release queue navigation, repeat one and return to the in-app player.
- Let a protected track run locked for at least six minutes. Interrupt it, change audio routes, and disconnect and restore the network. Record any audible gaps, recovery time and memory use. Compare a repeat boundary and a position-preserving version switch against a continuous reference track. Repeat the switch with an unavailable destination while the source plays.
- Resize the iPad window and switch between the iPhone Duo displays with playback running and a draft editor open. Check that the selected demo/version, position and draft survive, and that controls remain reachable at large text sizes.

## Server compatibility

The app discovers Wavecase at `GET /api/native`. This endpoint identifies the product, supported native API versions, available capabilities and the configured upload limit. Native v1 operations live under `/api/native/v1`. Existing web operations keep their current routes and cookie session. Deploy the server first and maintain current clients when extending v1.

On a signed build with a matching credential domain, the app can use the native passkey picker. Other installations, registration, recovery and adding a passkey use the system web authentication session on the chosen installation. That session verifies a passkey on its domain and returns a short-lived, single-use authorization code bound to the app's sign-in attempt. The app exchanges it for an installation-scoped credential stored in the device Keychain. Native requests send that credential in the Authorization header. App sign-out clears the local credential and asks the server to end the matching session. Music links can open without an account.

Keep versioned response fields compatible within v1. The native gateway reuses the same domain validations, upload processing and permissions as web actions. Private audio requests and previews use existing authorization rules. Range requests include the expected source revision so a replacement cannot be mixed into ongoing playback.

## TestFlight handoff

Deploy and verify the server on the intended test environment first. Run the core flows on iPhone and the adaptive layout checks on iPad and Duo. Prepare an Archive of the Release configuration using the owner's Apple Developer team and allocated bundle identifier. Set these in the ignored `ios/Signing.local.xcconfig` or in Xcode:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = your.registered.bundle.identifier
```

The project's default bundle identifier is for unsigned development. Choose the App Store Connect record and a fresh build number before uploading. Sign and validate the archive, then upload through Xcode Organizer at the agreed distribution step. See [upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) and [TestFlight](https://developer.apple.com/testflight/).

For automatic Universal Links on a known test or deployment domain, sign with the matching `applinks:` entry in the target's Associated Domains capability and configure the server's `APPLE_APP_ID` as described in [operations](../docs/operations.md). To enable the native passkey picker for a host, add the matching `webcredentials:` entry and list the same hostname in the `WAVECASE_WEB_CREDENTIAL_DOMAINS` build setting. Separate multiple hostnames with commas or spaces. Other installations use system web sign-in and the explicit Open in Wavecase link on music pages. Confirm both paths on the signed build.
