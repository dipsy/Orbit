import Foundation

struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable { case user, assistant, tool }
    let id: String
    let kind: Kind
    let body: String
    var images: Int?
    var time: Double?
    var live: Bool?
    var error: String?
    var name: String?
    var input: String?
    var detail: String?
    var phase: String?
    var diff: String?

    var date: Date? {
        guard let time, time > 0, time < 10_000_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: time / 1000)
    }

    var failed: Bool { error != nil || phase == "failed" }
    var working: Bool { live == true || phase == "running" }
}

struct ChatApproval: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let text: String
    let command: String
    let answerable: Bool
}

struct ChatPacket: Decodable, Sendable {
    enum Kind: String, Decodable { case ready, state, item, page, ack, error, result }
    let type: Kind
    var epoch: UUID?
    var workspace: UUID?
    var version: Int?
    var items: [ChatMessage]?
    var item: ChatMessage?
    var more: Bool?
    var model: String?
    var running: Bool?
    var run: UUID?
    var waiting: Bool?
    var approvals: [ChatApproval]?
    var ticket: UUID?
    var code: String?
    var panel: ChatPanel?
    var payload: ChatPage?
}

struct ChatRequest: Encodable, Sendable {
    enum Action: String, Encodable { case send, stop, approve, older, ping, control }
    let op: Action
    let epoch: UUID
    var ticket = UUID()
    var issued = Int(Date().timeIntervalSince1970)
    var before: String?
    var text: String?
    var photo: Data?
    var queue: Bool?
    var run: UUID?
    var approval: String?
    var choice: String?
    var command: String?
    var target: String?
    var value: String?
    var offset: Int?
    var answers: [ChatAnswer]?
    var token: String?
    var role: String?

    static let photoLimit = 2_500_000
    static let textLimit = 32_000

    func line() throws -> Data {
        if let photo, photo.count > Self.photoLimit { throw WorkspaceError.tooLarge }
        if let text, text.utf8.count > Self.textLimit { throw WorkspaceError.tooLarge }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var data = try encoder.encode(self)
        guard data.count < 4 * 1024 * 1024 else { throw WorkspaceError.tooLarge }
        data.append(10)
        return data
    }
}

// Keep framing independent of both UTF-8 scalar boundaries and SSH packet boundaries.
struct ChatFramer {
    private var line = Data()
    private let decoder = JSONDecoder()

    mutating func feed<Bytes: Collection>(_ bytes: Bytes, consume: (ChatPacket) -> Void) throws where Bytes.Element == UInt8 {
        var slice = bytes[...]
        while !slice.isEmpty {
            let end = slice.firstIndex(of: 10) ?? slice.endIndex
            let piece = slice[..<end]
            guard line.count + piece.count <= 1024 * 1024 else { throw WorkspaceError.tooLarge }
            line.append(contentsOf: piece)
            if end == slice.endIndex { return }
            if !line.isEmpty { consume(try decoder.decode(ChatPacket.self, from: line)) }
            line.removeAll(keepingCapacity: true)
            slice = slice[slice.index(after: end)...]
        }
    }
}
