import Foundation
import Network
import Observation

@Observable @MainActor
final class Library {
    static let lockByDefault = true
    private(set) var macs: [Mac]
    private(set) var folders: [DeviceFolder] = []
    let previews = PreviewStore()
    let tailnet = TailnetDirectory()
    let defaults: UserDefaults
    private static let key = "macs.v1"

    init(defaults: UserDefaults = .standard) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-orbit-ui-test") {
            // Keep a test library across cold launches without touching saved profiles.
            let testID = ProcessInfo.processInfo.environment["ORBIT_TEST_LIBRARY"] ?? UUID().uuidString
            let testStore = UserDefaults(suiteName: "app.orbit.ui-tests.\(testID)")!
            if !ProcessInfo.processInfo.arguments.contains("-orbit-test-lock") {
                testStore.set(false, forKey: "lockLibrary")
            }
            self.defaults = testStore
            if let data = testStore.data(forKey: Self.key), let saved = try? JSONDecoder().decode([Mac].self, from: data) {
                macs = saved
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-scroll-gallery") {
                let models = ["Mac mini", "Mac Studio", "MacBook Pro", "Office iMac", "ZGX7", "ZGX8",
                              "Mac Pro", "MacBook Air", "DGX Spark", "Acer GN100", "Asus GX10", "Dell GB10"]
                macs = (0..<36).map { i in
                    let model = models[i % models.count]
                    return Mac(name: i < models.count ? model : "\(model) \(i / models.count + 1)",
                               local: "device-\(i).example", username: "demo", wallpaper: Wallpaper.at(i).rawValue)
                }
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-folder-gallery") {
                let names = ["Mac Studio", "MacBook Pro", "Office iMac", "Mac mini", "Build server", "Storage", "ZGX7", "ZGX8", "DGX Spark", "Acer GN100", "ThinkStation PGX", "Lab Mac Pro"]
                macs = names.enumerated().map { i, name in
                    Mac(name: name, local: "device-\(i).example", username: "demo", wallpaper: Wallpaper.at(i).rawValue)
                }
                let ids = macs.map(\.id)
                let demo = [DeviceFolder(name:"Macs", tint:.blue, emblem:.macs, members:Set(ids[0...3])),
                            DeviceFolder(name:"Servers", tint:.mint, emblem:.servers, members:Set(ids[4...5])),
                            DeviceFolder(name:"Inference", tint:.violet, emblem:.inference, members:Set(ids[6...10]))]
                testStore.set(try? JSONEncoder().encode(demo), forKey: DeviceFolder.storageKey)
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-linux-install") {
                macs = [Mac(name:"ZGX7", local:"127.0.0.1", username:"sparkqa", screenLogin:.vnc,
                            sshPort:12242, platform:"Linux", screenEnabled:false)]
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-sparks") {
                let open = ProcessInfo.processInfo.environment["ORBIT_DUO_POSE"] == "open"
                macs = ["ZGX7", "ZGX8", "DGX Spark", "Acer GN100", "Asus GX10", "Dell GB10", "AI TOP ATOM", "ThinkStation PGX", "MSI EdgeXpert"].enumerated().map { index, name in
                    Mac(name: name, local: index == 0 ? "127.0.0.1" : "spark-\(index).example", username: "demo",
                        sshPort: open ? 12222 : 12221)
                }
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-gallery") {
                macs = ["Mac Studio", "MacBook Pro", "Office iMac", "Mac mini"].enumerated().map { index, name in
                    Mac(name: name, local: "studio-\(index).example", tailscale: "studio-\(index).ts.example",
                        preferred: index.isMultiple(of: 2) ? .tailscale : .local,
                        username: "demo", wallpaper: Wallpaper.at(index).rawValue)
                }
            } else if ProcessInfo.processInfo.arguments.contains("-orbit-fixture") {
                let open = ProcessInfo.processInfo.environment["ORBIT_DUO_POSE"] == "open"
                let account = ProcessInfo.processInfo.arguments.contains("-orbit-key-user") ? "orbit-key-test" : "demo"
                macs = [Mac(name: "Studio", local: "127.0.0.1", tailscale: "127.0.0.2", preferred: .local,
                            username: account, screenLogin: .vnc, screenPort: open ? 15992 : 15991, sshPort: open ? 12222 : 12221,
                            platform: ProcessInfo.processInfo.arguments.contains("-orbit-mac-controls") ? "macOS" : nil)]
            } else {
                macs = []
            }
            if testStore.data(forKey: Self.key) == nil {
                // Relaunches must preserve fixture identity.
                testStore.set(try? JSONEncoder().encode(macs), forKey: Self.key)
            }
            folders = DeviceFolder.load(from: testStore, devices: macs)
            return
        }
        #endif
        self.defaults = defaults
        macs = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Mac].self, from: $0) } ?? []
        folders = DeviceFolder.load(from: defaults, devices: macs)
    }

    func folder(for id: UUID) -> DeviceFolder? {
        folders.first { $0.members.contains(id) }
    }

    private func writeFolders(_ value: [DeviceFolder]) throws {
        guard folders != value else { return }
        defaults.set(try JSONEncoder().encode(value), forKey: DeviceFolder.storageKey)
        folders = value
    }

    func saveFolder(_ draft: DeviceFolder, editing original: DeviceFolder? = nil) throws {
        if let issue = draft.issue(in: folders) { throw DeviceFolder.Problem(issue) }
        if let original, original.id != draft.id || !folders.contains(original) {
            throw DeviceFolder.Problem("This folder changed in another window. Reopen it to edit the current devices.")
        }
        var folder = draft
        folder.name = draft.name.trim
        folder.members.formIntersection(Set(macs.map(\.id)))
        var next = folders
        for index in next.indices { next[index].members.subtract(folder.members) }
        if let index = next.firstIndex(where: { $0.id == folder.id }) { next[index] = folder }
        else { next.append(folder) }
        try writeFolders(next)
    }

    func move(_ deviceID: UUID, to folderID: UUID?) throws {
        guard macs.contains(where: { $0.id == deviceID }) else { return }
        var next = folders
        for index in next.indices { next[index].members.remove(deviceID) }
        if let folderID {
            guard let index = next.firstIndex(where: { $0.id == folderID }) else {
                throw DeviceFolder.Problem("This folder is no longer available.")
            }
            next[index].members.insert(deviceID)
        }
        try writeFolders(next)
    }

    func removeFolder(_ id: UUID) throws {
        try writeFolders(folders.filter { $0.id != id })
    }

    func artwork(for mac: Mac) -> Wallpaper {
        mac.wallpaper.flatMap(Wallpaper.init(rawValue:)) ?? Wallpaper.at(macs.firstIndex { $0.id == mac.id } ?? macs.count)
    }

    func save(_ mac: Mac, passwords: EditorPasswords = .init()) throws {
        let index = macs.firstIndex { $0.id == mac.id }
        let old = index.map { macs[$0] }
        let changed = old.map { !$0.sameLoginSettings(as: mac) } ?? false
        var next = mac
        next.screenSlot = changed ? nil : old?.screenSlot
        next.sshSlot = changed ? nil : old?.sshSlot
        var staged = [String]()
        var rows = macs
        do {
            // Stage credentials before replacing the saved profile.
            for (service, login) in try passwords.logins(for: mac) {
                if service == .desktop { next.screenSlot = UUID() }
                else { next.sshSlot = UUID() }
                let id = next.passwordID(service)
                try Vault.saveSecret(JSONEncoder().encode(login), to: id)
                staged.append(id)
            }
            if let index { rows[index] = next } else { rows.append(next) }
            let data = try JSONEncoder().encode(rows)
            if changed {
                try previews.remove(mac.id)
                try old?.erasePasswords()
            }
            defaults.set(data, forKey: Self.key)
            macs = rows
        } catch {
            for id in staged { try? Vault.remove(id) }
            throw error
        }
        if let old, !changed {
            for service in [Service.desktop, .terminal] where old.passwordID(service) != next.passwordID(service) {
                try Vault.remove(old.passwordID(service))
            }
        }
    }

    func toggleFavorite(_ mac: Mac) throws {
        for index in macs.indices {
            macs[index].pinned = mac.id == macs[index].id && mac.pinned != true
        }
        defaults.set(try JSONEncoder().encode(macs), forKey: Self.key)
    }

    func enableDeviceKey(for original: Mac, username: String) throws {
        guard !username.isEmpty, let index = macs.firstIndex(where: { $0.id == original.id }),
              macs[index].sameLoginSettings(as: original),
              macs[index].username.isEmpty || macs[index].username == username
        else { throw WorkspaceError.unavailable }
        var rows = macs
        rows[index].username = username
        rows[index].useSSHKey = true
        rows[index].sshSlot = nil
        let data = try JSONEncoder().encode(rows)
        try Vault.remove(macs[index].passwordID(.terminal))
        defaults.set(data, forKey: Self.key)
        macs = rows
    }

    /// Keep the SSH and screen credentials independent.
    func usePrivateDesktop(for original: Mac, username: String) throws {
        guard let i = macs.firstIndex(where: { $0.id == original.id }),
              macs[i].username.isEmpty || macs[i].username == username else { throw WorkspaceError.unavailable }
        var expected = original
        expected.screenLogin = .vnc
        expected.screenPort = 5909
        if macs[i].sameLoginSettings(as: expected) && macs[i].offersScreen { return }
        guard macs[i].sameLoginSettings(as: original) else { throw WorkspaceError.unavailable }
        var rows = macs
        let oldScreen = rows[i].passwordID(.desktop)
        let changed = rows[i].screenLogin != .vnc || rows[i].screenPort != 5909
        rows[i].screenEnabled = true
        rows[i].platform = "Linux"
        rows[i].screenLogin = .vnc
        rows[i].screenPort = 5909
        rows[i].options.tunnel = true
        if changed { rows[i].screenSlot = nil }
        let encoded = try JSONEncoder().encode(rows)
        if changed {
            try previews.remove(original.id)
            try Vault.remove(oldScreen)
        }
        defaults.set(encoded, forKey: Self.key)
        macs = rows
    }

    func remove(_ mac: Mac) throws {
        if tailnet.source == mac.id { try tailnet.forget() }
        try mac.erasePasswords()
        try Vault.remove(mac.pinID)
        try previews.remove(mac.id)
        defaults.removeObject(forKey: mac.displayIDKey)
        if defaults === UserDefaults.standard { JobInbox.shared.remove(mac.id) }
        WorkspaceBook(macID: mac.id, defaults: defaults).clear()
        try move(mac.id, to: nil)
        macs.removeAll { $0.id == mac.id }
        defaults.set(try JSONEncoder().encode(macs), forKey: Self.key)
    }
}
