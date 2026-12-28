import Foundation
import Observation

struct ChatDraft {
    let saved = Date()
    let text: String
    let photo: Data?
    let documents: [ChatDocument]
    let epoch: UUID
}

@MainActor @Observable
final class ChatStore {
    enum Phase: Equatable {
        case idle, connecting, online, unavailable(String)
    }

    let workspace: Workspace
    let documents = ChatFileTransfer()
    @ObservationIgnored private weak var ssh: SSHConnection?
    var terminal = false
    var sheet: ChatPane?
    var pickingNew = false
    var mention: String?
    private(set) var panel: ChatPanel?
    private(set) var changing = false
    @ObservationIgnored private let rpc = ChatRPC()
    var draft = ""
    var photo: Data?
    var notice: String?
    private(set) var phase = Phase.idle
    private(set) var rows: [ChatMessage] = []
    private(set) var running = false
    private(set) var run: UUID?
    private(set) var waiting = false
    private(set) var model = ""
    private(set) var approvals: [ChatApproval] = []
    private(set) var pending: ChatRequest.Action?
    private(set) var older = false
    private(set) var fetching = false
    private(set) var revision = 0
    private(set) var initialPage = 0
    private(set) var pageAnchor: String?
    private(set) var epoch: UUID?
    private(set) var queued = false
    @ObservationIgnored private var link: ChatLink?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var ticket: UUID?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var received = Date.distantPast
    @ObservationIgnored private var pageDeadline: Task<Void, Never>?

    init(workspace: Workspace) { self.workspace = workspace }

    var currentDraft: ChatDraft? {
        guard pending == nil, let epoch, !draft.isEmpty || photo != nil || !documents.items.isEmpty else { return nil }
        return ChatDraft(text: draft, photo: photo, documents: documents.items, epoch: epoch)
    }

    func restore(_ value: ChatDraft) {
        epoch = value.epoch
        draft = value.text
        photo = value.photo
        documents.restore(value.documents)
    }

    var online: Bool { phase == .online }
    var canCompose: Bool { online && !changing && pending == nil && !waiting && approvals.isEmpty && !documents.busy }
    var canSend: Bool {
        canCompose && (photo != nil || !documents.items.isEmpty || !draft.trim.isEmpty) && documents.messageBytes(draft) <= ChatRequest.textLimit
    }

    func connect(_ ssh: SSHConnection?) {
        guard let ssh else { fail("Нет активного подключения SSH."); return }
        pause()
        self.ssh = ssh
        phase = .connecting
        let current = generation
        do {
            link = try ssh.chatLink(for: workspace.id) { [weak self] event in
                guard let self, self.generation == current else { return }
                switch event {
                case .opened: break
                case .ended(let reason): self.fail(reason)
                case .packet(let frame): self.receive(frame)
                }
            }
        } catch { fail("Не удалось подключиться к OMP."); return }
        received = Date()
        heartbeat = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            while !Task.isCancelled {
                guard let self, self.generation == current else { return }
                guard self.online, let epoch = self.epoch, Date().timeIntervalSince(self.received) < 55 else {
                    self.fail("OMP не отвечает. Проверьте расширение на Mac."); return
                }
                do {
                    try self.link?.send(ChatRequest(op: .ping, epoch: epoch))
                    try await Task.sleep(for: .seconds(22))
                } catch is CancellationError { return }
                catch { self.fail("Не удалось связаться с Mac."); return }
            }
        }
    }

    func pause() {
        generation = UUID()
        documents.cancel()
        ssh = nil
        rpc.cancel()
        sheet = nil
        changing = false
        link?.close()
        link = nil
        heartbeat?.cancel()
        heartbeat = nil
        pageDeadline?.cancel()
        pageDeadline = nil
        fetching = false
        if pending != nil { unknown() }
        phase = .idle
        approvals = []
    }

    private func fail(_ reason: String) {
        pause()
        phase = .unavailable(reason)
    }

    func receive(_ frame: ChatPacket) {
        received = Date()
        if frame.type == .error { fail("Сессия изменилась. Подключитесь заново."); return }
        guard let origin = frame.epoch else { fail("Неизвестная версия чата."); return }
        if frame.type == .ready {
            guard frame.workspace == workspace.id, frame.version == 1, let items = frame.items,
                  Set(items.map(\.id)).count == items.count else {
                fail("Чат не соответствует выбранной сессии."); return
            }
            if let epoch, epoch != origin {
                clearPending()
                documents.restore([])
                sheet = nil
                rpc.cancel()
                draft = ""
                photo = nil
                queued = false
                notice = "В OMP открыт другой диалог."
            }
            epoch = origin
            rows = items
            pageAnchor = nil
            pageDeadline?.cancel()
            pageDeadline = nil
            fetching = false
            older = frame.more == true
            updateState(frame)
            phase = .online
            initialPage += 1
            return
        }
        guard online, origin == epoch else { return }
        switch frame.type {
        case .state: updateState(frame)
        case .result: rpc.receive(frame)
        case .item:
            guard let item = frame.item else { return }
            if let index = rows.lastIndex(where: { $0.id == item.id }) {
                guard rows[index] != item else { return }
                rows[index] = item
            } else {
                rows.append(item)
                if item.kind == .user { queued = false }
            }
            revision += 1
        case .page:
            guard fetching, let items = frame.items else { return }
            fetching = false
            pageDeadline?.cancel()
            pageDeadline = nil
            var ids = Set(rows.map(\.id))
            let incoming = items.filter { ids.insert($0.id).inserted }
            pageAnchor = rows.first?.id
            rows.insert(contentsOf: incoming, at: 0)
            older = frame.more == true && !incoming.isEmpty
        case .ack:
            guard let ticket, frame.ticket == ticket, let action = pending else { return }
            clearPending(discardFiles: ["busy", "expired", "waiting", "invalid", "stale", "rejected"].contains(frame.code ?? ""))
            switch frame.code {
            case "accepted", "queued":
                if action == .send {
                    draft = ""
                    photo = nil
                    documents.restore([])
                    queued = frame.code == "queued"
                }
            case "stopping", "resolved": break
            case "busy": notice = "OMP занят. Дождитесь ответа или отправьте в очередь."
            case "rejected": notice = "OMP отклонил сообщение. Проверьте терминал."
            case "expired": notice = "Запрос устарел. Сверьте время на устройствах."
            case "waiting": notice = "Сначала ответьте на вопрос OMP."
            case "stale": notice = "Этот запрос уже закрыт."
            case "duplicate": notice = "Сообщение уже отправлялось. Проверьте историю."
            default: notice = "Запрос отклонён. Проверьте текст и вложение."
            }
        default: break
        }
    }

    private func updateState(_ frame: ChatPacket) {
        panel = frame.panel
        model = frame.model ?? ""
        running = frame.running == true
        run = frame.run
        waiting = frame.waiting == true
        approvals = frame.approvals ?? []
        if !running { queued = false }
    }

    var enhanced: Bool { (panel?.version ?? 0) >= 2 }
    var displayTitle: String {
        guard let title = panel?.title, !title.trim.isEmpty else { return workspace.name }
        return title
    }

    func request(_ command: String, target: String? = nil, value: String? = nil, offset: Int? = nil,
                 choice: String? = nil, answers: [ChatAnswer]? = nil, token: String? = nil,
                 role: String? = nil, change: Bool = false) async throws -> ChatPage {
        guard online, let link, let epoch else { throw ChatProblem(code: "offline") }
        guard enhanced else { throw ChatProblem(code: "version") }
        let start = generation
        if change {
            guard !changing, pending == nil, !documents.busy else { throw ChatProblem(code: "busy") }
            changing = true
        }
        defer { if change && generation == start { changing = false } }
        let packet = ChatRequest(op: .control, epoch: epoch, choice: choice, command: command,
                                 target: target, value: value, offset: offset, answers: answers, token: token, role: role)
        let page = try await rpc.send(packet, on: link)
        guard start == generation && epoch == self.epoch else { throw ChatProblem(code: "changed") }
        try Task.checkCancellation()
        return page
    }

    func previousPage() {
        guard online, !fetching, older, let id = rows.first?.id, let epoch, let link else { return }
        do { try link.send(ChatRequest(op: .older, epoch: epoch, before: id)) }
        catch { fail("Не удалось загрузить историю."); return }
        fetching = true
        pageDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.fetching = false
            self?.notice = "История пока недоступна. Повторите загрузку."
        }
    }

    func attach(_ urls: [URL], in origin: UUID) {
        guard !urls.isEmpty, epoch == origin, canCompose else { return }
        notice = nil
        documents.add(urls) { [weak self] issue in self?.notice = issue }
    }

    func submit() {
        guard canSend, let epoch else { return }
        if documents.items.isEmpty {
            transmit(ChatRequest(op: .send, epoch: epoch, text: draft, photo: photo, queue: running))
            return
        }
        guard let ssh else { notice = ChatDocumentIssue.offline.localizedDescription; return }
        notice = nil
        let original = draft, image = photo, active = run, selected = panel?.selector
        documents.upload(via: ssh, text: original) { [weak self] text in
            guard let self else { return false }
            guard self.canCompose, self.epoch == epoch, self.panel?.selector == selected,
                  self.draft == original, self.photo == image, !self.running || (active != nil && self.run == active) else {
                self.notice = ChatDocumentIssue.changed.localizedDescription
                return false
            }
            return self.transmit(ChatRequest(op: .send, epoch: epoch, text: text, photo: image, queue: self.running))
        } failure: { [weak self] issue in self?.notice = issue }
    }

    func stop(_ target: UUID?) {
        guard running, let epoch, let target, target == run else {
            notice = "Этот ответ уже завершён."; return
        }
        transmit(ChatRequest(op: .stop, epoch: epoch, run: target))
    }

    func decide(_ item: ChatApproval, allow: Bool, in origin: UUID) {
        guard origin == epoch, approvals.contains(item), item.answerable else {
            notice = "Этот запрос больше не активен."; return
        }
        transmit(ChatRequest(op: .approve, epoch: origin, approval: item.id, choice: allow ? "once" : "deny"))
    }

    @discardableResult private func transmit(_ request: ChatRequest) -> Bool {
        guard online, let link, pending == nil else { return false }
        notice = nil
        do { try link.send(request) }
        catch { notice = "Не удалось отправить запрос."; return false }
        ticket = request.ticket
        pending = request.op
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(18)) } catch { return }
            self?.unknown()
        }
        return true
    }

    private func unknown() {
        clearPending()
        notice = "Нет подтверждения. Проверьте диалог перед повторной отправкой."
    }

    private func clearPending(discardFiles: Bool = false) {
        documents.resolve(discard: discardFiles)
        timeout?.cancel()
        timeout = nil
        ticket = nil
        pending = nil
    }
}
