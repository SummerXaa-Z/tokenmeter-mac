import XCTest

final class ModelDetailUITests: XCTestCase {
    func testRangeRecoversFromEmptyStateAndCanReturnToIt() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=model-empty"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let empty = window.staticTexts["近 30 天暂无该模型明细"]
        XCTAssertTrue(empty.waitForExistence(timeout: 5))

        for _ in 0..<2 {
            window.radioButtons["90D"].click()
            XCTAssertTrue(window.staticTexts["近 90 天 Token"].waitForExistence(timeout: 5))
            XCTAssertTrue(window.staticTexts["2M"].exists)
            XCTAssertFalse(empty.exists)

            window.radioButtons["30D"].click()
            XCTAssertTrue(empty.waitForExistence(timeout: 5))
            XCTAssertFalse(window.staticTexts["2M"].exists)
        }
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }
}

final class QwenSourceHealthUITests: XCTestCase {
    func testMissingQwenSummaryShowsScopedHelpWhenReturningToTools() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-window", "--ui-smoke-scenario=qwen-missing"]
        app.launch()
        app.activate()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let scroll = window.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let hint = window.staticTexts["若使用 Qwen Code 0.x，请结束终端会话后刷新。"]
        func revealHint() -> Bool {
            for _ in 0..<3 {
                if hint.waitForExistence(timeout: 1) && hint.isHittable { return true }
                scroll.scroll(byDeltaX: 0, deltaY: -210)
            }
            return hint.exists && hint.isHittable
        }
        XCTAssertTrue(revealHint(), app.debugDescription)
        let sections = window.descendants(matching: .any)
        let dataSources = sections["TokenMeter.Settings.Section.数据来源"]
        let tools = sections["TokenMeter.Settings.Section.工具与维护"]
        XCTAssertTrue(dataSources.isHittable, app.debugDescription)
        dataSources.click()
        let hidden = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: hint)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        XCTAssertTrue(tools.isHittable, app.debugDescription)
        tools.click()
        XCTAssertTrue(revealHint(), app.debugDescription)
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }
}

final class StatusPopoverUITests: XCTestCase {
    func testRealStatusItemOpensClosesAndReopensPopover() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-popover"]
        app.launch()
        defer { app.terminate() }

        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Initial status item accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)
        let statusItem = app.descendants(matching: .any)["TokenMeter.StatusItem"].firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), app.debugDescription)
        let range = app.buttons["TokenMeter.Range.30D"]
        XCTAssertFalse(range.exists)
        for cycle in 0..<3 {
            statusItem.click()
            XCTAssertTrue(range.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(range.isHittable)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Real status popover open cycle \(cycle)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTAssertNotEqual(app.state, .notRunning)
            statusItem.click()
            let closed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: range)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
            XCTAssertNotEqual(app.state, .notRunning)
        }
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testRealStatusPopoverSettingsNavigationMenubarPickerAndRankingsFilter() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-popover"]
        app.launch()
        defer { app.terminate() }

        let statusItem = app.descendants(matching: .any)["TokenMeter.StatusItem"].firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), app.debugDescription)
        statusItem.click()

        let range = app.buttons["TokenMeter.Range.30D"]
        XCTAssertTrue(range.waitForExistence(timeout: 5), app.debugDescription)
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        let overviewScroll = popover.scrollViews.firstMatch
        XCTAssertTrue(overviewScroll.waitForExistence(timeout: 5), app.debugDescription)
        // NSPopover 外框包含系统 13pt 边框/箭头（402×626），内容滚动区精确为 376pt
        let panelFrame = overviewScroll.frame
        XCTAssertEqual(panelFrame.width, 376, accuracy: 2, "真实 popover 内容宽度应保持 376pt: \(panelFrame)")
        let contentMinX = panelFrame.minX + 13
        let contentMaxX = panelFrame.maxX - 13

        // 连续两次点击齿轮进设置页再返回，验证所有核心控件留在 376pt 边距内且原生菜单可用
        for attempt in 1...2 {
            let gear = popover.buttons["打开设置"].firstMatch
            XCTAssertTrue(gear.waitForExistence(timeout: 5), "第\(attempt)次未找到打开设置: \(app.debugDescription)")
            gear.click()

            let back = popover.buttons["返回上一页"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5), "第\(attempt)次未进入设置页: \(app.debugDescription)")
            let sections = popover.descendants(matching: .any)
            for name in ["返回上一页", "TokenMeter.Settings.Section.全部",
                         "TokenMeter.Settings.Section.工具与维护", "TokenMeter.Settings.Source.Codex"] {
                let item = sections[name].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 5), "第\(attempt)次缺少 \(name)")
                let frame = item.frame
                XCTAssertFalse(frame.isEmpty, "第\(attempt)次 \(name) 尺寸为空")
                XCTAssertGreaterThanOrEqual(frame.minX, contentMinX, "第\(attempt)次 \(name) 左越界: \(frame) vs \(panelFrame)")
                XCTAssertLessThanOrEqual(frame.maxX, contentMaxX, "第\(attempt)次 \(name) 右越界: \(frame) vs \(panelFrame)")
            }

            if attempt == 1 {
                let alertsChip = sections["TokenMeter.Settings.Section.菜单栏与提醒"].firstMatch
                XCTAssertTrue(alertsChip.waitForExistence(timeout: 5), app.debugDescription)
                alertsChip.click()

                let menubarPicker = popover.popUpButtons["TokenMeter.Settings.MenubarInfoMode"].firstMatch
                XCTAssertTrue(menubarPicker.waitForExistence(timeout: 5), "菜单栏显示应为原生 popUpButton: \(app.debugDescription)")
                let pickerFrame = menubarPicker.frame
                XCTAssertFalse(pickerFrame.isEmpty)
                XCTAssertGreaterThanOrEqual(pickerFrame.minX, contentMinX, "菜单栏选择器左越界: \(pickerFrame)")
                XCTAssertLessThanOrEqual(pickerFrame.maxX, contentMaxX, "菜单栏选择器右越界: \(pickerFrame)")

                menubarPicker.click()
                let tightestOption = app.menuItems["最紧绷额度"].firstMatch
                XCTAssertTrue(tightestOption.waitForExistence(timeout: 5), app.debugDescription)
                tightestOption.click()
                XCTAssertEqual(menubarPicker.value as? String, "最紧绷额度")

                menubarPicker.click()
                let allOption = app.menuItems["全部"].firstMatch
                XCTAssertTrue(allOption.waitForExistence(timeout: 5), app.debugDescription)
                allOption.click()
                XCTAssertEqual(menubarPicker.value as? String, "全部")

                let settingsShot = XCTAttachment(screenshot: app.screenshot())
                settingsShot.name = "Real popover settings menubar menu selected"
                settingsShot.lifetime = .keepAlways
                add(settingsShot)

                menubarPicker.click()
                let offOption = app.menuItems["关闭"].firstMatch
                XCTAssertTrue(offOption.waitForExistence(timeout: 5), app.debugDescription)
                offOption.click()
                XCTAssertEqual(menubarPicker.value as? String, "关闭")
            }

            back.click()
            XCTAssertTrue(range.waitForExistence(timeout: 5), "第\(attempt)次未能返回总览: \(app.debugDescription)")
        }

        // 在真实 popover 总览页滚至模型榜，验证模型榜来源菜单筛选与近期请求折叠区
        let scroll = popover.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let modelSourceFilter = popover.popUpButtons["TokenMeter.Rankings.ModelSourceFilter"].firstMatch
        for _ in 0..<8 {
            if modelSourceFilter.exists && modelSourceFilter.isHittable { break }
            scroll.scroll(byDeltaX: 0, deltaY: -220)
        }
        XCTAssertTrue(modelSourceFilter.waitForExistence(timeout: 5), "总览模型榜应显示来源菜单: \(app.debugDescription)")
        XCTAssertTrue(modelSourceFilter.isHittable, app.debugDescription)
        XCTAssertGreaterThanOrEqual(modelSourceFilter.frame.minX, contentMinX)
        XCTAssertLessThanOrEqual(modelSourceFilter.frame.maxX, contentMaxX)

        func rankingButton(containing text: String) -> XCUIElement {
            popover.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH 'TokenMeter.Rankings.ModelRow.' AND label CONTAINS %@", text)
            ).firstMatch
        }
        XCTAssertTrue(rankingButton(containing: "5.6M").waitForExistence(timeout: 5), "未筛选时应包含 Codex 5.6M 行: \(app.debugDescription)")
        modelSourceFilter.click()
        let claudeOption = app.menuItems["Claude"].firstMatch
        XCTAssertTrue(claudeOption.waitForExistence(timeout: 5), app.debugDescription)
        claudeOption.click()
        XCTAssertEqual(modelSourceFilter.value as? String, "Claude")
        let codexHidden = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: rankingButton(containing: "5.6M"))
        XCTAssertEqual(XCTWaiter.wait(for: [codexHidden], timeout: 5), .completed)
        XCTAssertTrue(rankingButton(containing: "2.8M").exists, "筛选 Claude 后应保留 Claude 2.8M 行")

        let rankingsShot = XCTAttachment(screenshot: app.screenshot())
        rankingsShot.name = "Real popover model rankings filtered to Claude"
        rankingsShot.lifetime = .keepAlways
        add(rankingsShot)

        modelSourceFilter.click()
        let allSourcesOption = app.menuItems["全部来源"].firstMatch
        XCTAssertTrue(allSourcesOption.waitForExistence(timeout: 5), app.debugDescription)
        allSourcesOption.click()
        XCTAssertTrue(rankingButton(containing: "5.6M").waitForExistence(timeout: 5))

        let disclosure = popover.disclosureTriangles["近期请求与事件明细"].firstMatch
        let scrollMinY = scroll.frame.minY + 12
        let scrollMaxY = scroll.frame.maxY - 12
        for _ in 0..<14 {
            if disclosure.exists {
                let f = disclosure.frame
                if f.minY >= scrollMinY && f.maxY <= scrollMaxY && disclosure.isHittable { break }
                if f.minY < scrollMinY {
                    scroll.scroll(byDeltaX: 0, deltaY: 140)
                    continue
                }
            }
            scroll.scroll(byDeltaX: 0, deltaY: -140)
        }
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5), "总览应包含近期请求与事件明细折叠区: \(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(disclosure.frame.minY, scrollMinY, "折叠区未滚入可视区: \(disclosure.frame) vs \(scroll.frame)")
        XCTAssertLessThanOrEqual(disclosure.frame.maxY, scrollMaxY, "折叠区未滚入可视区: \(disclosure.frame) vs \(scroll.frame)")
        // FullRowDisclosureStyle 支持点击整行文字中部直接展开，不再局限于左侧 13pt 三角
        disclosure.click()
        let activityTitle = popover.staticTexts["本地近期请求 / 事件"].firstMatch
        for _ in 0..<4 {
            if activityTitle.exists { break }
            scroll.scroll(byDeltaX: 0, deltaY: -140)
        }
        XCTAssertTrue(activityTitle.waitForExistence(timeout: 5), "展开折叠区后应展示本地近期请求 / 事件卡: \(app.debugDescription)")

        let activityShot = XCTAttachment(screenshot: app.screenshot())
        activityShot.name = "Real popover activity disclosure expanded"
        activityShot.lifetime = .keepAlways
        add(activityShot)
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }

    func testRealStatusPopoverLightAppearanceRendersCleanly() {
#if DEBUG
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-smoke-popover", "--ui-smoke-appearance=light"]
        app.launch()
        defer { app.terminate() }

        let statusItem = app.descendants(matching: .any)["TokenMeter.StatusItem"].firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10), app.debugDescription)
        statusItem.click()

        let range = app.buttons["TokenMeter.Range.30D"]
        XCTAssertTrue(range.waitForExistence(timeout: 5), app.debugDescription)
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        let overviewScroll = popover.scrollViews.firstMatch
        XCTAssertTrue(overviewScroll.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(overviewScroll.frame.width, 376, accuracy: 2, "浅色真弹窗内容宽度应保持 376pt: \(overviewScroll.frame)")

        let lightOverviewShot = XCTAttachment(screenshot: app.screenshot())
        lightOverviewShot.name = "Real popover light overview"
        lightOverviewShot.lifetime = .keepAlways
        add(lightOverviewShot)

        let gear = popover.buttons["打开设置"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 5), app.debugDescription)
        gear.click()
        let back = popover.buttons["返回上一页"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)

        let lightSettingsShot = XCTAttachment(screenshot: app.screenshot())
        lightSettingsShot.name = "Real popover light settings"
        lightSettingsShot.lifetime = .keepAlways
        add(lightSettingsShot)
#else
        XCTFail("UI interaction validation requires a Debug build")
#endif
    }
}
