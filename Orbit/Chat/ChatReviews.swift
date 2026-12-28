import SwiftUI

struct ChatQuestionView: View {
    let chat: ChatStore
    @State private var form: ChatForm?
    @State private var identifier: String?
    @State private var values = [String: ChatAnswer]()
    @State private var issue: String?

    private var canAnswer: Bool {
        guard let form, !chat.changing, chat.panel?.question?.id == identifier else { return false }
        let filled = form.fields.filter { field in
            guard let value = values[field.id] else { return false }
            return !value.text.trim.isEmpty || !value.options.isEmpty
        }
        return !filled.isEmpty && form.fields.allSatisfy { !$0.isRequired || filled.contains($0) } &&
            values.values.allSatisfy { $0.text.utf16.count <= 4000 }
    }

    var body: some View {
        Group {
            if let form {
                List {
                    if let text = form.text, !text.isEmpty {
                        Section { Text(verbatim: text).font(.subheadline).textSelection(.enabled) }
                    }
                    ForEach(form.fields) { field in
                        Section {
                            Text(verbatim: field.title + (field.isRequired ? " *" : ""))
                                .font(.headline).fixedSize(horizontal: false, vertical: true)
                            ForEach(field.options ?? []) { option in button(field, option) }
                            if field.kind == "text" || field.other == true { input(field) }
                        }
                    }
                    Section {
                        Button("Отправить ответ", systemImage: "paperplane.fill") { send(form) }
                            .disabled(!canAnswer).accessibilityIdentifier("sendChatAnswer")
                    } footer: {
                        Text("OMP получит ответы одним сообщением и закроет форму в терминале. Если нужно прикрепить изображение к ответу, используйте терминал.")
                    }
                    if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
                    Button("Открыть в терминале", systemImage: "terminal") { chat.sheet = nil; chat.terminal = true }
                }.scrollDismissesKeyboard(.interactively)
            } else if let issue {
                ContentUnavailableView(issue, systemImage: "questionmark.bubble")
            } else { ProgressView() }
        }
        .task {
            guard let prompt = chat.panel?.question else { chat.sheet = nil; return }
            identifier = prompt.id
            do {
                guard let form = try await chat.request("question", target: prompt.id).form,
                      !form.fields.isEmpty else { throw ChatProblem(code: "stale") }
                for field in form.fields {
                    let selected = field.options?.filter { $0.selected == true && $0.disabled != true }.map(\.id) ?? []
                    values[field.id] = ChatAnswer(id: field.id, text: field.initial ?? "", options: selected)
                }
                self.form = form
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .onChange(of: chat.panel?.question?.id) { _, next in
            if let identifier, next != identifier { chat.sheet = nil }
        }
    }

    private func button(_ field: ChatField, _ option: ChatEntry) -> some View {
        let selected = values[field.id]?.options.contains(option.id) == true
        let multi = field.kind == "many"
        return Button {
            guard var value = values[field.id] else { return }
            if selected { value.options.removeAll { $0 == option.id } }
            else if multi { value.options.append(option.id) }
            else { value.options = [option.id]; value.text = "" }
            values[field.id] = value
        } label: {
            HStack(spacing: 12) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square") :
                        selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.action : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: option.title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    if option.selected == true {
                        Text("Предложено OMP").font(.caption.weight(.medium)).foregroundStyle(Color.action)
                    }
                }
                Spacer(minLength: 2)
            }.frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(option.disabled == true || chat.changing)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("answer." + field.id + "." + option.id)
    }

    private func input(_ field: ChatField) -> some View {
        let prompt = field.kind == "choice" || field.other == true ? "Свой вариант" : "Ваш ответ"
        return TextField(field.placeholder?.isEmpty == false ? field.placeholder ?? prompt : prompt, text: Binding(
            get: { values[field.id]?.text ?? "" },
            set: { next in
                values[field.id]?.text = next
                if field.kind == "single" && !next.trim.isEmpty { values[field.id]?.options.removeAll() }
            }
        ), axis: .vertical).lineLimit(1...8)
        .disabled(chat.changing).accessibilityIdentifier("answerText." + field.id)
    }

    private func send(_ form: ChatForm) {
        guard canAnswer, let identifier else { return }
        let answers = form.fields.compactMap { values[$0.id] }
        Task {
            do {
                _ = try await chat.request("answer", target: identifier, answers: answers, change: true)
                if chat.sheet == .question && chat.panel?.question?.id == identifier { chat.sheet = nil }
            } catch { issue = error.localizedDescription }
        }
    }
}

private extension ChatField {
    var isRequired: Bool { required == true }
}

struct ChatPlanReview: View {
    let chat: ChatStore
    @State private var page: ChatPage?
    @State private var id: String?
    @State private var selected: ChatEntry?
    @State private var feedback = ""
    @State private var tier = ""
    @State private var issue: String?
    @State private var saved = false

    private func name(_ choice: String) -> String {
        switch choice {
        case "execute": "Выполнить в новом контексте"
        case "keep": "Выполнить в текущем контексте"
        case "compact": "Сжать контекст и выполнить"
        case "refine": "Отправить замечания"
        case "save": "Сохранить план на Mac"
        default: "В терминал"
        }
    }

    var body: some View {
        Group {
            if let page {
                List {
                    Section {
                        Text(verbatim: page.title ?? "План OMP").font(.title2.bold())
                        ChatRichText(bodyText: page.text ?? "").fixedSize(horizontal: false, vertical: true)
                    }
                    if page.changed == true || page.truncated == true {
                        Section {
                            Text("План изменился или не помещается целиком. Проверьте его в терминале перед запуском.")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        if let tiers = page.tiers, !tiers.isEmpty {
                            Section {
                                Picker("Модель", selection: $tier) {
                                    Text("Как на Mac").tag("")
                                    ForEach(tiers) { t in Text(t.id + " · " + t.title).tag(t.id) }
                                }
                            }
                        }
                        Section("Действия") {
                            ForEach((page.entries ?? []).filter { $0.id != "refine" }) { option in
                                Button { selected = option } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(name(option.id)).fontWeight(.medium).foregroundStyle(Color.action)
                                        Text(verbatim: option.title).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 3)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .disabled(option.disabled == true || chat.changing || (option.id == "save" && saved))
                                .accessibilityIdentifier("review." + option.id)
                            }
                            if saved { Label("Запрос на сохранение отправлен", systemImage: "checkmark.circle").foregroundStyle(.green) }
                        }
                    }
                    Section("Доработать план") {
                        TextField("Что изменить?", text: $feedback, axis: .vertical)
                            .lineLimit(2...8).accessibilityIdentifier("planFeedback")
                        Button("Отправить замечания") { decide("refine") }
                            .disabled(feedback.trim.isEmpty || feedback.utf16.count > 4000 || chat.changing)
                            .accessibilityIdentifier("refinePlan")
                    }
                    if let issue { Text(issue).foregroundStyle(.red) }
                    Button("Проверить в терминале", systemImage: "terminal") { chat.sheet = nil; chat.terminal = true }
                }.scrollDismissesKeyboard(.interactively)
            } else if let issue { ContentUnavailableView(issue, systemImage: "list.bullet.clipboard") }
            else { ProgressView() }
        }
        .task {
            guard let prompt = chat.panel?.plan else { chat.sheet = nil; return }
            id = prompt.id
            do { page = try await chat.request("review", target: prompt.id) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .onChange(of: chat.panel?.plan?.id) { _, new in if let id, id != new { chat.sheet = nil } }
        .alert(selected.map { name($0.id) + "?" } ?? "План OMP", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { option in
            Button(option.id == "save" ? "Сохранить" : "Выполнить") { decide(option.id) }
            Button("Отмена", role: .cancel) {}
        } message: { option in
            Text(option.id == "save" ? "OMP сохранит план в файл «\(option.title)» в папке проекта на Mac." :
                 option.id == "execute" ? "OMP начнёт с текущей версией плана на Mac, без истории диалога." :
                 "OMP начнёт работу в проекте «\(chat.panel?.project ?? chat.displayTitle)». Будет использована текущая версия плана на Mac.")
        }
    }

    private func decide(_ choice: String) {
        guard let id, let token = page?.token, chat.panel?.plan?.id == id else { return }
        Task {
            do {
                let role = tier.isEmpty || choice == "refine" || choice == "save" ? nil : tier
                _ = try await chat.request("decidePlan", target: id, value: feedback.trim, choice: choice,
                                           token: token, role: role, change: true)
                if choice == "save" { saved = true }
                else if chat.sheet == .review && chat.panel?.plan?.id == id { chat.sheet = nil }
            } catch { issue = error.localizedDescription }
        }
    }
}
