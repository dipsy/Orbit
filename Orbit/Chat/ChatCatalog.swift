import SwiftUI

struct ChatCatalog: View {
    let pane: ChatPane
    let chat: ChatStore
    let session: Session
    @State private var filter = ""
    @State private var entries = [ChatEntry]()
    @State private var total = 0
    @State private var more = false
    @State private var truncated = false
    @State private var loading = true
    @State private var offset = 0
    @State private var revision = 0
    @State private var issue: String?
    @State private var selectedModel: ChatEntry?
    @State private var newDialog = false
    @State private var problem: String?

    private var command: String { pane.rawValue }
    private var searchHint: String {
        switch pane {
        case .models: "Модель или провайдер"
        case .sessions: "Название или первый запрос"
        default: "Имя файла или путь"
        }
    }

    var body: some View {
        List {
            shortcuts
            if let issue {
                Section {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Повторить") { revision += 1 }
                }
            } else if entries.isEmpty && loading {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if entries.isEmpty && !more {
                ContentUnavailableView(emptyTitle, systemImage: pane.icon)
                    .listRowBackground(Color.clear)
            } else if pane == .changes {
                ForEach(["w","i","u"], id: \.self) { side in
                    let items = entries.filter { $0.side == side }
                    if !items.isEmpty {
                        Section(side == "w" ? "Рабочие изменения" : side == "i" ? "Подготовлено к коммиту" : "Новые файлы") {
                            ForEach(items) { entry in
                                NavigationLink { ChatPatch(chat: chat, entry: entry) } label: { row(entry) }
                                    .accessibilityIdentifier("change." + entry.id)
                            }
                        }
                    }
                }
            } else {
                Section {
                    ForEach(entries) { entry in
                        Button { if entry.selected != true { pick(entry) } } label: { row(entry) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(entry.selected == true ? .isSelected : [])
                            .disabled(loading || chat.changing ||
                                      (pane == .models && (chat.running || !chat.canCompose)))
                            .accessibilityIdentifier("chatEntry." + entry.id)
                    }
                } header: {
                    if pane == .sessions { Text(chat.panel?.project ?? "Проект") }
                    else { Text("\(total) найдено") }
                }
            }
            if more {
                Button { offset += 60 } label: {
                    HStack { Text("Показать ещё"); Spacer(); if loading { ProgressView() } }
                }.disabled(loading)
            }
            if pane == .files || pane == .changes {
                Section {} footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if pane == .files { Text("В сообщение вставится путь к файлу. OMP сможет прочитать его на Mac.") }
                        else { Text("Просмотр на Mac. Изменения не отправляются модели.") }
                        if truncated { Text("Поиск ограничен размером папки.") }
                        Text("Некоторые служебные файлы и файлы с ключами скрыты.")
                    }
                }
            }
        }
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: searchHint)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if pane == .sessions && chat.pickingNew {
                chat.pickingNew = false
                newDialog = true
            }
            if pane == .files && entries.isEmpty && filter.isEmpty, let mention = chat.mention {
                filter = String(mention.dropFirst())
            }
        }
        .onChange(of: filter) { offset = 0 }
        .task(id: "\(revision):\(offset):\(filter)") { await load() }
        .refreshable { offset = 0; revision += 1 }
        .alert("Новый диалог?", isPresented: $newDialog) {
            Button("Начать") { switchTo(nil) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Откроется новая сессия OMP в той же папке. Текущая останется на Mac.")
        }
        .alert("Сменить модель?", isPresented: Binding(get: { selectedModel != nil },
                set: { if !$0 { selectedModel = nil } }), presenting: selectedModel) { item in
            Button("Сменить") {
                Task {
                    do {
                        _ = try await chat.request("model", target: item.id, change: true)
                        chat.sheet = nil
                    } catch { problem = error.localizedDescription }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { item in
            Text("\(item.id)\n\nНовая модель может получить контекст текущего диалога при следующем запросе.")
        }
        .alert("Не удалось выполнить", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("Закрыть") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    @ViewBuilder private var shortcuts: some View {
        if pane == .sessions {
            Section {
                Button("Новый диалог", systemImage: "square.and.pencil") { newDialog = true }
                    .accessibilityIdentifier("newDialog")
                Button("Переименовать текущий", systemImage: "pencil") { chat.show(.rename) }
                    .accessibilityIdentifier("renameCurrent")
            }
        } else if pane == .models {
            Section {
                Button { chat.show(.effort) } label: {
                    LabeledContent {
                        Text(chat.panel?.effort?.isEmpty == false ? chat.panel?.effort ?? "" : "По умолчанию")
                    } label: { Label("Размышления", systemImage: "brain.head.profile") }
                }.accessibilityIdentifier("chatEffort")
            } footer: {
                if chat.running { Text("Сменить модель можно после завершения ответа.") }
            }
        }
    }

    private var emptyTitle: String {
        if !filter.isEmpty { return "Ничего не найдено" }
        switch pane {
        case .sessions: return "Нет сохранённых диалогов"
        case .changes: return "Изменений нет"
        case .models: return "Нет доступных моделей"
        default: return "Нет доступных файлов"
        }
    }

    private func row(_ item: ChatEntry) -> some View {
        HStack(spacing: 12) {
            if pane == .changes {
                Text(verbatim: item.detail ?? "M").font(.footnote.monospaced().bold())
                    .foregroundStyle(item.detail == "D" ? Color.red : item.detail == "M" ? Color.orange : Color.green)
                    .frame(width: 27, height: 27).background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            }
            if pane == .files { Image(systemName: "doc.text").foregroundStyle(Color.action) }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.title)
                    .font(pane == .changes || pane == .files ? .subheadline.monospaced() : .body.weight(.medium))
                    .foregroundStyle(.primary).lineLimit(2).truncationMode(.middle)
                if let detail = item.detail, !detail.isEmpty && pane != .changes {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let time = item.time {
                    HStack {
                        if item.workspace != nil {
                            Label(item.selected == true ? "Текущий" : "Открыт", systemImage: "circle.fill")
                                .foregroundStyle(.green)
                        }
                        Text(Date(timeIntervalSince1970: time), format: .relative(presentation: .named))
                        if let count = item.count, count > 0 { Text("· \(count) сообщ.") }
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if item.selected == true { Image(systemName: "checkmark").foregroundStyle(Color.action).fontWeight(.semibold) }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
    }

    private func switchTo(_ entry: ChatEntry?) {
        do {
            guard let board = session.workspaces else { throw ChatProblem(code: "offline") }
            try board.switchDialog(in: session, from: chat, to: entry)
        } catch { problem = error.localizedDescription }
    }

    private func pick(_ entry: ChatEntry) {
        switch pane {
        case .models: selectedModel = entry
        case .files:
            chat.draft = ChatShortcut.inserting(path: entry.title, for: chat.mention, in: chat.draft)
            chat.sheet = nil
        case .sessions: switchTo(entry)
        default: break
        }
    }

    private func load() async {
        let requested = offset
        loading = true
        if requested == 0 { entries = []; more = false }
        issue = nil
        do {
            if requested == 0 && !filter.isEmpty { try await Task.sleep(for: .milliseconds(220)) }
            let result = try await chat.request(command, value: filter, offset: requested)
            try Task.checkCancellation()
            var seen = Set(entries.map(\.id))
            entries.append(contentsOf: (result.entries ?? []).filter { seen.insert($0.id).inserted })
            total = result.total ?? entries.count
            more = result.more == true
            truncated = result.truncated == true
        } catch {
            if Task.isCancelled { return }
            issue = error.localizedDescription
        }
        loading = false
    }
}

private struct ChatPatch: View {
    let chat: ChatStore
    let entry: ChatEntry
    @State private var result: ChatPage?
    @State private var issue: String?
    @State private var lines = [String]()
    @State private var wrap = true
    @State private var added = 0
    @State private var removed = 0

    var body: some View {
        Group {
            if let issue {
                ContentUnavailableView(issue, systemImage: "doc.text")
            } else if let result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            Text(verbatim: entry.title).font(.subheadline.monospaced()).textSelection(.enabled)
                            Spacer(minLength: 10)
                            Text("+\(added)").foregroundStyle(.green)
                            Text("−\(removed)").foregroundStyle(.red)
                        }.font(.footnote.monospacedDigit().bold())
                        if result.truncated == true {
                            Label("Показано начало изменений", systemImage: "info.circle").foregroundStyle(.orange)
                        }
                        if lines.isEmpty { Text("Изменений больше нет.") }
                        else if wrap { code }
                        else { ScrollView(.horizontal) { code.fixedSize(horizontal: true, vertical: false) } }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { wrap.toggle() } label: { Image(systemName: wrap ? "text.alignleft" : "text.line.first.and.arrowtriangle.forward") }
                            .accessibilityLabel("Перенос строк")
                        ChatCopy(value: result.text ?? "")
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle("Изменения").navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let page = try await chat.request("diff", target: entry.id)
                lines = (page.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                if lines.last == "" { lines.removeLast() }
                added = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++ ") }.count
                removed = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("--- ") }.count
                result = page
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private var code: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { position in
                let value = lines[position]
                let color: Color = value.hasPrefix("+") ? .green : value.hasPrefix("-") ? .red :
                                  value.hasPrefix("@@") ? .action : .clear
                Text(verbatim: value.isEmpty ? " " : value)
                    .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    .padding(.vertical, 2).padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(color.opacity(0.13))
                    .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}
