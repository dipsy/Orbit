import Foundation
import Observation

@MainActor @Observable
final class ChatFileTransfer {
    private(set) var items = [ChatDocument]()
    private(set) var progress: Double?
    private(set) var preparing = false
    var busy: Bool { progress != nil || preparing }
    var total: UInt64 { items.reduce(0) { $0 + $1.bytes } }

    @ObservationIgnored private var job = UUID()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var waiting: (SFTP, SFTP.ChatUpload)?

    func restore(_ documents: [ChatDocument]) {
        cancel()
        items = documents
    }

    func remove(_ id: UUID) {
        guard !busy, waiting == nil else { return }
        items.removeAll { $0.id == id }
    }

    private func done() {
        worker = nil
        preparing = false
        progress = nil
    }

    func cancel() {
        job = UUID()
        worker?.cancel()
        done()
    }

    func add(_ urls: [URL], failure: @escaping (String) -> Void) {
        guard !busy, waiting == nil, !urls.isEmpty else { return }
        let id = UUID()
        job = id
        preparing = true
        let current = items
        worker = Task { [weak self] in
            do {
                let copies = try await ChatDocument.prepare(urls, existing: current)
                guard let self, self.job == id, !Task.isCancelled else { return }
                self.items.append(contentsOf: copies)
                self.done()
            } catch {
                guard let self, self.job == id else { return }
                self.done()
                failure(((error as? ChatDocumentIssue) ?? .unsuitable).localizedDescription)
            }
        }
    }

    func messageBytes(_ text: String) -> Int {
        if items.isEmpty { return text.utf8.count }
        let message = ChatFileMessage.make(text: text, documents: items, id: job)
        return (try? message.encoded().utf8.count) ?? Int.max
    }

    func upload(via connection: SSHConnection, text: String, deliver: @escaping (String) -> Bool,
                failure: @escaping (String) -> Void) {
        guard !busy, waiting == nil, !items.isEmpty else { return }
        let id = UUID()
        let copies = items
        job = id
        progress = 0
        worker = Task { [weak self] in
            do {
                let message = try ChatFileMessage.make(text: text, documents: copies, id: id).encoded()
                guard message.utf8.count <= ChatRequest.textLimit else { throw ChatDocumentIssue.tooLong }
                try Task.checkCancellation()
                let service = try await connection.fileChannel()
                let upload: SFTP.ChatUpload
                do {
                    upload = try await service.uploadChatFiles(copies, id: id) { [weak self] sent, total in
                        await self?.update(id, sent, total)
                    }
                } catch {
                    service.close()
                    throw error
                }
                guard let self, self.job == id, !Task.isCancelled else {
                    await upload.discard()
                    service.close()
                    return
                }
                self.done()
                self.waiting = (service, upload)
                if !deliver(message) { self.resolve(discard: true) }
            } catch {
                guard let self, self.job == id else { return }
                self.done()
                failure(((error as? ChatDocumentIssue) ?? .offline).localizedDescription)
            }
        }
    }

    private func update(_ id: UUID, _ sent: UInt64, _ total: UInt64) {
        if job == id, progress != nil { progress = Double(sent) / Double(max(1, total)) }
    }

    // A lost acknowledgement can mean OMP already received the paths. Never remove those copies.
    func resolve(discard: Bool) {
        guard let (service, upload) = waiting else { return }
        waiting = nil
        if discard {
            Task {
                await upload.discard()
                service.close()
            }
        } else { service.close() }
    }

    deinit {
        worker?.cancel()
        waiting?.0.close()
    }
}
