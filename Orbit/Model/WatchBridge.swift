import Foundation
import UIKit
import WatchConnectivity

extension WatchSnapshot {
    @MainActor init(catalog: StatusCatalog, feed: FleetSnapshot?, created: Date) {
        var groups = [UUID: String]()
        for target in catalog.targets {
            for id in target.members ?? [] { groups[id] = target.title }
        }
        let rows = catalog.targets.filter { !$0.folder }.map { item in
            let local = JobInbox.shared.latest(on: item.id)
            let received = feed?.events?.filter { $0.valid(for: item.id, now: created) }.max { $0.time < $1.time }
            let current = [local, received].compactMap { $0 }.max { $0.time < $1.time }
            return WatchDevice(id: item.id, name: item.title, symbol: item.symbol, folder: groups[item.id],
                               reading: catalog.reading(item.id, feed: feed, at: created), job: current)
        }
        self.init(created: created, enabled: true, devices: rows)
    }
}

@MainActor final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()
    private var channel: WCSession?
    private var lastRequest = Date.distantPast
    private var preference: Bool {
        let defaults = UserDefaults.standard
        return ["shareWatchStatus", "statusWidgets"].allSatisfy {
            defaults.object(forKey: $0) == nil || defaults.bool(forKey: $0)
        }
    }

    func start() {
        guard UIDevice.current.userInterfaceIdiom == .phone, WCSession.isSupported() else { return }
        let session = WCSession.default
        channel = session
        session.delegate = self
        session.activate()
    }

    private var available: WCSession? {
        guard let channel, channel.activationState == .activated, channel.isPaired,
              channel.isWatchAppInstalled else { return nil }
        return channel
    }

    private func packet(feed: FleetSnapshot? = nil) -> Data? {
        guard preference else {
            return try? WatchSnapshot(created: .now, enabled: false, devices: []).encoded()
        }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-orbit-ui-test") {
            guard ProcessInfo.processInfo.arguments.contains("-orbit-board-fixture") else { return nil }
            return try? WatchSnapshot(catalog: StatusCenter.shared.catalog, feed: nil, created: .now).encoded()
        }
        #endif
        guard let directory = StatusStorage.load(.directory, as: StatusCatalog.self) else { return nil }
        var latest: FleetSnapshot?
        if let server = StatusStorage.load(.collector, as: Collector.self),
           let current = feed ?? StatusStorage.load(.feed, as: FleetSnapshot.self),
           current.collector == server.id { latest = current }
        return try? WatchSnapshot(catalog: directory, feed: latest, created: .now).encoded()
    }

    func publish() {
        guard let session = available, let data = packet() else { return }
        send(data, over: session)
    }

    private func send(_ data: Data, over session: WCSession) {
        // Keep only the newest pending inventory, even when the Watch is away.
        for transfer in session.outstandingFileTransfers where transfer.file.metadata?["orbitStatus"] != nil {
            transfer.cancel()
        }
        if data.count <= WatchSnapshot.contextLimit {
            if session.isReachable && !preference {
                session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
            }
            do {
                try session.updateApplicationContext(["orbitStatus": data])
                return
            } catch { }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".orbitwatch")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            session.transferFile(url, metadata: ["orbitStatus": true])
        } catch { try? FileManager.default.removeItem(at: url) }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { Task { @MainActor in self.publish() } }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.publish() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        if url.pathExtension == "orbitwatch" { try? FileManager.default.removeItem(at: url) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                             replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            guard let current = self.available, current === session else { replyHandler(Data()); return }
            if messageData != Data([1]) {
                guard self.preference, let call = WatchTaskRequest.read(messageData) else {
                    replyHandler(WatchTaskReply("disabled").encoded)
                    return
                }
                let response = await WatchTaskRelay.shared.handle(call)
                replyHandler(response.encoded)
                return
            }
            let refresh = self.preference && Date().timeIntervalSince(self.lastRequest) >= 30
            if refresh { self.lastRequest = .now }
            let feed = refresh ? await WidgetFeed.shared.latest() : nil
            guard let data = self.packet(feed: feed) else { replyHandler(Data()); return }
            if data.count <= WatchSnapshot.contextLimit {
                replyHandler(data)
            } else {
                self.send(data, over: current)
                replyHandler(Data([1]))
            }
        }
    }
}
