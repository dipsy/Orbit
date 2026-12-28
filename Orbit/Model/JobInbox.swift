import SwiftUI
import UserNotifications
import Observation

@MainActor @Observable final class JobInbox {
    static let shared = JobInbox()
    private(set) var events: [String: JobEvent] = [:]
    var pending: JobEvent?
    private(set) var permission: UNAuthorizationStatus = .notDetermined
    private static let chatKey = "orbit.localChatAlerts"
    private var chatAlerts = UserDefaults.standard.dictionary(forKey: chatKey) as? [String: Double] ?? [:]
    @ObservationIgnored private var watchers = [UUID: Task<Void, Never>]()
    @ObservationIgnored private var watched = [UUID: Set<UUID>]()
    @ObservationIgnored private var connections = [UUID: Source]()
    private final class Source {
        weak var channel: SSHConnection?
        init(_ channel: SSHConnection) { self.channel = channel }
    }
    private static let storeKey = "recentAgentStates"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey),
           let saved = try? JSONDecoder().decode([String: JobEvent].self, from: data) {
            events = saved.filter { $0.value.valid(for: $0.value.host) }
        }
    }

    func chatEnabled(_ id: UUID) -> Bool { chatAlerts[id.uuidString] != nil }

    func tracks(_ item: Workspace) -> Bool { item.monitored == true || chatEnabled(item.id) }

    func refreshPermission() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func setChatAlerts(_ enabled: Bool, item: Workspace, session: Session) async {
        guard item.kind == .agent, item.monitored != true else { return }
        if enabled {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            await refreshPermission()
            guard permission == .authorized || permission == .provisional || permission == .ephemeral else { return }
        }
        guard let connection = session.ssh, session.workspaces?.selection?.id == item.id else { return }
        let key = item.id.uuidString
        if enabled {
            chatAlerts[key] = Date().timeIntervalSince1970
            follow(item.id, on: session.mac.id, via: connection)
        } else {
            stop(item.id)
        }
        UserDefaults.standard.set(chatAlerts, forKey: Self.chatKey)
    }

    func receiveChat(_ signal: ChatActivity?, item: UUID, host: UUID) {
        guard let signal, signal.job == item, let since = chatAlerts[item.uuidString],
              let phase = JobEvent.Phase(rawValue: signal.phase),
              signal.time >= since else { return }
        receive(JobEvent(host: host, job: item, id: signal.id, phase: phase, time: signal.time), on: host)
    }

    func requestPermission() {
        Task {
            let center = UNUserNotificationCenter.current()
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            permission = await center.notificationSettings().authorizationStatus
        }
    }

    func follow(_ id: UUID, on host: UUID, via channel: SSHConnection) {
        watched[host, default: []].insert(id)
        if connections[host]?.channel === channel && watchers[host] != nil { return }
        watchers[host]?.cancel()
        let source = Source(channel)
        connections[host] = source
        watchers[host] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let ids = self.watched[host], !ids.isEmpty, source.channel != nil else { break }
                if UIApplication.shared.applicationState == .active {
                    await self.check(source, host, Array(ids))
                }
                do { try await Task.sleep(for: .seconds(9)) } catch { break }
            }
            if let self, self.connections[host] === source {
                self.watchers[host] = nil
                self.connections[host] = nil
            }
        }
    }

    private func check(_ source: Source, _ host: UUID, _ ids: [UUID]) async {
        for start in stride(from: 0, to: ids.count, by: 64) {
            guard let channel = source.channel, !Task.isCancelled else { return }
            let batch = Array(ids.dropFirst(start).prefix(64))
            guard let data = try? await channel.run(.events(batch)), !Task.isCancelled else { return }
            for line in data.split(separator: 10) where line.count <= 512 {
                if let signal = try? JSONDecoder().decode(ChatActivity.self, from: Data(line)),
                   signal.session != nil, batch.contains(signal.job), watched[host]?.contains(signal.job) == true {
                    receiveChat(signal, item: signal.job, host: host)
                    continue
                }
                guard let event = try? JSONDecoder().decode(JobEvent.self, from: Data(line)),
                      batch.contains(event.job), watched[host]?.contains(event.job) == true else { continue }
                receive(event, on: host)
            }
        }
    }

    func acceptReported(_ reports: [JobEvent]) {
        for (host, group) in Dictionary(grouping: reports, by: \.host) {
            guard let records = try? WorkspaceBook(macID: host).all() else { continue }
            let allowed = Set(records.filter { $0.monitored == true }.map(\.id))
            for event in group where allowed.contains(event.job) { receive(event, on: host) }
        }
    }

    func latest(on host: UUID) -> JobEvent? {
        events.values.filter { $0.valid(for: host) }.max { $0.time < $1.time }
    }

    func receive(_ event: JobEvent, on host: UUID, notify: Bool = true) {
        guard event.valid(for: host) else { return }
        let key = event.job.uuidString
        if let previous = events[key], previous.id == event.id || previous.time > event.time { return }
        events[key] = event
        save()
        WatchBridge.shared.publish()
        let chat = chatEnabled(event.job)
        guard notify, event.phase != .running, Date().timeIntervalSince(event.date) < (chat ? 86400 : 600),
              chat || !PushRegistration.shared.active else { return }
        let content = UNMutableNotificationContent()
        content.title = chat ? "Orbit · Oh My Pi" : "Orbit · Workspace"
        if chat {
            switch event.phase {
            case .waiting: content.body = "OMP ждёт вашего ответа"
            case .stopped: content.body = "Ответ остановлен"
            case .failed: content.body = "При выполнении возникла ошибка"
            default: content.body = "Ответ готов"
            }
        } else { content.body = event.phase.title }
        content.sound = .default
        content.threadIdentifier = key
        content.userInfo = ["orbit": String(decoding: (try? JSONEncoder().encode(event)) ?? Data(), as: UTF8.self)]
        let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func clearAlerts(_ jobs: Set<UUID>) {
        if let pending, jobs.contains(pending.job) { self.pending = nil }
        let keys = jobs.map(\.uuidString)
        for key in keys { chatAlerts[key] = nil }
        UserDefaults.standard.set(chatAlerts, forKey: Self.chatKey)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: keys)
        center.removeDeliveredNotifications(withIdentifiers: keys)
    }

    func stop(_ id: UUID) {
        clearAlerts([id])
        for host in Array(watched.keys) { watched[host]?.remove(id) }
        events[id.uuidString] = nil
        save()
    }

    func remove(_ host: UUID) {
        let records = (try? WorkspaceBook(macID: host).all()) ?? []
        let jobs = events.values.filter { $0.host == host }.map(\.job)
        clearAlerts(Set(records.map(\.id)).union(watched[host] ?? []).union(jobs))
        watchers.removeValue(forKey: host)?.cancel()
        watched[host] = nil
        connections[host] = nil
        events = events.filter { $0.value.host != host }
        save()
    }

    private func save() {
        events = events.filter { $0.value.valid(for: $0.value.host) }
        UserDefaults.standard.set(try? JSONEncoder().encode(events), forKey: Self.storeKey)
    }
}

struct JobList: View {
    let computer: UUID
    private let inbox = JobInbox.shared
    var body: some View {
        let records = (try? WorkspaceBook(macID: computer).all()) ?? []
        let states = inbox.events.values.filter { $0.valid(for: computer) }.sorted { $0.time > $1.time }
        if !states.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent jobs").font(.subheadline.bold())
                ForEach(states.prefix(6)) { event in
                    HStack {
                        Image(systemName: event.phase.symbol)
                            .foregroundStyle(event.phase == .waiting ? Color.orange : Color.action)
                        VStack(alignment: .leading) {
                            Text(records.first { $0.id == event.job }?.name ?? "Oh My Pi").font(.subheadline)
                            Text(event.phase.title).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(event.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
