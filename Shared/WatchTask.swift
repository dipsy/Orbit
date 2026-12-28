import Foundation

struct WatchTarget: Codable, Identifiable, Hashable, Sendable {
    let session: String
    let workspace: String
    let folder: String
    var title: String?
    var id: String { session }
    var label: String { title ?? folder }
}

struct WatchTaskRequest: Codable, Sendable {
    let host: UUID
    let op: String
    let ticket: UUID
    let issued: Int
    let session: String?
    let workspace: String?
    let text: String?

    init(host: UUID, target: WatchTarget? = nil, text: String? = nil, ticket: UUID = UUID()) {
        self.host = host
        op = target == nil ? "list" : "send"
        self.ticket = ticket
        issued = Int(Date().timeIntervalSince1970)
        session = target?.session
        workspace = target?.workspace
        self.text = text
    }

    static func accepts(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return false }
        return raw.utf8.count <= 3000 && !"!/$@".contains(first)
            && !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    static func read(_ data: Data) -> Self? {
        guard data.count < 8000, let call = try? JSONDecoder().decode(Self.self, from: data),
              abs(Date().timeIntervalSince1970 - Double(call.issued)) < 25 else { return nil }
        if call.op == "list" && call.text == nil && call.session == nil && call.workspace == nil { return call }
        guard call.op == "send", let message = call.text, accepts(message),
              let session = call.session, let workspace = call.workspace,
              UUID(uuidString: session) != nil, UUID(uuidString: workspace) != nil else { return nil }
        return call
    }
}

struct WatchTaskReply: Codable, Sendable {
    let status: String
    var sessions: [WatchTarget]?
    init(_ status: String, _ sessions: [WatchTarget]? = nil) {
        self.status = status
        self.sessions = sessions
    }
    var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var message: String {
        switch status {
        case "disabled": "На iPhone откройте Orbit → Settings → Задания с часов."
        case "empty": "Нет активных сессий. Откройте Oh My Pi в Orbit на iPhone."
        case "gone": "Сессия сменилась. Выберите её заново."
        case "busy": "OMP занят. Повторите позже."
        case "auth": "Mac не принял ключ часов. Проверьте настройки на iPhone."
        case "trust": "Ключ Mac изменился. Отправка отменена."
        case "phone": "iPhone недоступен. Проверьте связь и запустите Orbit на iPhone."
        case "mac": "Нет связи с Mac. Проверьте Wi-Fi."
        case "accepted": "Задание передано в OMP."
        case "duplicate": "Это задание уже передавалось."
        case "invalid": "Проверьте текст и повторите."
        default: "Нет подтверждения. Проверьте сессию перед повтором."
        }
    }
}
