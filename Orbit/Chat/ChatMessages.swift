import SwiftUI

struct ChatRow: View, Equatable {
    let item: ChatMessage

    var body: some View {
        switch item.kind {
        case .user: outgoing
        case .assistant: response
        case .tool: ChatToolCard(item: item)
        }
    }

    private var outgoing: some View {
        let message = ChatFileMessage.parse(item.body)
        return HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: 34)
            VStack(alignment: .trailing, spacing: 5) {
                if let count = item.images, count > 0 {
                    Label(count == 1 ? "Фото" : "Фото · \(count)", systemImage: "photo.fill")
                        .font(.subheadline.weight(.medium))
                }
                ForEach(message.files) { file in
                    ChatDocumentLabel(name: file.name, bytes: file.bytes, sent: true)
                        .frame(maxWidth: 268, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                        .accessibilityIdentifier("sentDocument." + file.name)
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text).lineSpacing(2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let date = item.date {
                    Text(date, style: .time).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.82))
                }
            }
            .padding(.horizontal, 15).padding(.top, 10).padding(.bottom, 9)
            .foregroundStyle(.white)
            .background(Color.orbit.gradient, in: UnevenRoundedRectangle(
                topLeadingRadius: 21, bottomLeadingRadius: 21, bottomTrailingRadius: 6, topTrailingRadius: 21))
            .contextMenu {
                if !message.files.isEmpty {
                    Button(message.files.count == 1 ? "Скопировать путь на Mac" : "Скопировать пути на Mac", systemImage: "folder") {
                        let paths = message.files.map(\.path).joined(separator: "\n")
                        UIPasteboard.general.setItems([["public.utf8-plain-text": paths]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                    }
                }
                if !message.text.isEmpty {
                    Button("Скопировать", systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": message.text]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                    }
                }
            }
        }.padding(.top, 8)
    }

    private var response: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                ConnectionIcon(service: .terminal, omp: true, size: 23).accessibilityHidden(true)
                Text("Oh My Pi").font(.subheadline.bold())
                if let date = item.date {
                    Text(date, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if !item.working && !item.body.isEmpty {
                    ChatCopy(value: item.body).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 34)
            if !item.body.isEmpty {
                ChatRichText(bodyText: item.body, live: item.working)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if (item.images ?? 0) > 0 {
                Label("Изображение в терминале", systemImage: "photo").font(.subheadline).foregroundStyle(.secondary)
            }
            if let error = item.error {
                Label(error == "Stopped" ? "Ответ остановлен" : error, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatToolCard: View {
    let item: ChatMessage
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var action: (name: String, icon: String) {
        switch item.name?.lowercased() {
        case "read": ("Чтение", "doc.text")
        case "edit", "apply_patch": ("Изменение", "pencil.line")
        case "write": ("Запись", "square.and.pencil")
        case "bash", "shell", "exec": ("Команда", "terminal")
        case "grep", "find", "search": ("Поиск", "magnifyingglass")
        case "web_search", "fetch": ("Поиск в сети", "globe")
        case "ask": ("Вопрос", "questionmark.bubble")
        case "task": ("Подзадача", "square.stack.3d.up")
        default: (item.name ?? "Инструмент", "wrench.and.screwdriver")
        }
    }

    private var summary: String {
        if let input = item.input, !input.isEmpty { return input }
        return item.detail ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.17)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: action.icon).font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.action).frame(width: 26, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        if !summary.isEmpty {
                            Text(verbatim: summary).font(.caption.monospaced()).lineLimit(1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 3)
                    if item.working { ProgressView().controlSize(.mini) }
                    else if item.failed { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                    else if item.phase == "done" { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .padding(.horizontal, 12).padding(.vertical, 9).frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("chatTool." + (item.name ?? "tool"))
            if expanded {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 9) {
                    if let detail = item.detail, !detail.isEmpty {
                        Text(verbatim: detail).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    if let input = item.input, !input.isEmpty {
                        Text(verbatim: input).font(.system(.footnote, design: .monospaced, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let diff = item.diff, !diff.isEmpty { ChatCode(text: diff, language: "diff") }
                    if !item.body.isEmpty { ChatCode(text: item.body, language: "text", live: item.working) }
                    if item.body.isEmpty && (item.diff ?? "").isEmpty {
                        Text(item.working ? "Выполняется…" : "Без вывода").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Color.secondary.opacity(0.17), lineWidth: 1) }
    }
}
