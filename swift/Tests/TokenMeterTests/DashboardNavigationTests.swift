import SwiftUI
import XCTest
@testable import TokenMeter

final class DashboardNavigationTests: XCTestCase {
    @MainActor
    func testSettingsControlsStayInsidePanelOnRepeatedGearNavigation() async throws {
        let state = AppState()
        state.codexEnabled = true
        let host = NSHostingController(rootView: RootView().environmentObject(state))
        let panel = NSRect(x: 0, y: 0, width: Theme.panelWidth, height: Theme.panelHeight)
        let window = NSWindow(contentRect: panel, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        // 在同一个宿主中按齿轮和返回键，直接挂载 SettingsView 会跳过页面切换。
        func find(_ name: String, in node: AnyObject) -> AnyObject? {
            if node.accessibilityLabel?() == name || node.accessibilityIdentifier?() == name { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(name, in: child as AnyObject) { return match }
            }
            return nil
        }

        func press(_ label: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while find(label, in: host.view) == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let button = try XCTUnwrap(find(label, in: host.view), label)
            XCTAssertEqual(button.accessibilityPerformPress?(), true, label)
            // 等 RootView 的 0.18s 淡入结束，避免量到两页共存的中间帧。
            try await Task.sleep(for: .milliseconds(300))
        }

        // 宿主始终是 420pt。检查子控件仍在 14pt 页边距内，给像素取整留 1pt。
        let content = panel.insetBy(dx: 14 - 1, dy: 0)
        for attempt in 1...2 {
            try await press("打开设置")
            for name in ["返回上一页", "TokenMeter.Settings.Section.全部",
                         "TokenMeter.Settings.Section.工具与维护", "TokenMeter.Settings.Source.Codex"] {
                let item = try XCTUnwrap(find(name, in: host.view), name)
                let frame = try XCTUnwrap(item.accessibilityFrame?())
                let local = host.view.convert(window.convertFromScreen(frame), from: nil)
                XCTAssertFalse(local.isEmpty)
                XCTAssertTrue(content.contains(local), "第\(attempt)次，\(name) \(local)")
            }
            try await press("返回上一页")
        }
    }

    func testSettingsReturnsToSourceRatherThanOverview() {
        var navigation = DashboardNavigation()
        navigation.open(.source(.codex))
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.codex])
        XCTAssertEqual(navigation.current, .source(.codex))
    }

    func testRepeatedSettingsRouteKeepsOriginalOrigin() {
        var navigation = DashboardNavigation()
        navigation.open(.source(.claude))
        navigation.open(.settings)
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.claude])
        XCTAssertEqual(navigation.current, .source(.claude))
    }

    func testDisablingOriginSourceFallsBackWithoutDeletingItsHistory() {
        var navigation = DashboardNavigation()
        navigation.open(.source(.kimi))
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.codex])
        XCTAssertEqual(navigation.current, .dashboard)
    }

    func testOverviewAndIndependentPlatformHaveCorrectReturnTargets() {
        var navigation = DashboardNavigation()
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [])
        XCTAssertEqual(navigation.current, .dashboard)
        navigation.open(.source(.deepseek))
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.deepseek])
        XCTAssertEqual(navigation.current, .source(.deepseek))
    }

    func testNewEntryReplacesPreviousSettingsOrigin() {
        var navigation = DashboardNavigation()
        navigation.open(.source(.codex))
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.codex])
        navigation.open(.source(.claude))
        navigation.open(.settings)
        navigation.leaveSettings(enabledProviders: [.claude])
        XCTAssertEqual(navigation.current, .source(.claude))
    }
}
