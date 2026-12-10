import Foundation
import XCTest
@testable import WindowGear

final class WindowGearTests: XCTestCase {
    func testCoordinateRoundTrip() {
        let originalQuartz = CGRect(x: 240, y: 160, width: 1080, height: 720)
        let appKit = ScreenCoordinateConverter.quartzToAppKit(originalQuartz)
        let roundTripped = ScreenCoordinateConverter.appKitToQuartz(appKit)

        XCTAssertEqual(roundTripped.origin.x, originalQuartz.origin.x, accuracy: 0.001)
        XCTAssertEqual(roundTripped.origin.y, originalQuartz.origin.y, accuracy: 0.001)
        XCTAssertEqual(roundTripped.size.width, originalQuartz.size.width, accuracy: 0.001)
        XCTAssertEqual(roundTripped.size.height, originalQuartz.size.height, accuracy: 0.001)
    }

    func testParkingOriginIsDetectedAsEffectivelyOffScreen() {
        let parkPoint = ScreenCoordinateConverter.safeParkingOrigin()
        let parkedWindowRect = CGRect(x: parkPoint.x, y: parkPoint.y, width: 1200, height: 800)
        XCTAssertTrue(ScreenCoordinateConverter.isEffectivelyOffScreen(parkedWindowRect))

        let rescuedRect = ScreenCoordinateConverter.clampToVisibleScreen(parkedWindowRect)
        XCTAssertFalse(ScreenCoordinateConverter.isEffectivelyOffScreen(rescuedRect))
    }

    func testAutoCaptureRuleKeyNormalization() {
        XCTAssertEqual(
            AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: "com.jetbrains.intellij", appName: "IntelliJ IDEA"),
            "com.jetbrains.intellij"
        )
        XCTAssertEqual(
            AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: "  ", appName: "CustomTool"),
            "app:customtool"
        )
        // OpenUU DockProxy generation suffixes (.g1, .g12) normalize to the same stable remote app key
        let g1 = "ren.onekb.openuu.dockproxy.428FBD8D-15EA-442C-ABD1-1B8033270B4F__com.google.antigravity.g1"
        let g12 = "ren.onekb.openuu.dockproxy.428FBD8D-15EA-442C-ABD1-1B8033270B4F__com.google.antigravity.g12"
        let expectedKey = "ren.onekb.openuu.dockproxy.428FBD8D-15EA-442C-ABD1-1B8033270B4F__com.google.antigravity"
        XCTAssertEqual(AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: g1, appName: "Antigravity"), expectedKey)
        XCTAssertEqual(AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: g12, appName: "Antigravity"), expectedKey)
        XCTAssertNotEqual(
            AutoCaptureRuleStore.makeRuleKey(bundleIdentifier: "com.google.antigravity", appName: "Antigravity"),
            expectedKey
        )
    }

    func testRemoteStreamWindowDetection() {
        // OpenUU DockProxy remote Antigravity -> detected as remote stream
        XCTAssertTrue(
            RemoteStreamDetector.isRemoteStreamWindow(
                bundleIdentifier: "ren.onekb.openuu.dockproxy.428FBD8D-15EA-442C-ABD1-1B8033270B4F__com.google.antigravity.g1",
                appName: "Antigravity",
                windowTitle: "windowgear — Antigravity"
            )
        )

        // Local native Antigravity -> NOT remote stream
        XCTAssertFalse(
            RemoteStreamDetector.isRemoteStreamWindow(
                bundleIdentifier: "com.google.antigravity",
                appName: "Antigravity",
                windowTitle: "windowgear — Antigravity"
            )
        )

        // OpenUU local main control panel ("OpenUU") -> NOT remote stream, whereas direct remote desktop window -> remote stream
        XCTAssertFalse(
            RemoteStreamDetector.isRemoteStreamWindow(
                bundleIdentifier: "ren.onekb.openuu",
                appName: "OpenUU",
                windowTitle: "OpenUU"
            )
        )
        XCTAssertTrue(
            RemoteStreamDetector.isRemoteStreamWindow(
                bundleIdentifier: "ren.onekb.openuu",
                appName: "OpenUU",
                windowTitle: "Mac Studio — 远程桌面"
            )
        )
    }

    func testAspectFitRectLetterboxAndPillarbox() {
        // Remote OpenUU Antigravity stream at 2369x1305 (aspect ~ 1.8153) inside a taller 1400x900 viewport -> letterbox
        let remoteAspect: CGFloat = 2369.0 / 1305.0
        let tallViewport = CGRect(x: 300, y: 100, width: 1400, height: 900)
        let letterboxed = ScreenCoordinateConverter.aspectFitRect(in: tallViewport, aspectRatio: remoteAspect)

        XCTAssertEqual(letterboxed.width, 1400, accuracy: 0.001)
        XCTAssertEqual(letterboxed.height, 771, accuracy: 1.0)
        XCTAssertEqual(letterboxed.minX, 300, accuracy: 0.001)
        XCTAssertEqual(letterboxed.midY, tallViewport.midY, accuracy: 1.0)
        XCTAssertEqual(letterboxed.width / letterboxed.height, remoteAspect, accuracy: 0.005)

        // Inside an ultra-wide 1800x700 viewport -> pillarbox
        let wideViewport = CGRect(x: 200, y: 120, width: 1800, height: 700)
        let pillarboxed = ScreenCoordinateConverter.aspectFitRect(in: wideViewport, aspectRatio: remoteAspect)

        XCTAssertEqual(pillarboxed.height, 700, accuracy: 0.001)
        XCTAssertEqual(pillarboxed.width, 1271, accuracy: 1.0)
        XCTAssertEqual(pillarboxed.minY, 120, accuracy: 0.001)
        XCTAssertEqual(pillarboxed.midX, wideViewport.midX, accuracy: 1.0)
        XCTAssertEqual(pillarboxed.width / pillarboxed.height, remoteAspect, accuracy: 0.005)
    }

    func testSnappedViewportRectPreservesTopLeftAndClampsBounds() {
        let remoteAspect: CGFloat = 2369.0 / 1305.0
        let currentVP = CGRect(x: 280, y: 90, width: 1400, height: 920)
        let snapped = ScreenCoordinateConverter.snappedViewportRect(
            for: currentVP,
            aspectRatio: remoteAspect,
            minViewportSize: CGSize(width: 520, height: 430),
            maxViewportSize: CGSize(width: 2200, height: 1200)
        )

        XCTAssertEqual(snapped.origin.x, 280, accuracy: 0.001)
        XCTAssertEqual(snapped.origin.y, 90, accuracy: 0.001)
        XCTAssertEqual(snapped.width, 1400, accuracy: 0.001)
        XCTAssertEqual(snapped.height, 771, accuracy: 1.0)
    }

    func testLegacyAutoCaptureConfigDecodesWithoutAspectOverrideField() throws {
        let legacyJSON = """
        {
          "alsoAutoCaptureNewWindowsWhileRunning": true,
          "rules": [
            {
              "id": "com.google.Chrome",
              "bundleIdentifier": "com.google.Chrome",
              "appName": "Google Chrome",
              "autoCaptureOnLaunch": true,
              "dontAskAgain": true,
              "updatedAt": 100000
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AutoCaptureConfigFile.self, from: legacyJSON)
        XCTAssertTrue(decoded.alsoAutoCaptureNewWindowsWhileRunning)
        XCTAssertEqual(decoded.rules.count, 1)
        XCTAssertNil(decoded.rules.first?.aspectRatioLockOverride)
    }
}
