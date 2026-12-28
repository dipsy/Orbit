import XCTest
import UIKit
import Network
import SwiftUI
import HarborBridge
import LocalAuthentication
import NIOSSH
import rootshellVNC
import CryptoKit
@testable import Orbit

extension LoopbackTests {
    // Resize the same mounted session through each display geometry.
    func testLiveSessionsAcrossDuoSizedWindows() async throws {
        try fixture()
        let host = mac
        defer { try? Vault.remove(host.pinID) }
        let desktop = Session(Launch(mac: host, service: .desktop, only: .local))
        defer { desktop.close() }
        try await beginScreen(desktop, screenPassword: password)
        try await until("No remote framebuffer") {
            desktop.desktopChanged()
            return desktop.phase == .connected && desktop.desktop?.currentImage != nil
        }
        let client = try XCTUnwrap(desktop.desktop)
        let terminal = Session(Launch(mac: host, service: .terminal, only: .local))
        defer { terminal.close() }
        await terminal.prepare()
        terminal.submit(username: login, password: password, remember: false)
        try await until("No interactive shell") { terminal.phase == .connected }
        let console = try XCTUnwrap(terminal.console)
        let tern = Session(Launch(mac: host, service: .workspaces, only: .local))
        let book = WorkspaceBook(macID: host.id)
        defer { tern.close(); book.clear() }
        await tern.prepare()
        tern.submit(username: login, password: password, remember: false)
        let board = try XCTUnwrap(tern.workspaces)
        try await until("No Tern inventory") { board.inventory?.hasOMP == true && board.busy == nil }
        let plan = try AgentLaunch(surface: .ternPlain, directory: "~", model: "fixture/studio")
        board.create(name: "Fold check", kind: .agent, plan: plan)
        try await until("Tern didn't attach") { board.attached && tern.console != nil }
        let agent = try XCTUnwrap(tern.console)
        let chat = try XCTUnwrap(board.chat)
        XCTAssertFalse(chat.terminal)
        // Mount the PTY before checking its grid at each size.
        chat.terminal = true
        let workspace = try XCTUnwrap(board.selection)
        var windows = [UIWindow]()
        defer { windows.forEach { $0.isHidden = true } }
        for session in [desktop, terminal, tern] {
            windows.append(try await exerciseResizing(session))
            XCTAssertEqual(session.phase, .connected)
            XCTAssertEqual(session.attempts, [.local])
        }
        XCTAssertTrue(tern.console === agent)
        XCTAssertTrue(board.attached)
        XCTAssertEqual(board.selection?.id, workspace.id)
        XCTAssertEqual(try book.all(), [workspace])
        agent.view.send(txt: "end-workspace\r")
        try await until("Workspace did not finish") { tern.console == nil && board.busy == nil }
        XCTAssertTrue(terminal.console === console)
        XCTAssertTrue(desktop.desktop === client)
        let image = client.currentImage
        client.sendPointerEvent(buttonMask: 1, x: 18, y: 20)
        client.sendPointerEvent(buttonMask: 0, x: 18, y: 20)
        try await until("No input after resize") { client.currentImage !== image }
        console.view.send(txt: "after-resize\r")
        try await until("Shell not interactive after resize") {
            String(decoding: console.view.getBufferAsData(), as: UTF8.self).contains("echo after-resize")
        }
    }

    private func exerciseResizing(_ session: Session) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let container = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = container
        window.isHidden = false
        let preview = PreviewStore()
        let wrapper = UIHostingController(rootView: LayoutProbe(session: session, preview: preview, division: nil))
        wrapper.safeAreaRegions = []
        container.addChild(wrapper)
        container.view.addSubview(wrapper.view)
        wrapper.didMove(toParent: container)
        let closed = CGSize(width: 466, height: 678)
        let wide = CGSize(width: 951, height: 669)
        let tall = CGSize(width: 669, height: 951)
        let frames: [(String, CGSize, CGRect?)] = [
            ("Cover", closed, nil),
            ("Inner", wide, nil),
            ("Book", wide, CGRect(x: 455.5, y: 0, width: 40, height: wide.height)),
            ("Laptop", tall, CGRect(x: 0, y: 455.5, width: tall.width, height: 40)),
            ("Portrait", tall, nil),
            ("Refold", closed, nil)
        ]
        var grids = [String: Int]()
        for (name, size, gap) in frames {
            let primary = SessionPanes(size: size, division: gap).primary
            wrapper.view.frame = CGRect(origin: .zero, size: size)
            wrapper.rootView = LayoutProbe(session: session, preview: preview, division: gap)
            wrapper.view.setNeedsLayout()
            wrapper.view.layoutIfNeeded()
            try await until("Wrong viewport after " + name) {
                guard let value = session.viewport?.size else { return false }
                return abs(value.width - primary.width) < 1 && abs(value.height - primary.height) < 1
            }
            try await Task.sleep(for: .milliseconds(240))
            XCTAssertEqual(session.phase, .connected, name)
            if let view = session.console?.view {
                XCTAssertLessThanOrEqual(view.bounds.width, primary.width + 1)
                XCTAssertGreaterThan(view.bounds.width, primary.width * 0.8)
                grids[name] = view.terminalDimensions.cols
                let marker = "check-" + name.lowercased()
                view.send(txt: marker + "\r")
                try await until("No \(session.service) echo at \(name)") {
                    String(decoding: view.getBufferAsData(), as: UTF8.self).contains("echo " + marker)
                }
            } else if let client = session.desktop {
                let before = client.currentImage
                client.sendPointerEvent(buttonMask: 1, x: 90, y: 130)
                client.sendPointerEvent(buttonMask: 0, x: 90, y: 130)
                try await until("No desktop click response at " + name) { client.currentImage !== before }
                let clicked = client.currentImage
                client.sendKeyEvent(downFlag: true, key: 66)
                client.sendKeyEvent(downFlag: false, key: 66)
                try await until("No desktop key response at " + name) { client.currentImage !== clicked }
            } else {
                XCTFail("Lost the active session while resizing to " + name)
            }
            if name != "Refold" {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    wrapper.view.drawHierarchy(in: wrapper.view.bounds, afterScreenUpdates: true)
                }
                let shot = XCTAttachment(image: image)
                shot.name = "Layout " + session.service.rawValue + " " + name
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
        if session.console != nil {
            XCTAssertGreaterThan(try XCTUnwrap(grids["Inner"]), try XCTUnwrap(grids["Cover"]))
            XCTAssertEqual(grids["Cover"], grids["Refold"])
            XCTAssertLessThan(try XCTUnwrap(grids["Book"]), try XCTUnwrap(grids["Inner"]))
        }
        // The caller checks liveness before releasing the hosted view.
        return window
    }
}

private struct LayoutProbe: View {
    let session: Session
    let preview: PreviewStore
    let division: CGRect?
    var body: some View {
        SessionView(model: session, layout: { SessionPanes(size: $0.size, division: division) }) {}
            .environment(preview)
            // A standalone UIHostingController has no SwiftUI Scene ancestor.
            .environment(\.scenePhase, .active)
            .environment(\.colorScheme, .dark)
    }
}
