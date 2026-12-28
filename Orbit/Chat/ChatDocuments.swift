import Foundation

enum ChatDocumentIssue: LocalizedError {
    case selection, unsuitable, tooLarge, tooLong, changed, offline
    var errorDescription: String? {
        switch self {
        case .selection: "К сообщению можно добавить до \(ChatDocument.limit) файлов."
        case .unsuitable: "Выберите доступные файлы без папок и ссылок. Проверьте имена и загрузку из iCloud."
        case .tooLarge: "Общий размер вложений превышает 256 МиБ. Разделите их или загрузите через меню «Файлы»."
        case .tooLong: "Не хватает места для описания вложений. Сократите сообщение или уберите часть файлов."
        case .changed: "Состояние диалога изменилось. Проверьте черновик и отправьте его ещё раз."
        case .offline: "Не удалось загрузить файлы на Mac. Проверьте соединение и доступ к SFTP."
        }
    }
}

struct ChatDocument: Identifiable, Sendable {
    static let limit = 12
    static let capacity: UInt64 = 256 * 1024 * 1024
    let batch: FileBatch
    let bytes: UInt64
    var id: UUID { batch.id }
    var url: URL { batch.urls[0] }
    var name: String { url.lastPathComponent }

    static func mayContainCredentials(_ filename: String) -> Bool {
        let name = filename.lowercased()
        return [".env", ".npmrc", ".netrc", "id_ed25519", "id_rsa", "id_ecdsa", "credentials"].contains(name)
            || name.hasPrefix(".env.") || name.hasPrefix("credentials.")
            || ["pem", "p12", "p8", "pfx", "mobileprovision", "ppk"].contains((name as NSString).pathExtension)
    }

    static func valid(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 255 &&
        !name.contains("/") && name != "." && name != ".." &&
        !name.unicodeScalars.contains { scalar in
            CharacterSet.newlines.contains(scalar) || scalar.properties.generalCategory == .control ||
            (0x202a...0x202e).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
        }
    }

    // Copy selected files while the security scope is open. Retain only the local, protected copies.
    static func prepare(_ sources: [URL], existing: [ChatDocument]) async throws -> [ChatDocument] {
        guard !sources.isEmpty, sources.count + existing.count <= limit else { throw ChatDocumentIssue.selection }
        var remaining = capacity - existing.reduce(0) { $0 + $1.bytes }
        var items = [ChatDocument]()
        for source in sources {
            try Task.checkCancellation()
            let item = try snapshot(source, remaining: remaining)
            remaining -= item.bytes
            items.append(item)
        }
        return items
    }

    private static func snapshot(_ source: URL, remaining: UInt64) throws -> Self {
        guard source.isFileURL, valid(source.lastPathComponent) else { throw ChatDocumentIssue.unsuitable }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var issue: NSError?
        var result: Result<ChatDocument, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &issue) { url in
            result = Result {
                try Task.checkCancellation()
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, info.isAliasFile != true
                else { throw ChatDocumentIssue.unsuitable }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let size = try input.seekToEnd()
                guard size <= remaining else { throw ChatDocumentIssue.tooLarge }
                try input.seek(toOffset: 0)
                let copy = try FileBatch(names: [source.lastPathComponent], preview: true)
                try Data().write(to: copy.urls[0], options: [.completeFileProtection, .withoutOverwriting])
                let output = try FileHandle(forWritingTo: copy.urls[0])
                var count: UInt64 = 0
                defer { try? output.close() }
                while let block = try input.read(upToCount: 512 * 1024), !block.isEmpty {
                    try Task.checkCancellation()
                    count += UInt64(block.count)
                    guard count <= size else { throw ChatDocumentIssue.unsuitable }
                    try output.write(contentsOf: block)
                }
                guard count == size else { throw ChatDocumentIssue.unsuitable }
                return ChatDocument(batch: copy, bytes: size)
            }
        }
        if let issue { throw issue }
        guard let result else { throw ChatDocumentIssue.unsuitable }
        return try result.get()
    }
}

struct ChatFileReference: Codable, Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let bytes: UInt64
    var id: String { path }
    var filename: String { (path as NSString).lastPathComponent }

    static func filename(_ name: String, index: Int) -> String {
        let file = name as NSString
        let ext = file.pathExtension
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let stem = file.deletingPathExtension.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }
        let title = stem.joined().split(separator: "_").joined(separator: "_")
        let suffix = !ext.isEmpty && ext.utf8.count <= 20 && ext.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
            ? "." + ext : ""
        return "\(index + 1)-" + (title.isEmpty ? "file" : String(title.unicodeScalars.prefix(42))) + suffix
    }
}

struct ChatFileMessage: Sendable {
    let text: String
    let files: [ChatFileReference]
    private static let header = "Вложения Orbit на Mac (пути для чтения в поле path)\n"
    static let base = "~/.orbit-chat/attachments/"

    static func make(text: String, documents: [ChatDocument], id: UUID) -> Self {
        let path = base + id.uuidString.lowercased() + "/"
        let files = documents.enumerated().map { index, file in
            ChatFileReference(name: file.name, path: path + ChatFileReference.filename(file.name, index: index), bytes: file.bytes)
        }
        return Self(text: text, files: files)
    }

    func encoded() throws -> String {
        if files.isEmpty { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let paths = String(decoding: try encoder.encode(files), as: UTF8.self)
        return (text.isEmpty ? "" : text + "\n\n") + Self.header + paths
    }

    // Treat the suffix as display-only metadata. A transcript never initiates a file read.
    static func parse(_ body: String) -> Self {
        let plain = Self(text: body, files: [])
        guard let match = body.range(of: header, options: .backwards), body.utf8.count <= ChatRequest.textLimit else { return plain }
        let prefix = body[..<match.lowerBound]
        guard prefix.isEmpty || prefix.hasSuffix("\n\n"),
              let files = try? JSONDecoder().decode([ChatFileReference].self, from: Data(body[match.upperBound...].utf8)),
              (1...ChatDocument.limit).contains(files.count), let first = files.first, first.path.hasPrefix(base),
              let id = UUID(uuidString: String(first.path.dropFirst(base.count).prefix(36))) else { return plain }
        var remaining = ChatDocument.capacity
        for (index, ref) in files.enumerated() {
            let expected = base + id.uuidString.lowercased() + "/" + ChatFileReference.filename(ref.name, index: index)
            guard ref.path == expected, ChatDocument.valid(ref.name), ref.bytes <= remaining else { return plain }
            remaining -= ref.bytes
        }
        let result = Self(text: String(prefix.dropLast(2)), files: files)
        return (try? result.encoded()) == body ? result : plain
    }
}
