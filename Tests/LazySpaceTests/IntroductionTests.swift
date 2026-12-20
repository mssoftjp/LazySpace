import AppKit
import Copy
import Settings
import XCTest
@testable import LazySpaceApp

/// The introduction: what opens at launch, which slides it has, and how it pages and closes. Its window never shows on the
/// user's screen (`TestWindows`).
@MainActor
final class IntroductionTests: XCTestCase {
    private var testPreferences: TestPreferences!

    override func setUp() {
        _ = NSApplication.shared
        Copy.language = .english
        testPreferences = TestPreferences("IntroductionTests")
    }

    override func tearDown() {
        testPreferences.remove()
        Copy.language = .english
    }

    // MARK: What opens at launch

    private func opens(trusted: Bool = true, manual: Bool = true, auto: Bool = true, firstLaunchDone: Bool, seen: Bool,
                       ready: Bool = false) -> LaunchWindow {
        LaunchWindow.decide(trusted: trusted, manualAvailable: manual, autoAvailable: auto, firstLaunchDone: firstLaunchDone,
                            introductionSeen: seen, readyRequested: ready)
    }

    func testANewUserWhoCanStartSeesTheIntroductionInsteadOfTheWindowList() {
        XCTAssertEqual(opens(firstLaunchDone: false, seen: false), .introduction)
    }

    func testANewUserWhoCannotStartSeesTheWindowListAndTheIntroductionLater() {
        XCTAssertEqual(opens(auto: false, firstLaunchDone: false, seen: false), .windowList)
        // The window list ended the first launch; a later launch that can start shows the introduction.
        XCTAssertEqual(opens(auto: false, firstLaunchDone: true, seen: false), .none)
        XCTAssertEqual(opens(firstLaunchDone: true, seen: false), .introduction)
    }

    func testACurrentUserSeesTheIntroductionOnceAfterTheUpdate() {
        XCTAssertEqual(opens(firstLaunchDone: true, seen: false), .introduction)
        XCTAssertEqual(opens(firstLaunchDone: true, seen: true), .none)
        XCTAssertEqual(opens(auto: false, firstLaunchDone: true, seen: false), .none, "nothing new while it cannot start")
    }

    func testTheWindowListStillOpensWhenSetupIsNeededOrRequested() {
        XCTAssertEqual(opens(manual: false, auto: false, firstLaunchDone: true, seen: true), .windowList)
        XCTAssertEqual(opens(manual: false, auto: false, firstLaunchDone: false, seen: false), .windowList)
        XCTAssertEqual(opens(firstLaunchDone: true, seen: true, ready: true), .windowList)
        XCTAssertEqual(opens(firstLaunchDone: false, seen: false, ready: true), .windowList)
    }

    func testWithoutAccessOnlyARequestOpensTheWindowList() {
        XCTAssertEqual(opens(trusted: false, manual: false, auto: false, firstLaunchDone: false, seen: false), .none)
        XCTAssertEqual(opens(trusted: false, manual: false, auto: false, firstLaunchDone: false, seen: false, ready: true), .windowList)
    }

    // MARK: The slides

    func testTheSlidesFollowTheConfiguration() throws {
        let all = IntroductionSlides.make(config: Config())
        XCTAssertEqual(all.map(\.kind), [.arrange, .resize, .swap, .shortcuts, .menuBar, .checkWindows])
        let shortcuts = try XCTUnwrap(all.first { $0.kind == .shortcuts })
        XCTAssertEqual(shortcuts.modifiers, "⌥")
        XCTAssertTrue(shortcuts.heading.contains("⌥") && shortcuts.body.contains("⌥"), shortcuts.heading)
        XCTAssertTrue(try XCTUnwrap(all.last).heading.contains(L(.windowListMenuTitle)), "names the menu item as the menu does")
        for slide in all {
            XCTAssertFalse(slide.heading.isEmpty)
            XCTAssertFalse(slide.body.isEmpty)
        }

        XCTAssertFalse(IntroductionSlides.make(config: Config(), monitorsModifiers: false).contains { $0.kind == .shortcuts })

        var off = Config()
        off.showShortcutGuide = false
        XCTAssertEqual(IntroductionSlides.make(config: off).map(\.kind), [.arrange, .resize, .swap, .menuBar, .checkWindows])

        var control = Config()
        control.keys = [
            "focus-left": Config.Key(modifiers: ["ctrl"], key: "h"),
            "focus-right": Config.Key(modifiers: ["ctrl"], key: "l"),
            "zoom": Config.Key(modifiers: ["alt"], key: "z"),
        ]
        XCTAssertEqual(IntroductionSlides.make(config: control).first { $0.kind == .shortcuts }?.modifiers, "⌃", "the set most main shortcuts use")

        var bare = Config()
        bare.keys = ["zoom": Config.Key(modifiers: [], key: "f13")]
        XCTAssertFalse(IntroductionSlides.make(config: bare).contains { $0.kind == .shortcuts }, "no set to hold opens the list")
    }

    // MARK: The window

    private func introduction(_ slides: [IntroductionSlide]? = nil, reduceMotion: Bool = false,
                              onClose: @escaping () -> Void = {}) -> IntroductionWindowController {
        let controller = TestWindows.introduction(slides: slides ?? IntroductionSlides.make(config: Config()),
                                                  reduceMotion: reduceMotion, onClose: onClose)
        controller.showWindow(nil)
        return controller
    }

    func testItPagesForwardAndBackAndDoneCloses() {
        var closes = 0
        let controller = introduction(onClose: { closes += 1 })
        defer { controller.close() }
        XCTAssertEqual(controller.page, 0)
        XCTAssertFalse(controller.backButton.isEnabled)
        XCTAssertEqual(controller.nextButton.title, "Next")
        XCTAssertEqual(controller.nextButton.keyEquivalent, "\r")
        for _ in 0..<5 { controller.nextButton.performClick(nil) }
        XCTAssertEqual(controller.page, 5)
        XCTAssertEqual(controller.nextButton.title, "Done")
        XCTAssertTrue(controller.backButton.isEnabled)
        controller.backButton.performClick(nil)
        XCTAssertEqual(controller.page, 4)
        XCTAssertEqual(controller.nextButton.title, "Next")
        XCTAssertEqual(controller.headingText, IntroductionSlides.make(config: Config())[4].heading)
        controller.nextButton.performClick(nil)
        XCTAssertEqual(closes, 0)
        controller.nextButton.performClick(nil)
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(controller.window?.isVisible ?? true)
    }

    func testTheArrowKeysPageAndEscapeCloses() throws {
        var closes = 0
        let controller = introduction(onClose: { closes += 1 })
        defer { controller.close() }
        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                           windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        controller.contentView.keyDown(with: try key(124, right, modifiers: .option))
        XCTAssertEqual(controller.page, 0)
        controller.contentView.keyDown(with: try key(124, right))
        controller.contentView.keyDown(with: try key(124, right))
        XCTAssertEqual(controller.page, 2)
        controller.contentView.keyDown(with: try key(123, left))
        XCTAssertEqual(controller.page, 1)
        controller.contentView.keyDown(with: try key(123, left))
        controller.contentView.keyDown(with: try key(123, left))
        XCTAssertEqual(controller.page, 0, "no page before the first")
        controller.show(page: 5)
        controller.contentView.keyDown(with: try key(124, right))
        XCTAssertEqual(controller.page, 5)
        XCTAssertEqual(closes, 0, "→ on the last slide does not close; Done and Return do")
        controller.cancelOperation(nil)
        XCTAssertEqual(closes, 1)
    }

    /// Through the window, with Next focused as full keyboard access leaves it: ← and → still page, Esc closes.
    func testKeysReachTheWindowWithAButtonFocused() throws {
        var closes = 0
        let controller = introduction(onClose: { closes += 1 })
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.makeFirstResponder(controller.nextButton)
        func send(_ code: UInt16, _ characters: String) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        try send(124, String(UnicodeScalar(NSRightArrowFunctionKey)!))
        XCTAssertEqual(controller.page, 1)
        try send(123, String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        XCTAssertEqual(controller.page, 0)
        try send(53, "\u{1b}")
        XCTAssertEqual(closes, 1)
    }

    func testCommandWClosesAndEveryCloseCountsOnce() throws {
        var closes = 0
        let controller = introduction(onClose: { closes += 1 })
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .capsLock], timestamp: 0,
                                                   windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: "w",
                                                   charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        XCTAssertTrue(try XCTUnwrap(controller.window).performKeyEquivalent(with: event), "through the window, as a key equivalent")
        XCTAssertEqual(closes, 1)
        controller.close()
        controller.window?.performClose(nil)
        XCTAssertEqual(closes, 1)
    }

    func testThePictureAlternatesUnlessMotionIsReduced() {
        let moving = introduction()
        defer { moving.close() }
        XCTAssertEqual(moving.picture.step, 0)
        moving.advancePicture()
        XCTAssertEqual(moving.picture.step, 1)
        moving.advancePicture()
        XCTAssertEqual(moving.picture.step, 0)
        let still = introduction(reduceMotion: true)
        defer { still.close() }
        XCTAssertEqual(still.picture.step, 1, "the second step, which shows the result")
        still.advancePicture()
        XCTAssertEqual(still.picture.step, 1)
        moving.nextButton.performClick(nil)
        XCTAssertEqual(moving.picture.kind, .resize)
    }

    /// Each picture is drawn from its slide and step alone, and the two steps differ.
    func testEachPictureDrawsBothSteps() throws {
        func image(_ kind: IntroductionSlide.Kind, _ step: Int) throws -> Data {
            let picture = IntroductionPicture(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            picture.kind = kind
            picture.modifiers = "⌥"
            picture.step = step
            let rep = try XCTUnwrap(picture.bitmapImageRepForCachingDisplay(in: picture.bounds))
            picture.cacheDisplay(in: picture.bounds, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        for kind in IntroductionSlide.Kind.allCases {
            XCTAssertNotEqual(try image(kind, 0), try image(kind, 1), "\(kind)")
            XCTAssertEqual(try image(kind, 1), try image(kind, 1), "\(kind) is a pure function of its step")
        }
    }

    /// The menu bar icon takes the label color, so it shows in dark appearance as the menu bar's own icon does.
    func testTheMenuBarIconFollowsTheAppearance() throws {
        func brightest(_ appearance: NSAppearance.Name) throws -> CGFloat {
            let picture = IntroductionPicture(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
            picture.appearance = NSAppearance(named: appearance)
            picture.kind = .menuBar
            picture.step = 0
            let rep = try XCTUnwrap(picture.bitmapImageRepForCachingDisplay(in: picture.bounds))
            picture.cacheDisplay(in: picture.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / rep.size.width
            let icon = IntroductionPicture.menuBarIconRect(in: picture.bounds)
            var best: CGFloat = 0
            for y in Int(icon.minY * scale)..<Int(icon.maxY * scale) {
                for x in Int(icon.minX * scale)..<Int(icon.maxX * scale) {
                    // Bitmap rows count from the top.
                    guard let color = rep.colorAt(x: x, y: rep.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9 else { continue }
                    best = max(best, color.brightnessComponent)
                }
            }
            return best
        }
        XCTAssertGreaterThan(try brightest(.darkAqua), 0.8, "a light icon on the dark menu bar")
    }

    // MARK: The record

    func testGrantingAccessWithThePreviewOpenAdoptsItForLaunch() {
        var ended = false
        let controller = IntroductionRecord.window(config: Config(), monitorsModifiers: true, preferences: testPreferences.defaults,
                                                   reduceMotion: false, atLaunch: false, markFirstLaunchDone: { ended = true }, onClose: {})
        TestWindows.conceal(controller.window)
        controller.showWindow(nil)
        controller.adoptForLaunch()
        controller.close()
        XCTAssertTrue(ended)
    }

    func testPreviewBeforeAccessKeepsSetupPending() {
        let preferences = testPreferences.defaults
        var ended = false
        let controller = IntroductionRecord.window(config: Config(), monitorsModifiers: true, preferences: preferences, reduceMotion: false,
                                                   atLaunch: false, markFirstLaunchDone: { ended = true }, onClose: {})
        TestWindows.conceal(controller.window)
        controller.showWindow(nil)
        controller.close()
        XCTAssertTrue(IntroductionRecord.seen(in: preferences))
        XCTAssertFalse(ended)
        XCTAssertEqual(opens(auto: false, firstLaunchDone: ended, seen: true), .windowList)
    }

    /// Closing the app's introduction records it as seen and ends the first launch.
    func testClosingRecordsItAsSeenAndEndsTheFirstLaunch() {
        let preferences = testPreferences.defaults
        var ended = 0
        XCTAssertFalse(IntroductionRecord.seen(in: preferences))
        let controller = IntroductionRecord.window(config: Config(), monitorsModifiers: true, preferences: preferences, reduceMotion: false,
                                                   atLaunch: true, markFirstLaunchDone: { ended += 1 }, onClose: {})
        TestWindows.conceal(controller.window)
        controller.showWindow(nil)
        XCTAssertFalse(IntroductionRecord.seen(in: preferences), "opening is not seeing")
        controller.close()
        XCTAssertTrue(IntroductionRecord.seen(in: preferences))
        XCTAssertEqual(ended, 1)
    }
}
