import SwiftUI
import SwiftTerm

extension TerminalScreen {
    func symbol(_ name: String, size: CGFloat = 16) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .medium))
            .foregroundStyle(muted).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    func headerInsets(_ geometry: GeometryProxy) -> EdgeInsets {
        var result = EdgeInsets()
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let width = geometry.size.width
            for region in geometry.reservedRegions(kind: .occlusion) where region.isActive {
                let rect = region.frame
                guard rect.maxY > 0, rect.minY < 50 else { continue }
                if rect.midX < width * 0.25 { result.leading = max(result.leading, rect.maxX + 6) }
                if rect.midX > width * 0.75 { result.trailing = max(result.trailing, width - rect.minX + 6) }
            }
        }
        #endif
        return result
    }

    func titleBar(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            if session.workspaces != nil {
                Button { session.leaveWorkspace() } label: { symbol("chevron.left") }
                    .accessibilityLabel("Back to workspaces")
            } else {
                Button(action: session.onClose) { symbol("xmark", size: 14) }
                    .accessibilityLabel("Disconnect")
            }
            HStack(spacing: 7) {
                Circle().fill(active ? SwiftUI.Color(red: 0.41, green: 0.85, blue: 0.65) : .orange)
                    .frame(width: 7, height: 7)
                Text(session.mac.name).font(.system(.subheadline, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(active ? "SSH connected" : "Session ended")
            .accessibilityIdentifier("sshStatus")
            .layoutPriority(1)
            Rectangle().fill(ink.opacity(0.14)).frame(width: 1, height: 16).padding(.horizontal, 12)
            sessionTab
            if width >= 650 && active {
                ForEach(session.openSessions().prefix(width >= 840 ? 3 : 1)) { other in
                    Button { session.switchSession(to: other.id) } label: {
                        Label(other.sessionTitle, systemImage: other.service.symbol)
                            .font(.subheadline).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 12).frame(maxWidth: 136, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("terminalTab." + other.service.rawValue)
                }
            }
            Spacer(minLength: 4)
            if let showChat, active {
                Button(action: showChat) { symbol("bubble.left.and.bubble.right", size: 18) }
                    .accessibilityLabel("Чат OMP").accessibilityIdentifier("terminalChat")
            }
            if active, let board = session.workspaces, let workspace, board.inventory?.canOpenDesktop == true {
                Button { board.openOnMac(workspace) } label: {
                    if board.busy == .opening { ProgressView().frame(width: 44, height: 44) }
                    else { symbol("display") }
                }.accessibilityLabel("Show in Tern on Mac").disabled(board.busy != nil)
            }
            if active && (width >= 540 || (width >= 370 && workspace == nil)) {
                Button { session.switchTo(.files) } label: { symbol("folder") }
                    .accessibilityLabel("Open files").accessibilityIdentifier("terminalFiles")
            }
            Button {
                console.hideKeyboard()
                finding = true
            } label: { symbol("magnifyingglass") }
                .accessibilityLabel("Find in terminal").accessibilityIdentifier("findTerminal")
            options
        }
        .frame(height: 50)
        .padding(.horizontal, width >= 650 ? 6 : 1)
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
    }

    private var sessionTab: some View {
        Menu {
            if active {
                Button("Minimize session", systemImage: "rectangle.on.rectangle") { session.minimize() }
                if !session.openSessions().isEmpty {
                    Section("Open sessions") {
                        ForEach(session.openSessions()) { other in
                            Button("\(other.sessionTitle) · \(other.service.rawValue)", systemImage: other.service.symbol) {
                                session.switchSession(to: other.id)
                            }
                        }
                    }
                }
            }
            Button("Appearance", systemImage: "textformat.size") { appearance = true }
        } label: {
            HStack(spacing: 6) {
                if workspace == nil {
                    Image(systemName: "terminal").font(.system(size: 13, weight: .medium))
                }
                Text(workspace?.name ?? "SSH").lineLimit(1).truncationMode(.middle)
                    .font(.system(.footnote, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(muted)
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(ink.opacity(0.085), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .frame(height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(workspace?.name ?? "SSH session").accessibilityIdentifier("terminalTab")
        .layoutPriority(workspace == nil ? 2 : 1)
    }

    func contextBar(wide: Bool) -> some View {
        let path = console.context.label(account: session.username)
        let title = path ?? (workspace?.directory.isEmpty == false ? workspace?.directory : nil)
        return HStack(spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: title == nil ? "person" : "folder")
                Text(title ?? session.username).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("terminalContext")
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(accent)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(accent.opacity(0.075), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            if title != nil && wide {
                Text(session.username).lineLimit(1).truncationMode(.middle)
            }
            Rectangle().fill(ink.opacity(0.12)).frame(minWidth: 8, maxWidth: .infinity, maxHeight: 1)
                .layoutPriority(-1)
            if active, let route = session.route {
                Label(route.rawValue, systemImage: route.symbol).fixedSize()
            }
            if wide {
                Text(console.context.grid).monospacedDigit().fixedSize()
                    .accessibilityIdentifier("terminalGrid")
            }
            if offerKey && !declinedKey && !typing && !finding {
                Button {
                    console.hideKeyboard()
                    keySetup = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "key")
                        Text("Set up key")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.opacity(0.90)).fixedSize()
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Use an SSH key next time?")
                .accessibilityIdentifier("offerSSHKey").buttonStyle(.plain)
                .contextMenu {
                    Button("Set up SSH key", systemImage: "key") { keySetup = true }
                    Button("Not now", systemImage: "xmark") { declinedKey = true }
                }
            }
        }
        .font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
        .padding(.horizontal, wide ? 15 : 11).frame(height: 44)
    }

    private var options: some View {
        Menu {
            if active {
                if session.service != .tools && !session.embedded {
                    if !session.openSessions().isEmpty {
                        Menu("Switch Sessions", systemImage: "rectangle.on.rectangle") {
                            ForEach(session.openSessions()) { target in
                                Button("\(target.mac.name) · \(target.service.rawValue)", systemImage: target.service.symbol) {
                                    session.switchSession(to: target.id)
                                }.accessibilityIdentifier("toSession." + target.service.rawValue)
                            }
                        }
                    }
                    Button("Device Tools", systemImage: "square.grid.2x2") { session.switchTo(.tools) }
                }
                Button("Browse Files", systemImage: "folder") { session.switchTo(.files) }
                Button("Switch to screen", systemImage: "display") { session.switchTo(.desktop) }
                if session.workspaces == nil {
                    Button(session.mac.usesWorkspaceTern ? "Tern workspaces" : "Open Tern on Mac", systemImage: "bird.fill") { session.switchTo(.tern) }
                    Button("SSH workspaces", systemImage: "rectangle.stack") { session.switchTo(.workspaces) }
                } else {
                    Button(session.embedded ? "Close pane" : "Disconnect", systemImage: "xmark.circle", role: .destructive) { session.disconnect() }
                }
            }
            if active { Button("Minimize session", systemImage: "rectangle.on.rectangle") { session.minimize() } }
            if active && !session.embedded && session.service != .tools && !session.mac.useSSHKey && !session.keyEnabled {
                Button("Set up SSH key", systemImage: "key") { keySetup = true }
            }
            Button("Appearance", systemImage: "textformat.size") { appearance = true }
            Button("Paste", systemImage: "doc.on.clipboard") { console.view.paste(nil) }.disabled(!active)
            Button("Scroll to bottom", systemImage: "arrow.down.to.line") { console.view.scroll(toPosition: 1) }
            ForEach(session.embedded ? [] : session.mac.routes()) { route in
                Button("\(session.workspaces == nil ? "New shell" : "Reattach") via \(route.rawValue)", systemImage: route.symbol) { changeRoute = route }
            }
        } label: { symbol("ellipsis", size: 18) }
        .accessibilityLabel("Terminal options")
    }
}
