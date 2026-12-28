import SwiftUI
import SwiftTerm

private struct TerminalSurface: UIViewRepresentable {
    let console: Console
    let theme: TerminalTheme
    let size: Int
    func makeUIView(context: Context) -> TerminalView {
        console.configure(theme, size: size)
        return console.view
    }
    func updateUIView(_ uiView: TerminalView, context: Context) { console.configure(theme, size: size) }
}

struct TerminalScreen: View {
    let session: Session
    let console: Console
    var showChat: (() -> Void)?
    @AppStorage("terminalTheme") private var theme = TerminalTheme.graphite
    @AppStorage("terminalFont") var size = 14
    @State var appearance = false
    @State var keySetup = false
    @State var declinedKey = false
    @State var typing = false
    @State var finding = false
    @State private var query = ""
    @State private var match: Bool?
    @FocusState private var searchFocus: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var phase
    @State var changeRoute: Route?
    var active: Bool { session.phase == .connected }
    var workspace: Workspace? { session.workspaces?.selection }
    var accent: SwiftUI.Color { SwiftUI.Color(uiColor: theme.tint) }
    var ink: SwiftUI.Color { SwiftUI.Color(uiColor: theme.text) }
    var muted: SwiftUI.Color { ink.opacity(contrast == .increased ? 0.9 : 0.72) }
    private var panel: SwiftUI.Color { SwiftUI.Color(uiColor: theme.background) }
    private var border: SwiftUI.Color { accent.opacity(contrast == .increased ? 0.92 : typing ? 0.80 : 0.46) }
    var offerKey: Bool {
        active && session.service == .terminal && !session.mac.useSSHKey && !session.keyEnabled
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 650
            let short = geometry.size.height < 320
            let gutter: CGFloat = wide ? 12 : 7
            VStack(spacing: 0) {
                let insets = headerInsets(geometry)
                Group {
                    if finding { findBar }
                    else { titleBar(width: geometry.size.width - insets.leading - insets.trailing) }
                }.padding(insets)
                VStack(spacing: 0) {
                    if !short { contextBar(wide: wide) }
                    TerminalSurface(console: console, theme: theme, size: size)
                        .padding(.horizontal, wide ? 15 : 11)
                        .padding(.top, short ? 8 : 1).padding(.bottom, 5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(!finding)
                        .layoutPriority(-1)
                }
                .background(panel)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(active ? border : ink.opacity(0.18), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, gutter)
                if !active {
                    disconnected
                } else if !typing && !finding {
                    shortcutRow(width: geometry.size.width - 2 * gutter)
                        .padding(.horizontal, gutter)
                } else {
                    Color.clear.frame(height: 6)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background {
            ZStack(alignment: .top) {
                panel
                SwiftUI.Color.black.opacity(0.49)
                LinearGradient(colors: [.clear, accent.opacity(0.075)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 140).mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom))
            }.ignoresSafeArea()
        }
        .foregroundStyle(ink).tint(accent)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            typing = console.view.isFirstResponder
            console.view.onFocus = { [state = $typing] active in state.wrappedValue = active }
        }
        .onDisappear { console.view.onFocus = nil; closeFind() }
        .onChange(of: phase) { if phase != .active { closeFind() } }
        .onChange(of: session.workspaces?.message) {
            if let board = session.workspaces, let message = board.message {
                session.notice = message
                board.message = nil
            }
        }
        .onChange(of: active) { if !active { closeFind(); console.hideKeyboard() } }
        .sheet(isPresented: $keySetup) {
            NavigationStack { KeyView(session: session).toolbar { CloseButton() } }
                .privateWhileInactive()
        }
        .sheet(isPresented: $appearance) {
            NavigationStack { AppearanceView().toolbar { CloseButton() } }
        }
        .confirmationDialog(session.workspaces == nil ? "Switching routes closes this shell and opens a new one." : "Reconnect to this workspace over a different route?", isPresented: .init(
            get: { changeRoute != nil }, set: { if !$0 { changeRoute = nil } }
        ), titleVisibility: .visible, presenting: changeRoute) { route in
            Button("Connect via \(route.rawValue)") { session.start(only: route) }
        }
    }

    private var findBar: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(muted)
                .padding(.leading, 12).padding(.trailing, 8)
            TextField("Find in terminal", text: $query, prompt: Text("Find in terminal").foregroundStyle(muted))
                .font(.body).foregroundStyle(ink).tint(accent)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).focused($searchFocus)
                .onSubmit { find(backward: false) }
                .accessibilityIdentifier("terminalQuery")
            if match == false {
                Text("No match").font(.caption).foregroundStyle(muted)
                    .accessibilityIdentifier("noTerminalMatch")
            }
            Button { find(backward: true) } label: { symbol("chevron.up", size: 14) }
                .accessibilityLabel("Previous match").disabled(query.isEmpty)
            Button { find(backward: false) } label: { symbol("chevron.down", size: 14) }
                .accessibilityLabel("Next match").disabled(query.isEmpty)
            Button(action: closeFind) { symbol("xmark", size: 14) }
                .accessibilityLabel("Close find").accessibilityIdentifier("closeTerminalFind")
        }
        .buttonStyle(.plain).frame(height: 50)
        .task { searchFocus = true }
        .task(id: query) {
            guard !query.isEmpty else { console.view.clearSearch(); match = nil; return }
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard finding && !Task.isCancelled else { return }
            find(backward: false)
        }
    }

    private func find(backward: Bool) {
        guard !query.isEmpty else { return }
        match = backward ? console.view.findPrevious(query) : console.view.findNext(query)
    }

    private func closeFind() {
        guard finding else { return }
        searchFocus = false
        console.view.clearSearch()
        match = nil
        query = ""
        finding = false
    }

    private var disconnected: some View {
        HStack(spacing: 12) {
            Image(systemName: "bolt.slash").foregroundStyle(.orange)
            if case .failed(let reason) = session.phase { Text(reason).lineLimit(3) }
            else { Text("Session ended") }
            Spacer()
            Button("Reconnect", systemImage: "arrow.clockwise") { session.start(only: session.only) }
                .foregroundStyle(accent).frame(minHeight: 44).fixedSize()
        }
        .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 4)
    }

    private func shortcutRow(width: CGFloat) -> some View {
        let available = max(1, width - 50)
        let count = max(1, Int(available / 44))
        // A returning workspace can have zero available width during the display transition.
        let step = min(57, max(44, available / CGFloat(count)))
        return HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    shortcut("esc", width: step) { console.view.send([27]) }
                    shortcut("tab", width: step) { console.view.send([9]) }
                    shortcut("ctrl", width: step) { beginTyping(control: true) }
                    ForEach(Array(["←", "↑", "↓", "→"].enumerated()), id: \.offset) { i, arrow in
                        shortcut(arrow, width: step) {
                            console.view.send(txt: SessionKeyboard.cursor(["D","A","B","C"][i],
                                application: console.view.terminalInputStateSnapshot()?.applicationCursor ?? false, control: false, meta: false))
                        }
                    }
                    shortcut("⌥", width: step) { beginTyping(option: true) }.accessibilityLabel("Alt")
                    if workspace != nil {
                        shortcut("^B", width: step) { console.view.send([2]) }.accessibilityLabel("tmux prefix")
                    }
                    shortcut("^C", width: step) { console.view.send([3]) }
                    shortcut("^D", width: step) { console.view.send([4]) }
                    shortcut("^L", width: step) { console.view.send([12]) }
                    ForEach(["~", "/", "|", "-", "_"], id: \.self) { symbol in
                        shortcut(symbol, width: step) { console.view.send(txt: symbol) }
                    }
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            // Clip shortcuts before the fixed keyboard button on the cover.
            .frame(width: available, height: 44)
            .clipped().contentShape(Rectangle())
            Button { beginTyping() } label: {
                Image(systemName: "keyboard").font(.system(size: 19, weight: .medium)).foregroundStyle(ink)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Keyboard").accessibilityIdentifier(session.embedded ? "projectKeyboard" : "Keyboard")
        }
        .buttonStyle(.plain).padding(.vertical, 4)
    }

    private func beginTyping(control: Bool = false, option: Bool = false) {
        guard active else { return }
        let view = console.view
        view.controlModifier = control
        view.metaModifier = option
        (view.inputAccessoryView as? SessionKeyboard)?.refresh()
        if !view.becomeFirstResponder() { console.hideKeyboard() }
    }

    private func shortcut(_ name: String, width: CGFloat, press: @escaping () -> Void) -> some View {
        Button(action: press) {
            Text(name).font(.system(size: name.count == 1 ? 17 : 13, weight: .medium, design: .monospaced))
                .foregroundStyle(ink.opacity(0.94))
                .frame(width: width - 5, height: 32)
                .background(ink.opacity(contrast == .increased ? 0.17 : 0.095),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(width: width, height: 44).contentShape(Rectangle())
        }
    }
}
