import Foundation
import HarborBridge
import XCTest
@testable import Orbit

private func source(_ name: String, _ data: Data = Data("Привет".utf8)) throws -> FileBatch {
    let batch = try FileBatch(names: [name])
    try data.write(to: batch.urls[0])
    return batch
}

@MainActor final class ChatDocumentTests: XCTestCase {
    func testFilesAreSnapshotsAndOnlyReferencesEnterTheChat() async throws {
        let name = "Данные \"Тест\" $(echo 1).csv"
        let id = UUID()
        let one = try source(name)
        let two = try source(name, Data())
        let docs = try await ChatDocument.prepare([one.urls[0], two.urls[0]], existing: [])
        try Data("Changed".utf8).write(to: one.urls[0])
        XCTAssertEqual(try Data(contentsOf: docs[0].url), Data("Привет".utf8))
        XCTAssertEqual(docs[1].bytes, 0)
        XCTAssertNotEqual(docs[0].url, docs[1].url)
        let caption = "Проверь\n\nдве таблицы"
        let message = ChatFileMessage.make(text: caption, documents: docs, id: id)
        let body = try message.encoded()
        XCTAssertFalse(body.contains("Привет"))
        XCTAssertFalse(body.contains(one.directory.path))
        let restored = ChatFileMessage.parse(body)
        XCTAssertEqual(restored.text, caption)
        XCTAssertEqual(restored.files, message.files)
        XCTAssertEqual(restored.files.map(\.name), [name, name])
        XCTAssertNotEqual(restored.files[0].path, restored.files[1].path)
        for file in restored.files {
            XCTAssertTrue(file.path.hasPrefix(ChatFileMessage.base + id.uuidString.lowercased() + "/"))
            XCTAssertFalse(file.path.contains("$"))
            XCTAssertTrue(file.path.hasSuffix(".csv"))
        }
        let alone = try ChatFileMessage.make(text: "", documents: docs, id: id).encoded()
        XCTAssertTrue(ChatFileMessage.parse(alone).text.isEmpty)
        XCTAssertEqual(ChatFileMessage.parse(alone).files.count, 2)
        for malformed in [body + " tail", String(body.dropLast()), body.replacingOccurrences(of: "attachments/", with: "../")] {
            let result = ChatFileMessage.parse(malformed)
            XCTAssertTrue(result.files.isEmpty)
            XCTAssertEqual(result.text, malformed)
        }
    }

    func testCredentialHintUsesNamesOnly() {
        for name in [".env", ".env.production", "id_ed25519", "Server.PEM", "credentials.json", "certificate.p12"] {
            XCTAssertTrue(ChatDocument.mayContainCredentials(name))
        }
        for name in ["id_ed25519.pub", "Отчёт.xlsx", "talk.key", "sample.pdf"] {
            XCTAssertFalse(ChatDocument.mayContainCredentials(name))
        }
    }

    func testRejectsNonFilesAndOversizedImports() async throws {
        let sample = try source("file.txt")
        let link = sample.directory.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sample.urls[0])
        let big = try source("huge.zip")
        let file = try FileHandle(forWritingTo: big.urls[0])
        try file.truncate(atOffset: ChatDocument.capacity + 1)
        try file.close()
        for selection in [[sample.directory], [link], [big.urls[0]], [sample.urls[0], link],
                          Array(repeating: sample.urls[0], count: ChatDocument.limit + 1)] {
            do {
                _ = try await ChatDocument.prepare(selection, existing: [])
                XCTFail("Should reject invalid file selections")
            } catch {}
        }
        for invalid in ["", "..", ".", "/absolute", "a/b", "file\nname", "\u{202e}pdf.txt"] {
            XCTAssertFalse(ChatDocument.valid(invalid))
        }
    }

    func testConsentAndDraftStayInTheirDialog() async throws {
        let workspace = Workspace(name: "QA", kind: .agent, directory: "~", username: "demo")
        let chat = ChatStore(workspace: workspace)
        let epoch = UUID()
        let frame = ChatPacket(type: .ready, epoch: epoch, workspace: workspace.id, version: 1, items: [])
        let sample = try source("sample.docx")
        defer { withExtendedLifetime(sample) {} }
        chat.receive(frame)
        chat.attach(sample.urls, in: UUID())
        XCTAssertFalse(chat.documents.busy)
        chat.attach(sample.urls, in: epoch)
        chat.documents.cancel()
        XCTAssertFalse(chat.canSend)
        chat.attach(sample.urls, in: epoch)
        for _ in 0..<200 where chat.documents.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(chat.canSend)
        let selection = ChatFileConsent(chat)
        XCTAssertTrue(selection.current(chat))
        chat.draft = String(repeating: "A", count: ChatRequest.textLimit)
        XCTAssertFalse(selection.current(chat))
        XCTAssertFalse(chat.canSend)
        chat.draft = ""
        let entry = try XCTUnwrap(chat.currentDraft)
        let second = ChatStore(workspace: workspace)
        second.restore(entry)
        second.receive(frame)
        XCTAssertEqual(second.documents.items.map(\.name), ["sample.docx"])
        chat.documents.remove(try XCTUnwrap(chat.documents.items.first).id)
        XCTAssertFalse(chat.canSend)
        XCTAssertFalse(selection.current(chat))
        second.receive(ChatPacket(type: .ready, epoch: UUID(), workspace: workspace.id, version: 1, items: []))
        XCTAssertTrue(second.documents.items.isEmpty)
        XCTAssertNil(second.currentDraft)
    }
}

extension LoopbackTests {
    private func documentSession(_ target: Mac) async throws -> Session {
        try fixture()
        let session = Session(Launch(mac: target, service: .workspaces, only: .local, openOMP: true))
        session.submit(username: login, password: password, remember: false)
        try await until("Host key confirmation") {
            if case .verify = session.phase { return true }
            return false
        }
        session.trust()
        let board = try XCTUnwrap(session.workspaces)
        try await until("Ready") { board.inventory != nil && board.busy == nil }
        board.create(name: "Files", kind: .agent, plan: try AgentLaunch(surface: .ternPlain))
        try await until("Attached") { board.attached && session.console != nil }
        let chat = try XCTUnwrap(board.chat)
        chat.connect(session.ssh)
        try await until("Online") { chat.online }
        return session
    }

    func testDocumentTransportAndHistory() async throws {
        let target = mac
        let session = try await documentSession(target)
        defer { session.close(); WorkspaceBook(macID: target.id).clear(); try? Vault.remove(target.pinID) }
        let service = try await XCTUnwrap(session.ssh).fileChannel()
        defer { service.close() }
        let chat = try XCTUnwrap(session.workspaces?.chat)
        let bytes = Data((0..<834167).map { UInt8(truncatingIfNeeded: $0) })
        let a = try source("Тестовая таблица.xlsx", bytes)
        let b = try source("Тестовая таблица.xlsx", Data("Second".utf8))
        defer { withExtendedLifetime([a,b]) {} }
        chat.attach(a.urls + b.urls, in: try XCTUnwrap(chat.epoch))
        try await until("Files ready") { chat.canSend }
        chat.draft = "Прочитай таблицы"
        chat.photo = Data([0xff, 0xd8, 0xff, 1, 2, 3, 4, 5, 0xff, 0xd9])
        chat.submit()
        XCTAssertTrue(chat.documents.busy)
        try await until("Acknowledged") { !chat.documents.busy && chat.pending == nil }
        XCTAssertNil(chat.notice)
        XCTAssertTrue(chat.documents.items.isEmpty)
        XCTAssertNil(chat.photo)
        let row = try XCTUnwrap(chat.rows.last(where: { $0.kind == .user }))
        XCTAssertEqual(row.images, 1)
        let parsed = ChatFileMessage.parse(row.body)
        XCTAssertEqual(parsed.text, "Прочитай таблицы")
        XCTAssertEqual(parsed.files.count, 2)
        for (file, data) in zip(parsed.files, [bytes, Data("Second".utf8)]) {
            let path = String(file.path.dropFirst())
            let copy = try FileBatch(names: ["verify.bin"])
            try await service.download(path, to: copy.urls[0]) { _, _ in }
            XCTAssertEqual(try Data(contentsOf: copy.urls[0]), data)
        }
        try await until("Attachment response") { !chat.running }
        chat.pause()
        chat.connect(session.ssh)
        try await until("Reconnected") { chat.online }
        let history = try XCTUnwrap(chat.rows.last(where: { $0.kind == .user }))
        XCTAssertEqual(ChatFileMessage.parse(history.body).files, parsed.files)
        chat.pause()
    }

    func testChatDocumentsRecoveryAndDeliveryUncertainty() async throws {
        let target = mac
        let session = try await documentSession(target)
        defer { session.close(); WorkspaceBook(macID: target.id).clear(); try? Vault.remove(target.pinID) }
        let service = try await XCTUnwrap(session.ssh).fileChannel()
        defer { service.close() }
        let chat = try XCTUnwrap(session.workspaces?.chat)
        let sample = try source("Пример.txt")
        defer { withExtendedLifetime(sample) {} }
        let base = "/.orbit-chat/attachments"
        func uploads() async throws -> Set<String> {
            do { return Set(try await service.list(base).map(\.name)) }
            catch FileIssue.missing { return [] }
        }
        let initial = try await uploads()
        let epoch = try XCTUnwrap(chat.epoch)
        chat.attach(sample.urls, in: epoch)
        try await until("Staged") { chat.canSend }
        let before = try await uploads()
        XCTAssertEqual(initial, before)
        chat.draft = "busy-documents"
        chat.submit()
        try await until("Rejected") { !chat.documents.busy && chat.pending == nil }
        XCTAssertEqual(chat.draft, "busy-documents")
        XCTAssertEqual(chat.documents.items.count, 1)
        XCTAssertTrue(chat.notice?.contains("занят") == true)
        for _ in 0..<60 {
            if try await uploads() == initial { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let rejected = try await uploads()
        XCTAssertEqual(initial, rejected)
        chat.draft = "drop-documents"
        chat.submit()
        try await until("SSH chat channel closed before acknowledgement") { !chat.online }
        let uncertain = try await uploads()
        XCTAssertEqual(uncertain.subtracting(initial).count, 1)
        XCTAssertEqual(chat.draft, "drop-documents")
        XCTAssertEqual(chat.documents.items.count, 1)
        XCTAssertTrue(chat.notice?.contains("подтверждения") == true)
        chat.connect(session.ssh)
        try await until("Return without retransmitting") { chat.online }
        XCTAssertEqual(chat.epoch, epoch)
        XCTAssertTrue(chat.canSend)
        let retained = try await uploads()
        XCTAssertEqual(retained, uncertain)
        chat.submit()
        chat.receive(ChatPacket(type: .ready, epoch: UUID(), workspace: chat.workspace.id, version: 1, items: []))
        XCTAssertTrue(chat.documents.items.isEmpty)
        XCTAssertFalse(chat.documents.busy)
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertNil(chat.pending)
        chat.pause()
    }

    func testDocumentUploadRollbackAndCollision() async throws {
        let target = mac
        let session = try await documentSession(target)
        defer { session.close(); WorkspaceBook(macID: target.id).clear(); try? Vault.remove(target.pinID) }
        let service = try await XCTUnwrap(session.ssh).fileChannel()
        defer { service.close() }
        let sourceFile = try source("Пример.pdf", Data(repeating: 42, count: 524300))
        let docs = try await ChatDocument.prepare(sourceFile.urls + sourceFile.urls, existing: [])
        let batch = UUID()
        let base = "/.orbit-chat/attachments/"
        let upload = try await service.uploadChatFiles(docs, id: batch) { _, _ in }
        do {
            _ = try await service.uploadChatFiles(docs, id: batch) { _, _ in }
            XCTFail("An existing directory cannot be reused")
        } catch {}
        let dir = base + batch.uuidString.lowercased()
        let original = try await service.list(dir)
        XCTAssertEqual(original.count, 2)
        let cancelled = UUID()
        let task = Task {
            try await service.uploadChatFiles(docs, id: cancelled) { sent, _ in
                if sent > docs[0].bytes { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Cancelled transfer should not finish") }
        catch is CancellationError {}
        let pending = try await service.list(base)
        XCTAssertFalse(pending.contains { $0.name == cancelled.uuidString.lowercased() })
        let untouched = try await service.list(dir)
        XCTAssertEqual(untouched.count, 2)
        await upload.discard()
        let end = try await service.list(base)
        XCTAssertFalse(end.contains { $0.name == batch.uuidString.lowercased() })
    }
}
