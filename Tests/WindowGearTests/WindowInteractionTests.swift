import AppKit
import ApplicationServices
import XCTest
@testable import WindowGear

final class WindowInteractionTests: XCTestCase {
    func testTemporaryAXErrorsDoNotCloseTabs() {
        typealias Status = AccessibilityBridge.WindowStatus
        XCTAssertEqual(Status(result: .cannotComplete, title: nil), .unknown)
        XCTAssertEqual(Status(result: .apiDisabled, title: nil), .unknown)
        XCTAssertEqual(Status(result: .noValue, title: nil), .unknown)
        XCTAssertEqual(Status(result: .invalidUIElement, title: nil), .closed)
        XCTAssertEqual(Status(result: .success, title: "Document"), .title("Document"))
    }

    @MainActor
    func testCaptureCardStaysInPanelAndOnlyInterceptsItsOwnClicks() throws {
        _ = NSApplication.shared
        let fixture = Fixture(windowCount: 1)
        let controller = ContainerWindowController(store: fixture.store)
        let panel = try XCTUnwrap(controller.window)
        let root = try XCTUnwrap(panel.contentView)
        let size = AutoCapturePromptView.cardSize
        fixture.store.pendingAutoCapturePrompt = PendingAutoCapturePrompt(
            ruleKey: "test", bundleIdentifier: nil, appGroupID: "test", appName: "Test", icon: NSImage()
        )
        XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
        let card = try XCTUnwrap(root.subviews.first { $0.frame.size == size })
        let initial = card.frame
        controller.setDirectContainerFrame(panel.frame.insetBy(dx: -35, dy: -25))
        XCTAssertEqual(card.frame, initial.offsetBy(dx: 70, dy: 50))
        let point = CGPoint(x: card.frame.midX, y: card.frame.midY)
        XCTAssertNotNil(root.hitTest(point))
        XCTAssertNil(root.hitTest(CGPoint(x: root.bounds.midX, y: root.bounds.midY)))

        fixture.store.dismissAutoCapturePrompt(dontAskAgain: false)
        XCTAssertNil(card.superview)
        XCTAssertNil(root.hitTest(point))
    }

    func testVisibilityRequiresExactWindowAndSkipsOnlyOutgoingWindows() {
        let frame = CGRect(x: 80, y: 80, width: 640, height: 480)
        let placement = HostedWindowPlacement(frame: frame)
        XCTAssertTrue(placement.isExposed(windowID: 1, ignoring: []) { _, _ in 1 })
        XCTAssertFalse(placement.isExposed(windowID: 1, ignoring: []) { _, _ in 3 })
        XCTAssertFalse(placement.isExposed(windowID: 1, ignoring: []) { _, _ in 0 })
        XCTAssertTrue(placement.isExposed(windowID: 1, ignoring: [2, 3]) { _, below in
            [0: 2, 2: 3, 3: 1][below] ?? 0
        })
        XCTAssertFalse(placement.isExposed(windowID: 1, ignoring: [2]) { _, _ in 2 })
        // A sheet covering the center leaves the sides of its parent visible.
        XCTAssertTrue(placement.isExposed(windowID: 1, ignoring: []) { point, _ in
            abs(point.x - frame.midX) < 100 ? 3 : 1
        })
        let offscreen = HostedWindowPlacement(frame: frame.offsetBy(dx: 100_000, dy: 100_000))
        XCTAssertFalse(offscreen.isExposed(windowID: 1, ignoring: []) { _, _ in XCTFail(); return 1 })
        XCTAssertFalse(offscreen.canDisplay(in: frame))
    }

    func testTitleBarRemainsReachableAtDisplayEdges() throws {
        let display = try XCTUnwrap(ScreenCoordinateConverter.allVisibleScreensInQuartz().first)
        let inside = CGRect(x: display.minX + 60, y: display.minY + 60, width: 640, height: 480)
        XCTAssertEqual(ScreenCoordinateConverter.constrainedHostedOrigin(inside), inside.origin)
        let outside = inside.offsetBy(dx: 100_000, dy: 100_000)
        let adjusted = ScreenCoordinateConverter.constrainedHostedOrigin(outside)
        let title = CGRect(origin: adjusted, size: CGSize(width: outside.width, height: 28))
        XCTAssertTrue(ScreenCoordinateConverter.allVisibleScreensInQuartz().contains { screen in
            let overlap = screen.intersection(title)
            return !overlap.isNull && overlap.width >= 64 && overlap.height >= 28
        })
    }

    func testQueuedCallbacksAndDelayedFocusAreInvalidated() {
        let queue = DispatchQueue(label: "WindowInteractionTests.cancel")
        let interaction = WindowInteraction(queue: queue)
        queue.suspend()
        interaction.scheduleFrame { XCTFail("Superseded gesture wrote a frame") }
        interaction.perform { XCTFail("Superseded gesture raised a window") }
        XCTAssertTrue(interaction.mayRaise)
        interaction.relinquishFocus()
        XCTAssertFalse(interaction.mayRaise)
        XCTAssertTrue(interaction.isCurrent)
        interaction.cancel()
        XCTAssertFalse(interaction.isCurrent)
        queue.resume()
        queue.sync {}
    }

    func testSlowInspectionDoesNotDelayNewGesture() {
        let queue = DispatchQueue(label: "WindowInteractionTests.inspect")
        let inspecting = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let written = DispatchSemaphore(value: 0)
        let old = WindowInteraction(queue: queue)
        old.inspect {
            inspecting.signal()
            _ = finish.wait(timeout: .now() + 3)
        }
        defer { finish.signal() }
        XCTAssertEqual(inspecting.wait(timeout: .now() + 1), .success)
        old.cancel()
        let next = WindowInteraction(queue: queue)
        defer { next.cancel() }
        next.scheduleFrame { written.signal() }
        XCTAssertEqual(written.wait(timeout: .now() + 1), .success)
    }

    @MainActor
    func testSlowHostCoalescesPositionsAndChecksOnlyAfterFinalWrite() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let initial = panel.viewport
        store.beginInteractiveContainerTransform()
        let first = initial.offsetBy(dx: 1, dy: 3)
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: first)
        try await waitFor { driver.writes.count == 1 }
        for i in 1...160 {
            let t = CGFloat(i) * .pi / 40
            let dx = round(120 * sin(t)) + (i % 17 < 8 ? 180 : 40)
            let dy = round(65 * sin(2 * t)) + (i % 13 < 6 ? 30 : 120)
            let point = initial.offsetBy(dx: dx, dy: dy)
            store.updateInteractiveContainerMove(proposedContainerAppKitFrame: point)
            XCTAssertEqual(panel.viewport, point)
        }
        let final = initial.offsetBy(dx: 180, dy: 30)
        XCTAssertEqual(panel.viewport, final)
        XCTAssertEqual(driver.writes.count, 1)
        XCTAssertEqual(driver.reads, [])
        store.endInteractiveContainerTransform()
        driver.resume()
        try await waitFor { driver.reads == [1] }
        XCTAssertEqual(panel.completedPlacements, 0)
        XCTAssertEqual(driver.writes.map(\.frame), [first, final])
        XCTAssertEqual(driver.reads, [1])
        XCTAssertEqual(panel.viewport, final)
        XCTAssertEqual(panel.relativeOrders, [])
    }

    @MainActor
    func testPanelFollowsDisplayedCurveAndMouseUpDiscardsOlderSamples() async throws {
        let fixture = Fixture()
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let initial = panel.viewport
        let first = initial.offsetBy(dx: 40, dy: 22)
        let turn = initial.offsetBy(dx: 184, dy: 117)
        let jump = initial.offsetBy(dx: -51, dy: 61)
        var displayed: [CGRect] = []
        panel.panelMove = PanelMove(visibleOrigin: { _ in driver.visibleOrigin }, positionPanel: {
            displayed.append($0)
            return true
        })
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: first)
        try await waitFor { driver.writes.count == 1 }
        for i in 1...60 {
            let t = CGFloat(i) * .pi / 30
            store.updateInteractiveContainerMove(proposedContainerAppKitFrame: initial.offsetBy(
                dx: round(100 * cos(t)) + 30, dy: round(50 * sin(2 * t)) + 40
            ))
        }
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: turn)
        XCTAssertTrue(displayed.isEmpty)
        driver.visibleOrigin = first.origin
        try await waitFor { displayed == [first] && driver.writes.count == 2 }
        driver.visibleOrigin = turn.origin
        try await waitFor { displayed == [first, turn] }
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: jump)
        try await waitFor { driver.writes.count == 3 }
        // Mouse-up at the starting point still has to move the panel back.
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: initial)
        store.endInteractiveContainerTransform()
        driver.visibleOrigin = jump.origin
        try await waitFor { driver.reads == [1] }
        XCTAssertEqual(driver.writes.map(\.frame), [first, turn, jump, initial])
        XCTAssertEqual(displayed, [first, turn, initial])
        XCTAssertEqual(panel.viewport, initial)
    }

    @MainActor
    func testRejectedPanelMoveFallsBackToAppKitForTheRestOfTheGesture() async throws {
        let fixture = Fixture()
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let first = panel.viewport.offsetBy(dx: 41, dy: 37)
        var attempts = 0
        panel.panelMove = PanelMove(visibleOrigin: { _ in first.origin }, positionPanel: { _ in
            attempts += 1
            return false
        })
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: first)
        try await waitFor { panel.viewport == first }
        let last = first.offsetBy(dx: 93, dy: -25)
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: last)
        XCTAssertEqual(panel.viewport, last)
        store.endInteractiveContainerTransform()
        try await waitFor { driver.reads == [1] }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(driver.writes.last?.frame, last)
    }

    @MainActor
    func testParkPreviousTabOnlyAfterReplacementAppears() async throws {
        let fixture = Fixture()
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        driver.hiddenSamples = 4
        store.selectWindow(2)
        try await waitFor { driver.reads.count >= 4 }
        XCTAssertTrue(driver.parked.isEmpty)
        XCTAssertEqual(panel.completedPlacements, 0)
        try await waitFor { driver.parked == [1] }
        XCTAssertEqual(store.activeWindowID, 2)
        XCTAssertFalse(store.isWindowPickerPresented)
    }

    @MainActor
    func testBackToBackDragsNeverPullPanelToAnEarlierPointOnTheCurve() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let final = panel.viewport.offsetBy(dx: 250, dy: 115)
        let old = final.offsetBy(dx: -120, dy: 76)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: old)
        try await waitFor { driver.writes.count == 1 }
        store.endInteractiveContainerTransform()
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: final)
        store.endInteractiveContainerTransform()
        driver.simulateStaleFrame(old)
        driver.resume()
        try await waitFor { driver.writes.count == 3 }
        XCTAssertEqual(driver.reads, [1])
        XCTAssertEqual(driver.writes.map(\.frame), [old, final, final])
        XCTAssertEqual(panel.viewport, final)
        XCTAssertEqual(panel.completedPlacements, 0)
    }

    @MainActor
    func testBusyPreviousWindowDoesNotHoldUpNextDrag() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        defer { driver.resume() }
        store.selectWindow(2)
        try await waitFor { driver.writes.count == 1 }
        store.selectWindow(3)
        try await waitFor { panel.completedPlacements == 1 }
        let final = panel.viewport.offsetBy(dx: 188, dy: 72)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: final)
        store.endInteractiveContainerTransform()
        try await waitFor { driver.writes.contains { $0.id == 3 && $0.frame == final } }
        XCTAssertEqual(store.activeWindowID, 3)
        XCTAssertEqual(panel.viewport, final)
    }

    @MainActor
    func testTerminationRestoresOtherWindowsWhileOneWriteIsStalledAndRepliesOnlyOnce() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let original = panel.viewport
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: original.offsetBy(dx: 165, dy: 200))
        try await waitFor { driver.writes.count == 1 }
        var replies = 0
        var readyCount = 0
        XCTAssertTrue(store.prepareForTermination(timeout: 0.12, onReady: { readyCount += 1 }) {
            XCTAssertEqual(readyCount, 1)
            replies += 1
        })
        XCTAssertTrue(store.prepareForTermination { XCTFail("Repeated exit replaced reply") })
        try await waitFor { driver.writes.count == 3 }
        XCTAssertEqual(Set(driver.writes.dropFirst().map(\.id)), [2, 3])
        XCTAssertEqual(replies, 0)
        XCTAssertEqual(readyCount, 0)
        try await waitFor { replies == 1 }
        store.selectWindow(3)
        driver.resume()
        try await waitFor { driver.writes.count == 4 }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(readyCount, 1)
        XCTAssertEqual(driver.writes.last?.id, 1)
        XCTAssertTrue(driver.writes.dropFirst().allSatisfy { $0.frame == original })
        XCTAssertTrue(driver.activations.isEmpty)
    }

    @MainActor
    func testQuitDuringLastReleaseWaitsForOnlyThePendingRestore() async throws {
        let fixture = Fixture(blockFirstWrite: true, windowCount: 1)
        let (store, driver) = (fixture.store, fixture.driver)
        defer { driver.resume() }
        store.releaseWindow(1)
        XCTAssertTrue(store.allManagedWindows.isEmpty)
        try await waitFor { driver.writes.count == 1 }

        var events: [String] = []
        XCTAssertTrue(store.prepareForTermination(onReady: { events.append("ready") }) {
            events.append("reply")
        })
        XCTAssertTrue(events.isEmpty)
        driver.resume()
        try await waitFor { events.count == 2 }
        XCTAssertEqual(events, ["ready", "reply"])
        XCTAssertEqual(driver.writes.map(\.id), [1])
        XCTAssertFalse(store.prepareForTermination(onReady: { XCTFail("Enabled twice") }) {
            XCTFail("Repeated reply")
        })
    }

    @MainActor
    func testTerminationReturnsAsSoonAsAllRestoresFinishAndSkipsEmptySession() async throws {
        let fixture = Fixture()
        let store = fixture.store
        var replies = 0
        XCTAssertTrue(store.prepareForTermination(timeout: 5) { replies += 1 })
        try await waitFor { replies == 1 }
        XCTAssertEqual(Set(fixture.driver.writes.map(\.id)), [1, 2, 3])
        let empty = Fixture(windowCount: 0)
        var readyCount = 0
        for _ in 0..<2 {
            XCTAssertFalse(empty.store.prepareForTermination(onReady: { readyCount += 1 }) {
                XCTFail("No delayed reply needed")
            })
            XCTAssertEqual(readyCount, 1)
        }
    }

    @MainActor
    func testRapidSwitchBackCancelsOldFocusAndParksAllOutgoingTabs() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        store.selectWindow(2)
        try await waitFor { driver.writes.count == 1 }
        store.selectWindow(3)
        store.selectWindow(1)
        driver.resume()
        try await waitFor { driver.parked.count == 2 }
        XCTAssertEqual(store.activeWindowID, 1)
        XCTAssertEqual(driver.activations, [1])
        XCTAssertEqual(Set(driver.parked), [2, 3])
        XCTAssertEqual(driver.reads, [1])
        XCTAssertEqual(panel.completedPlacements, 1)
        XCTAssertNil(panel.cutout)
    }

    @MainActor
    func testLateSelectionCannotUndoNewDragOrRestoreOldMatte() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        store.selectWindow(2)
        try await waitFor { driver.writes.count == 1 }
        let final = panel.viewport.offsetBy(dx: 90, dy: 12)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: final)
        store.endInteractiveContainerTransform()
        driver.resume()
        try await waitFor { driver.parked == [1] }
        XCTAssertEqual(panel.viewport, final)
        XCTAssertEqual(panel.cutout, ScreenCoordinateConverter.aspectFitRect(in: final, aspectRatio: 16.0 / 9))
        XCTAssertEqual(panel.completedPlacements, 1)
        store.selectWindow(3)
        XCTAssertNil(panel.cutout)
        try await waitFor { driver.parked.contains(2) }
        XCTAssertEqual(panel.viewport, final)
        XCTAssertNil(panel.cutout)
    }

    @MainActor
    func testResizeUpdatesPanelBeforeHostRespondsAndVerifiesFinalSize() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let final = panel.viewport.insetBy(dx: -12, dy: -10)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerResize(proposedContainerAppKitFrame: final)
        try await waitFor { driver.writes.count == 1 }
        XCTAssertEqual(panel.viewport, final)
        XCTAssertEqual(driver.reads, [])
        store.endInteractiveContainerTransform()
        driver.resume()
        try await waitFor { panel.completedPlacements == 2 }
        XCTAssertEqual(driver.reads, [1])
        XCTAssertEqual(panel.viewport, final)
    }

    @MainActor
    func testCaptureCardRemainsAboveHostAfterLateActivation() async throws {
        let fixture = Fixture(windowCount: 1)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        store.selectWindow(1)
        store.pendingAutoCapturePrompt = PendingAutoCapturePrompt(
            ruleKey: "test", bundleIdentifier: nil, appGroupID: "test", appName: "Test", icon: NSImage()
        )
        try await waitFor { panel.completedPlacements == 1 }
        let initialOrders = panel.frontOrders
        try await waitFor { panel.frontOrders > initialOrders }
        XCTAssertEqual(driver.activations, [1])
        XCTAssertEqual(panel.completedPlacements, 1)
    }

    @MainActor
    func testVisibleHostStillLeavesPanelOnTopAfterDragWithoutReactivatingApp() async throws {
        let fixture = Fixture()
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let final = panel.viewport.offsetBy(dx: 82, dy: -12)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: final)
        store.endInteractiveContainerTransform()
        try await waitFor { panel.frontOrders == 1 }
        XCTAssertTrue(driver.activations.isEmpty)
        XCTAssertEqual(driver.writes.map(\.frame), [final])
        XCTAssertEqual(panel.viewport, final)
    }

    @MainActor
    func testCoveredHostIsRaisedAgainWithoutLoweringPanel() async throws {
        let fixture = Fixture(coveredUntilActivated: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let final = panel.viewport.offsetBy(dx: 60, dy: 10)
        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: final)
        store.endInteractiveContainerTransform()
        try await waitFor { panel.frontOrders == 1 }
        XCTAssertEqual(driver.activations, [1])
        XCTAssertEqual(panel.completedPlacements, 0)
        XCTAssertEqual(panel.relativeOrders, [])
        XCTAssertEqual(panel.frontOrders, 1)
        XCTAssertEqual(panel.viewport, final)
    }

    @MainActor
    func testLateParkingAfterSuccessfulSelectionIsRepairedOnce() async throws {
        let fixture = Fixture()
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let initial = panel.viewport
        store.selectWindow(1)
        try await waitFor { panel.completedPlacements == 1 }
        driver.simulateLateParking()
        try await waitFor { panel.completedPlacements == 2 }
        XCTAssertEqual(driver.activations, [1, 1])
        XCTAssertEqual(panel.viewport, initial)
        XCTAssertFalse(store.isWindowPickerPresented)
    }

    @MainActor
    func testParkedReadbackNeverMovesPanelOffScreenOrRetiresPreviousTab() async throws {
        let fixture = Fixture(stuckAtParking: 2)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        let initial = panel.viewport
        store.selectWindow(2)
        try await waitFor { driver.parked.contains(2) }
        XCTAssertEqual(store.activeWindowID, 1)
        XCTAssertEqual(driver.parked, [2])
        XCTAssertEqual(panel.viewport, initial)
        XCTAssertEqual(panel.completedPlacements, 1)
        XCTAssertTrue(store.managedWindowIDs.contains(2))
        XCTAssertNotNil(store.statusMessage)
    }

    @MainActor
    func testMinimizingDuringSelectionPreventsLateRaise() async throws {
        let fixture = Fixture(blockFirstWrite: true)
        let (store, driver, panel) = (fixture.store, fixture.driver, fixture.panel)
        store.selectWindow(2)
        try await waitFor { driver.writes.count == 1 }
        store.containerWillMinimize()
        driver.resume()
        try await waitFor { driver.parked.count == 2 }
        XCTAssertFalse(store.shouldUseTransparentViewportCutout)
        XCTAssertTrue(driver.activations.isEmpty)
        XCTAssertEqual(panel.completedPlacements, 0)
        store.containerDidDeminiaturize()
        try await waitFor { panel.completedPlacements == 1 }
        XCTAssertEqual(driver.activations, [2])
        XCTAssertTrue(store.shouldUseTransparentViewportCutout)
    }

    @MainActor
    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for window commands", file: file, line: line)
    }
}

@MainActor
private struct Fixture {
    let store: WorkspaceStore
    let driver: RecordingDriver
    let panel = TestPanel()

    init(blockFirstWrite: Bool = false, coveredUntilActivated: Bool = false,
         stuckAtParking: CGWindowID? = nil, windowCount: Int = 3) {
        driver = RecordingDriver(blockFirstWrite: blockFirstWrite, coveredUntilActivated: coveredUntilActivated,
                                 stuckAtParking: stuckAtParking)
        let initial = panel.viewport
        var windows: [ManagedWindow] = []
        let aspectRatio: CGFloat = 16.0 / 9.0
        for index in 0..<windowCount {
            let id = CGWindowID(index + 1)
            let isStream = id == 2
            let window = ManagedWindow(
                id: id, pid: 10, defaultAppGroupID: "test", appGroupID: "test",
                bundleIdentifier: nil, appName: "Test", title: "Window \(id)", originalFrame: initial,
                isRemoteStreamWindow: isStream, isAspectRatioLocked: isStream, preferredAspectRatio: aspectRatio,
                axElement: AXUIElementCreateSystemWide(), capturedAt: Date()
            )
            windows.append(window)
        }
        let group = AppGroup(id: "test", pid: 10, bundleIdentifier: nil, appName: "Test", icon: NSImage(),
                             isRemoteStreamApp: false, windows: windows)
        store = WorkspaceStore(previewAppGroups: [group], previewDiscoveredSections: [], previewLogicalGroups: [],
                               previewAutoCaptureRules: [], selectedAppGroupID: group.id, activeWindowID: windows.first?.id,
                               isWindowPickerPresented: false, overlayTab: .windowPicker, windowDriver: driver)
        store.containerController = panel
    }
}

private final class RecordingDriver: HostedWindowDriving, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private let blockFirstWrite: Bool
    private let coveredUntilActivated: Bool
    private let stuckAtParking: CGWindowID?
    private let parking = ScreenCoordinateConverter.safeParkingOrigin()
    private var applied: [(id: CGWindowID, frame: CGRect)] = []
    private var inspected: [CGWindowID] = []
    private var activated: [CGWindowID] = []
    private var lateParking = false
    private var staleFrame: CGRect?
    private var visible = CGPoint.zero
    var visibleOrigin: CGPoint {
        get { lock.withLock { visible } }
        set { lock.withLock { visible = newValue } }
    }
    @MainActor var hiddenSamples = 0

    var writes: [(id: CGWindowID, frame: CGRect)] { lock.withLock { applied } }
    var reads: [CGWindowID] { lock.withLock { inspected } }
    var activations: [CGWindowID] { lock.withLock { activated } }
    var parked: [CGWindowID] { writes.filter { $0.frame.origin == parking }.map(\.id) }

    init(blockFirstWrite: Bool, coveredUntilActivated: Bool, stuckAtParking: CGWindowID?) {
        self.blockFirstWrite = blockFirstWrite
        self.coveredUntilActivated = coveredUntilActivated
        self.stuckAtParking = stuckAtParking
    }

    func apply(_ frame: CGRect, to window: ManagedWindow, change: HostedFrameChange) {
        let count = lock.withLock {
            applied.append((window.id, frame))
            return applied.count
        }
        if blockFirstWrite && count == 1 { _ = gate.wait(timeout: .now() + 3) }
    }

    func resume() { gate.signal() }
    func simulateLateParking() { lock.withLock { lateParking = true } }
    func simulateStaleFrame(_ frame: CGRect) { lock.withLock { staleFrame = frame } }
    func restore(_ window: ManagedWindow, to frame: CGRect) -> Bool {
        apply(frame, to: window, change: .present(knownSize: nil))
        return true
    }
    func raise(_ window: ManagedWindow, focus: Bool) {}
    func activate(_ window: ManagedWindow) { lock.withLock { activated.append(window.id) } }
    var frontmostPID: pid_t? { 10 }
    @MainActor
    func isExposed(_ window: ManagedWindow, at frame: CGRect, ignoring outgoing: Set<CGWindowID>) -> Bool {
        if hiddenSamples > 0 {
            hiddenSamples -= 1
            return false
        }
        return lock.withLock { !coveredUntilActivated || !activated.isEmpty }
    }
    func placement(of window: ManagedWindow) -> HostedWindowPlacement? {
        lock.withLock {
            inspected.append(window.id)
            guard var frame = applied.last(where: { $0.id == window.id })?.frame else { return nil }
            if stuckAtParking == window.id || lateParking { frame.origin = parking }
            lateParking = false
            if let staleFrame {
                frame = staleFrame
                self.staleFrame = nil
            }
            return HostedWindowPlacement(frame: frame)
        }
    }
}

@MainActor
private final class TestPanel: ContainerWindowControlling {
    var viewport = CGRect(x: 100, y: 100, width: 640, height: 480)
    var cutout: CGRect?
    var completedPlacements = 0
    var frontOrders = 0
    var relativeOrders: [CGWindowID] = []
    var panelMove: PanelMove?
    func beginPanelMove() -> PanelMove? { panelMove }
    func minimumViewportSize() -> CGSize { viewport.size }
    func maximumVisibleViewportSize() -> CGSize { viewport.size }
    func clampContainerAppKitFrameToScreenTop(_ proposedFrame: CGRect) -> CGRect { proposedFrame }
    func viewportQuartzRect() -> CGRect { viewport }
    func viewportQuartzRect(forContainerAppKitFrame frame: CGRect) -> CGRect { frame }
    func setViewportCutout(quartzRect: CGRect?) { cutout = quartzRect }
    func wrapContainerAroundViewport(quartzRect: CGRect, cutoutQuartzRect: CGRect?) {
        completedPlacements += 1
        viewport = quartzRect
        cutout = cutoutQuartzRect
    }
    func setDirectContainerFrame(_ frame: CGRect) { viewport = frame }
    func keepContainerFrontNonActivating() { frontOrders += 1 }
    func orderContainerAbove(windowID: CGWindowID) { relativeOrders.append(windowID) }
    func updateViewportPresentation() {}
    func updateAutoCapturePromptPresentation() {}
    func bringContainerToFront(activateApp: Bool) {}
    func ensureContainerVisible() {}
    func minimizeContainer() {}
    func toggleZoomContainer() {}
    func requestCloseContainer() {}
}
