import SwiftUI
import XCTest
@testable import TokenMeter

final class DashboardNavigationTests: XCTestCase {
    @MainActor
    func testSettingsControlsStayInsidePanelOnRepeatedGearNavigation() async throws {
        // 真实点击齿轮/返回与原生「菜单栏显示」菜单、逐控件 AX 边界由
        // TokenMeterUITests.StatusPopoverUITests.testRealStatusPopoverSettingsNavigationMenubarPickerAndRankingsFilter
        // 在真实 macOS 菜单栏 popover 中验证；此处在无头单元测试内锁死 420pt 视口不被设置页撑宽。
        let state = AppState()
        state.codexEnabled = true
        let reader = HistorySnapshotReader(initial: .init(), read: { .init() })
        let expected = NSSize(width: Theme.panelWidth, height: Theme.panelHeight)
        let host = DebugUIRenderHarness.makeViewportHost(
            SettingsView(onBack: {})
                .environmentObject(state)
                .environmentObject(reader),
            height: expected.height
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: expected),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }

        func collectViews(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(collectViews)
        }
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.size, expected)
            XCTAssertEqual(window.contentRect(forFrameRect: window.frame).size, expected)
            for subview in collectViews(host) {
                XCTAssertLessThanOrEqual(subview.frame.width, Theme.panelWidth + 1,
                                         "设置页子视图越出 420pt: \(type(of: subview)) \(subview.frame)")
            }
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
