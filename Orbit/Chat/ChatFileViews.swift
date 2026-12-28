import SwiftUI
import UniformTypeIdentifiers

struct ChatDocumentLabel: View {
    let name: String
    let bytes: UInt64
    var sent = false
    var fullName = false

    static func size(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 Б" }
        return Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(Locale(identifier: "ru_RU")))
    }

    private var icon: String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "doc.richtext"
        case "xlsx", "xls", "csv", "numbers", "tsv": return "tablecells"
        case "pptx", "ppt", "key": return "rectangle.on.rectangle"
        case "py", "swift", "js", "ts", "json", "xml", "html": return "chevron.left.forwardslash.chevron.right"
        default:
            let type = UTType(filenameExtension: ext)
            if type?.conforms(to: .image) == true { return "photo" }
            if type?.conforms(to: .archive) == true { return "archivebox" }
            if type?.conforms(to: .audio) == true { return "waveform" }
            if type?.conforms(to: .movie) == true { return "film" }
            return "doc.text"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(sent ? Color.white : Color.action)
                .frame(width: 35, height: 40)
                .background((sent ? Color.white : Color.action).opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold)).lineLimit(fullName ? nil : 2).truncationMode(.middle)
                Text(verbatim: Self.size(bytes)).font(.caption)
                    .foregroundStyle(sent ? Color.white.opacity(0.86) : Color.secondary)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct ChatDocumentTray: View {
    let chat: ChatStore
    @State private var preview: FileBatch?

    private func card(_ document: ChatDocument) -> some View {
        HStack(spacing: 0) {
            Button { preview = document.batch } label: {
                ChatDocumentLabel(name: document.name, bytes: document.bytes)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityHint("Открыть предпросмотр файла")
            .accessibilityIdentifier("previewDocument." + document.name)
            Button { chat.documents.remove(document.id) } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Убрать " + document.name)
            .accessibilityIdentifier("removeDocument." + document.name)
        }
        .disabled(!chat.canCompose)
        .padding(.leading, 10).padding(.vertical, 5)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    var body: some View {
        Group {
            if chat.documents.items.count == 1, let item = chat.documents.items.first {
                card(item).padding(.horizontal, 4)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(chat.documents.items) { card($0).frame(width: 252) }
                    }.scrollTargetLayout().padding(.horizontal, 4)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 3)
        .sheet(item: $preview) { batch in LocalPreview(batch: batch).privateWhileInactive() }
        .onChange(of: chat.epoch) { preview = nil }
    }
}

struct ChatFileProgress: View {
    let transfer: ChatFileTransfer

    var body: some View {
        HStack(spacing: 10) {
            if let progress = transfer.progress {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Загрузка на Mac")
                        Spacer()
                        Text(progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    }.font(.caption.weight(.medium))
                    ProgressView(value: progress)
                }
            } else {
                ProgressView().controlSize(.small)
                Text("Подготовка файлов…").font(.subheadline)
                Spacer()
            }
            Button("Отмена") { transfer.cancel() }
                .frame(minHeight: 44).foregroundStyle(Color.action).font(.subheadline)
                .accessibilityIdentifier("cancelChatFiles")
        }.padding(.horizontal, 10)
    }
}

@MainActor struct ChatFileConsent: Identifiable {
    let id = UUID()
    let epoch: UUID?
    let run: UUID?
    let model: String?
    let draft: String
    let image: Data?
    let queued: Bool
    let documents: [ChatDocument]

    init(_ chat: ChatStore) {
        epoch = chat.epoch
        run = chat.run
        queued = chat.running
        model = chat.panel?.selector
        draft = chat.draft
        image = chat.photo
        documents = chat.documents.items
    }

    func current(_ chat: ChatStore) -> Bool {
        chat.canSend && chat.epoch == epoch && chat.draft == draft && chat.photo == image &&
        chat.panel?.selector == model && chat.documents.items.map(\.id) == documents.map(\.id) &&
        (!chat.running || (queued && chat.run == run))
    }
}

struct ChatFileReview: View {
    let chat: ChatStore
    let host: String
    let selection: ChatFileConsent
    let send: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ready = selection.current(chat)
        let count = selection.documents.count + (selection.image == nil ? 0 : 1)
        let sensitive = selection.documents.contains { ChatDocument.mayContainCredentials($0.name) }
        let size = ChatDocumentLabel.size(selection.documents.reduce(UInt64(selection.image?.count ?? 0)) { $0 + $1.bytes })
        NavigationStack {
            List {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: host).font(.headline)
                            Text(verbatim: chat.displayTitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "desktopcomputer").foregroundStyle(Color.action) }
                    if !selection.draft.trim.isEmpty {
                        Text(verbatim: selection.draft).lineLimit(4).font(.subheadline)
                    }
                }
                if sensitive {
                    Label {
                        Text("Вложение может содержать ключ или пароль. Проверьте файл перед отправкой.")
                            .font(.subheadline.weight(.medium))
                    } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
                Section {
                    ForEach(selection.documents) { item in
                        ChatDocumentLabel(name: item.name, bytes: item.bytes, fullName: true)
                    }
                    if let image = selection.image {
                        ChatDocumentLabel(name: "Фото", bytes: UInt64(image.count))
                    }
                } header: {
                    Text("Файлы · \(count) · \(size)")
                } footer: {
                    Text("Копии файлов останутся на Mac в ~/.orbit-chat/attachments. OMP может передать содержимое поставщику модели.")
                }
                if !ready { Text(ChatDocumentIssue.changed.localizedDescription).foregroundStyle(.orange) }
                if chat.running { Text("Сообщение попадёт в очередь после загрузки.").font(.footnote) }
            }
            .navigationTitle("Вложения").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.accessibilityIdentifier("cancelDocumentReview")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard selection.current(chat) else { return }
                    dismiss()
                    send()
                } label: {
                    Label(chat.running ? "Добавить в очередь" : "Загрузить и отправить", systemImage: "paperplane.fill")
                        .frame(maxWidth: .infinity, minHeight: 34).fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent).disabled(!ready).accessibilityIdentifier("sendDocuments")
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(.regularMaterial)
            }
        }
        .tint(Color.action)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .presentationDetents(count > 2 || sensitive ? [.large] : [.fraction(0.70), .large])
    }
}
