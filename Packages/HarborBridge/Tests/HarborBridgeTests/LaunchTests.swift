import Foundation
import XCTest
@testable import HarborBridge

final class LaunchTests: XCTestCase {
    func testDirectAndTernSurfaces() throws {
        XCTAssertEqual(try AgentLaunch().arguments, ["omp"])
        XCTAssertEqual(try AgentLaunch(surface: .ternPlain, resume: .latest).arguments,
                       ["tern", "plain", "omp", "--continue"])
        let app = try AgentLaunch(surface: .ternDesktop, model: "studio/local")
        XCTAssertEqual(app.arguments, ["tern", "-e", "omp", "--model", "studio/local"])
        XCTAssertThrowsError(try AgentWorkspace().create(app))
    }

    func testFreshChatAndStoredConversationUseDistinctArguments() throws {
        let id = UUID()
        let fresh = try AgentLaunch(surface: .terminal, directory: "~/Demo", resume: .fresh(id))
        let saved = try AgentLaunch(surface: .terminal, directory: "~/Demo", resume: .identifier(id.uuidString.lowercased()))
        XCTAssertEqual(fresh.arguments, ["omp", "--session-id", id.uuidString.lowercased()])
        XCTAssertEqual(saved.arguments, ["omp", "--resume", id.uuidString.lowercased()])
    }

    func testResumeLastAndHandoff() throws {
        let launch = try AgentLaunch(model: "local/family/a:1", handoff: "provider/b", resume: .picker)
        XCTAssertEqual(launch.arguments, ["omp", "--model", "local/family/a:1", "--prewalk",
                                          "--prewalk-into=provider/b", "--resume"])
        XCTAssertEqual(try AgentLaunch(resume: .identifier("abcd-1234")).arguments,
                       ["omp", "--resume", "abcd-1234"])
    }

    func testRejectsUnsupportedFields() throws {
        for item in ["--model", "name with space", "abc\ndef", String(repeating: "x", count: 201)] {
            XCTAssertThrowsError(try AgentLaunch(model: item))
            XCTAssertThrowsError(try AgentLaunch(handoff: item))
        }
        for id in ["", "--continue", "a/b", "bad\u{0}id"] {
            XCTAssertThrowsError(try AgentLaunch(resume: .identifier(id)))
        }
        for directory in ["", "relative", "~someone", "/tmp/first\nsecond"] {
            XCTAssertThrowsError(try AgentLaunch(directory: directory))
        }
    }

    func testParsesCatalogWithBannersAndDuplicateRows() throws {
        let json = #"""
        login {ready}
        {"models":[{},{"kind":"chat","provider":"q","selector":"a/b","name":"One"},{"kind":"chat","provider":"q","selector":"a/b","name":"Two"},{"kind":"image","provider":"q","selector":"a/c","name":"Other"}]}
        """#
        let models = try OmpModel.parse(Data(json.utf8))
        XCTAssertEqual(models.map(\.id), ["a/b"])
        XCTAssertEqual(models.first?.name, "One")
        XCTAssertThrowsError(try OmpModel.parse(Data("missing output".utf8)))
        XCTAssertTrue(try OmpModel.parse(Data(#"{"models":[]}"#.utf8)).isEmpty)
    }

    func testReconnectContainsOnlyAnExactAttach() throws {
        let workspace = AgentWorkspace()
        let create = try workspace.create(AgentLaunch(model: "test/one"))
        XCTAssertTrue(create.contains("new-session -d"))
        XCTAssertTrue(create.contains("orbit-omp"))
        XCTAssertTrue(workspace.attach.contains("attach-session -t '=\(workspace.name)'"))
        XCTAssertFalse(workspace.attach.contains("new-session"))
        XCTAssertFalse(workspace.attach.contains("--model"))
        XCTAssertFalse(workspace.attach.contains(" -d "))
    }

    #if os(macOS)
    // Use stand-ins for the installed commands.
    private func run(_ script: String, at root: URL) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = [
            "PATH": root.path + ":/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
            "TMUX_TMPDIR": root.path, "TERM": "xterm-256color", "SHELL": "/bin/sh",
            "HOME": root.path, "LC_ALL": "en_US.UTF-8"
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }

    private func setupHome() throws -> URL {
        let base = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("orbit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        for tool in ["omp", "tern"] {
            let file = base.appendingPathComponent(tool)
            let script = """
            #!/bin/sh
            printf '%s\\n' "$PWD" "$@" > "$HOME/args"
            printf 'start\\n' >> "$HOME/count"
            if [ -n "$TMUX" ]; then exec /bin/sleep 15; fi
            """
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        return base
    }

    func testInstallPlansParseAndRejectUnverifiedDownloads() throws {
        for tool in WorkspaceTool.allCases {
            let task = WorkspaceCommand.install(tool)
            let plan = try task.script()
            XCTAssertTrue(plan.hasPrefix("/bin/sh -c "))
            XCTAssertFalse(plan.contains("sudo"))
            XCTAssertGreaterThan(task.timeoutSeconds, WorkspaceCommand.inventory.timeoutSeconds)
            if tool != .tmux {
                XCTAssertTrue(plan.contains(tool.source))
                XCTAssertTrue(plan.contains("exit 82"))
                XCTAssertNotNil(plan.range(of: "[0-9a-f]{64}", options: .regularExpression))
            } else {
                XCTAssertTrue(plan.contains("apt-get download tmux"))
                XCTAssertTrue(plan.contains("brew install tmux"))
            }
            // Parse the actual inner script without executing it.
            let syntax = Process()
            syntax.executableURL = URL(fileURLWithPath: "/bin/sh")
            syntax.arguments = ["-c", "/bin/sh -n -c " + plan.dropFirst("/bin/sh -c ".count)]
            try syntax.run()
            syntax.waitUntilExit()
            XCTAssertEqual(syntax.terminationStatus, 0)
        }
    }

    func testLinuxToolInventoryDoesNotOfferMacWindow() throws {
        let status = try XCTUnwrap(WorkspaceInventory(Data("orbit/1\nlinux\ntern\ntmux\norbit/end\n".utf8)))
        XCTAssertTrue(status.isLinux)
        XCTAssertTrue(status.has(.tern))
        XCTAssertTrue(status.has(.tmux))
        XCTAssertFalse(status.has(.omp))
        XCTAssertFalse(status.canOpenDesktop)
    }

    func testShellArgumentRoundTrip() throws {
        let root = try setupHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = "Client's work & $notes"
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: false)
        for surface in [AgentSurface.terminal, .ternPlain, .ternDesktop] {
            let launch = try AgentLaunch(surface: surface, directory: "~/" + folder, model: "local/one", resume: .picker)
            let result = try run(launch.command, at: root)
            XCTAssertEqual(result.0, 0, result.1)
            let lines = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            XCTAssertTrue(lines.first?.hasSuffix(folder) == true)
            XCTAssertEqual(Array(lines.dropFirst()), Array(launch.arguments.dropFirst()))
        }
    }

    func testRealTmuxStartsFixtureOnlyOnce() throws {
        let root = try setupHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try XCTSkipUnless(try run("command -v tmux", at: root).0 == 0, "Requires tmux")
        let tmux = "tmux -u -L orbit-omp -f /dev/null"
        let workspace = AgentWorkspace()
        defer { _ = try? run(tmux + " kill-session -t '=\(workspace.name)'", at: root) }
        let create = try workspace.create(AgentLaunch(model: "test/one", resume: .latest))
        let result = try run(create, at: root)
        XCTAssertEqual(result.0, 0, result.1)
        let count = root.appendingPathComponent("count")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: count.path) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let probe = tmux + " display-message -p -t '=" + workspace.name + ":' '#{pane_pid}'"
        let initial = try run(probe, at: root)
        XCTAssertEqual(initial.0, 0, initial.1)
        XCTAssertNotNil(Int(initial.1.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertNotEqual(try run(create, at: root).0, 0)
        // Only change the UI to tmux control mode for the headless test.
        let control = workspace.attach.replacingOccurrences(of: "exec tmux -u", with: "exec tmux -C -u")
        let attached = try run("printf 'detach-client\\n' | /bin/sh -c " + shellQuote(control), at: root)
        XCTAssertEqual(attached.0, 0, attached.1)
        XCTAssertTrue(attached.1.contains("%session-changed"), attached.1)
        XCTAssertEqual(try run(probe, at: root).1, initial.1)
        XCTAssertEqual(try String(contentsOf: count, encoding: .utf8), "start\n")
        let args = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
        XCTAssertTrue(args.hasSuffix("--model\ntest/one\n--continue\n"), args)
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    #endif

    func testInventoryRequiresCompleteFrameAndRecognizedNames() throws {
        let target = AgentWorkspace()
        let raw = "login banner\norbit/1\ntern\ntmux\nomp\nlive \(target.name)\nlive other\norbit/end\n"
        let result = try XCTUnwrap(WorkspaceInventory(Data(raw.utf8)))
        XCTAssertEqual(result.live, [target.id])
        XCTAssertTrue(result.hasTern && result.hasTmux && result.hasOMP)
        XCTAssertNil(WorkspaceInventory(Data("orbit/1\ntern".utf8)))
        XCTAssertNil(WorkspaceInventory(Data("nothing".utf8)))
    }

    func testStencilOpensTheRightApplicationAndNativeAgentTab() throws {
        let open = try WorkspaceCommand.openTern.script()
        XCTAssertTrue(open.hasPrefix("/usr/bin/open -b so.stencil.tern && exit 0"))
        let plan = try AgentLaunch(surface: .ternDesktop, directory: "~/My Projects",
                                   model: "fixture/studio", resume: .latest)
        let script = try WorkspaceCommand.newTernAgent(plan).script()
        XCTAssertTrue(script.contains("/usr/bin/open -b so.stencil.tern"))
        XCTAssertTrue(script.contains("tern new tab --cwd \"$PWD\" -- 'omp' '--model' 'fixture/studio' '--continue'"))
        XCTAssertFalse(script.contains("tmux"))
        XCTAssertFalse(script.contains("plain"))
        XCTAssertThrowsError(try WorkspaceCommand.newTernAgent(AgentLaunch()).script())
    }

    func testTernDesktopUsesAnExistingWorkspaceOnly() throws {
        let target = AgentWorkspace()
        let handoff = try WorkspaceCommand.showInTern(target).script()
        XCTAssertTrue(handoff.contains("has-session -t '=\(target.name)'"))
        XCTAssertTrue(handoff.contains("tern new session"))
        XCTAssertTrue(handoff.contains("attach-session -t '=\(target.name)'"))
        XCTAssertFalse(handoff.contains("new-session"))
        XCTAssertFalse(handoff.contains("attach-session -d"))
        XCTAssertThrowsError(try target.createShell(directory: "relative"))
    }

    #if os(macOS)
    func testChatAlertsReadOnlySelectedStatusFiles() throws {
        let root = try setupHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent(".orbit-chat")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = UUID()
        let other = UUID()
        let link = UUID()
        let file: (UUID) -> URL = { folder.appendingPathComponent($0.uuidString.lowercased()+".status") }
        try Data("wanted\n".utf8).write(to: file(first))
        try Data("other\n".utf8).write(to: file(other))
        try FileManager.default.createSymbolicLink(at: file(link), withDestinationURL: file(other))
        let output = try run(WorkspaceCommand.events([first, link]).script(), at: root)
        XCTAssertEqual(output.0, 0)
        XCTAssertEqual(output.1.trimmingCharacters(in: .whitespacesAndNewlines), "wanted")
    }

    func testTrackedLaunchAndTestResultInRealTmux() throws {
        let root = try setupHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try XCTSkipUnless(try run("command -v tmux", at: root).0 == 0, "Requires tmux")
        let workspace = AgentWorkspace()
        let suite = AgentWorkspace()
        defer { _ = try? run("tmux -L orbit-omp kill-server", at: root) }
        let plan = try AgentLaunch(surface: .ternPlain, directory: "~")
        let launch = try WorkspaceCommand.monitored(workspace, plan, screenshot: true).script()
        XCTAssertEqual(try run(launch, at: root).0, 0)
        let file = root.appendingPathComponent("args")
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: file.path) { Thread.sleep(forTimeInterval: 0.05) }
        let args = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        let path = root.path + "/.orbit-job-" + workspace.id.uuidString.lowercased()
        XCTAssertEqual(Array(args.dropFirst()), ["plain", "omp", "--extension", path + "/events.mjs",
                                                "@" + path + "/request.md", "@" + path + "/screen.jpg",
                                                "Follow the attached request."])
        let fake = root.appendingPathComponent("swift")
        try Data("#!/bin/sh\nexit 2\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let command = try WorkspaceCommand.tests(suite, host: UUID(), directory: "~", .swift).script()
        XCTAssertEqual(try run(command, at: root).0, 0)
        let check = try WorkspaceCommand.events([suite.id]).script()
        var reply = ""
        for _ in 0..<25 {
            reply = try run(check, at: root).1
            if reply.contains("failed") { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let event = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        XCTAssertEqual(event["phase"] as? String, "failed")
        XCTAssertEqual(event["job"] as? String, suite.id.uuidString.lowercased())
    }

    func testShellInventoryWithRealTmux() throws {
        let root = try setupHome()
        defer { try? FileManager.default.removeItem(at: root) }
        try XCTSkipUnless(try run("command -v tmux", at: root).0 == 0, "Requires tmux")
        let workspace = AgentWorkspace()
        defer { _ = try? run("tmux -L orbit-omp kill-session -t '=\(workspace.name)'", at: root) }
        let start = try run(WorkspaceCommand.createShell(workspace, directory: "~").script(), at: root)
        XCTAssertEqual(start.0, 0, start.1)
        let raw = try run(WorkspaceCommand.inventory.script(), at: root)
        let inventory = try XCTUnwrap(WorkspaceInventory(Data(raw.1.utf8)))
        XCTAssertEqual(inventory.live, [workspace.id])
        XCTAssertTrue(inventory.hasTmux)
    }
    #endif
}
