import Foundation
import Observation
import HarborBridge

enum WorkspaceKind: String, Codable, CaseIterable {
    case shell = "Shell", agent = "Oh My Pi"
}

/// Workspace names are for display. Only the UUID addresses a session.
struct Workspace: Identifiable, Codable, Equatable {
    var id = UUID()
    let name: String
    let kind: WorkspaceKind
    let directory: String
    let username: String
    var monitored: Bool?
    var target: AgentWorkspace { AgentWorkspace(id: id) }
}

struct WorkspaceBook {
    let macID: UUID
    let defaults: UserDefaults
    init(macID: UUID, defaults: UserDefaults = .standard) {
        self.macID = macID
        self.defaults = defaults
    }
    private var key: String { "workspaces.v1.\(macID)" }
    func all() throws -> [Workspace] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return try JSONDecoder().decode([Workspace].self, from: data)
    }
    func save(_ workspace: Workspace) throws {
        var rows = try all().filter { $0.id != workspace.id }
        rows.insert(workspace, at: 0)
        defaults.set(try JSONEncoder().encode(rows), forKey: key)
    }
    func forget(_ id: UUID) throws {
        let rows = try all().filter { $0.id != id }
        defaults.set(try JSONEncoder().encode(rows), forKey: key)
    }
    func clear() { defaults.removeObject(forKey: key) }
}

@Observable @MainActor
final class Workspaces {
    enum Operation: Equatable {
        case checking, starting, attaching, opening, loadingModels, installing(WorkspaceTool)
    }
    private weak var ssh: SSHConnection?
    private let book: WorkspaceBook
    private(set) var username = ""
    private(set) var inventory: WorkspaceInventory?
    private(set) var records = [Workspace]()
    private(set) var models = [OmpModel]()
    private(set) var busy: Operation?
    private(set) var selection: Workspace?
    private(set) var attached = false
    private(set) var chat: ChatStore?
    @ObservationIgnored private var drafts = [UUID: ChatDraft]()
    var message: String?
    var modelError: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var resumeID: UUID?
    @ObservationIgnored private var incoming: ProjectReference?

    func requestResume(_ reference: ProjectReference) { incoming = reference }
    @ObservationIgnored var showScreen: () -> Void = {}
    @ObservationIgnored var interactive = true

    init(book: WorkspaceBook) { self.book = book }

    func connect(_ connection: SSHConnection, username: String) {
        if self.username != username {
            chat?.pause()
            chat = nil
            drafts.removeAll()
            resumeID = nil
            records = []
        }
        self.username = username
        ssh = connection
        refresh()
    }

    func offline() {
        chat?.pause()
        if let selection { resumeID = selection.id }
        pending?.cancel()
        pending = nil
        ssh = nil
        selection = nil
        inventory = nil
        busy = nil
        attached = false
        models = []
        modelError = nil
    }

    func isRunning(_ workspace: Workspace) -> Bool {
        inventory?.live.contains(workspace.id) == true
    }

    private func reloadRecords() throws {
        records = try book.all().filter { $0.username == username }
    }

    private func perform(_ operation: Operation, _ work: @escaping @MainActor (SSHConnection) async throws -> Void) {
        guard let connection = ssh, interactive, busy == nil else { return }
        busy = operation
        message = nil
        pending = Task { [weak self] in
            do {
                try await work(connection)
                guard let self, self.ssh === connection, !Task.isCancelled else { return }
                if self.busy == operation { self.busy = nil }
            } catch {
                guard let self, self.ssh === connection, !Task.isCancelled else { return }
                self.busy = nil
                if operation == .loadingModels { self.modelError = error.localizedDescription }
                else { self.message = error.localizedDescription }
            }
        }
    }

    func refresh() {
        perform(.checking) { [weak self] connection in
            let result = try await connection.run(.inventory)
            guard let self, let status = WorkspaceInventory(result) else { throw WorkspaceError.noTools }
            try self.reloadRecords()
            for item in self.records where JobInbox.shared.tracks(item) {
                JobInbox.shared.follow(item.id, on: self.book.macID, via: connection)
            }
            self.inventory = status
            if let item = self.incoming, self.interactive {
                self.incoming = nil
                guard status.live.contains(item.id) else { throw WorkspaceError.missing }
                if !self.records.contains(where: { $0.id == item.id }) {
                    try self.book.save(Workspace(id: item.id, name: "Continued " + item.kind.rawValue,
                                                 kind: item.kind, directory: "~", username: self.username))
                    try self.reloadRecords()
                }
                self.resumeID = item.id
            }
            if let resumeID = self.resumeID, self.interactive {
                self.resumeID = nil
                if let previous = self.records.first(where: { $0.id == resumeID }), self.isRunning(previous) {
                    try self.attach(previous, connection)
                } else {
                    self.message = "The workspace is no longer running. Orbit didn’t start a replacement."
                }
            }
        }
    }

    func install(_ tool: WorkspaceTool) {
        guard let inventory, !inventory.has(tool) else { return }
        perform(.installing(tool)) { [weak self] connection in
            _ = try await connection.run(.install(tool))
            let data = try await connection.run(.inventory)
            guard let self, let latest = WorkspaceInventory(data) else { throw WorkspaceError.noTools }
            self.inventory = latest
            if !latest.has(tool) { self.message = "Refresh after checking the installation on your host." }
        }
    }

    func loadModels() {
        modelError = nil
        perform(.loadingModels) { [weak self] connection in
            let data = try await connection.run(.models)
            do { self?.models = try OmpModel.parse(data) }
            catch { self?.modelError = "Couldn’t read the model list. Enter a model selector instead." }
        }
    }

    /// Save the UUID before sending the creation request.
    func create(name: String, kind: WorkspaceKind, plan: AgentLaunch, track: Bool = false, request: AgentInput? = nil, test: ProjectTest? = nil) {
        guard let inventory, inventory.hasTmux, !name.trim.isEmpty, name.trim.count <= 80 else { return }
        if kind == .agent && !inventory.hasOMP { message = "Install Oh My Pi on this host first."; return }
        let tracked = kind == .agent && (track || request != nil)
        let workspace = Workspace(name: name.trim, kind: kind, directory: plan.directory, username: username,
                                  monitored: track ? true : nil)
        let operation: WorkspaceCommand
        if let test {
            operation = .tests(workspace.target, host: book.macID, directory: plan.directory, test, alerts: track)
        } else if tracked {
            operation = .monitored(workspace.target, plan, screenshot: request != nil)
        } else {
            operation = kind == .agent ? .createAgent(workspace.target, plan) : .createShell(workspace.target, directory: plan.directory)
        }
        perform(.starting) { [weak self] connection in
            guard let self else { return }
            if tracked {
                try await AgentInput.stage(request, workspace: workspace.id, computer: self.book.macID, alerts: track, over: connection)
                try Task.checkCancellation()
                guard self.interactive else { throw CancellationError() }
            }
            try self.book.save(workspace)
            try self.reloadRecords()
            self.resumeID = workspace.id
            if track { JobInbox.shared.follow(workspace.id, on: self.book.macID, via: connection) }
            do {
                _ = try await connection.run(operation)
            } catch let error as WorkspaceError {
                // Keep uncertain launches available for reattachment.
                if case .failed = error {
                    self.resumeID = nil
                    if tracked { JobInbox.shared.stop(workspace.id) }
                    try self.book.forget(workspace.id)
                    try self.reloadRecords()
                }
                throw error
            }
            guard let latest = WorkspaceInventory(try await connection.run(.inventory)) else { throw WorkspaceError.noTools }
            self.inventory = latest
            self.resumeID = nil
            guard latest.live.contains(workspace.id) else {
                throw WorkspaceError.missing
            }
            if self.interactive { try self.attach(workspace, connection) }
        }
    }

    func open(_ workspace: Workspace) {
        guard let ssh, busy == nil, interactive, isRunning(workspace) else { return }
        do { try attach(workspace, ssh) }
        catch { message = error.localizedDescription }
    }

    private func attach(_ workspace: Workspace, _ connection: SSHConnection) throws {
        guard records.contains(workspace), workspace.username == username else { throw WorkspaceError.missing }
        try connection.attach(workspace.target)
        if chat?.workspace.id != workspace.id {
            chat?.pause()
            chat = workspace.kind == .agent ? ChatStore(workspace: workspace) : nil
            if let draft = drafts.removeValue(forKey: workspace.id) { chat?.restore(draft) }
        }
        selection = workspace
        busy = .attaching
        attached = false
    }

    func didAttach() {
        attached = true
        busy = nil
    }

    private func stash() {
        if let chat, let draft = chat.currentDraft {
            if drafts.count >= 8, let oldest = drafts.min(by: { $0.value.saved < $1.value.saved }) {
                drafts[oldest.key] = nil
            }
            drafts[chat.workspace.id] = draft
        }
        chat?.pause()
        chat = nil
    }

    func switchDialog(in session: Session, from source: ChatStore, to item: ChatEntry?) throws {
        guard self.chat === source, source.pending == nil, !source.changing, let ssh, let inventory, inventory.hasTmux, inventory.hasOMP,
              interactive, busy == nil, attached, let folder = source.panel?.folder, !folder.isEmpty,
              !session.suspended, !session.requiresUnlock else { throw ChatProblem(code: "busy") }
        let destination: Workspace?
        let resume: AgentResume
        if let item {
            guard UUID(uuidString: item.id) != nil, item.id != source.panel?.session else { throw ChatProblem(code: "stale") }
            destination = item.workspace.flatMap { id in records.first { $0.id == id && $0.kind == .agent } }
            if item.workspace != nil && destination == nil { throw ChatProblem(code: "stale") }
            resume = .identifier(item.id)
        } else {
            destination = nil
            resume = .fresh(UUID())
        }
        let launch = try AgentLaunch(surface: inventory.hasTern ? .ternPlain : .terminal, directory: folder, resume: resume)
        stash()
        session.console?.end()
        session.console = nil
        selection = nil
        attached = false
        resumeID = nil
        ssh.detach()
        if let destination { try attach(destination, ssh) }
        else { create(name: "Oh My Pi " + String(records.count + 1), kind: .agent, plan: launch) }
    }

    func detach() {
        stash()
        let interrupted = busy == .attaching
        ssh?.detach()
        selection = nil
        resumeID = nil
        attached = false
        if interrupted { busy = nil }
        refresh()
        if interrupted { message = "Couldn’t attach. Refresh and check that this workspace is still running." }
    }

    func forget(_ record: Workspace) {
        guard busy == nil, inventory != nil, !isRunning(record) else { return }
        do {
            if resumeID == record.id { resumeID = nil }
            try book.forget(record.id)
            drafts[record.id] = nil
            JobInbox.shared.stop(record.id)
            try reloadRecords()
        } catch { message = error.localizedDescription }
    }

    func openOnMac(_ workspace: Workspace? = nil) {
        guard inventory?.canOpenDesktop == true else { return }
        if let workspace, !records.contains(workspace) { return }
        perform(.opening) { [weak self] connection in
            do {
                _ = try await connection.run(workspace.map { .showInTern($0.target) } ?? .openTern)
            } catch WorkspaceError.failed {
                throw TernUnavailable()
            }
            guard let self, self.interactive else { return }
            self.showScreen()
        }
    }

    func startInTern(_ plan: AgentLaunch) {
        guard plan.surface == .ternDesktop, inventory?.canOpenDesktop == true, inventory?.hasOMP == true else { return }
        perform(.opening) { [weak self] connection in
            do { _ = try await connection.run(.newTernAgent(plan)) }
            catch WorkspaceError.failed { throw TernUnavailable() }
            guard let self, self.interactive else { return }
            self.showScreen()
        }
    }

    private struct TernUnavailable: LocalizedError {
        var errorDescription: String? { "Tern couldn’t open on the Mac. Check the installation and sign in to the Mac desktop." }
    }
}
