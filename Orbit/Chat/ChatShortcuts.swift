import SwiftUI

struct ChatShortcut: Identifiable, Equatable {
    let id: String
    let pane: ChatPane
    var title: String { id == "/new" ? "Новый диалог" : pane.title }
    var symbol: String { id == "/new" ? "square.and.pencil" : pane.icon }

    static let all = [
        ChatShortcut(id: "/new", pane: .sessions), .init(id: "/resume", pane: .sessions),
        .init(id: "/model", pane: .models), .init(id: "/thinking", pane: .effort),
        .init(id: "/context", pane: .context), .init(id: "/plan", pane: .plan),
        .init(id: "/diff", pane: .changes), .init(id: "/files", pane: .files),
        .init(id: "/rename", pane: .rename), .init(id: "/compact", pane: .compact),
        .init(id: "/alerts", pane: .alerts), .init(id: "/help", pane: .help)
    ]

    static func matching(_ text: String) -> [Self] {
        let token = text.lowercased().trimmingCharacters(in: .whitespaces)
        return all.filter { $0.id.hasPrefix(token) }
    }

    static func mention(_ text: String) -> String? {
        guard text.last?.isWhitespace == false else { return nil }
        let token = String(text.suffix(220).split(whereSeparator: \.isWhitespace).last ?? "")
        guard token.hasPrefix("@"), token.count < 201, !token.contains("\"") else { return nil }
        return token
    }

    static func inserting(path: String, for mention: String?, in text: String) -> String {
        var prefix = text
        if let mention, text.hasSuffix(mention) { prefix.removeLast(mention.count) }
        if !prefix.isEmpty && prefix.last?.isWhitespace == false { prefix += " " }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let quoted = path.contains(where: \.isWhitespace) || escaped != path
        return prefix + "@" + (quoted ? "\"" + escaped + "\"" : path) + " "
    }
}

extension ChatStore {
    func show(_ pane: ChatPane, mention: String? = nil, new: Bool = false) {
        guard enhanced else {
            notice = ChatProblem(code: "version").localizedDescription
            return
        }
        self.mention = mention
        pickingNew = new
        sheet = pane
    }

    func run(_ shortcut: ChatShortcut, fromDraft: Bool) {
        if fromDraft { draft = "" }
        show(shortcut.pane, new: shortcut.id == "/new")
    }

    var isShortcut: Bool {
        enhanced && draft.hasPrefix("/") && !draft.contains(where: \.isNewline)
    }
}

struct ChatShortcutRow: View {
    let action: ChatShortcut

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: action.symbol).foregroundStyle(Color.action).frame(width: 22)
            Text(action.title).foregroundStyle(.primary)
            Spacer(minLength: 3)
            Text(verbatim: action.id).foregroundStyle(.secondary).font(.footnote.monospaced())
        }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
    }
}

struct ChatSuggestions: View {
    let chat: ChatStore

    var body: some View {
        if chat.isShortcut {
            let candidates = ChatShortcut.matching(chat.draft)
            if candidates.isEmpty {
                HStack {
                    Text("Такую команду можно ввести в терминале.").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("Вставить как текст") { chat.draft.insert(" ", at: chat.draft.startIndex) }
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.action)
                }.padding(12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(candidates) { action in
                            Button { chat.run(action, fromDraft: true) } label: { ChatShortcutRow(action: action) }
                                .accessibilityIdentifier("chatCommand." + action.id)
                        }
                    }.padding(.horizontal, 14)
                }
                .frame(height: min(176, CGFloat(candidates.count) * 44))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        } else if let mention = ChatShortcut.mention(chat.draft) {
            Button { chat.show(.files, mention: mention) } label: {
                HStack {
                    Label("Выбрать файл", systemImage: "doc.text.magnifyingglass")
                    Spacer()
                    Text(verbatim: mention).font(.caption.monospaced()).lineLimit(1)
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(Color.action)
                .padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityIdentifier("chatMention")
        }
    }
}

struct ChatContextRing: View {
    let chat: ChatStore
    var body: some View {
        if let value = chat.panel?.fraction {
            let percent = Int((value*100).rounded())
            let tint: Color = value > 0.9 ? .red : value > 0.72 ? .orange : .action
            Button { chat.show(.context) } label: {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 2.5)
                    Circle().trim(from: 0, to: value)
                        .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(verbatim: String(percent)).font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(.primary)
                }.frame(width: 29, height: 29).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Контекст занят на \(percent)%")
            .accessibilityIdentifier("chatContext")
        }
    }
}
