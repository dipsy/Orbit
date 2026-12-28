import SwiftUI
import WatchConnectivity
import WatchKit

struct WatchComposer: View {
    let host: UUID
    let name: String
    @State private var choices: [WatchTarget] = []
    @State private var target: WatchTarget?
    @State private var draft = ""
    @State private var ticket = UUID()
    @State private var pending: UUID?
    @State private var timeout: Task<Void, Never>?
    @State private var notice: String?
    @State private var delivered = false
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss

    private var text: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            if delivered {
                Label("Передано в OMP", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if let target { Text(target.label).font(.caption) }
                Button("Готово") { dismiss() }
            } else if let target {
                Button {
                    self.target = nil
                    notice = nil
                    ticket = UUID()
                    refresh()
                } label: {
                    VStack(alignment: .leading) {
                        Text(target.label).font(.headline)
                        Text(target.folder + " · " + target.workspace.prefix(6)).font(.caption2).foregroundStyle(.cyan)
                    }
                }.disabled(pending != nil)
                TextField("Надиктовать", text: $draft)
                    .accessibilityLabel("Надиктовать задание")
                    .onChange(of: draft) { ticket = UUID(); notice = nil }
                    .disabled(pending != nil)
                if !text.isEmpty {
                    Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if !WatchTaskRequest.accepts(text) {
                        Text("Одна строка до 3000 байт, без команд в начале.").font(.caption).foregroundStyle(.orange)
                    }
                }
                Button { confirm = true } label: {
                    Label("Отправить", systemImage: "paperplane.fill").foregroundStyle(.cyan)
                }.disabled(pending != nil || !WatchTaskRequest.accepts(text))
            } else {
                Section("Сессия OMP") {
                    ForEach(choices) { item in
                        Button {
                            target = item
                            ticket = UUID()
                            notice = nil
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.label).font(.headline)
                                Text(item.folder + " · " + item.workspace.prefix(6)).font(.caption2).foregroundStyle(.cyan)
                            }
                        }
                    }
                    if pending == nil {
                        Button("Обновить", systemImage: "arrow.clockwise", action: refresh)
                    }
                }
            }
            if pending != nil { ProgressView(target == nil ? "Ищу сессии" : "Отправляю") }
            if let notice { Text(notice).font(.footnote).foregroundStyle(.orange) }
        }
        .navigationTitle(target == nil ? name : "Задание")
        .privacySensitive()
        .onAppear { if target == nil && pending == nil { refresh() } }
        .onDisappear { timeout?.cancel(); pending = nil }
        .alert("Отправить в OMP?", isPresented: $confirm) {
            Button("Отправить") {
                guard let target, WatchTaskRequest.accepts(text) else { return }
                exchange(WatchTaskRequest(host: host, target: target, text: text, ticket: ticket))
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text([name, target?.label ?? "", target?.folder ?? "", text].joined(separator: "\n"))
        }
    }

    private func refresh() {
        choices = []
        exchange(WatchTaskRequest(host: host))
    }

    private func exchange(_ call: WatchTaskRequest) {
        guard pending == nil else { return }
        let connection = WCSession.default
        guard connection.activationState == .activated, connection.isReachable,
              let data = try? JSONEncoder().encode(call) else {
            notice = WatchTaskReply("phone").message
            return
        }
        notice = nil
        let attempt = UUID()
        pending = attempt
        let failure = WatchTaskReply(call.op == "send" ? "unknown" : "phone")
        timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(14)) } catch { return }
            finish(failure, attempt)
        }
        connection.sendMessageData(data, replyHandler: { result in
            let response = try? JSONDecoder().decode(WatchTaskReply.self, from: result)
            Task { @MainActor in finish(response ?? failure, attempt) }
        }, errorHandler: { _ in
            Task { @MainActor in finish(failure, attempt) }
        })
    }

    private func finish(_ reply: WatchTaskReply, _ attempt: UUID) {
        guard pending == attempt else { return }
        timeout?.cancel()
        pending = nil
        if reply.status == "ok", let items = reply.sessions, !items.isEmpty {
            choices = items
        } else if reply.status == "accepted" {
            draft = ""
            delivered = true
            WKInterfaceDevice.current().play(.success)
        } else {
            notice = reply.message
            WKInterfaceDevice.current().play(.failure)
        }
    }
}
