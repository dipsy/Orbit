import XCTest

extension OrbitUITests {
    func testKeyboardAcrossDisplayChange() async throws {
        #if targetEnvironment(simulator) && compiler(>=6.4)
        if #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge {
            try open(true)
            login("SSH")
            XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
            app.buttons["Trust and connect"].tap()
            XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 8))
            app.buttons["Keyboard"].tap()
            let bar = app.buttons["hideTerminalKeyboard"]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            let width = app.windows.firstMatch.frame.width
            let original = hinge.angle
            app.typeText(original > .pi / 2 ? "duo-open\n" : "duo-cover\n")
            hinge.angle = .pi / 2
            try await Task.sleep(for: .seconds(2))
            XCTAssertTrue(bar.exists)
            snapshot("Keyboard in book")
            hinge.angle = original > .pi / 2 ? 0 : .pi
            try await Task.sleep(for: .seconds(2))
            XCTAssertNotEqual(width, app.windows.firstMatch.frame.width)
            XCTAssertTrue(bar.exists)
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            app.typeText(original > .pi / 2 ? "duo-cover\n" : "duo-open\n")
            snapshot("Keyboard after fold")
            bar.tap()
            XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 4))
            app.buttons["Disconnect"].tap()
        }
        #endif
    }

    func testTernSystemKeyboard() throws {
        try open(true)
        login("Tern")
        let keyboard = app.buttons["Keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Command"].waitForExistence(timeout: 3))
        snapshot("Tern keyboard")
        app.typeText(requestedPose == "open" ? "7" : "6")
        app.buttons["hideMacKeyboard"].tap()
        XCTAssertTrue(keyboard.wait(for: \.isHittable, toEqual: true, timeout: 4))
        app.buttons["Disconnect"].tap()
    }

    func testWorkspaceSystemKeyboard() throws {
        try open(true)
        login("OMP")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["startWorkspace"].waitForExistence(timeout: 8))
        app.buttons["startWorkspace"].tap()
        XCTAssertTrue(app.buttons["chatTerminal"].waitForExistence(timeout: 8))
        app.buttons["chatTerminal"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 8))
        app.buttons["Keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sessionKey.Control"].exists)
        app.typeText(requestedPose == "open" ? "duo-open\n" : "duo-cover\n")
        snapshot("Workspace keyboard")
        app.buttons["hideTerminalKeyboard"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].wait(for: \.isHittable, toEqual: true, timeout: 4))
        app.buttons["Back to workspaces"].tap()
        XCTAssertTrue(app.buttons["new.Shell"].waitForExistence(timeout: 6))
    }

    func testSystemLoginKeyboard() throws {
        try open(true)
        openConnection()
        tapService("SSH")
        let user = app.textFields["loginUser"]
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        user.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["moreSessionKeys"].exists)
        user.typeText("\n")
        XCTAssertTrue(app.secureTextFields["password"].exists)
        snapshot("Secure sign in")
        // Send to the focused responder to verify Next.
        app.typeText(fixturePassword + "\n")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["Terminal options"].waitForExistence(timeout: 8))
        app.buttons["Disconnect"].tap()
    }

    func testPortKeyboardDismissal() throws {
        try open()
        XCTAssertTrue(app.buttons["add"].waitForExistence(timeout: 6))
        app.buttons["add"].tap()
        XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5))
        func reveal(_ element: XCUIElement) {
            for _ in 0..<4 where !element.exists || !element.isHittable {
                let window = app.windows.firstMatch
                let from = window.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: 0.72))
                from.press(forDuration: 0.08, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.46, dy: 0.39)),
                           withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTAssertTrue(element.isHittable)
        }
        let ports = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Ports'")).firstMatch
        reveal(ports)
        ports.tap()
        let port = app.textFields["SSH"]
        reveal(port)
        port.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let done = app.buttons["dismissPortKeyboard"]
        XCTAssertTrue(done.waitForExistence(timeout: 4))
        snapshot("Port keyboard")
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
    }

    func testTerminalFindAndDirectory() throws {
        try open(true)
        login("SSH")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        let folder = app.staticTexts["terminalContext"]
        XCTAssertTrue(folder.wait(for: \.label, toEqual: "~/Projects/Orbit", timeout: 8))
        snapshot("Shell connected")
        app.buttons["Keyboard"].tap()
        app.typeText("fixture-change-folder\n")
        // Compact-height terminals hide the directory while the keyboard is docked.
        if !folder.exists && app.buttons["hideTerminalKeyboard"].exists {
            app.buttons["hideTerminalKeyboard"].tap()
        }
        XCTAssertTrue(folder.wait(for: \.label, toEqual: "~/Source Code", timeout: 5))
        app.buttons["findTerminal"].tap()
        let query = app.textFields["terminalQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["hideTerminalKeyboard"].exists)
        query.tap()
        query.typeText("Documents")
        app.buttons["Previous match"].tap()
        XCTAssertFalse(app.staticTexts["noTerminalMatch"].exists)
        snapshot("Shell find")
        query.typeText(" missing")
        XCTAssertTrue(app.staticTexts["noTerminalMatch"].waitForExistence(timeout: 3))
        app.buttons["closeTerminalFind"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 4))
        app.buttons["terminalTab"].tap()
        XCTAssertTrue(app.buttons["Appearance"].waitForExistence(timeout: 4))
        app.buttons["Appearance"].tap()
        revealEditorField(app.buttons["Ember"])
        XCTAssertTrue(app.buttons["Ember"].waitForExistence(timeout: 4))
        app.buttons["Ember"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 5))
        snapshot("Shell ember")
        app.buttons["Keyboard"].tap()
        app.typeText("size\n")
        app.buttons["hideTerminalKeyboard"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["connection.Studio"].waitForExistence(timeout: 5))
    }

    func testLiveSSH() throws {
        try open(true)
        login("SSH")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["Terminal options"].waitForExistence(timeout: 8))
        snapshot("Terminal")
        app.buttons["Keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let ctrl = app.buttons["sessionKey.Control"]
        XCTAssertTrue(ctrl.waitForExistence(timeout: 3))
        ctrl.tap()
        XCTAssertTrue(ctrl.isSelected)
        app.typeText("u")
        XCTAssertTrue(ctrl.wait(for: \.isSelected, toEqual: false, timeout: 3))
        app.keyboards.keys["s"].firstMatch.tap()
        app.typeText("ize\n")
        snapshot("Typing")
        app.buttons["hideTerminalKeyboard"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].wait(for: \.isHittable, toEqual: true, timeout: 3))
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["connection.Studio"].waitForExistence(timeout: 3))
    }
}
