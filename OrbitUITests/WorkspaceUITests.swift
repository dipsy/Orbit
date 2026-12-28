import XCTest

extension OrbitUITests {
    func testOMPShortcut() throws {
        try open(true)
        openConnection()
        let omp = app.buttons["connect.OMP"]
        XCTAssertGreaterThan(omp.frame.minY, app.buttons["connect.Tern"].frame.minY)
        app.buttons["route.Local"].tap()
        omp.tap()
        signIn()
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 7))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["startWorkspace"].waitForExistence(timeout: 8))
        snapshot("OMP shortcut")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["new.Oh My Pi"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Back to workspaces"].exists)
    }

    func testOMPShortcutShowsMissingTools() throws {
        try open(true)
        openConnection()
        tapService("OMP")
        let user = app.textFields["loginUser"]
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        user.tap()
        user.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "bare")
        signIn()
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 7))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.staticTexts["Oh My Pi is missing"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["tmux is missing"].exists)
        XCTAssertFalse(app.buttons["startWorkspace"].exists)
        snapshot("Missing tools")
        app.buttons["install.tmux"].tap()
        XCTAssertTrue(app.alerts.buttons["Install"].waitForExistence(timeout: 3))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["tmux is missing"].exists)
    }

    func testTernWorkspacesAndScreenHandoff() async throws {
        // Restore a known orientation after rotating through the workspace layouts.
        if XCUIDevice.shared.orientation == .unknown { XCUIDevice.shared.orientation = .portrait }
        try open(true)
        XCTAssertTrue(app.buttons["connection.Studio"].waitForExistence(timeout: 6))
        snapshot("Mac library")
        app.buttons["Computer options"].tap()
        app.buttons["sshWorkspaces"].tap()
        signIn()
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 7))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["new.Shell"].waitForExistence(timeout: 7))
        snapshot("SSH Workspaces")
        app.buttons["new.Oh My Pi"].tap()
        XCTAssertTrue(app.buttons["Browse host models"].waitForExistence(timeout: 4))
        app.buttons["Browse host models"].tap()
        let model = app.buttons.containing(.staticText, identifier: "Studio model").firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 7))
        model.tap()
        XCTAssertTrue(app.buttons["startWorkspace"].waitForExistence(timeout: 4))
        snapshot("OMP")
        app.buttons["startWorkspace"].tap()
        XCTAssertTrue(app.buttons["Back to workspaces"].waitForExistence(timeout: 8))
        app.buttons["chatTerminal"].tap()
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 6))
        try await resizeSession("Workspace", control: "Back to workspaces")
        app.buttons["Keyboard"].tap()
        app.typeText("size\n")
        snapshot("Workspace terminal")
        app.buttons["Back to workspaces"].tap()
        let workspace = app.buttons["workspace.Oh My Pi 1"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        snapshot("Running workspaces")
        workspace.tap()
        XCTAssertTrue(app.buttons["chatTerminal"].waitForExistence(timeout: 6))
        app.buttons["chatTerminal"].tap()
        XCTAssertTrue(app.buttons["Show in Tern on Mac"].waitForExistence(timeout: 6))
        app.buttons["Show in Tern on Mac"].tap()
        signInToScreen(trusted: true)
        XCTAssertTrue(app.buttons["Session controls"].waitForExistence(timeout: 8))
        app.buttons["Session controls"].tap()
        let returnToWorkspace = app.buttons["toWorkspaces"]
        XCTAssertTrue(app.navigationBars["Session controls"].waitForExistence(timeout: 5))
        revealEditorField(returnToWorkspace)
        returnToWorkspace.tap()
        XCTAssertTrue(app.buttons["Back to workspaces"].waitForExistence(timeout: 6))
        app.buttons["Back to workspaces"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["resume.Screen"].waitForExistence(timeout: 4))
    }

    func testStencilTernOpensOnMac() async throws {
        try open(true)
        login("Tern")
        XCTAssertTrue(app.buttons["Session controls"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["new.Shell"].exists)
        try await resizeSession("Tern", control: "Session controls")
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["connection.Studio"].waitForExistence(timeout: 5))
    }

    func testOMPResumesAfterRelaunch() throws {
        try open(true)
        login("OMP")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["startWorkspace"].waitForExistence(timeout: 8))
        app.buttons["startWorkspace"].tap()
        XCTAssertTrue(app.buttons["Back to workspaces"].waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        login("OMP")
        XCTAssertTrue(app.buttons["Back to workspaces"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["startWorkspace"].exists)
    }

    func testNativeOMPInTern() throws {
        try open(true)
        login("OMP")
        XCTAssertTrue(app.buttons["Trust and connect"].waitForExistence(timeout: 8))
        app.buttons["Trust and connect"].tap()
        XCTAssertTrue(app.buttons["startWorkspace"].waitForExistence(timeout: 8))
        let native = app.switches["nativeAgent"].switches.firstMatch
        XCTAssertTrue(native.waitForExistence(timeout: 4))
        XCTAssertEqual(native.value as? String, "0")
        native.tap()
        XCTAssertEqual(native.value as? String, "1")
        app.buttons["startWorkspace"].tap()
        signInToScreen(trusted: true)
        XCTAssertTrue(app.buttons["Session controls"].waitForExistence(timeout: 10))
        app.buttons["Disconnect"].tap()
    }
}
