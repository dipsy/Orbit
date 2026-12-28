import Foundation
import NIOCore
import NIOSSH

struct SFTP: Sendable {
    private let pipe: FileChannel
    static func connect(_ parent: Channel) async throws -> Self {
        let pipe = FileChannel(loop: parent.eventLoop)
        try await pipe.start(parent)
        return Self(pipe: pipe)
    }
    func close() { pipe.close() }

    private func call(_ operation: UInt8, expecting: UInt8, _ encode: (inout ByteBuffer) -> Void) async throws -> ByteBuffer {
        var body = ByteBuffer()
        encode(&body)
        var reply = try await pipe.request(operation, body: body)
        let type: UInt8 = try reply.number()
        if type == 101 {
            let status: UInt32 = try reply.number()
            switch status {
            case 0 where expecting == 101: return reply
            case 1 where operation == 12: throw EndOfDirectory()
            case 1: throw FileIssue.changed
            case 2: throw FileIssue.missing
            case 3: throw FileIssue.denied
            default: throw FileIssue.server(status)
            }
        }
        guard type == expecting else { throw FileIssue.invalid }
        return reply
    }
    private struct EndOfDirectory: Error {}

    func resolve(_ path: String) async throws -> String {
        var result = try await call(16, expecting: 104) { $0.put(path) }
        let count: UInt32 = try result.number()
        let absolute = try result.text(max: 16_384)
        guard count == 1, absolute.hasPrefix("/") else { throw FileIssue.invalid }
        return absolute
    }

    private func handle(_ path: String, directory: Bool = false, writing: Bool = false) async throws -> Data {
        var result = try await call(directory ? 11 : 3, expecting: 102) {
            $0.put(path)
            guard !directory else { return }
            // WRITE | CREAT | EXCL. Never truncate an existing file.
            $0.writeInteger(UInt32(writing ? 0x2a : 1))
            $0.writeInteger(UInt32(writing ? 4 : 0))
            if writing { $0.writeInteger(UInt32(0o600)) }
        }
        return try result.blob(max: 256)
    }

    private func release(_ handle: Data) async throws {
        _ = try await call(4, expecting: 101) { $0.put(handle) }
    }

    func list(_ path: String) async throws -> [RemoteItem] {
        let handle = try await handle(path, directory: true)
        var items = [RemoteItem]()
        var ids = Set<Data>()
        do {
            while true {
                try Task.checkCancellation()
                var reply = try await call(12, expecting: 104) { $0.put(handle) }
                let count: UInt32 = try reply.number()
                guard count > 0, count <= 32_768 else { throw FileIssue.invalid }
                for _ in 0..<count {
                    let name = try reply.text(max: 4096)
                    _ = try reply.blob(max: 65_536) // Server-supplied long display name
                    let item = try reply.attributes(for: name)
                    if name == "." || name == ".." { continue }
                    _ = try RemoteItem.child(name, of: path)
                    if ids.insert(item.id).inserted { items.append(item) }
                    guard items.count <= 50_000 else { throw FileIssue.limit }
                }
            }
        } catch is EndOfDirectory {
            try await release(handle)
            return items
        } catch {
            try? await release(handle)
            throw error
        }
    }

    func makeDirectory(_ path: String) async throws {
        _ = try await call(14, expecting: 101) {
            $0.put(path)
            $0.writeInteger(UInt32(4))
            $0.writeInteger(UInt32(0o700))
        }
    }

    func discardStagedInput(_ path: String) async {
        let url = URL(fileURLWithPath: path)
        guard ["events.mjs", "request.md", "screen.jpg"].contains(url.lastPathComponent),
              url.deletingLastPathComponent().lastPathComponent.hasPrefix(".orbit-job-") else { return }
        _ = try? await call(13, expecting: 101) { $0.put(path) }
    }

    func info(_ path: String) async throws -> RemoteItem {
        var result = try await call(7, expecting: 105) { $0.put(path) }
        return try result.attributes(for: (path as NSString).lastPathComponent)
    }

    private func read(_ handle: Data, at offset: UInt64, count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            let size = count - data.count
            var reply = try await call(5, expecting: 103) {
                $0.put(handle)
                $0.writeInteger(offset + UInt64(data.count))
                $0.writeInteger(UInt32(size))
            }
            let block = try reply.blob(max: size)
            guard !block.isEmpty else { throw FileIssue.changed }
            data.append(block)
        }
        return data
    }

    typealias Progress = @Sendable (UInt64, UInt64) async -> Void
    private static let block = 32 * 1024

    func download(_ path: String, to url: URL, progress: @escaping Progress) async throws {
        let stat = try await info(path)
        guard stat.kind == .file, let size = stat.size else { throw FileIssue.unsupported }
        let handle = try await handle(path)
        var created = false
        do {
            try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtection])
            created = true
            let file = try FileHandle(forWritingTo: url)
            var open = true
            defer { if open { try? file.close() } }
            var received: UInt64 = 0
            while received < size {
                try Task.checkCancellation()
                let start = received
                try await withThrowingTaskGroup(of: (UInt64, Data).self) { group in
                    for n in 0..<8 {
                        let offset = start + UInt64(n * Self.block)
                        if offset >= size { break }
                        let count = Int(min(UInt64(Self.block), size - offset))
                        group.addTask { (offset, try await read(handle, at: offset, count: count)) }
                    }
                    for try await (offset, data) in group {
                        try Task.checkCancellation()
                        try file.seek(toOffset: offset)
                        try file.write(contentsOf: data)
                        received += UInt64(data.count)
                    }
                }
                await progress(received, size)
            }
            try file.close()
            open = false
            guard try await info(path) == stat else { throw FileIssue.changed }
        } catch {
            try? await release(handle)
            if created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        try await release(handle)
    }

    func upload(_ url: URL, to path: String, progress: @escaping Progress) async throws {
        let destination = (path as NSString).deletingLastPathComponent
        let temporary = try RemoteItem.child(".orbit-\(UUID().uuidString).part", of: destination)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let total = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let handle = try await handle(temporary, writing: true)
        var closed = false
        do {
            var sent: UInt64 = 0
            while sent < total {
                try Task.checkCancellation()
                let start = sent
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0..<8 where sent < total {
                        guard let bytes = try file.read(upToCount: Self.block), !bytes.isEmpty else { throw FileIssue.changed }
                        let offset = sent
                        sent += UInt64(bytes.count)
                        group.addTask {
                            try Task.checkCancellation()
                            _ = try await call(6, expecting: 101) {
                                $0.put(handle)
                                $0.writeInteger(offset)
                                $0.put(bytes)
                            }
                        }
                    }
                    try await group.waitForAll()
                }
                guard sent > start else { throw FileIssue.changed }
                await progress(sent, total)
            }
            try await release(handle)
            closed = true
            try Task.checkCancellation()
            guard try await info(temporary).size == total else { throw FileIssue.changed }
            try Task.checkCancellation()
            // SFTP v3 RENAME fails on an existing target, unlike posix-rename.
            _ = try await call(18, expecting: 101) { $0.put(temporary); $0.put(path) }
        } catch {
            if !closed { try? await release(handle) }
            _ = try? await call(13, expecting: 101) { $0.put(temporary) }
            throw error
        }
    }
}

extension SFTP {
    struct ChatUpload: Sendable {
        fileprivate let service: SFTP
        fileprivate let directory: String
        fileprivate var written: [String] = []

        // Before handoff only, undo the files created by this transfer in its exclusive directory.
        func discard() async {
            for path in written {
                _ = try? await service.call(13, expecting: 101) { $0.put(path) }
            }
            _ = try? await service.call(15, expecting: 101) { $0.put(directory) }
        }
    }

    private func chatDirectory(_ name: String, parent: String) async throws -> String {
        let path = try RemoteItem.child(name, of: parent)
        do { _ = try await info(path) }
        catch FileIssue.missing {
            do { try await makeDirectory(path) }
            catch { guard (try? await info(path))?.folder == true else { throw error } }
        }
        guard try await info(path).folder, try await resolve(path) == path else { throw FileIssue.invalid }
        return path
    }

    func uploadChatFiles(_ documents: [ChatDocument], id: UUID, progress: @escaping Progress) async throws -> ChatUpload {
        guard !documents.isEmpty, documents.count <= ChatDocument.limit else { throw FileIssue.limit }
        let total = documents.reduce(0) { $0 + $1.bytes }
        guard total <= ChatDocument.capacity else { throw FileIssue.limit }
        try Task.checkCancellation()
        let chat = try await chatDirectory(".orbit-chat", parent: resolve("."))
        let root = try await chatDirectory("attachments", parent: chat)
        let directory = try RemoteItem.child(id.uuidString.lowercased(), of: root)
        var result = ChatUpload(service: self, directory: directory)
        try Task.checkCancellation()
        try await makeDirectory(directory)
        do {
            var sent: UInt64 = 0
            for (index, document) in documents.enumerated() {
                try Task.checkCancellation()
                let name = ChatFileReference.filename(document.name, index: index)
                let target = try RemoteItem.child(name, of: directory)
                let initial = sent
                let local = try document.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard local.isRegularFile == true, local.isSymbolicLink != true,
                      let size = local.fileSize, UInt64(size) == document.bytes else { throw FileIssue.changed }
                try await upload(document.url, to: target) { count, _ in await progress(initial + count, total) }
                result.written.append(target)
                let entry = try await info(target)
                guard entry.kind == .file, entry.size == document.bytes else { throw FileIssue.changed }
                sent += document.bytes
            }
            try Task.checkCancellation()
            return result
        } catch {
            await result.discard()
            throw error
        }
    }
}
