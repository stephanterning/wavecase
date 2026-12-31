# Wavecase for iPhone and iPad

Open `Wavecase.xcodeproj` and select the shared Wavecase scheme. The target runs on iOS and iPadOS 26 or later and supports compact and regular layouts. The app uses the server address entered on the device. Run an updated, disposable Wavecase installation for development and test data.

## Simulator and device builds

Use Xcode 26.1 or later to build the app. Reuse a single iPhone 17 Pro simulator and its installed iOS runtime for simulator verification. Build without signing:

```sh
xcodebuild -project ios/Wavecase.xcodeproj -scheme Wavecase \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Reuse the project's Derived Data directory across routine builds and tests. Keep signed TestFlight archives separately so their debug symbols remain available.

Select the iPhone 17 Pro simulator in Xcode and run the app to test interactions. Use an HTTPS test installation with valid trust for passkeys and protected audio. Device-specific playback behavior, including the lock screen, Bluetooth, audio interruptions and background transfers, requires a physical iPhone.

### Isolated QA builds

Use the [shared iOS QA helper](../docs/ios-qa.md) for builds, tests, and fixtures that need separate scratch space.

### Automated simulator flows

The shared scheme includes `WavecaseUITests`. The connection-screen check runs without a server. The remaining cases use generated data with the standard app, API, database and HTTPS transport. From the repository root, set `DATABASE_URL` to a new disposable PostgreSQL database named `wavecase_acceptance` and `DATA_DIR` to a disposable empty media directory. Use the same values for migration, the seed and the server. FFmpeg must be available on `PATH`.

```sh
npm run db:migrate
./node_modules/.bin/tsx tests/simulator/seed.ts /tmp/wavecase-fixture.json \
  ios/Wavecase/Assets.xcassets/AppIcon.appiconset/Wavecase.png
```

Build and run the server with `APP_URL` set to the HTTPS loopback URL served by your local TLS proxy. Trust its development CA in the iPhone 17 Pro simulator's keychain. Add the same URL to the generated fixture and pass the fixture to the XCTest runner:

```sh
export TEST_RUNNER_WAVECASE_FIXTURE="$(jq --arg origin 'https://localhost:39138' \
  '. + {origin: $origin}' /tmp/wavecase-fixture.json)"
xcodebuild -project ios/Wavecase.xcodeproj -scheme Wavecase \
  -destination 'id=IPHONE_17_PRO_UDID' -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- test
```

Use the fixture only on loopback. Its temporary bearer bootstraps the owner flows in Debug simulator builds, while listener tests use share links without a session. The fixture file contains that bearer. Delete it and dispose of the database and media after testing.

For repeat regression testing, also play a six-minute 24-bit/48 kHz stereo WAV from the beginning with Repeat enabled. Let it play through the first 100 seconds of the second pass without seeking. Skipping to the end can leave the opening audio cached and hide a refill stall. Check that the playhead keeps moving and that range requests resume before the available audio runs out. On a separate run, have the local proxy withhold one range response for 22 seconds while serving subsequent requests normally. The player should retry the same range before draining its buffer.

To check that preparing the next pass preserves the current tail, serve this WAV at 2,000,000 bytes/s. From 275 to 386 seconds after the first request, slow responses starting at or beyond byte 4,500,000 to 105,000 bytes/s. Check that the last seconds stay playable while iOS reads the beginning again. Watch for large repeated reads of the already buffered tail just before the transition.

To run `WavecaseFlows/testPlaybackRecoversFromRangeOutage` alone, set `"expectPlaybackOutage": true` in the fixture and use the standard four-minute mono demo. Configure the loopback proxy to return 503 for 23 seconds starting with the first audio range whose offset is at least 1 MiB and whose response exceeds 100,000 bytes. Keep serving HEAD, smaller metadata reads and earlier offsets normally. Then restore all ranges. The test checks that the playhead stops when the opening audio runs out and advances from there without pressing Play. Also try pressing Pause during the outage. After connectivity returns the player should stay paused until Play is pressed.

### Device acceptance before distribution

- On a signed build, sign in with a passkey on both an associated host and a separate installation. Check Universal Links from another app and the explicit Open in Wavecase action on the unassociated site. Open a shared demo without signing in.
- On a physical iPhone, follow Apple's [audio playback guidance](https://developer.apple.com/design/human-interface-guidelines/playing-audio). Open a demo while another app is playing music. The other app should continue until Wavecase starts playback. Check explicit playback in Silent mode, hardware volume, VoiceOver controls and large text. Backgrounding a paused player should release the audio session.
- Verify the Lock Screen, Control Center and AirPods with a demo and a public release. Check [Now Playing](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter) metadata, elapsed time, play/pause, seeking, queue destinations, repeat one and return to the in-app player. Stop playback or revoke access and confirm the system no longer shows the private track or handles commands for it.
- Loop a demo without artwork from the beginning with the screen locked. On each of two consecutive repeats, check that the Lock Screen and Control Center both count up from the start of the new pass. Compare with the app about 45 seconds into each pass, before pausing or seeking. The simulator checks the timing data sent to iOS. The system display requires a physical device.
- Test [interruptions](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions) on iOS 26 and 27. After a temporary call, resume only if playback was requested and iOS recommends it. A user pause during the interruption must win. After a [media services reset](https://developer.apple.com/documentation/avfaudio/avaudiosession/mediaserviceswereresetnotification), require an explicit Play.
- Test [route changes](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes) while preparing the first track, playing and buffering. Disconnecting headphones must prevent playback on the speaker. Reconnecting alone must not restart playback. Use the [AirPlay picker](https://developer.apple.com/documentation/avfoundation/supporting-airplay-in-your-app) in Now Playing to change output and return to the phone.
- Let a protected track run locked for at least six minutes. Interrupt it, change audio routes, and disconnect and restore the network. Record any audible gaps, recovery time and memory use. Compare a repeat boundary and a position-preserving version switch against a continuous reference track. Repeat the switch with an unavailable destination while the source plays.
- On a physical iPad or iPhone Duo, when available, resize the window or switch displays with playback running and a draft editor open. Check that the selected demo/version, position and draft survive, and that controls remain reachable at large text sizes.

## Server compatibility

The app discovers Wavecase at `GET /api/native`. This endpoint identifies the product, supported native API versions, available capabilities and the configured upload limit. Native v1 operations live under `/api/native/v1`. Existing web operations keep their current routes and cookie session. Deploy the server first and maintain current clients when extending v1.

On a signed build with a matching credential domain, the app can use the native passkey picker. Other installations, registration, recovery and adding a passkey use the system web authentication session on the chosen installation. That session verifies a passkey on its domain and returns a short-lived, single-use authorization code bound to the app's sign-in attempt. The app exchanges it for an installation-scoped credential stored in the device Keychain. Native requests send that credential in the Authorization header. App sign-out clears the local credential and asks the server to end the matching session. Music links can open without an account.

Keep versioned response fields compatible within v1. The native gateway reuses the same domain validations, upload processing and permissions as web actions. Private audio requests and previews use existing authorization rules. Range requests include the expected source revision so a replacement cannot be mixed into ongoing playback.

## TestFlight handoff

Deploy and verify the server on the intended test environment first. Run the core simulator flows on iPhone 17 Pro and record the results of the physical-device acceptance checks. The Release configuration defaults to Wavecase's Apple Developer team and registered bundle identifier. Override these for another distribution team in the ignored `ios/Signing.local.xcconfig`:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = your.registered.bundle.identifier
```

The Debug configuration uses the development bundle identifier. The **Wavecase TestFlight Stage** workflow in Xcode Cloud archives the shared Wavecase scheme for **TestFlight (Internal Testing Only)** and distributes to **Stage**. A Git tag beginning with `testflight-` starts the workflow. Push a matching tag for an explicitly requested TestFlight build and point it at the exact commit to distribute. Keep the Cloud build number above the builds previously uploaded for the same version.

For a manual distribution, choose the App Store Connect record and a fresh build number, sign and validate the Release archive, then upload through Xcode Organizer. See [upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) and [TestFlight](https://developer.apple.com/testflight/).

For automatic Universal Links on a known test or deployment domain, sign with the matching `applinks:` entry in the target's Associated Domains capability and configure the server's `APPLE_APP_ID` as described in [operations](../docs/operations.md). To enable the native passkey picker for a host, add the matching `webcredentials:` entry and list the same hostname in the `WAVECASE_WEB_CREDENTIAL_DOMAINS` build setting. Separate multiple hostnames with commas or spaces. Other installations use system web sign-in and the explicit Open in Wavecase link on music pages. Confirm both paths on the signed build.
