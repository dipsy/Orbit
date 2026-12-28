import Foundation
import NIOCore
import NIOSSH

/// A second SSH session channel over the verified connection. Only a UUID goes into exec.
@MainActor final class ChatLink {
    enum Event: Sendable {
        case opened(Channel)
        case packet(ChatPacket)
        case ended(String)
    }
    private var channel: Channel?
    private var closed = false
    private let deliver: (Event) -> Void

    init(parent: Channel, workspace: UUID, deliver: @escaping (Event) -> Void) {
        self.deliver = deliver
        let receive: @Sendable (Event) -> Void = { [weak self] event in
            DispatchQueue.main.async {
                guard let self, !self.closed else {
                    if case .opened(let channel) = event { channel.close(promise: nil) }
                    return
                }
                if case .opened(let channel) = event { self.channel = channel }
                self.deliver(event)
            }
        }
        parent.eventLoop.execute {
            do {
                let ssh = try parent.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let result = parent.eventLoop.makePromise(of: Channel.self)
                result.futureResult.whenFailure { _ in receive(.ended("Не удалось открыть канал чата по SSH.")) }
                ssh.createChannel(result, channelType: .session) { child, _ in
                    child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(ChatHandler(workspace: workspace, receive: receive))
                    }
                }
            } catch { receive(.ended("Соединение SSH закрылось.")) }
        }
    }

    func send(_ request: ChatRequest) throws {
        guard !closed, let channel, channel.isActive else { throw WorkspaceError.unavailable }
        let data = try request.line()
        let packet = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: data)))
        let deliver = self.deliver
        channel.writeAndFlush(packet).whenFailure { _ in
            DispatchQueue.main.async { deliver(.ended("Не удалось передать сообщение.")) }
        }
    }

    func close() {
        closed = true
        channel?.close(promise: nil)
        channel = nil
    }
}

private final class ChatHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private var decoder = ChatFramer()
    private let workspace: UUID
    private let receive: @Sendable (ChatLink.Event) -> Void
    private var exitCode: Int?
    private var ended = false

    init(workspace: UUID, receive: @escaping @Sendable (ChatLink.Event) -> Void) {
        self.workspace = workspace
        self.receive = receive
    }

    func channelActive(context: ChannelHandlerContext) {
        receive(.opened(context.channel))
        let command = """
        export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        bridge="$HOME/.local/lib/orbit-chat/connect.mjs"
        [ -r "$bridge" ] && command -v node >/dev/null || exit 78
        exec node "$bridge" '\(workspace.uuidString.lowercased())'
        """
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let packet = unwrapInboundIn(data)
        guard !ended, packet.type == .channel, case .byteBuffer(let bytes) = packet.data else { return }
        do {
            try decoder.feed(bytes.readableBytesView) { [receive] packet in receive(.packet(packet)) }
        } catch {
            finish("Mac вернул непонятный ответ. Проверьте версию Orbit Chat.", context: context)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let exit as SSHChannelRequestEvent.ExitStatus: exitCode = exit.exitStatus
        case is ChannelFailureEvent: finish("Mac отклонил запуск чата.", context: context)
        default: break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        let message = exitCode == 78 || exitCode == 127
            ? "Расширение чата не отвечает. В терминале OMP выполните /reload или откройте новую сессию."
            : "Чат отключён. Проверьте, что OMP запущен."
        finish(message, context: context)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish("Связь с OMP прервалась.", context: context)
    }

    private func finish(_ reason: String, context: ChannelHandlerContext) {
        guard !ended else { return }
        ended = true
        receive(.ended(reason))
        if context.channel.isActive { context.close(promise: nil) }
    }
}
