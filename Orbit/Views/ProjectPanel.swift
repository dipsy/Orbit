import SwiftUI
import rootshellVNC

struct ProjectPanel: View {
    let session: Session
    @Bindable var desk: ProjectDesk
    @Environment(\.scenePhase) private var phase
    @State private var width: CGFloat = 0
    private var wide: Bool { width >= 580 }
    private var needsReview: Bool { JobInbox.shared.latest(on: session.mac.id)?.phase == .failed }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                projects
                ForEach(ProjectTab.allCases) { tab in
                    Button { desk.select(tab, in: session) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                            if wide || tab == desk.tab { Text(tab.rawValue).font(.footnote.weight(.semibold)) }
                        }
                        .padding(.horizontal, 9).frame(minWidth: 40, minHeight: 36)
                        .background(.white.opacity(tab == desk.tab ? 0.13 : 0), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityLabel(tab.rawValue).accessibilityIdentifier("project." + tab.rawValue)
                        .accessibilityAddTraits(tab == desk.tab ? .isSelected : [])
                }
                Spacer(minLength: 0)
                if width >= 770, let job = JobInbox.shared.latest(on: session.mac.id) {
                    Button { desk.select(.activity, in: session) } label: {
                        Label(job.phase.title, systemImage: job.phase.symbol)
                            .font(.caption.weight(.semibold)).foregroundStyle(.mint)
                    }
                }
                Button(action: capture) {
                    if desk.capturing { ProgressView() }
                    else if wide {
                        Label(needsReview ? "Review failure" : "Ask OMP", systemImage: "viewfinder").font(.footnote.weight(.semibold))
                            .foregroundStyle(.cyan).padding(.horizontal, 10)
                    } else { symbol("viewfinder").foregroundStyle(.cyan) }
                }.disabled(desk.capturing).accessibilityLabel("Ask OMP about this screen").accessibilityIdentifier("askScreen")
                Button { desk.hide() } label: { symbol("arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel("Full desktop").accessibilityIdentifier("closeProject")
            }.padding(.horizontal, 6).foregroundStyle(.white).buttonStyle(.plain)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 38).onEnded { event in
                    let shift = event.translation
                    guard abs(shift.width) > 1.5 * abs(shift.height), let tab = desk.tab,
                          let index = ProjectTab.allCases.firstIndex(of: tab) else { return }
                    let next = index + (shift.width < 0 ? 1 : -1)
                    if ProjectTab.allCases.indices.contains(next) { desk.select(ProjectTab.allCases[next], in: session) }
                })
                .background(Color(red: 0.087, green: 0.117, blue: 0.16))
            Divider()
            switch desk.tab {
            case .terminal:
                if let terminal = desk.terminal, let board = terminal.workspaces {
                    @Bindable var current = terminal
                    if let console = terminal.console {
                        SessionConsole(session: terminal, console: console).id(ObjectIdentifier(console))
                            .problem($current.notice)
                    } else { SSHWorkspacesView(session: terminal, board: board) }
                } else { ProgressView() }
            case .files:
                if let model = desk.files, let browser = model.files {
                    FilesView(session: model, browser: browser)
                } else { ProgressView() }
            case .activity:
                ProjectActivity(session: session)
            case nil: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.sky)
        .environment(\.colorScheme, .dark)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .sheet(isPresented: $desk.showTests) {
            if let board = desk.terminal?.workspaces {
                TestRunSheet(board: board, host: session.mac.name).privateWhileInactive()
            }
        }
        .sheet(item: $desk.draft) { item in
            if let board = desk.terminal?.workspaces {
                ScreenRequest(draft: item, board: board, host: session.mac.name).privateWhileInactive()
            }
        }
        .sheet(isPresented: $desk.showNewShell) {
            if let board = desk.terminal?.workspaces {
                NewWorkspaceView(board: board, kind: .shell, allowNative: false).privateWhileInactive()
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).frame(width: 39, height: 44).contentShape(Rectangle())
    }

    private var projects: some View {
        Menu {
            if let board = desk.terminal?.workspaces {
                Section("Projects on \(session.mac.name)") {
                    ForEach(board.records.filter(board.isRunning)) { item in
                        Button(item.name, systemImage: item.kind == .shell ? "terminal" : "sparkles") {
                            desk.switchProject(item)
                        }.disabled(board.busy != nil)
                    }
                    Button("New shell", systemImage: "plus") {
                        desk.select(.terminal, in: session)
                        desk.showNewShell = true
                    }.disabled(board.busy != nil || board.inventory?.hasTmux != true)
                    Button("Run tests…", systemImage: "checkmark.diamond") {
                        desk.select(.terminal, in: session)
                        desk.showTests = true
                    }.disabled(board.busy != nil || board.inventory?.hasTmux != true)
                    Button("Refresh projects", systemImage: "arrow.clockwise") { board.refresh() }
                        .disabled(board.busy != nil)
                }
            }
            if !session.openSessions().isEmpty {
                Section("Open sessions") {
                    ForEach(session.openSessions()) { other in
                        Button("\(other.mac.name) · \(other.sessionTitle)", systemImage: other.service.symbol) {
                            session.switchSession(to: other.id)
                        }
                    }
                }
            }
            Button("Minimize workspace", systemImage: "rectangle.on.rectangle") { session.minimize() }
        } label: { symbol("rectangle.stack") }
        .accessibilityLabel("Switch project").accessibilityIdentifier("projectPicker")
    }

    private func capture() {
        guard let client = session.desktop, !session.observing, !desk.capturing else { return }
        desk.capturing = true
        Task {
            defer { desk.capturing = false }
            let image = await client.captureDesktop()
            guard session.desktop === client, !session.suspended, !session.requiresUnlock, !session.observing,
                  desk.tab != nil, phase == .active else { return }
            guard let image else { session.notice = "Wait for the next frame and try again."; return }
            desk.select(.terminal, in: session)
            desk.terminal?.console?.hideKeyboard()
            desk.draft = AgentDraft(image: image)
        }
    }
}

private struct ProjectActivity: View {
    let session: Session
    @State private var history: [MachineMetrics] = []
    @Environment(\.scenePhase) private var phase
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label(session.mac.name, systemImage: "waveform.path.ecg").font(.headline)
                    Spacer()
                    Text(session.route?.rawValue ?? "SSH").foregroundStyle(.secondary).font(.caption)
                }
                if let values = history.last {
                    if history.count > 1 {
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(history.indices, id: \.self) { index in
                                Capsule().fill(Color.blue.gradient).frame(maxWidth: 9)
                                    .frame(height: max(2, (history[index].cpu ?? 0) * 0.46))
                            }
                        }.frame(maxWidth: .infinity, minHeight: 46, alignment: .bottomLeading)
                            .accessibilityLabel("CPU history")
                    }
                    ActivityPanel(values: values)
                } else if failed { Text("Activity unavailable. Retrying…").foregroundStyle(.secondary) }
                else { ProgressView("Reading activity…") }
                JobList(computer: session.mac.id)
            }.padding(18)
        }
        .background { OrbitBackdrop(quiet: true) }
        .environment(\.colorScheme, .dark)
        .task(id: phase) {
            guard phase == .active, let client = session.ssh else { return }
            while !Task.isCancelled && !session.suspended && !session.requiresUnlock {
                do {
                    let values = try await client.metrics()
                    guard session.ssh === client, !Task.isCancelled else { return }
                    StatusCenter.shared.record(values, for: session.mac)
                    if history.count >= 60 { history.removeFirst() }
                    history.append(values)
                    failed = false
                } catch { failed = true; history.removeAll() }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
