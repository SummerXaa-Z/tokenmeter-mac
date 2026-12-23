import XCTest

final class ActivityUITests: XCTestCase {
    private static let expectedPanelWidth: CGFloat = 376

    func testActivityInteractiveCascadingFiltersResetAndModelDrillDown() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=activity"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(window.frame.width, Self.expectedPanelWidth, accuracy: 2)

        let sourceFilter = window.popUpButtons["TokenMeter.Activity.SourceFilter"].firstMatch
        XCTAssertTrue(sourceFilter.waitForExistence(timeout: 5), app.debugDescription)
        func row(containing text: String) -> XCUIElement {
            window.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        XCTAssertTrue(row(containing: "opus-5-5").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row(containing: "gpt-5.4 (xhigh)").exists)
        XCTAssertTrue(row(containing: "openai/gpt-5").exists)
        XCTAssertTrue(row(containing: "custom-relay/private-coder-preview-x").exists)

        // 1. 来源筛选 -> OpenCode，级联展示上游供应商菜单并隐藏其他来源记录
        sourceFilter.click()
        let openCodeItem = app.menuItems["OpenCode"].firstMatch
        XCTAssertTrue(openCodeItem.waitForExistence(timeout: 5), app.debugDescription)
        openCodeItem.click()
        XCTAssertEqual(sourceFilter.value as? String, "OpenCode")

        let opusHidden = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: row(containing: "opus-5-5"))
        XCTAssertEqual(XCTWaiter.wait(for: [opusHidden], timeout: 5), .completed)
        XCTAssertTrue(row(containing: "openai/gpt-5").exists)
        XCTAssertTrue(row(containing: "custom-relay/private-coder-preview-x").exists)

        // 2. 上游供应商筛选 -> openai，只保留 openai/gpt-5
        let providerFilter = window.popUpButtons["TokenMeter.Activity.ProviderFilter"].firstMatch
        XCTAssertTrue(providerFilter.waitForExistence(timeout: 5), app.debugDescription)
        providerFilter.click()
        let openaiItem = app.menuItems["openai"].firstMatch
        XCTAssertTrue(openaiItem.waitForExistence(timeout: 5), app.debugDescription)
        openaiItem.click()
        XCTAssertEqual(providerFilter.value as? String, "openai")

        let relayHidden = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: row(containing: "custom-relay/private-coder-preview-x"))
        XCTAssertEqual(XCTWaiter.wait(for: [relayHidden], timeout: 5), .completed)
        XCTAssertTrue(row(containing: "openai/gpt-5").exists)

        // 3. 点击重置，恢复全部来源与记录
        let reset = window.buttons["TokenMeter.Activity.ResetFilter"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 5), app.debugDescription)
        reset.click()
        XCTAssertTrue(row(containing: "opus-5-5").waitForExistence(timeout: 5))
        XCTAssertTrue(row(containing: "custom-relay/private-coder-preview-x").exists)

        // 4. 点击首行（Claude opus-5-5），验证模型下钻回调触发
        let firstRow = window.buttons["TokenMeter.Activity.Row.0"].firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5), app.debugDescription)
        firstRow.click()
        let drilldown = window.staticTexts["TokenMeter.Activity.DrilldownTarget"].firstMatch
        XCTAssertTrue(drilldown.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(drilldown.value as? String, "已下钻: Claude / opus-5-5")
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testActivityLongNamesControlsStayInsidePanelWidthAndTruncationBannerStaysAccurate() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=activity-long-names"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        let windowFrame = window.frame
        XCTAssertEqual(windowFrame.width, Self.expectedPanelWidth, accuracy: 2, "宿主窗口被超长名称撑宽: \(windowFrame)")
        let contentMinX = windowFrame.minX + 13
        let contentMaxX = windowFrame.maxX - 13

        let popUps: [(id: String, maxWidth: CGFloat)] = [
            ("TokenMeter.Activity.SourceFilter", 122),
            ("TokenMeter.Activity.ProviderFilter", 132),
            ("TokenMeter.Activity.ModelFilter", 162),
        ]
        for expected in popUps {
            let item = window.popUpButtons[expected.id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "缺少控件 \(expected.id): \(app.debugDescription)")
            let frame = item.frame
            XCTAssertFalse(frame.isEmpty, "控件尺寸为空: \(expected.id)")
            XCTAssertGreaterThanOrEqual(frame.minX, contentMinX, "\(expected.id) 左越界: \(frame) vs \(windowFrame)")
            XCTAssertLessThanOrEqual(frame.maxX, contentMaxX, "\(expected.id) 右越界: \(frame) vs \(windowFrame)")
            XCTAssertLessThanOrEqual(frame.width, expected.maxWidth, "\(expected.id) 超出最大宽度 \(expected.maxWidth): \(frame)")
        }

        for buttonID in ["TokenMeter.Activity.ResetFilter", "导出近期明细 CSV"] {
            let button = window.buttons[buttonID].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), "缺少按钮 \(buttonID): \(app.debugDescription)")
            let frame = button.frame
            XCTAssertFalse(frame.isEmpty, buttonID)
            XCTAssertGreaterThanOrEqual(frame.minX, contentMinX, "\(buttonID) 左越界: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, contentMaxX, "\(buttonID) 右越界: \(frame)")
        }

        // 检查滚动区内全部可见文本/按钮/下拉菜单均不越出面板 14pt 页边距
        let scroll = window.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let checked = scroll.staticTexts.allElementsBoundByIndex
            + scroll.buttons.allElementsBoundByIndex
            + scroll.popUpButtons.allElementsBoundByIndex
        XCTAssertGreaterThan(checked.count, 10)
        for element in checked {
            let frame = element.frame
            guard !frame.isEmpty, frame.minY >= windowFrame.minY, frame.maxY <= windowFrame.maxY else { continue }
            XCTAssertGreaterThanOrEqual(
                frame.minX, contentMinX,
                "元素左越界: id=\(element.identifier) label=\(element.label) frame=\(frame) window=\(windowFrame)")
            XCTAssertLessThanOrEqual(
                frame.maxX, contentMaxX,
                "元素右越界: id=\(element.identifier) label=\(element.label) frame=\(frame) window=\(windowFrame)")
        }

        // 截断提示始终反映源实际保留的 200/245 条，而非筛选后的匹配数 1
        let bannerPredicate = NSPredicate(format: "value CONTAINS 'OpenCode 仅保留最近 200/245 条'")
        let banner = window.staticTexts.matching(bannerPredicate).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "截断提示应显示 200/245: \(app.debugDescription)")
        XCTAssertTrue(window.staticTexts["样本记录"].exists)
        XCTAssertTrue(window.staticTexts["1"].exists)

        // 点击重置后：样本记录由 1 变为 200，截断提示仍保持 200/245
        window.buttons["TokenMeter.Activity.ResetFilter"].firstMatch.click()
        XCTAssertTrue(window.staticTexts["200"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(banner.exists)
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testSingleSourceLockedActivityHidesSourcePickerAndStaysInsidePanelWidth() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=activity-locked"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        let windowFrame = window.frame
        XCTAssertEqual(windowFrame.width, Self.expectedPanelWidth, accuracy: 2)
        let contentMinX = windowFrame.minX + 13
        let contentMaxX = windowFrame.maxX - 13

        let providerFilter = window.popUpButtons["TokenMeter.Activity.ProviderFilter"].firstMatch
        let modelFilter = window.popUpButtons["TokenMeter.Activity.ModelFilter"].firstMatch
        XCTAssertTrue(providerFilter.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(modelFilter.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(window.popUpButtons["TokenMeter.Activity.SourceFilter"].exists, "单来源锁定模式不应渲染多余来源菜单")
        XCTAssertFalse(window.buttons["TokenMeter.Activity.ResetFilter"].exists, "未额外筛选时不应误显重置按钮")

        for (item, maxWidth) in [(providerFilter, CGFloat(132)), (modelFilter, CGFloat(162))] {
            let frame = item.frame
            XCTAssertFalse(frame.isEmpty)
            XCTAssertGreaterThanOrEqual(frame.minX, contentMinX)
            XCTAssertLessThanOrEqual(frame.maxX, contentMaxX)
            XCTAssertLessThanOrEqual(frame.width, maxWidth, "\(item.identifier) frame=\(frame)")
        }
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testSourcePeriodPickersHideClippedLabelAndStayInsidePanelWidth() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=source-period-pickers"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        let windowFrame = window.frame
        XCTAssertEqual(windowFrame.width, Self.expectedPanelWidth, accuracy: 2)
        let contentMinX = windowFrame.minX + 13
        let contentMaxX = windowFrame.maxX - 13

        let allElements = window.descendants(matching: .any)
        for id in ["TokenMeter.Source.APICost.Period", "TokenMeter.Source.Compare.Period"] {
            let picker = allElements[id].firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "缺少分段选择器 \(id): \(app.debugDescription)")
            let frame = picker.frame
            XCTAssertFalse(frame.isEmpty, id)
            XCTAssertLessThanOrEqual(frame.width, 114, "\(id) frame=\(frame)")
            XCTAssertGreaterThanOrEqual(frame.minX, contentMinX, "\(id) 左越界: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, contentMaxX, "\(id) 右越界: \(frame)")
        }

        // .labelsHidden() 生效：不应渲染外置「周期」静态文本标签导致窄列竖条裁切
        XCTAssertFalse(window.staticTexts["周期"].exists, "不应出现外置「周期」静态文本标签")
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testAntigravityQuotaGroupsAndOrderStayInsidePanelWidth() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=antigravity-quota"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        let windowFrame = window.frame
        XCTAssertEqual(windowFrame.width, Self.expectedPanelWidth, accuracy: 2)
        let contentMinX = windowFrame.minX + 13
        let contentMaxX = windowFrame.maxX - 13

        let geminiGroup = window.staticTexts["Gemini Models"].firstMatch
        let partnerGroup = window.staticTexts["Claude and GPT models"].firstMatch
        XCTAssertTrue(geminiGroup.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(partnerGroup.exists, app.debugDescription)
        XCTAssertTrue(window.staticTexts["84%"].exists, app.debugDescription)
        XCTAssertTrue(window.staticTexts["72%"].exists, app.debugDescription)
        XCTAssertTrue(window.staticTexts["100%"].exists, app.debugDescription)

        // 校验短窗（5小时）排在周窗前，且全部可见文字不越出面板页边距
        let fiveHour = window.staticTexts["5小时"].firstMatch
        let weekly = window.staticTexts["周"].firstMatch
        XCTAssertTrue(fiveHour.exists && weekly.exists)
        XCTAssertLessThan(fiveHour.frame.minY, weekly.frame.minY, "5小时窗口应排在周窗口之上")

        let scroll = window.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        for text in scroll.staticTexts.allElementsBoundByIndex {
            let frame = text.frame
            guard !frame.isEmpty, frame.minY >= windowFrame.minY, frame.maxY <= windowFrame.maxY else { continue }
            XCTAssertGreaterThanOrEqual(frame.minX, contentMinX, "Antigravity 额度文本左越界: \(text.value ?? "") \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, contentMaxX, "Antigravity 额度文本右越界: \(text.value ?? "") \(frame)")
        }
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }
}
