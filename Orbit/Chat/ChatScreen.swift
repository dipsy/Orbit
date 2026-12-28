import SwiftUI

/// The PTY stays attached to the same tmux pane while the native view is visible.
struct SessionConsole: View {
    let session: Session
    let console: Console
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if let chat = session.workspaces?.chat, session.phase == .connected {
            ZStack {
                if chat.terminal {
                    TerminalScreen(session: session, console: console, showChat: {
                        console.hideKeyboard()
                        chat.terminal = false
                    })
                } else {
                    ChatScreen(session: session, chat: chat)
                }
            }
            .onAppear { resume(chat) }
            .onDisappear { chat.pause() }
            .onChange(of: chat.panel?.activity, initial: true) {
                JobInbox.shared.receiveChat(chat.panel?.activity, item: chat.workspace.id, host: session.mac.id)
            }
            .onChange(of: phase) {
                if phase == .background { chat.pause() }
                if phase == .active { resume(chat) }
            }
            .onChange(of: session.requiresUnlock || session.suspended) { _, blocked in
                if blocked { chat.pause() } else { resume(chat) }
            }
            .onChange(of: chat.terminal) {
                if !chat.terminal && !chat.online && chat.phase != .connecting { resume(chat, retry: true) }
            }
        } else {
            TerminalScreen(session: session, console: console)
        }
    }

    private func resume(_ chat: ChatStore, retry: Bool = false) {
        guard !session.requiresUnlock, !session.suspended, phase == .active, retry || chat.phase == .idle else { return }
        chat.connect(session.ssh)
    }
}

struct ChatScreen: View {
    let session: Session
    @Bindable var chat: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var atBottom = true
    @State private var upgradeHidden = false
    @State private var jump = 0
    @State private var follow = true

    private var subtitle: String {
        switch chat.phase {
        case .idle, .connecting: return "Подключение…"
        case .unavailable: return "Нет связи с OMP"
        case .online:
            if chat.waiting || !chat.approvals.isEmpty { return "Ждёт ответа" }
            if chat.running { return "Работает…" }
            if chat.enhanced {
                let detail = [chat.panel?.project, chat.panel?.planning == true ? "План" : nil, chat.panel?.effort]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !detail.isEmpty { return detail.joined(separator: " · ") }
            }
            return chat.model.isEmpty ? session.mac.name : chat.model
        }
    }

    private func terminal() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        chat.terminal = true
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider().opacity(0.55)
            switch chat.phase {
            case .connecting, .idle:
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Подключаюсь к OMP…").font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let issue):
                ScrollView {
                    VStack(spacing: 14) {
                        ConnectionIcon(service: .terminal, omp: true, size: 48)
                        Text("Не удалось открыть чат").font(.title3.bold())
                        Text(issue).multilineTextAlignment(.center).font(.subheadline).foregroundStyle(.secondary)
                        Button("Подключиться снова") { chat.connect(session.ssh) }.buttonStyle(ActionStyle())
                        Button("Открыть терминал", action: terminal).buttonStyle(ActionStyle(primary: false))
                    }.padding(24).frame(maxWidth: 440).padding(.top, 26).frame(maxWidth: .infinity)
                }.frame(maxHeight: .infinity)
            case .online:
                if !chat.enhanced && !upgradeHidden {
                    HStack(spacing: 8) {
                        Button(action: terminal) {
                            Label("Для новых функций введите /reload в терминале OMP.", systemImage: "arrow.clockwise")
                                .font(.footnote).multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Button { upgradeHidden = true } label: { icon("xmark") }.accessibilityLabel("Скрыть")
                    }.padding(.leading, 15).background(Color.action.opacity(0.07))
                }
                transcript
                VStack(spacing: 0) {
                    ChatApprovalBar(chat: chat, host: session.mac.name, showTerminal: terminal)
                    ChatComposer(chat: chat, host: session.mac.name) { jump += 1 }
                }
                .padding(.horizontal, 12).padding(.bottom, 7).padding(.top, 7)
                .frame(maxWidth: 780)
            }
        }
        .background {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Color.action.opacity(scheme == .dark ? 0.09 : 0.04), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 280).ignoresSafeArea()
                }
        }
        .tint(Color.action)
        .privacySensitive()
        .sheet(item: $chat.sheet) { pane in
            ChatPanelView(pane: pane, chat: chat, session: session)
                .id(pane).privateWhileInactive()
        }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            Button { session.leaveWorkspace() } label: { icon("chevron.left") }
                .accessibilityLabel("Назад к сессиям").accessibilityIdentifier("Back to workspaces")
            Button { chat.show(.sessions) } label: {
                HStack(spacing: 9) {
                    ConnectionIcon(service: .terminal, omp: true, size: 32).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(verbatim: chat.displayTitle).font(.headline).lineLimit(1).truncationMode(.middle)
                            if chat.enhanced {
                                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 5) {
                            Circle().fill(chat.online ? Color.green : Color.orange).frame(width: 6, height: 6)
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("chatHistory").disabled(!chat.online || !chat.enhanced)
            Spacer(minLength: 0)
            if chat.online { ChatContextRing(chat: chat) }
            Button(action: terminal) { icon("terminal") }
                .accessibilityLabel("Терминал").accessibilityIdentifier("chatTerminal")
            Menu {
                if chat.enhanced && chat.online {
                    Section {
                        Button("Новый диалог", systemImage: "square.and.pencil") { chat.show(.sessions, new: true) }
                        ForEach([ChatPane.sessions, .rename, .changes], id: \.id) { pane in
                            Button(pane.title, systemImage: pane.icon) { chat.show(pane) }
                        }
                    }
                    Section {
                        ForEach([ChatPane.models, .effort, .context, .plan, .alerts, .help], id: \.id) { pane in
                            Button(pane.title, systemImage: pane.icon) { chat.show(pane) }
                        }
                    }
                }
                Section(session.mac.name) {
                    Button("Переподключить чат", systemImage: "arrow.clockwise") { chat.connect(session.ssh) }
                    Button("Файлы", systemImage: "folder") { session.switchTo(.files) }
                    if let board = session.workspaces, board.inventory?.canOpenDesktop == true {
                        Button("Открыть в Tern", systemImage: "display") { board.openOnMac(chat.workspace) }
                    }
                    Button("Свернуть", systemImage: "rectangle.on.rectangle") { session.minimize() }
                }
                if !session.openSessions().isEmpty {
                    Section("Открытые сессии") {
                        ForEach(session.openSessions()) { other in
                            Button(other.sessionTitle, systemImage: other.service.symbol) { session.switchSession(to: other.id) }
                        }
                    }
                }
            } label: { icon("ellipsis.circle") }.accessibilityLabel("Действия чата").accessibilityIdentifier("chatMenu")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5).frame(minHeight: 58)
        .background(.thinMaterial)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 19, weight: .medium))
            .frame(width: 44, height: 44).contentShape(Rectangle()).foregroundStyle(Color.action)
    }

    private var emptyState: some View {
        VStack(spacing: 11) {
            ConnectionIcon(service: .terminal, omp: true, size: 62)
            Text("Oh My Pi").font(.title2.bold())
            Label(chat.workspace.directory, systemImage: "folder")
                .font(.footnote.monospaced()).lineLimit(2).truncationMode(.middle)
            Text("Задайте вопрос о проекте или прикрепите файлы через «+».")
                .font(.subheadline).frame(maxWidth: 278).padding(.top, 3)
        }
        .foregroundStyle(.secondary).multilineTextAlignment(.center)
        .padding(.top, 44).padding(.horizontal, 20).frame(maxWidth: .infinity)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 11) {
                    if chat.older {
                        Button {
                            follow = false
                            chat.previousPage()
                        } label: {
                            if chat.fetching { ProgressView() }
                            else { Label("Ранее", systemImage: "arrow.up.circle") }
                        }.disabled(chat.fetching).font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    if chat.rows.isEmpty && !chat.running { emptyState }
                    ForEach(chat.rows) { row in
                        ChatRow(item: row).equatable().id(row.id)
                    }
                    if chat.running && !chat.waiting && chat.approvals.isEmpty && chat.rows.last?.working != true {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("OMP работает…").font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 9)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16).padding(.top, 10)
                .frame(maxWidth: 780).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentSize.height - geo.visibleRect.maxY < 65
            } action: { _, bottom in
                atBottom = bottom
                if bottom { follow = true }
                else if follow { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { follow = false }
                if phase == .idle && !follow { follow = atBottom }
            }
            .overlay(alignment: .bottomTrailing) {
                if !atBottom {
                    Button { jump += 1 } label: {
                        Image(systemName: "arrow.down").font(.body.bold()).frame(width: 42, height: 42)
                            .background(.regularMaterial, in: Circle()).shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                    }.accessibilityLabel("К последнему сообщению").padding(14)
                }
            }
            .onChange(of: chat.pageAnchor) {
                if let anchor = chat.pageAnchor { proxy.scrollTo(anchor, anchor: .top) }
            }
            .onChange(of: chat.initialPage, initial: true) {
                follow = true
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: chat.revision) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: jump) {
                follow = true
                withAnimation(reduced ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
}
