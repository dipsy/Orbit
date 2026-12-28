import XCTest

extension OrbitUITests {
    private func openChat() throws {
        try open(true)
        login("OMP")
        if app.secureTextFields["password"].exists && app.keyboards.firstMatch.exists {
            app.typeText("\n")
        }
        guard app.buttons["Trust and connect"].waitForExistence(timeout: 10) else {
            snapshot("Trust prompt not available")
            XCTFail("Missing SSH confirmation. " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
            return
        }
        app.buttons["Trust and connect"].tap()
        let start = app.buttons["startWorkspace"]
        guard start.waitForExistence(timeout: 12) else {
            snapshot("Workspace not available")
            XCTFail("Could not open the OMP workspace. " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
            return
        }
        start.tap()
        XCTAssertTrue(app.buttons["chatTerminal"].waitForExistence(timeout: 9))
        guard app.descendants(matching: .any)["chatDraft"].firstMatch.waitForExistence(timeout: 9) else {
            snapshot("Chat not available")
            XCTFail("Could not open the chat. " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
            return
        }
    }

    private func sendChat(_ text: String) {
        let draft = app.descendants(matching: .any)["chatDraft"].firstMatch
        draft.tap()
        app.typeText(text)
        let send = app.buttons["chatSend"]
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        tapButton("chatSend")
    }

    func testNativeOMPChatAndTerminal() throws {
        try openChat()
        let tool = app.buttons["chatTool.read"]
        XCTAssertTrue(tool.waitForExistence(timeout: 5))
        snapshot("Orbit chat")
        tool.tap()
        snapshot("Orbit chat tool")
        tool.tap()
        let draft = app.descendants(matching: .any)["chatDraft"].firstMatch
        draft.tap()
        app.typeText("Keep draft")
        snapshot("Orbit chat composer")
        app.buttons["chatTerminal"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["terminalChat"].exists)
        app.buttons["terminalChat"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String, "Keep draft")
        app.buttons["chatSend"].tap()
        let reply = app.staticTexts["Готово. Проект восстановлен."].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        snapshot("Orbit chat response")
        app.buttons["Back to workspaces"].tap()
        let saved = app.buttons["workspace.Oh My Pi 1"]
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        saved.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
    }

    private func tapButton(_ id: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
        let candidate = app.buttons[id].firstMatch
        guard candidate.waitForExistence(timeout: timeout) else {
            snapshot("Missing " + id)
            XCTFail("No button "+id, file: file, line: line)
            return
        }
        candidate.tap()
    }

    func testChatModelContextAndHistory() throws {
        try openChat()
        snapshot("Chat with context")
        tapButton("chatContext")
        XCTAssertTrue(app.staticTexts["Переписка"].waitForExistence(timeout: 5))
        snapshot("Context breakdown")
        tapButton("closeChatSheet")
        tapButton("chatModel")
        XCTAssertTrue(app.buttons["chatEntry.studio/swift-pro"].waitForExistence(timeout: 5))
        snapshot("Model picker")
        tapButton("chatEntry.studio/swift-pro")
        tapButton("Сменить")
        XCTAssertTrue(app.buttons["chatModel"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["chatModel"].label.contains("swift-pro"))
        tapButton("chatModel")
        tapButton("chatEffort")
        tapButton("effort.high")
        tapButton("chatHistory")
        XCTAssertTrue(app.staticTexts["Сохранение проекта"].firstMatch.waitForExistence(timeout: 6))
        snapshot("OMP history")
        tapButton("renameCurrent")
        let name = app.descendants(matching: .any)["dialogName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        app.typeText(" Swift")
        tapButton("saveDialogName")
        XCTAssertTrue(app.buttons["chatHistory"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["chatHistory"].label.contains("Swift"))
    }

    func testChatQuestionAndPlan() throws {
        try openChat()
        sendChat("ask-test")
        tapButton("chatQuestion")
        tapButton("answer.0.1")
        snapshot("OMP question")
        tapButton("sendChatAnswer")
        XCTAssertTrue(app.staticTexts["Принято."].firstMatch.waitForExistence(timeout: 5))
        sendChat("plan-test")
        tapButton("chatReview")
        let feedback = app.descendants(matching: .any)["planFeedback"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        snapshot("OMP plan")
        let execute = app.buttons["review.execute"]
        XCTAssertTrue(execute.waitForExistence(timeout: 5))
        execute.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let cancel = app.alerts.buttons["Отмена"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        tapButton("review.save")
        let save = app.alerts.buttons["Сохранить"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["Запрос на сохранение отправлен"].waitForExistence(timeout: 5))
        feedback.tap()
        app.typeText("Add tests")
        tapButton("refinePlan")
        XCTAssertTrue(app.staticTexts["Уточню план."].firstMatch.waitForExistence(timeout: 5))
    }

    func testChatShortcutsFilesAndDiff() throws {
        try openChat()
        let input = app.descendants(matching: .any)["chatDraft"].firstMatch
        input.tap()
        app.typeText("/diff")
        tapButton("chatCommand./diff")
        snapshot("Git changes")
        tapButton("change.w:Model.swift")
        XCTAssertTrue(app.staticTexts["+let visible = true"].firstMatch.waitForExistence(timeout: 5))
        snapshot("Git patch")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tapButton("closeChatSheet")
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        input.tap()
        app.typeText("Read @Pro")
        tapButton("chatMention")
        tapButton("chatEntry.Views/Project List.swift")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue((input.value as? String)?.contains("Read @\"Views/Project List.swift\"") == true)
    }

    #if targetEnvironment(simulator)
    private func fileButton(_ names: [String]) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
    }

    private func confirmInPicker(_ button: XCUIElement) {
        // The iPad document browser can report a hittable button before finishing its layout.
        for _ in 0..<2 where button.exists {
            XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 6))
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if button.waitForNonExistence(timeout: 4) { return }
        }
    }

    private func saveDocumentForChat() throws -> String {
        try open(true)
        login("Files")
        if app.secureTextFields["password"].exists && app.keyboards.firstMatch.exists { app.typeText("\n") }
        tapButton("Trust and connect", timeout: 10)
        tapButton("file.Projects", timeout: 12)
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'file.OrbitDemo-'")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 6))
        let name = project.label
        project.tap()
        XCTAssertTrue(app.staticTexts["fileContents"].waitForExistence(timeout: 7))
        tapButton("exportFile")
        let save = fileButton(["Save", "Сохранить"])
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 10))
        confirmInPicker(save)
        XCTAssertTrue(app.buttons["exportFile"].wait(for: \.label, toEqual: "Saved to Files", timeout: 15))
        app.terminate()
        return name
    }

    func testChatDocumentPickerRoundTrip() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ORBIT_FILES_QA"] == "1",
                          "Use a dedicated simulator for the system Files picker.")
        let name = try saveDocumentForChat()
        try openChat()
        tapButton("chatTools")
        snapshot("Add to chat")
        tapButton("pickChatDocuments")
        let source = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 12))
        let choose = fileButton(["Open", "Открыть"])
        let remove = app.buttons["removeDocument." + name]
        source.tap()
        if choose.waitForExistence(timeout: 3) {
            if !choose.wait(for: \.isEnabled, toEqual: true, timeout: 3), source.isHittable, !remove.exists {
                source.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.32)).tap()
            }
            if !remove.exists {
                confirmInPicker(choose)
            }
        }
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        snapshot("File in draft")
        tapButton("previewDocument." + name)
        XCTAssertTrue(app.staticTexts["fileContents"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["fileContents"].label.contains("Hello, Orbit!"))
        tapButton("Done")
        tapButton("chatSend")
        XCTAssertTrue(app.buttons["sendDocuments"].waitForExistence(timeout: 6))
        snapshot("Review documents")
        tapButton("cancelDocumentReview")
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        tapButton("chatSend")
        tapButton("sendDocuments")
        let sent = app.descendants(matching: .any)["sentDocument." + name].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 12))
        XCTAssertFalse(remove.exists)
        XCTAssertTrue(app.staticTexts["Готово. Проект восстановлен."].firstMatch.waitForExistence(timeout: 8))
        snapshot("Document sent")
        tapButton("Back to workspaces")
        tapButton("workspace.Oh My Pi 1")
        XCTAssertTrue(sent.waitForExistence(timeout: 8))
    }

    private func enableChatAlerts() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ORBIT_ALERT_QA"] == "1",
                          "Only grant notifications in a dedicated simulator.")
        try openChat()
        let input = app.descendants(matching: .any)["chatDraft"].firstMatch
        input.tap()
        app.typeText("/alerts")
        tapButton("chatCommand./alerts")
        let enabled = app.switches["chatAlertsEnabled"].switches.firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 6))
        enabled.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        let isOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: enabled)
        XCTAssertEqual(XCTWaiter.wait(for: [isOn], timeout: 5), .completed)
        snapshot("Local chat alerts")
        tapButton("closeChatSheet")
    }

    func testChatLocalAlerts() throws {
        try enableChatAlerts()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        sendChat("ask-test")
        let banner = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "OMP ждёт вашего ответа")).firstMatch
        let shown = banner.waitForExistence(timeout: 18)
        snapshot("Chat waiting event")
        XCTAssertTrue(shown)
        tapButton("chatQuestion")
        tapButton("answer.0.1")
        tapButton("sendChatAnswer")
        let completed = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Ответ готов")).firstMatch
        let shownAgain = completed.waitForExistence(timeout: 18)
        snapshot("Chat completion event")
        XCTAssertTrue(shownAgain)
    }
    func testChatAlertOnReturn() throws {
        try enableChatAlerts()
        sendChat("resume-test")
        XCTAssertTrue(app.buttons["chatStop"].waitForExistence(timeout: 7))
        app.terminate()
        app.launch()
        login("OMP")
        if app.secureTextFields["password"].exists && app.keyboards.firstMatch.exists { app.typeText("\n") }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Ответ готов")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 18))
        XCTAssertTrue(app.staticTexts["Ответ после возвращения."].firstMatch.waitForExistence(timeout: 5))
        snapshot("Completion after return")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 14))
        tapButton("Back to workspaces")
        tapButton("workspace.Oh My Pi 1")
        XCTAssertTrue(app.staticTexts["Ответ после возвращения."].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(banner.waitForExistence(timeout: 3))
    }
    #endif

    func testChatStartingNewDialog() throws {
        try openChat()
        tapButton("chatHistory")
        tapButton("newDialog")
        tapButton("Начать")
        XCTAssertTrue(app.buttons["chatHistory"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["chatHistory"].label.contains("Oh My Pi 2"))
        tapButton("Back to workspaces")
        XCTAssertTrue(app.buttons["workspace.Oh My Pi 1"].waitForExistence(timeout: 7))
        XCTAssertTrue(app.buttons["workspace.Oh My Pi 2"].exists)
    }

    func testNativeOMPQueueAndStop() throws {
        try openChat()
        sendChat("hold-test")
        let stop = app.buttons["chatStop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        sendChat("in queue")
        let queue = app.alerts.buttons["В очередь"]
        XCTAssertTrue(queue.waitForExistence(timeout: 4))
        queue.tap()
        XCTAssertTrue(app.staticTexts["Сообщение в очереди"].firstMatch.waitForExistence(timeout: 4))
        stop.tap()
        let confirm = app.alerts.buttons["Остановить"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Ответ остановлен"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["chatSend"].exists)
    }

    func testNativeOMPApprovals() throws {
        try openChat()
        for (button, answer) in [("chatDeny", "Отклонено."), ("chatAllowOnce", "Подтверждено.")] {
            sendChat("approval-test")
            let review = app.buttons["reviewApproval"]
            XCTAssertTrue(review.waitForExistence(timeout: 7))
            review.tap()
            let visible = app.buttons[button].waitForExistence(timeout: 4)
            snapshot("Orbit approval")
            XCTAssertTrue(visible, app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " "))
            app.buttons[button].tap()
            XCTAssertTrue(app.staticTexts[answer].firstMatch.waitForExistence(timeout: 6))
        }
    }
}
