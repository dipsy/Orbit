import Foundation
import LocalAuthentication
import CryptoKit
import NIOSSH
import Security
import SwiftUI

// This identity is exclusively for the fixed-command receiver. Never reuse a login key.
private struct WatchGrant: Codable {
    let host: UUID
    let address: String
    let username: String
    let port: UInt16
    let pin: String
    let seed: Data

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.orbit.watch-tasks.v1",
         kSecAttrAccount as String: "restricted-ed25519"]
    }
    static var publicFile: URL { URL.cachesDirectory.appendingPathComponent("orbit-watch.pub") }

    static func load() throws -> Self? {
        var q = query
        q[kSecReturnData as String] = true
        var raw: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &raw)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = raw as? Data else { throw Vault.AccessError(status: status) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func enroll(_ mac: Mac) throws -> Self {
        guard mac.useSSHKey, !mac.local.isEmpty, !mac.username.isEmpty,
              let pin = try Vault.read(mac.pinID) else { throw WorkspaceError.unavailable }
        let item = Self(host: mac.id, address: mac.local, username: mac.username, port: mac.sshPort,
                        pin: pin, seed: Curve25519.Signing.PrivateKey().rawRepresentation)
        var q = query
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        q[kSecValueData as String] = try JSONEncoder().encode(item)
        let result = SecItemAdd(q as CFDictionary, nil)
        guard result == errSecSuccess else { throw Vault.AccessError(status: result) }
        return item
    }

    static func disable() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Vault.AccessError(status: status) }
        try? FileManager.default.removeItem(at: publicFile)
    }
    func matches(_ mac: Mac) -> Bool {
        mac.id == host && mac.useSSHKey && address == mac.local && username == mac.username && port == mac.sshPort
    }
    var key: NIOSSHPrivateKey {
        get throws { NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: seed)) }
    }
    func exportPublicKey() throws -> String {
        let value = try String(openSSHPublicKey: key.publicKey) + " orbit-watch-omp"
        try Data((value + "\n").utf8).write(to: Self.publicFile, options: [.atomic, .completeFileProtection])
        return value
    }
}

struct WatchTaskSettings: View {
    let library: Library
    @State private var active: UUID?
    @State private var publicLine: String?
    @State private var error: String?
    @State private var pending = false
    @State private var probe: String?
    @AppStorage("statusWidgets") private var widgets = true
    @AppStorage("shareWatchStatus") private var sharing = true

    var body: some View {
        Form {
            Section {
                if let active {
                    Label(library.macs.first { $0.id == active }?.name ?? "Mac", systemImage: "applewatch")
                    if !widgets || !sharing { Text("Включите Settings → Status Widgets → Show on Apple Watch.") }
                    Button("Проверить связь с Mac") {
                        pending = true
                        Task {
                            let result = await WatchTaskRelay.shared.handle(WatchTaskRequest(host: active))
                            switch result.status {
                            case "empty", "ok": probe = "Mac доступен. Сессий OMP: \(result.sessions?.count ?? 0)"
                            default: probe = result.message
                            }
                            pending = false
                        }
                    }.disabled(pending)
                    if let probe { Text(probe).font(.footnote) }
                    Button("Отключить и удалить ключ", role: .destructive) {
                        do { try WatchGrant.disable(); self.active = nil; publicLine = nil; probe = nil }
                        catch { self.error = error.localizedDescription }
                    }
                } else {
                    ForEach(library.macs.filter { $0.useSSHKey && !$0.local.isEmpty && !$0.linux }) { mac in
                        Button("Включить для \(mac.name)") { enable(mac) }.disabled(pending)
                    }
                    Text("Сначала войдите на Mac по SSH с ключом устройства.").font(.footnote)
                }
            } footer: {
                Text("Часы смогут отправлять задания в OMP через заблокированный iPhone. Отдельный ключ доступен с первой разблокировки после перезагрузки. OMP сохраняет свои обычные права.")
            }
            if let publicLine {
                Section("Открытый ключ для Mac") {
                    Text(publicLine).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Скопировать открытый ключ") { UIPasteboard.general.string = publicLine }
                    Text("На Mac разрешите этому ключу только команду приёма заданий. Не добавляйте его как обычный ключ SSH.").font(.footnote)
                }
            }
        }
        .navigationTitle("Задания с часов")
        .onAppear { do { try refresh() } catch { self.error = error.localizedDescription } }
        .problem($error)
    }

    private func refresh() throws {
        let grant = try WatchGrant.load()
        active = grant?.host
        publicLine = try grant?.exportPublicKey()
    }
    private func enable(_ mac: Mac) {
        pending = true
        Task {
            defer { pending = false }
            do {
                guard try Vault.read(mac.pinID) != nil else {
                    error = "Сначала подключитесь к этому Mac в Orbit по SSH."
                    return
                }
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: "Разрешить задания OMP с Apple Watch") else { return }
                _ = try WatchGrant.enroll(mac)
                try refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor final class WatchTaskRelay {
    static let shared = WatchTaskRelay()
    private var busy = false

    func handle(_ call: WatchTaskRequest) async -> WatchTaskReply {
        guard !busy else { return WatchTaskReply("busy") }
        guard let grant = try? WatchGrant.load(), call.host == grant.host,
              let data = UserDefaults.standard.data(forKey: "macs.v1"),
              let macs = try? JSONDecoder().decode([Mac].self, from: data),
              macs.contains(where: grant.matches),
              let key = try? grant.key else { return WatchTaskReply("disabled") }
        let records = (try? WorkspaceBook(macID: grant.host).all()) ?? []
        let agents = records.filter { $0.kind == .agent && $0.username == grant.username }
        if call.op == "send" {
            guard let id = call.workspace, agents.contains(where: { $0.id.uuidString.lowercased() == id })
            else { return WatchTaskReply("gone") }
        }
        guard let payload = try? JSONEncoder().encode(call), WatchTaskRequest.read(payload) != nil
        else { return WatchTaskReply("invalid") }
        busy = true
        defer { busy = false }
        let response = await exchange(grant, key, payload)
        guard response.status == "ok" else { return response }
        let targets = (response.sessions ?? []).compactMap { item -> WatchTarget? in
            guard let agent = agents.first(where: { $0.id.uuidString.lowercased() == item.workspace }),
                  UUID(uuidString: item.session) != nil else { return nil }
            var value = item
            value.title = String(agent.name.prefix(60))
            return value
        }
        return WatchTaskReply(targets.isEmpty ? "empty" : "ok", targets)
    }

    private func exchange(_ grant: WatchGrant, _ key: NIOSSHPrivateKey, _ payload: Data) async -> WatchTaskReply {
        let connection = SSHConnection()
        defer { connection.close() }
        return await withCheckedContinuation { continuation in
            var done = false
            var sent = false
            var timer: Task<Void, Never>?
            @MainActor func finish(_ value: WatchTaskReply) {
                guard !done else { return }
                done = true
                timer?.cancel()
                connection.receive = { event in
                    if case .verify(_, let promise) = event { promise.fail(CancellationError()) }
                }
                continuation.resume(returning: value)
            }
            timer = Task {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                finish(WatchTaskReply(sent ? "unknown" : "mac"))
            }
            connection.receive = { event in
                switch event {
                case .verify(let fingerprint, let promise):
                    guard fingerprint == grant.pin else {
                        promise.fail(CancellationError())
                        finish(WatchTaskReply("trust"))
                        return
                    }
                    promise.succeed(())
                case .workspaceReady(let parent):
                    guard !sent, !done, (try? WatchGrant.load())?.seed == grant.seed else {
                        finish(WatchTaskReply("disabled")); return
                    }
                    sent = true
                    Task {
                        do {
                            let data = try await WorkspaceExec.watch(payload, over: parent)
                            finish(try JSONDecoder().decode(WatchTaskReply.self, from: data))
                        } catch { finish(WatchTaskReply("unknown")) }
                    }
                case .authenticationFailed: finish(WatchTaskReply("auth"))
                case .failed, .ended: finish(WatchTaskReply(sent ? "unknown" : "mac"))
                default: break
                }
            }
            connection.connect(host: grant.address, port: grant.port,
                               login: Login(username: grant.username, password: ""), key: key, workspaces: true)
        }
    }
}
