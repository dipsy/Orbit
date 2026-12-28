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
        app.buttons["chatSend"].tap()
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
