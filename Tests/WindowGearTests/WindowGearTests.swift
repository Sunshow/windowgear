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
    }
}
