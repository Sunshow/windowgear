import CryptoKit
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

    func testLogicalGroupRuleAndRegexMatching() {
        let remoteAntigravityGroup = LogicalGroupDefinition(
            name: "Antigravity (远程)",
            sourceScope: .remoteOnly,
            combinator: .all,
            conditions: [
                LogicalGroupCondition(field: .appName, op: .startsWith, pattern: "Antigravity")
            ]
        )

        // Matches remote Antigravity from Host A & Host B
        XCTAssertTrue(
            remoteAntigravityGroup.matches(
                appName: "Antigravity",
                windowTitle: "商品恢复上架失败原因排查 - seller - Antigravity",
                bundleIdentifier: "ren.onekb.openuu.dockproxy.HOST_A__com.google.antigravity",
                isRemoteStream: true
            )
        )
        // Excludes local Antigravity due to .remoteOnly scope
        XCTAssertFalse(
            remoteAntigravityGroup.matches(
                appName: "Antigravity",
                windowTitle: "windowgear — Antigravity",
                bundleIdentifier: "com.google.antigravity",
                isRemoteStream: false
            )
        )

        // Regex cross-app project group
        let regexProjectGroup = LogicalGroupDefinition(
            name: "Seller 项目",
            sourceScope: .all,
            combinator: .any,
            conditions: [
                LogicalGroupCondition(field: .windowTitle, op: .regex, pattern: "\\bseller\\b"),
                LogicalGroupCondition(field: .bundleIdentifier, op: .equals, pattern: "com.custom.sellertool")
            ]
        )
        XCTAssertTrue(
            regexProjectGroup.matches(
                appName: "Google Chrome",
                windowTitle: "Seller Admin Console",
                bundleIdentifier: "com.google.Chrome",
                isRemoteStream: false
            )
        )
        XCTAssertFalse(
            regexProjectGroup.matches(
                appName: "Google Chrome",
                windowTitle: "Bestseller Books",
                bundleIdentifier: "com.google.Chrome",
                isRemoteStream: false
            )
        )

        // Pure manual/free group (empty conditions) never auto-matches random windows
        let freeGroup = LogicalGroupDefinition(name: "自由分组", conditions: [])
        XCTAssertTrue(freeGroup.isManualOnlyGroup)
        XCTAssertFalse(
            freeGroup.matches(
                appName: "Antigravity",
                windowTitle: "Any Window",
                bundleIdentifier: "com.google.antigravity",
                isRemoteStream: false
            )
        )
    }

    func testSmartSuggestionsMergeMultiHostOpenUUWindowsAndExtractProjectKeyword() {
        let remoteA = WindowMatchCandidate(
            id: 5093,
            appName: "Antigravity",
            windowTitle: "商品恢复上架失败原因排查 - seller - Antigravity",
            bundleIdentifier: "ren.onekb.openuu.dockproxy.428FBD8D__com.google.antigravity",
            isRemoteStreamWindow: true,
            isAlreadyManaged: false
        )
        let remoteB = WindowMatchCandidate(
            id: 5110,
            appName: "Antigravity",
            windowTitle: "Merchant Login Device Limit - Antigravity",
            bundleIdentifier: "ren.onekb.openuu.dockproxy.3486F94A__com.google.antigravity",
            isRemoteStreamWindow: true,
            isAlreadyManaged: false
        )
        let localAG = WindowMatchCandidate(
            id: 3037,
            appName: "Antigravity",
            windowTitle: "windowgear - Antigravity",
            bundleIdentifier: "com.google.antigravity",
            isRemoteStreamWindow: false,
            isAlreadyManaged: false
        )
        let chromeSeller = WindowMatchCandidate(
            id: 4100,
            appName: "Google Chrome",
            windowTitle: "后台管理 - seller",
            bundleIdentifier: "com.google.Chrome",
            isRemoteStreamWindow: false,
            isAlreadyManaged: false
        )

        let suggestions = LogicalGroupStore.generateSmartSuggestions(
            from: remoteA,
            allCandidates: [remoteA, remoteB, localAG, chromeSeller]
        )

        // 1. Recommended remote-only preset hits both remote Host A & Host B (2 windows)
        let remoteOnlyPreset = suggestions.first { $0.id == "remote_same_app" }
        XCTAssertNotNil(remoteOnlyPreset)
        XCTAssertEqual(Set(remoteOnlyPreset?.matchedWindowIDs ?? []), Set([5093, 5110]))

        // 2. All-hosts preset hits remote A + remote B + local Antigravity (3 windows)
        let allSameAppPreset = suggestions.first { $0.id == "all_same_app" }
        XCTAssertNotNil(allSameAppPreset)
        XCTAssertEqual(Set(allSameAppPreset?.matchedWindowIDs ?? []), Set([5093, 5110, 3037]))

        // 3. Title keyword extraction finds "seller" and matches both remoteA and Chrome "后台管理 - seller"
        let sellerPreset = suggestions.first { $0.suggestedGroupName == "seller" }
        XCTAssertNotNil(sellerPreset)
        XCTAssertEqual(Set(sellerPreset?.matchedWindowIDs ?? []), Set([5093, 4100]))
    }

    // MARK: - Auto-Updater Tests

    func testSemverComparisonAndIsNewerVersion() {
        let cases: [(String, String, Bool)] = [
            ("0.1.0", "0.1.1", true),
            ("v0.1.1", "v0.2.0", true),
            ("0.1.2-rc.1", "0.1.2", true),
            ("0.1.2-dev", "0.1.2-rc.1", true),
            ("0.1.2", "0.1.2", false),
            ("0.2.0", "0.1.9", false),
            ("0.2.0", "0.2.0-rc.1", false),
            ("1.9.0", "1.10.0", true),
            ("invalid", "0.2.0", false),
            ("0.1.1", "invalid", false)
        ]
        for (cur, cand, expectedNewer) in cases {
            XCTAssertEqual(
                Semver.isNewerVersion(current: cur, candidate: cand),
                expectedNewer,
                "Expected isNewerVersion(\(cur), \(cand)) == \(expectedNewer)"
            )
        }
    }

    func testSelectReleaseAssetChecksumsAndBundlePathHelpers() {
        let assets = [
            ReleaseAsset(name: "WindowGear_0.2.0_darwin_arm64.dmg", browserDownloadURL: "https://example.com/arm64.dmg", size: 1024),
            ReleaseAsset(name: "WindowGear_0.2.0_darwin_x64.dmg", browserDownloadURL: "https://example.com/x64.dmg", size: 2048),
            ReleaseAsset(name: "checksums.txt", browserDownloadURL: "https://example.com/checksums.txt", size: 128)
        ]

        let armSel = ReleaseClient.selectReleaseAsset(assets: assets, arch: "arm64")
        XCTAssertEqual(armSel?.asset.name, "WindowGear_0.2.0_darwin_arm64.dmg")
        XCTAssertEqual(armSel?.checksumsURL, "https://example.com/checksums.txt")

        let x64Sel = ReleaseClient.selectReleaseAsset(assets: assets, arch: "x86_64")
        XCTAssertEqual(x64Sel?.asset.name, "WindowGear_0.2.0_darwin_x64.dmg")

        let hashA = String(repeating: "a", count: 64)
        let hashB = String(repeating: "b", count: 64)
        let checksumsRaw = """
        # SHA-256 manifest
        \(hashA)  WindowGear_0.2.0_darwin_arm64.dmg
        \(hashB) *dist/WindowGear_0.2.0_darwin_x64.dmg
        """
        let parsed = ReleaseClient.parseChecksumsTxt(checksumsRaw)
        XCTAssertEqual(parsed["WindowGear_0.2.0_darwin_arm64.dmg"], hashA)
        XCTAssertEqual(parsed["WindowGear_0.2.0_darwin_x64.dmg"], hashB)

        XCTAssertEqual(
            MacAppInstaller.resolveMacAppBundle(fromExecutablePath: "/Applications/WindowGear.app/Contents/MacOS/WindowGear"),
            "/Applications/WindowGear.app"
        )
        XCTAssertNil(MacAppInstaller.resolveMacAppBundle(fromExecutablePath: "/usr/local/bin/WindowGear"))

        XCTAssertNoThrow(try ReleaseClient.validateAllowedRemoteURL("https://api.github.com/repos/Sunshow/windowgear/releases/latest"))
        XCTAssertNoThrow(try ReleaseClient.validateAllowedRemoteURL("http://127.0.0.1:8080/latest"))
        XCTAssertThrowsError(try ReleaseClient.validateAllowedRemoteURL("http://evil.example.com/update.dmg"))
    }

    @MainActor
    func testUpdateServiceEndToEndCheckDownloadVerifyAndChecksumRejection() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("windowgear-updater-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeDMGPayload = Data("FAKE-DMG-BINARY-CONTENT-FOR-SHA256-TEST".utf8)
        let validSHA256 = SHA256.hash(data: fakeDMGPayload).map { String(format: "%02x", $0) }.joined()

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "WindowGear v0.2.0",
          "body": "- 新增自动升级与逻辑分组",
          "html_url": "https://github.com/Sunshow/windowgear/releases/tag/v0.2.0",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-10T05:00:00Z",
          "assets": [
            {
              "name": "WindowGear_0.2.0_darwin_arm64.dmg",
              "browser_download_url": "https://mock.windowgear.test/WindowGear_0.2.0_darwin_arm64.dmg",
              "size": \(fakeDMGPayload.count)
            },
            {
              "name": "checksums.txt",
              "browser_download_url": "https://mock.windowgear.test/checksums.txt",
              "size": 96
            }
          ]
        }
        """.data(using: .utf8)!

        MockUpdateURLProtocol.routes = [
            "https://mock.windowgear.test/releases/latest": (200, releaseJSON),
            "https://mock.windowgear.test/checksums.txt": (200, Data("\(validSHA256)  WindowGear_0.2.0_darwin_arm64.dmg\n".utf8)),
            "https://mock.windowgear.test/WindowGear_0.2.0_darwin_arm64.dmg": (200, fakeDMGPayload)
        ]

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockUpdateURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        let mockInstaller = MockUpdateInstaller(canAutoInstall: true)
        var didTriggerQuit = false
        let suiteName = "com.sunshow.windowgear.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = UpdateService(
            dataDirectoryURL: tempDir,
            apiURL: "https://mock.windowgear.test/releases/latest",
            currentVersion: "0.1.0",
            targetArch: "arm64",
            session: mockSession,
            installer: mockInstaller,
            userDefaults: defaults,
            initialDelay: 0,
            periodicInterval: 0,
            triggerQuit: {
                didTriggerQuit = true
            }
        )

        let checked = await service.checkForUpdates(userInitiated: true)
        XCTAssertEqual(checked.state, .available)
        XCTAssertEqual(checked.latestVersion, "0.2.0")
        XCTAssertEqual(checked.assetName, "WindowGear_0.2.0_darwin_arm64.dmg")
        XCTAssertTrue(checked.canAutoInstall)

        service.startDownloadAndInstall()
        for _ in 0..<40 {
            if didTriggerQuit { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(didTriggerQuit)
        XCTAssertEqual(mockInstaller.installedPackageName, "WindowGear_0.2.0_darwin_arm64.dmg")

        // Now corrupt the expected checksum and verify installation is rejected before running installer
        let badSHA = String(repeating: "f", count: 64)
        MockUpdateURLProtocol.routes["https://mock.windowgear.test/checksums.txt"] = (
            200,
            Data("\(badSHA)  WindowGear_0.2.0_darwin_arm64.dmg\n".utf8)
        )
        let badInstaller = MockUpdateInstaller(canAutoInstall: true)
        var badQuitCalled = false
        let serviceBad = UpdateService(
            dataDirectoryURL: tempDir,
            apiURL: "https://mock.windowgear.test/releases/latest",
            currentVersion: "0.1.0",
            targetArch: "arm64",
            session: mockSession,
            installer: badInstaller,
            userDefaults: defaults,
            initialDelay: 0,
            periodicInterval: 0,
            triggerQuit: {
                badQuitCalled = true
            }
        )
        _ = await serviceBad.checkForUpdates(userInitiated: true)
        serviceBad.startDownloadAndInstall()
        for _ in 0..<40 {
            if serviceBad.status.state == .error { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(serviceBad.status.state, .error)
        XCTAssertTrue(serviceBad.status.lastError.contains("SHA-256"))
        XCTAssertFalse(badQuitCalled)
        XCTAssertNil(badInstaller.installedPackageName)
    }

    // MARK: - Appearance Mode & Theme Palette Tests

    func testAppearanceModeDefaultsPersistenceAndResolution() {
        let suiteName = "com.sunshow.windowgear.appearance-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is .system ("跟随系统")
        XCTAssertEqual(AppearanceMode.load(from: defaults), .system)

        // Round-trip save & load
        AppearanceMode.light.save(to: defaults)
        XCTAssertEqual(AppearanceMode.load(from: defaults), .light)

        AppearanceMode.dark.save(to: defaults)
        XCTAssertEqual(AppearanceMode.load(from: defaults), .dark)

        AppearanceMode.system.save(to: defaults)
        XCTAssertEqual(AppearanceMode.load(from: defaults), .system)

        // Unknown value falls back to .system
        defaults.set("unexpected_mode", forKey: AppearanceMode.userDefaultsKey)
        XCTAssertEqual(AppearanceMode.load(from: defaults), .system)

        // Resolution logic
        XCTAssertTrue(AppearanceMode.system.resolvedIsDark(systemIsDark: true))
        XCTAssertFalse(AppearanceMode.system.resolvedIsDark(systemIsDark: false))
        XCTAssertFalse(AppearanceMode.light.resolvedIsDark(systemIsDark: true))
        XCTAssertFalse(AppearanceMode.light.resolvedIsDark(systemIsDark: false))
        XCTAssertTrue(AppearanceMode.dark.resolvedIsDark(systemIsDark: true))
        XCTAssertTrue(AppearanceMode.dark.resolvedIsDark(systemIsDark: false))

        // NSAppearance mapping
        XCTAssertNil(AppearanceMode.system.nsAppearance)
        XCTAssertEqual(AppearanceMode.light.nsAppearance?.name, .aqua)
        XCTAssertEqual(AppearanceMode.dark.nsAppearance?.name, .darkAqua)
    }

    @MainActor
    func testThemePaletteContrastAndWorkspaceStoreThemeSwitching() {
        let lightSidebarRGB = ThemePalette.light.nsSidebarAndRailBackground.usingColorSpace(.deviceRGB)!
        let darkSidebarRGB = ThemePalette.dark.nsSidebarAndRailBackground.usingColorSpace(.deviceRGB)!
        XCTAssertGreaterThan(lightSidebarRGB.brightnessComponent, 0.85)
        XCTAssertLessThan(darkSidebarRGB.brightnessComponent, 0.25)

        let lightMatteRGB = ThemePalette.light.nsMatteBackground.usingColorSpace(.deviceRGB)!
        let darkMatteRGB = ThemePalette.dark.nsMatteBackground.usingColorSpace(.deviceRGB)!
        XCTAssertGreaterThan(lightMatteRGB.brightnessComponent, 0.85)
        XCTAssertLessThan(darkMatteRGB.brightnessComponent, 0.20)

        let store = WorkspaceStore(
            previewAppGroups: [],
            previewDiscoveredSections: [],
            previewLogicalGroups: [],
            previewAutoCaptureRules: [],
            selectedAppGroupID: nil,
            activeWindowID: nil,
            isWindowPickerPresented: true,
            overlayTab: .aboutAndUpdate,
            previewAppearanceMode: .light
        )
        XCTAssertFalse(store.effectiveIsDark)
        XCTAssertEqual(store.theme, .light)

        store.appearanceMode = .dark
        XCTAssertTrue(store.effectiveIsDark)
        XCTAssertEqual(store.theme, .dark)
    }

    // MARK: - Native Drag, Zero-Bitmap Chrome & Position Clamp Optimization Tests

    func testWindowServerPositionClampBoundaryHeuristic() {
        ScreenCoordinateConverter.refreshCachedScreens()
        let visibleScreens = ScreenCoordinateConverter.allVisibleScreensInQuartz()
        guard let primaryVisible = visibleScreens.first else {
            XCTFail("Expected at least one visible screen snapshot")
            return
        }

        // Normal interior window comfortably inside visible display -> false (skips redundant copyPosition AX IPC)
        let interiorRect = CGRect(
            x: primaryVisible.minX + 120,
            y: primaryVisible.minY + 90,
            width: min(900, primaryVisible.width - 160),
            height: min(620, primaryVisible.height - 140)
        )
        XCTAssertFalse(ScreenCoordinateConverter.mightHitWindowServerPositionClamp(interiorRect))

        // Pushed above top menu bar -> true (triggers clamp verification)
        let aboveMenuBarRect = CGRect(
            x: primaryVisible.minX + 120,
            y: primaryVisible.minY - 12,
            width: 800,
            height: 600
        )
        XCTAssertTrue(ScreenCoordinateConverter.mightHitWindowServerPositionClamp(aboveMenuBarRect))

        // Pushed way off all displays -> true
        let farOffscreenRect = CGRect(x: -50_000, y: 50_000, width: 900, height: 600)
        XCTAssertTrue(ScreenCoordinateConverter.mightHitWindowServerPositionClamp(farOffscreenRect))
    }

    @MainActor
    func testContainerWindowControllerFastOriginMoveAndDeduplication() {
        let store = WorkspaceStore(
            previewAppGroups: [],
            previewDiscoveredSections: [],
            previewLogicalGroups: [],
            previewAutoCaptureRules: [],
            selectedAppGroupID: nil,
            activeWindowID: nil,
            isWindowPickerPresented: true,
            overlayTab: .windowPicker
        )
        let controller = ContainerWindowController(store: store)
        guard let panel = controller.window else {
            XCTFail("Expected ContainerNSPanel instance")
            return
        }

        // Must allow explicit `NSWindow.performDrag(with:)` while blocking accidental background drag
        XCTAssertTrue(panel.isMovable)
        XCTAssertFalse(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.contentView?.mouseDownCanMoveWindow, false)

        let initialSize = panel.frame.size
        let targetOrigin = CGPoint(x: panel.frame.origin.x + 48, y: panel.frame.origin.y - 24)
        let movedFrame = CGRect(origin: targetOrigin, size: initialSize)

        store.beginInteractiveContainerTransform()
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: movedFrame)
        XCTAssertEqual(panel.frame.origin.x, targetOrigin.x, accuracy: 0.5)
        XCTAssertEqual(panel.frame.origin.y, targetOrigin.y, accuracy: 0.5)
        XCTAssertEqual(panel.frame.size.width, initialSize.width, accuracy: 0.5)
        XCTAssertEqual(panel.frame.size.height, initialSize.height, accuracy: 0.5)

        // Duplicate sub-pixel move is deduplicated cleanly
        let subPixelDuplicate = CGRect(
            x: targetOrigin.x + 0.1,
            y: targetOrigin.y - 0.1,
            width: initialSize.width,
            height: initialSize.height
        )
        store.updateInteractiveContainerMove(proposedContainerAppKitFrame: subPixelDuplicate)
        XCTAssertEqual(panel.frame.origin.x, targetOrigin.x, accuracy: 0.5)
        XCTAssertEqual(panel.frame.origin.y, targetOrigin.y, accuracy: 0.5)
        store.endInteractiveContainerTransform()
    }
}

private final class MockUpdateInstaller: UpdateInstalling, @unchecked Sendable {
    let canAutoInstall: Bool
    let appBundlePath: String? = "/Applications/WindowGear.app"
    private(set) var installedPackageName: String?

    init(canAutoInstall: Bool) {
        self.canAutoInstall = canAutoInstall
    }

    func cleanStaleArtifacts(updatesDir: URL) {}

    func installAndRestart(
        packageURL: URL,
        updatesDir: URL,
        triggerQuit: @escaping @MainActor @Sendable () -> Void
    ) async throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: packageURL.path))
        installedPackageName = packageURL.lastPathComponent
        await MainActor.run {
            triggerQuit()
        }
    }
}

private final class MockUpdateURLProtocol: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, Data)] = [:]

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let (statusCode, payload) = Self.routes[url.absoluteString],
              let resp = HTTPURLResponse(
                  url: url,
                  statusCode: statusCode,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Length": "\(payload.count)"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
