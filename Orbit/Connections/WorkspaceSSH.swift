import Foundation
import NIOCore
import NIOSSH
import HarborBridge

enum WorkspaceError: LocalizedError {
    case unavailable, timeout, tooLarge, denied, missing, failed(Int), invalidDirectory, noTools
    var errorDescription: String? {
        switch self {
        case .unavailable: "The SSH connection closed. Reconnect to check the workspace."
        case .timeout: "The Mac didn’t respond in time. Refresh before trying again."
        case .tooLarge: "The Mac returned more data than Orbit can display."
        case .denied: "Remote Login refused this request. Check your account’s permissions."
        case .missing: "That workspace has ended. Start another workspace or resume a saved OMP conversation."
        case .failed(90): "Tailscale CLI is unavailable on this device."
        case .failed(91), .failed(92): "Use a regular Debian or Ubuntu account with sudo access."
        case .failed(93): "Complete the VNC password setup first."
        case .failed(94): "The desktop couldn’t start. Check whether another service is already using display :9 or port 5909."
        case .failed(95): "Start the private desktop first."
        case .failed(96): "The app couldn’t open. Check the installation and desktop login."
        case .failed(78): "Automatic installation supports macOS and Linux on Apple silicon, ARM64 or x86-64."
        case .failed(80): "Install tmux with the host’s package manager, then refresh. Orbit never requests administrator privileges."
        case .failed(81): "The host couldn’t download the installer over HTTPS."
        case .failed(82): "The installer has changed. Orbit stopped before running it. Check the official release and update Orbit."
        case .failed(83): "The installer finished, but the tool isn’t on the SSH path yet. Refresh after checking your host."
        case .failed(let code): "The Mac returned exit code \(code). Check the folder and the tools installed on the Mac."
        case .invalidDirectory: "Enter an absolute folder path or a path starting with ~/."
        case .noTools: "Couldn’t read workspace information. Check that Remote Login allows SSH commands."
        }
    }
}

/// Only the NIO event loop touches channel state.
final class WorkspaceExec: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let request: String
    private let limit: Int
    private let promise: EventLoopPromise<Data>
    private var output = Data()
    private var input: Data?
    private var status: Int?
    private var channel: Channel?
    private var finished = false

    private init(_ request: String, limit: Int, promise: EventLoopPromise<Data>) {
        self.request = request
        self.limit = limit
        self.promise = promise
    }

    static func execute(_ operation: WorkspaceCommand, over parent: Channel) async throws -> Data {
        try await execute(operation.script(), limit: operation.limit, seconds: operation.timeoutSeconds, over: parent)
    }

    static func metrics(over parent: Channel) async throws -> MachineMetrics {
        guard let file = Bundle.main.url(forResource: "sample", withExtension: "sh") else { throw WorkspaceError.unavailable }
        let script = try String(contentsOf: file, encoding: .utf8)
        let quoted = script.replacingOccurrences(of: "'", with: "'\\''")
        let response = try await execute("/bin/sh -c '\(quoted)'", limit: 4096, seconds: 10, over: parent)
        let result = try JSONDecoder().decode(MachineMetrics.self, from: response)
        guard result.valid else { throw WorkspaceError.unavailable }
        return result
    }

    static func watch(_ data: Data, over parent: Channel) async throws -> Data {
        guard data.count <= 8000 else { throw WorkspaceError.tooLarge }
        return try await execute("orbit-watch-v1", limit: 32768, seconds: 5, over: parent, input: data + Data([10]))
    }

    private static func execute(_ request: String, limit: Int, seconds: Int64, over parent: Channel, input: Data? = nil) async throws -> Data {
        let eventLoop = parent.eventLoop
        let promise = eventLoop.makePromise(of: Data.self)
        eventLoop.execute {
            let handler = WorkspaceExec(request, limit: limit, promise: promise)
            handler.input = input
            let timeout = eventLoop.scheduleTask(in: .seconds(seconds)) {
                handler.finish(.failure(WorkspaceError.timeout))
            }
            promise.futureResult.whenComplete { _ in timeout.cancel() }
            do {
                let ssh = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let ready = eventLoop.makePromise(of: Channel.self)
                ready.futureResult.whenFailure { _ in handler.finish(.failure(WorkspaceError.denied)) }
                ssh.createChannel(ready, channelType: .session) { child, _ in
                    child.eventLoop.makeCompletedFuture {
                        guard !handler.finished else { throw WorkspaceError.timeout }
                        try child.pipeline.syncOperations.addHandler(handler)
                    }
                }
            } catch { handler.finish(.failure(WorkspaceError.unavailable)) }
        }
        return try await promise.futureResult.get()
    }

    private func finish(_ result: Result<Data, Error>) {
        guard !finished else { return }
        finished = true
        promise.completeWith(result)
        channel?.close(promise: nil)
        channel = nil
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !finished else { context.close(promise: nil); return }
        channel = context.channel
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: request, wantReply: true), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !finished else { return }
        let packet = unwrapInboundIn(data)
        guard packet.type == .channel, case .byteBuffer(let bytes) = packet.data else { return }
        guard bytes.readableBytes <= limit - output.count else {
            finish(.failure(WorkspaceError.tooLarge))
            return
        }
        output.append(contentsOf: bytes.readableBytesView)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            if let input, !finished {
                self.input = nil
                let packet = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: input)))
                context.channel.writeAndFlush(packet, promise: nil)
            }
        case let exit as SSHChannelRequestEvent.ExitStatus: status = exit.exitStatus
        case is SSHChannelRequestEvent.ExitSignal: finish(.failure(WorkspaceError.unavailable))
        case is ChannelFailureEvent: finish(.failure(WorkspaceError.denied))
        default: break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        channel = nil
        guard let status else { finish(.failure(WorkspaceError.unavailable)); return }
        switch status {
        case 0: finish(.success(output))
        case 73: finish(.failure(WorkspaceError.missing))
        default: finish(.failure(WorkspaceError.failed(status)))
        }
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { finish(.failure(WorkspaceError.unavailable)) }
}
