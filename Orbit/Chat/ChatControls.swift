import Foundation
import Observation

struct ChatPanel: Decodable, Equatable, Sendable {
    struct Prompt: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }
    let version: Int
    var session: String?
    var folder: String?
    var project: String?
    var title: String?
    var provider: String?
    var selector: String?
    var effort: String?
    var levels: [String]?
    var tokens: Int?
    var window: Int?
    var planning: Bool?
    var plan: Prompt?
    var question: Prompt?
    var activity: ChatActivity?

    var fraction: Double? {
        guard let tokens, let window, tokens >= 0, window > 0 else { return nil }
        return min(1, Double(tokens) / Double(window))
    }
}

struct ChatActivity: Decodable, Equatable, Sendable {
    let job: UUID
    let id: UUID
    let time: TimeInterval
    let phase: String
    var session: String?
}

struct ChatEntry: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    var detail: String?
    var time: TimeInterval?
    var count: Int?
    var selected: Bool?
    var disabled: Bool?
    var side: String?
    var workspace: UUID?
}

struct ChatField: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let kind: String
    var required: Bool?
    var options: [ChatEntry]?
    var other: Bool?
    var initial: String?
    var placeholder: String?
}

struct ChatForm: Decodable, Equatable, Sendable {
    var text: String?
    let fields: [ChatField]
}

struct ChatAnswer: Encodable, Equatable, Sendable {
    let id: String
    var text = ""
    var options = [String]()
}

struct ChatPage: Decodable, Sendable {
    var entries: [ChatEntry]?
    var total: Int?
    var more: Bool?
    var title: String?
    var text: String?
    var truncated: Bool?
    var changed: Bool?
    var token: String?
    var tiers: [ChatEntry]?
    var form: ChatForm?
}

enum ChatPane: String, Identifiable, CaseIterable {
    case sessions, models, effort, context, changes, files, rename, plan, compact, alerts, help, question, review
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: "Диалоги проекта"
        case .models: "Модель"
        case .effort: "Уровень размышлений"
        case .context: "Контекст"
        case .changes: "Изменения Git"
        case .files: "Упомянуть файл"
        case .rename: "Переименовать диалог"
        case .plan: "Режим планирования"
        case .compact: "Сжать контекст"
        case .alerts: "Уведомления"
        case .help: "Команды чата"
        case .question: "Вопросы OMP"
        case .review: "План OMP"
        }
    }

    var icon: String {
        switch self {
        case .sessions: "clock.arrow.circlepath"
        case .models: "cpu"
        case .effort: "brain.head.profile"
        case .context: "chart.donut"
        case .changes: "plus.forwardslash.minus"
        case .files: "at"
        case .rename: "pencil"
        case .plan, .review: "list.bullet.clipboard"
        case .compact: "arrow.down.right.and.arrow.up.left"
        case .alerts: "bell"
        case .help: "command"
        case .question: "questionmark.bubble"
        }
    }
}

struct ChatProblem: LocalizedError {
    let code: String
    var errorDescription: String? {
        switch code {
        case "busy": "OMP занят. Дождитесь окончания ответа."
        case "stale", "changed": "Данные изменились. Откройте этот раздел заново."
        case "expired": "Запрос устарел. Проверьте время на устройствах."
        case "duplicate": "Запрос уже обработан. Проверьте состояние чата."
        case "rejected": "OMP отклонил запрос. Проверьте модель и её настройки."
        case "git": "Не удалось прочитать Git. Проверьте, что папка проекта входит в репозиторий."
        case "folder": "Откройте папку проекта, чтобы выбрать файл."
        case "file": "Этот файл недоступен."
        case "large": "Слишком много данных. Откройте в терминале."
        case "binary": "Двоичный файл. Откройте его через «Файлы»."
        case "invalid": "Проверьте выбранные значения."
        case "planMissing": "OMP пока не сохранил план для этого диалога."
        case "disabled", "conflict": "Проверьте активные режимы и настройки планирования в OMP."
        case "timeout": "Нет подтверждения от Mac. Проверьте результат перед повтором."
        case "offline": "Связь с OMP прервана."
        case "version": "В терминале OMP выполните /reload для подключения новых функций."
        default: "Это действие сейчас недоступно. Проверьте терминал OMP."
        }
    }
}

@MainActor final class ChatRPC {
    private struct Call {
        let continuation: CheckedContinuation<ChatPage, Error>
        let deadline: Task<Void, Never>
    }
    private var outstanding = [UUID: Call]()

    func send(_ packet: ChatRequest, on link: ChatLink) async throws -> ChatPage {
        try Task.checkCancellation()
        let id = packet.ticket
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(packet.command == "compact" ? 150 : 16)) }
                    catch { return }
                    self?.fail(id, ChatProblem(code: "timeout"))
                }
                outstanding[id] = Call(continuation: next, deadline: timeout)
                do { try link.send(packet) }
                catch { fail(id, error) }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.fail(id, CancellationError()) } }
    }

    func receive(_ packet: ChatPacket) {
        guard let ticket = packet.ticket, let call = outstanding.removeValue(forKey: ticket) else { return }
        call.deadline.cancel()
        if packet.code == "ok", let page = packet.payload { call.continuation.resume(returning: page) }
        else { call.continuation.resume(throwing: ChatProblem(code: packet.code ?? "")) }
    }

    func cancel() {
        for id in Array(outstanding.keys) { fail(id, ChatProblem(code: "offline")) }
    }

    private func fail(_ id: UUID, _ issue: Error) {
        guard let call = outstanding.removeValue(forKey: id) else { return }
        call.deadline.cancel()
        call.continuation.resume(throwing: issue)
    }
}
