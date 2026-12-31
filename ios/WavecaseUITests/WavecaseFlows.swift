import Foundation
import UIKit
import XCTest

final class WavecaseFlows: XCTestCase {
    private struct Fixture: Decodable {
        let origin: URL
        let bearer: String
        let demo: String
        let idle: String
        let share: String
        let unavailable: String
        let release: String
        let expectMeasuredDownload: Bool?
        let expectPlaybackOutage: Bool?

        static func load() throws -> Self {
            guard let raw = ProcessInfo.processInfo.environment["WAVECASE_FIXTURE"] else {
                throw XCTSkip("Run the server flows with the isolated Wavecase simulator fixture.")
            }
            return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
        }

        func link(_ path: String) throws -> URL {
            var components = URLComponents()
            components.scheme = "wavecase"
            components.host = "open"
            let serverURL = try XCTUnwrap(URL(string: path, relativeTo: origin)).absoluteURL
            components.queryItems = [URLQueryItem(name: "url", value: serverURL.absoluteString)]
            return try XCTUnwrap(components.url)
        }
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    func testAppShowsConnectionScreen() {
        let app = launch()
        XCTAssertTrue(app.textFields["server-address"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Connect"].isEnabled)
        snapshot("Connect to Wavecase", in: app)
    }

    @MainActor
    func testCanOpenAPastedLinkWithoutSigningIn() throws {
        let fixture = try Fixture.load()
        let app = launch()
        let paste = app.buttons["Open a Shared Link"]
        try require(paste)
        paste.tap()
        let field = app.textFields["shared-link-address"]
        try require(field)
        let open = app.navigationBars["Open a Shared Link"].buttons["Open"]
        XCTAssertFalse(open.isEnabled)
        field.tap()
        field.typeText(fixture.origin.appending(path: "/s/\(fixture.share)").absoluteString)
        open.tap()
        try require(app.staticTexts["demo-title"])
        XCTAssertFalse(app.tabBars["Tab Bar"].exists)
    }

    @MainActor
    func testSystemPasteButtonFillsLinkWithoutOpeningIt() throws {
        let fixture = try Fixture.load()
        let link = fixture.origin.appending(path: "/s/\(fixture.share)")
        UIPasteboard.general.setItems([["public.url": link]], options: [.localOnly: true])
        let app = launch()
        let entry = app.buttons["Open a Shared Link"]
        try require(entry)
        entry.tap()

        let paste = app.descendants(matching: .any)["shared-link-paste"].firstMatch
        try require(paste)
        XCTAssertTrue(paste.isEnabled)
        paste.tap()

        let field = app.textFields["shared-link-address"]
        XCTAssertEqual(field.value as? String, link.absoluteString)
        XCTAssertFalse(app.staticTexts["demo-title"].exists)
        let open = app.navigationBars["Open a Shared Link"].buttons["Open"]
        XCTAssertTrue(open.isEnabled)
        open.tap()
        try require(app.staticTexts["demo-title"])
    }

    @MainActor
    func testFindsRealServerAndOffersPasskey() throws {
        let fixture = try Fixture.load()
        let app = launch()
        let field = app.textFields["server-address"]
        try require(field)
        field.tap()
        field.typeText(fixture.origin.absoluteString)
        let connect = app.buttons["Connect"]
        try require(connect)
        if connect.isHittable { connect.tap() } else { field.typeText("\n") }
        try require(app.buttons["Sign In With a Passkey"])
        let installation = app.descendants(matching: .any)["installation-origin"].firstMatch
        try require(installation)
        XCTAssertTrue([installation.label, installation.value as? String ?? ""].contains(where: { $0.contains("localhost") }))
        XCTAssertTrue(app.buttons["Change Server"].exists)
    }

    @MainActor
    func testDisabledLinkShowsNoProtectedTitle() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.unavailable)"))
        try require(app.staticTexts["Music unavailable"])
        XCTAssertFalse(app.staticTexts["Test Transmission"].exists)
    }

    @MainActor
    func testListenerCanPlayAndAddFeedbackFromTheFirstScreen() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let title = app.staticTexts["demo-title"]
        try require(title)
        XCTAssertTrue(app.navigationBars["Wavecase"].exists)
        XCTAssertFalse(app.textFields["server-address"].exists)
        XCTAssertFalse(app.buttons["Connect"].exists)
        XCTAssertFalse(app.tabBars["Tab Bar"].exists)
        let version = app.descendants(matching: .any)["demo-version"].firstMatch
        let player = app.descendants(matching: .any)["demo-player"].firstMatch
        let play = app.buttons["Play"].firstMatch
        let feedback = app.buttons["demo-feedback-action"].firstMatch
        try require(version)
        try require(player)
        try require(play)
        try require(feedback)
        XCTAssertTrue(play.isHittable)
        XCTAssertTrue(feedback.isHittable, "Add Feedback should be reachable before scrolling.")
        XCTAssertLessThan(title.frame.midY, version.frame.midY)
        XCTAssertLessThan(version.frame.midY, play.frame.midY)
        XCTAssertLessThan(play.frame.midY, feedback.frame.midY)
        XCTAssertEqual(app.sliders.matching(identifier: "playback.position").count, 1)
        XCTAssertFalse(app.buttons["Back 15 seconds"].exists)
        XCTAssertFalse(app.buttons["Forward 15 seconds"].exists)
        snapshot("Listener demo", in: app)
        feedback.tap()
        try require(app.navigationBars["Add Feedback"])
        try require(app.staticTexts["Signal Garden · First Mix"].firstMatch)
        snapshot("Feedback composer", in: app)
        app.navigationBars["Add Feedback"].buttons["Cancel"].tap()
        let close = app.navigationBars["Wavecase"].buttons["Close"]
        try require(close)
        close.tap()
        try require(app.textFields["server-address"])
    }

    @MainActor
    func testNativePlaybackTimelineSeeksInDemoAndNowPlaying() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let play = app.buttons["Play"].firstMatch
        try require(play)
        play.tap()

        let timeline = app.sliders["playback.position"].firstMatch
        try require(timeline)
        try advances(timeline)
        let pause = app.buttons["Pause"].firstMatch
        try require(pause)
        pause.tap()

        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))
        let middle = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 0.2)
        try requirePlaybackPosition(timeline, in: 95...145)
        XCTAssertTrue(play.exists)
        snapshot("Demo playback timeline", in: app)

        let miniPlayer = app.buttons["now-playing-item"].firstMatch
        try require(miniPlayer)
        miniPlayer.tap()
        try require(app.navigationBars["Now Playing"])
        let nowPlayingTimeline = app.sliders["playback.position"].firstMatch
        try require(nowPlayingTimeline)
        try require(app.descendants(matching: .any)["playback.output"].firstMatch)
        let destination = nowPlayingTimeline.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        nowPlayingTimeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.2)
        try requirePlaybackPosition(nowPlayingTimeline, in: 155...205)
        snapshot("Now Playing timeline", in: app)
    }

    @MainActor
    func testPlaybackRecoversFromRangeOutage() throws {
        let fixture = try Fixture.load()
        guard fixture.expectPlaybackOutage == true else {
            throw XCTSkip("Run with the temporary range outage described in ios/README.md.")
        }
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let play = app.buttons["Play"].firstMatch
        try require(play)
        play.tap()
        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)

        let buffering = app.descendants(matching: .any)["Buffering…"].firstMatch
        try require(buffering, timeout: 22)
        let miniPlayer = app.buttons["now-playing-item"].firstMatch
        XCTAssertTrue((miniPlayer.value as? String)?.contains("Buffering…") == true)
        let stopped = try XCTUnwrap(playbackElapsed(slider))
        // The proxy holds back all ranges past the first 12–18 seconds.
        // The clock must stop with the audio and recover without a manual Play.
        XCTAssertTrue((9...18).contains(stopped))
        XCTAssertTrue(buffering.waitForNonExistence(timeout: 22))
        try requirePlaybackPosition(slider, in: stopped...(stopped + 3), timeout: 2)
        try requirePlaybackPosition(slider, in: (stopped + 8)...(stopped + 12), timeout: 12)
        XCTAssertFalse(buffering.exists)
        XCTAssertFalse((miniPlayer.value as? String)?.contains("Buffering…") == true)
    }

    @MainActor
    func testNowPlayingSeeksAcrossRepeatedDemoLoops() throws {
        let fixture = try Fixture.load()
        let app = launch(inspectNowPlaying: true)
        app.open(try fixture.link("/s/\(fixture.share)"))
        let play = app.buttons["Play"].firstMatch
        try require(play)
        // Set repeat before the mini player adds another copy of the control.
        let repeatTrack = app.descendants(matching: .any)["Repeat track"].firstMatch
        try reveal(repeatTrack, in: app)
        let enableRepeat = repeatTrack.value as? String == "Off"
        if enableRepeat { repeatTrack.tap() }
        XCTAssertEqual(repeatTrack.value as? String, "On")
        play.tap()
        let miniPlayer = app.buttons["now-playing-item"].firstMatch
        try require(miniPlayer)
        miniPlayer.tap()
        try require(app.navigationBars["Now Playing"])
        defer {
            if enableRepeat {
                app.navigationBars["Now Playing"].buttons["Done"].tap()
                repeatTrack.tap()
            }
        }

        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)
        // The fixture runs for four minutes. Seek again while the new
        // iteration still has its opening seconds buffered.
        for _ in 0..<2 {
            let fraction = CGFloat(try XCTUnwrap(playbackElapsed(slider))) / 240
            let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.955, dy: 0.5))
            slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            // A drag is relative to the moving thumb. Allow the actual
            // remaining audio to play, then require progress past zero.
            try requirePlaybackPosition(slider, in: 220...239, nowPlaying: 215...240, timeout: 4)
            let remaining = 240 - (try XCTUnwrap(playbackElapsed(slider)))
            // A repeated zero with unchanged metadata and rate is insufficient.
            // Check the fresh time published to iOS, not just the app's slider.
            try requirePlaybackPosition(slider, in: 1...8, nowPlaying: 1...8, timeout: TimeInterval(remaining + 4))
        }
        // A loop can start normally and stall when its initial buffer drains.
        // Let it continue without a seek, pause or manual restart.
        try requirePlaybackPosition(slider, in: 95...102, timeout: 98)
        try advances(slider)
    }

    @MainActor
    func testHomeQuickActionsAndAccountNavigation() throws {
        let app = launch(owner: try Fixture.load())
        let newDemo = app.buttons["New Demo"]
        try require(newDemo)
        for tab in ["Home", "Demos", "Releases", "Artists"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists)
        }
        XCTAssertTrue(app.descendants(matching: .any)["home-activity-period"].firstMatch.isHittable)
        XCTAssertTrue(newDemo.isHittable)
        XCTAssertTrue(app.buttons["New Release"].isHittable)
        XCTAssertTrue(app.buttons["New Artist"].isHittable)
        snapshot("Home", in: app)
        newDemo.tap()
        try require(app.navigationBars["New Demo"])
        snapshot("New Demo", in: app)
        app.navigationBars["New Demo"].buttons["Cancel"].tap()
        app.buttons["Your account"].tap()
        let account = app.navigationBars["Your Account"]
        try require(account)
        let settings = app.buttons.containing(.staticText, identifier: "Installation Settings").firstMatch
        try require(settings)
        snapshot("Account", in: app)
        settings.tap()
        try require(app.navigationBars["Installation Settings"])
        snapshot("Installation settings", in: app)
    }

    @MainActor
    func testActivityPeriodAndCoverageCanBeChanged() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        try selectActivityWeek("home-activity-period", in: app)
        snapshot("Home period control", in: app)

        let feedback = app.staticTexts["Public feedback fixture"].firstMatch
        try reveal(feedback, in: app)
        feedback.tap()
        let activity = app.descendants(matching: .any)["demo-listening-activity"].firstMatch
        try reveal(activity, in: app)
        activity.tap()
        try selectActivityWeek("demo-activity-period", in: app)

        let slider = app.sliders["demo-coverage-slider"].firstMatch
        try reveal(slider, in: app)
        snapshot("Listening coverage before selection", in: app)
        let initialValue = try XCTUnwrap(slider.value as? String)
        let chart = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -34))
        chart.tap()
        let tappedInterval = try XCTUnwrap(slider.value as? String)
        XCTAssertNotEqual(tappedInterval, initialValue)

        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertNotEqual(slider.value as? String, tappedInterval)
        snapshot("Listening coverage selection", in: app)
    }

    @MainActor
    func testZoomedWaveformExposesVisibleTimeRange() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let waveform = app.descendants(matching: .any)["Waveform"].firstMatch
        try require(waveform)
        waveform.pinch(withScale: 2, velocity: 2)
        let scroll = app.sliders["Waveform scroll position"].firstMatch
        try require(scroll)
        let range = try XCTUnwrap(scroll.value as? String)
        XCTAssertEqual(range.components(separatedBy: " to ").count, 2)
        XCTAssertNotEqual(range, "0:00 to 4:00")
    }

    @MainActor
    func testDemoCoverHasAShortSaveAction() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        let demos = app.tabBars.buttons["Demos"]
        try require(demos)
        demos.tap()
        let demo = app.buttons["demo-open-\(fixture.demo)"]
        try require(demo)
        demo.tap()
        let cover = app.buttons["Add Demo Cover"]
        try require(cover)
        cover.tap()
        let editor = app.navigationBars["Demo Cover"]
        try require(editor)
        let save = editor.buttons["Save"]
        XCTAssertTrue(save.exists)
        XCTAssertGreaterThan(save.frame.width, 32)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(editor.buttons["Save Cover"].exists)
        snapshot("Demo cover", in: app)
    }

    @MainActor
    func testCoOwnerInvitationHasAVisibleCreateAction() throws {
        let app = launch(owner: try Fixture.load())
        let artists = app.tabBars.buttons["Artists"]
        try require(artists)
        artists.tap()
        let artist = app.buttons.containing(.staticText, identifier: "Signal Garden").firstMatch
        try require(artist)
        artist.tap()
        let invite = app.buttons["Invite Co-owner"]
        try reveal(invite, in: app)
        invite.tap()
        let create = app.navigationBars["Invite Co-owner"].buttons["Create"]
        try require(create)
        XCTAssertTrue(create.isHittable)
        XCTAssertTrue(create.isEnabled)
        snapshot("Co-owner invitation", in: app)
    }

    @MainActor
    func testPublicArtistReleaseAndCreditsKeepListenerNavigation() throws {
        let fixture = try Fixture.load()
        let app = launch()
        let artistPath = "/" + fixture.release.split(separator: "/").dropLast().joined(separator: "/")
        app.open(try fixture.link(artistPath))
        try require(app.staticTexts["Signal Garden"].firstMatch)
        let release = app.buttons.containing(.staticText, identifier: "Signals in Sequence").firstMatch
        try require(release)
        snapshot("Public artist", in: app)
        release.tap()
        let play = app.buttons["Play"].firstMatch
        try require(play)
        XCTAssertTrue(play.isHittable)
        XCTAssertFalse(app.buttons["Edit Release"].exists)
        snapshot("Public release hierarchy", in: app)
        let credits = app.buttons.containing(.staticText, identifier: "Metadata and Credits").firstMatch
        try reveal(credits, in: app)
        credits.tap()
        try require(app.navigationBars["Metadata and Credits"])
        snapshot("Release credits", in: app)
    }

    @MainActor
    func testPinnedLinkPlaysAndPostsFeedbackWithoutSigningIn() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let version = app.staticTexts["Version, First Mix"].firstMatch
        try require(version)
        XCTAssertFalse(app.staticTexts["Version, Second Mix"].exists)
        XCTAssertFalse(app.staticTexts["QA private share label"].exists)
        XCTAssertFalse(app.staticTexts["Private feedback fixture"].exists)

        let play = app.buttons["Play"].firstMatch
        try require(play)
        play.tap()
        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)

        let compose = app.buttons["Add Feedback"].firstMatch
        try reveal(compose, in: app)
        compose.tap()
        let name = app.textFields["Your name"]
        try require(name)
        name.tap()
        if let value = name.value as? String, value != "Your name", !value.isEmpty {
            name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        name.typeText("QA Listener")
        let message = app.descendants(matching: .any)["feedback-body"].firstMatch
        try reveal(message, in: app)
        message.tap()
        let comment = "Simulator feedback " + UUID().uuidString.prefix(6)
        message.typeText(String(comment))
        app.buttons["Post"].tap()
        try reveal(app.staticTexts[String(comment)].firstMatch, in: app)
    }

    @MainActor
    func testListenerDownloadRequiresEmailAndPreparesAZip() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let openDownload = app.buttons["Download Version"].firstMatch
        try reveal(openDownload, in: app)
        openDownload.tap()
        let download = app.navigationBars["Download Version"].buttons["Download"]
        try require(download)
        XCTAssertFalse(download.isEnabled)

        let email = app.textFields["Email"]
        try reveal(email, in: app)
        email.tap()
        email.typeText("listener@example.invalid")
        XCTAssertTrue(download.isEnabled)
        download.tap()
        if fixture.expectMeasuredDownload == true {
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            let bytes = app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS[c] %@ AND (label CONTAINS[c] %@ OR label CONTAINS[c] %@)", " of ", "MB", "KB"
            )).firstMatch
            try require(bytes, timeout: 15)
            snapshot("Measured ZIP download", in: app)
        }
        let zip = app.buttons["Save or Share ZIP"].firstMatch
        try require(zip, timeout: 45)
        XCTAssertTrue(zip.isEnabled)
    }

    @MainActor
    func testFavoritesKeepMostRecentUploadFirstInBothDirections() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        let demos = app.tabBars.buttons["Demos"]
        try require(demos)
        demos.tap()
        let recent = app.buttons["demo-open-\(fixture.demo)"]
        let earlier = app.staticTexts["Earlier Upload"].firstMatch
        let draft = app.buttons["demo-open-\(fixture.idle)"]
        try require(recent)
        try require(earlier)
        try require(draft)

        let sort = app.buttons["Sort"].firstMatch
        // The selected field persists across app launches.
        sort.tap()
        app.buttons["Updated"].firstMatch.tap()
        sort.tap()
        app.buttons["Created"].firstMatch.tap()
        XCTAssertLessThan(earlier.frame.midY, recent.frame.midY)

        // The artist's Work in Progress section shares the library order.
        app.tabBars.buttons["Artists"].tap()
        let artist = app.buttons.containing(.staticText, identifier: "Signal Garden").firstMatch
        try require(artist)
        artist.tap()
        let title = app.staticTexts["Test Transmission"].firstMatch
        try reveal(title, in: app)
        try require(earlier)
        XCTAssertLessThan(earlier.frame.midY, title.frame.midY)
        sort.tap()
        app.buttons["Favorite"].firstMatch.tap()
        XCTAssertLessThan(title.frame.midY, earlier.frame.midY)

        demos.tap()
        try require(recent)
        XCTAssertLessThan(recent.frame.midY, earlier.frame.midY)
        XCTAssertLessThan(earlier.frame.midY, draft.frame.midY)
        sort.tap()
        app.buttons["Favorite"].firstMatch.tap()
        XCTAssertLessThan(draft.frame.midY, recent.frame.midY)
        XCTAssertLessThan(recent.frame.midY, earlier.frame.midY)
        sort.tap()
        app.buttons["Updated"].firstMatch.tap()
    }

    @MainActor
    func testOwnerNavigatesAndSwitchesPlayingVersion() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        try require(app.tabBars.buttons["Demos"])
        app.tabBars.buttons["Demos"].tap()
        try require(app.staticTexts["Test Transmission"].firstMatch)
        snapshot("Demo library", in: app)
        let play = app.buttons["Play Test Transmission"]
        try require(play)
        play.tap()
        try require(app.buttons["Pause Test Transmission"])
        app.buttons["demo-open-\(fixture.idle)"].tap()
        try require(app.staticTexts["Upload a version to start listening."].firstMatch)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)
        let miniPlayer = app.buttons["now-playing-item"].firstMatch
        try require(miniPlayer)
        miniPlayer.tap()
        try require(app.buttons["Back 15 seconds"])
        try require(app.buttons["Forward 15 seconds"])
        let openDemo = app.buttons["Open Demo"]
        let compare = app.buttons["Compare Versions"].firstMatch
        try reveal(compare, in: app)
        compare.tap()
        try reveal(app.buttons.containing(.staticText, identifier: "First Mix").firstMatch, in: app)
        snapshot("Now Playing compare", in: app)
        try reveal(openDemo, in: app)
        openDemo.tap()
        try require(app.staticTexts["demo-title"])
        XCTAssertFalse(app.buttons["Back 15 seconds"].exists)
        XCTAssertFalse(app.buttons["Forward 15 seconds"].exists)
        snapshot("Owner demo", in: app)

        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)
        let version = app.descendants(matching: .any)["demo-version"].firstMatch
        try require(version)
        version.tap()
        try require(app.buttons["First Mix"].firstMatch)
        app.buttons["First Mix"].firstMatch.tap()
        XCTAssertEqual(version.value as? String, "First Mix")
        try advances(slider)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)

        version.tap()
        let missing = app.buttons["Missing Mix"].firstMatch
        try require(missing)
        missing.tap()
        try require(app.staticTexts["Audio unavailable"].firstMatch)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)
        miniPlayer.tap()
        try reveal(openDemo, in: app)
        openDemo.tap()
        try require(slider)
        XCTAssertEqual(version.value as? String, "First Mix")
        try advances(slider)
    }

    @MainActor
    func testOwnerFeedbackFiltersKeepIndependentSelections() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        let demos = app.tabBars.buttons["Demos"]
        try require(demos)
        demos.tap()
        let demo = app.buttons["demo-open-\(fixture.demo)"]
        try require(demo)
        demo.tap()
        try require(app.staticTexts["demo-title"])

        let version = try feedbackFilter("demo-version-filter", in: app)
        let discussion = try feedbackFilter("demo-discussion-filter", in: app)
        assertSelection("This Version", in: version)
        assertSelection("All Conversations", in: discussion)

        try feedbackFilter("demo-version-filter", in: app).tap()
        let allVersions = app.buttons["All Versions"].firstMatch
        try require(allVersions)
        allVersions.tap()
        assertSelection("All Versions", in: try feedbackFilter("demo-version-filter", in: app))

        let updatedDiscussion = try feedbackFilter("demo-discussion-filter", in: app)
        assertSelection("All Conversations", in: updatedDiscussion)
        updatedDiscussion.tap()
        let internalOnly = app.buttons["Internal"].firstMatch
        try require(internalOnly)
        internalOnly.tap()
        assertSelection("All Versions", in: try feedbackFilter("demo-version-filter", in: app))
        assertSelection("Internal", in: try feedbackFilter("demo-discussion-filter", in: app))
        snapshot("Owner feedback filters", in: app)
    }

    @MainActor
    func testPlayingLinkSurvivesRotation() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let play = app.buttons["Play"].firstMatch
        try require(play)
        play.tap()
        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)

        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .landscapeLeft
        let miniPlayer = app.buttons["now-playing-item"].firstMatch
        try require(miniPlayer)
        XCTAssertTrue(miniPlayer.label.contains("First Mix"))
        try advances(slider)
    }

    @MainActor
    func testRepeatButtonIndicatesState() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let repeatTrack = app.descendants(matching: .any)["Repeat track"].firstMatch
        try reveal(repeatTrack, in: app)
        let initialRepeat = try XCTUnwrap(repeatTrack.value as? String)
        repeatTrack.tap()
        XCTAssertEqual(repeatTrack.value as? String, initialRepeat == "Off" ? "On" : "Off")
        repeatTrack.tap()
        XCTAssertEqual(repeatTrack.value as? String, initialRepeat)
    }

    @MainActor
    func testPlayingLinkKeepsAudioActiveInBackground() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link("/s/\(fixture.share)"))
        let play = app.buttons["Play"].firstMatch
        try require(play)
        play.tap()
        let slider = app.sliders["playback.position"].firstMatch
        try require(slider)
        try advances(slider)
        let before = try XCTUnwrap(playbackElapsed(slider))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        let foregroundAgain = expectation(description: "Audio runs for three seconds in the background")
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { foregroundAgain.fulfill() }
        wait(for: [foregroundAgain], timeout: 5)
        app.activate()

        try require(slider)
        let after = try XCTUnwrap(playbackElapsed(slider))
        XCTAssertGreaterThanOrEqual(after - before, 3)
    }

    @MainActor
    func testCancellingDeleteKeepsTheDemoEditorDraft() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        let demos = app.tabBars.buttons["Demos"]
        try require(demos)
        demos.tap()
        let demo = app.buttons["demo-open-\(fixture.idle)"]
        try require(demo)
        demo.tap()
        let options = app.buttons["Demo options"]
        try require(options)
        options.tap()
        app.buttons["Edit Demo"].tap()
        let title = app.textFields["Title"]
        try require(title)
        title.tap()
        title.typeText(" Revised")
        let delete = app.buttons["Delete Demo"].firstMatch
        try reveal(delete, in: app)
        delete.tap()
        let alert = app.alerts.firstMatch
        try require(alert)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(title.value as? String, "Empty Draft Revised")
        app.buttons["Cancel"].tap()
        app.buttons["Discard Changes"].tap()
        try require(app.staticTexts["demo-title"])
        XCTAssertEqual(app.staticTexts["demo-title"].label, "Empty Draft")
    }

    @MainActor
    func testPublicReleasePlaysNextTrack() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link(fixture.release))
        let first = app.buttons["Play Opening Signal"].firstMatch
        try reveal(first, in: app)
        snapshot("Public release", in: app)
        first.tap()
        try require(app.buttons["Pause Opening Signal"].firstMatch)
        // Repeat persists across demos and releases. Exercise switching it
        // off during playback before expecting the queue to advance.
        let repeatTrack = app.descendants(matching: .any)["Repeat track"].firstMatch
        try require(repeatTrack)
        let wasRepeating = repeatTrack.value as? String == "On"
        if wasRepeating { repeatTrack.tap() }
        defer { if wasRepeating { repeatTrack.tap() } }
        XCTAssertEqual(repeatTrack.value as? String, "Off")
        try require(app.buttons["Pause Closing Signal"].firstMatch, timeout: 22)
        XCTAssertFalse(app.buttons["Play Credits Only"].exists)
    }

    @MainActor
    func testPublicReleaseDownloadOpensSaveOrShare() throws {
        let fixture = try Fixture.load()
        let app = launch()
        app.open(try fixture.link(fixture.release))
        let openDownload = app.buttons["Download"].firstMatch
        try reveal(openDownload, in: app)
        openDownload.tap()

        let download = app.navigationBars["Download Release"].buttons["Download"]
        try require(download)
        XCTAssertFalse(download.isEnabled)
        let email = app.textFields["Email"]
        try reveal(email, in: app)
        email.tap()
        email.typeText("listener@example.invalid")
        XCTAssertTrue(download.isEnabled)
        download.tap()
        let zip = app.buttons["Save or Share ZIP"].firstMatch
        try require(zip, timeout: 45)
        XCTAssertTrue(zip.isEnabled)
    }

    @MainActor
    func testOwnerCreatesReleaseDraft() throws {
        let fixture = try Fixture.load()
        let app = launch(owner: fixture)
        let releases = app.tabBars.buttons["Releases"]
        try require(releases)
        releases.tap()
        let add = app.buttons["Add Release"].firstMatch
        try require(add)
        add.tap()
        let title = app.textFields["Title"]
        try require(title)
        title.tap()
        let releaseTitle = "Simulator Release " + UUID().uuidString.prefix(6)
        title.typeText(String(releaseTitle))
        app.buttons["Create Draft"].tap()
        try require(app.navigationBars["Release"])
        try require(app.staticTexts[String(releaseTitle)].firstMatch)
        try require(app.staticTexts["Private draft"])
        snapshot("Release editor", in: app)
        let publish = app.buttons["Publish Release"].firstMatch
        try reveal(publish, in: app)
        XCTAssertFalse(publish.isEnabled)
    }

    @MainActor
    private func launch(owner: Fixture? = nil, inspectNowPlaying: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["WAVECASE_QA_RUN"] = "1"
        if inspectNowPlaying { app.launchEnvironment["WAVECASE_QA_NOW_PLAYING"] = "1" }
        if let owner {
            app.launchEnvironment["WAVECASE_QA_ORIGIN"] = owner.origin.absoluteString
            app.launchEnvironment["WAVECASE_QA_BEARER"] = owner.bearer
        }
        app.launch()
        return app
    }

    @MainActor
    private func require(_ element: XCUIElement, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        if !element.waitForExistence(timeout: timeout) {
            add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
            XCTFail("Missing element \(element)", file: file, line: line)
        }
    }

    @MainActor
    private func selectActivityWeek(_ identifier: String, in app: XCUIApplication) throws {
        let period = app.descendants(matching: .any)[identifier].firstMatch
        try require(period)
        let segment = period.buttons["7 Days"]
        if segment.exists {
            segment.tap()
            XCTAssertTrue(segment.isSelected)
        } else {
            period.tap()
            let week = app.buttons["7 Days"].firstMatch
            try require(week)
            week.tap()
            XCTAssertTrue([period.label, period.value as? String].compactMap { $0 }.contains { $0.contains("7 Days") })
        }
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        for _ in 0..<8 {
            if element.isHittable { return }
            app.swipeUp()
        }
        if !element.isHittable {
            add(XCTAttachment(screenshot: XCUIScreen.main.screenshot()))
            XCTFail("Element is not visible \(element)", file: file, line: line)
        }
    }

    @MainActor
    private func advances(_ slider: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        let initialValue = slider.value as? String
        let moved = NSPredicate { object, _ in
            guard let slider = object as? XCUIElement, let value = slider.value as? String else { return false }
            return value != initialValue && !value.hasPrefix("0:00")
        }
        let expectation = XCTNSPredicateExpectation(predicate: moved, object: slider)
        let result = XCTWaiter.wait(for: [expectation], timeout: 10)
        if result != .completed { add(XCTAttachment(screenshot: XCUIScreen.main.screenshot())) }
        XCTAssertEqual(result, .completed, "Playback time did not advance from \(initialValue ?? "?").", file: file, line: line)
    }

    @MainActor
    private func playbackElapsed(_ slider: XCUIElement) -> Int? {
        let clock = (slider.value as? String)?.split(separator: " ").first?.split(separator: ":")
        guard let clock, clock.count == 2, let minutes = Int(clock[0]), let seconds = Int(clock[1]) else { return nil }
        return minutes * 60 + seconds
    }

    @MainActor
    private func requirePlaybackPosition(_ slider: XCUIElement, in range: ClosedRange<Int>,
                                         nowPlaying: ClosedRange<Double>? = nil, timeout: TimeInterval = 10,
                                         file: StaticString = #filePath, line: UInt = #line) throws {
        let sought = NSPredicate { [self] object, _ in
            guard let slider = object as? XCUIElement, let elapsed = playbackElapsed(slider),
                  range.contains(elapsed) else { return false }
            guard let nowPlaying else { return true }
            // During an asynchronous seek the slider can preview the target
            // before the app has published the new position and playback rate.
            guard let value = slider.value as? String,
                  let timing = value.components(separatedBy: ", Now Playing: ").last else { return false }
            let fields = timing.components(separatedBy: " at ")
            guard fields.count == 2, let time = Double(fields[0]) else { return false }
            return nowPlaying.contains(time) && Double(fields[1]) == 1
        }
        let expectation = XCTNSPredicateExpectation(predicate: sought, object: slider)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        if result != .completed { add(XCTAttachment(screenshot: XCUIScreen.main.screenshot())) }
        XCTAssertEqual(result, .completed, "Expected a seek into \(range). Position: \(slider.value ?? "unknown").", file: file, line: line)
    }

    @MainActor
    private func feedbackFilter(_ identifier: String, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) throws -> XCUIElement {
        let matches = app.buttons.matching(identifier: identifier)
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.45))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.72))
        let navigationBottom = app.navigationBars.firstMatch.frame.maxY
        for _ in 0..<8 {
            let candidates = matches.allElementsBoundByIndex
            if let visible = candidates.first(where: \.isHittable) { return visible }
            let frames = candidates.map(\.frame).filter { !$0.isEmpty }
            let aboveNavigation = !frames.isEmpty && frames.allSatisfy { $0.midY < navigationBottom }
            let start = aboveNavigation ? upper : lower
            let end = aboveNavigation ? lower : upper
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        add(XCTAttachment(screenshot: app.screenshot()))
        return try XCTUnwrap(matches.allElementsBoundByIndex.first(where: \.isHittable),
                             "No visible feedback filter with identifier \(identifier).", file: file, line: line)
    }

    @MainActor
    private func assertSelection(_ selection: String, in picker: XCUIElement,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let descriptions = [picker.label, picker.value as? String ?? ""]
        XCTAssertTrue(descriptions.contains { $0.localizedCaseInsensitiveContains(selection) },
                      "Expected \(selection) in picker. Found \(descriptions).", file: file, line: line)
    }

    @MainActor
    private func snapshot(_ title: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = title
        image.lifetime = .keepAlways
        add(image)
    }
}
