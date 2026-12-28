import SwiftUI
import PhotosUI
import AVFoundation

struct ChatComposer: View {
    @Bindable var chat: ChatStore
    let scroll: () -> Void
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @State private var selected: PhotosPickerItem?
    @State private var importing = false
    @State private var voice = ChatVoice()
    @State private var confirmStop = false
    @State private var stopTarget: UUID?
    @State private var confirmQueue = false
    @State private var confirmImage = false

    private var listening: Bool { voice.recording || voice.starting || voice.finishing }
    private var shouldStop: Bool { chat.running && chat.run != nil && chat.draft.trim.isEmpty && chat.photo == nil }
    private var sendEnabled: Bool { chat.canSend && !listening && !importing }

    var body: some View {
        VStack(spacing: 6) {
            if let notice = chat.notice {
                HStack {
                    Text(notice).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { chat.notice = nil } label: {
                        Image(systemName: "xmark").frame(width: 34, height: 34)
                    }.accessibilityLabel("Скрыть сообщение")
                }
                .padding(.horizontal, 8)
            }
            if chat.queued {
                Label("Сообщение в очереди", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !chat.approvals.isEmpty || chat.waiting {
                if chat.pending != nil { ProgressView() }
            } else {
                VStack(spacing: 4) {
                    if let bytes = chat.photo, let image = UIImage(data: bytes) {
                        attachment(image)
                    }
                    if listening { recording }
                    if chat.draft.utf8.count > ChatRequest.textLimit {
                        Text("Слишком длинное сообщение. Сократите его или отправьте частями.")
                            .font(.caption).foregroundStyle(.orange).padding(.horizontal, 12)
                    }
                    HStack(alignment: .bottom, spacing: 2) {
                        picker
                        TextField("Сообщение OMP", text: $chat.draft, axis: .vertical)
                            .lineLimit(1...6)
                            .textFieldStyle(.plain)
                            .focused($focused)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.sentences)
                            .padding(.vertical, 11).padding(.horizontal, 1)
                            .disabled(!chat.canCompose || listening)
                            .accessibilityIdentifier("chatDraft")
                        if !listening {
                            mic
                            sendButton
                        }
                    }
                }
                .padding(5)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(focused ? Color.action.opacity(0.5) : Color.secondary.opacity(0.22), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.045), radius: 8, y: 3)
            }
        }
        .buttonStyle(.plain)
        .task(id: selected) {
            guard let selected else { return }
            let epoch = chat.epoch
            importing = true
            defer { if !Task.isCancelled { importing = false; self.selected = nil } }
            do {
                guard let data = try await selected.loadTransferable(type: Data.self) else { throw WorkspaceError.tooLarge }
                let photo = try await ChatPhoto.jpeg(data)
                guard !Task.isCancelled, epoch == chat.epoch else { return }
                chat.photo = photo
            } catch {
                if !Task.isCancelled { chat.notice = "Не удалось подготовить фото. Выберите другое изображение." }
            }
        }
        .onChange(of: focused) { if focused { scroll() } }
        .onChange(of: voice.error) {
            guard let issue = voice.error else { return }
            chat.notice = issue
            voice.error = nil
            focused = true
        }
        .onChange(of: phase) {
            if phase == .background || (voice.recording && phase != .active) { voice.stop() }
        }
        .onChange(of: chat.epoch) { voice.stop(); selected = nil; importing = false }
        .onChange(of: chat.canCompose) { if !chat.canCompose { voice.stop() } }
        .onDisappear { voice.stop(); importing = false; selected = nil }
        .alert("Остановить ответ OMP?", isPresented: $confirmStop) {
            Button("Остановить", role: .destructive) { chat.stop(stopTarget) }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Добавить в очередь?", isPresented: $confirmQueue) {
            Button("В очередь") { deliver() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("OMP получит сообщение после текущего ответа.")
        }
        .alert("Отправить фото в OMP?", isPresented: $confirmImage) {
            Button(chat.running ? "В очередь" : "Отправить") { deliver() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Фотография попадёт в эту сессию на Mac. OMP может передать её поставщику модели и сохранить в истории.")
        }
    }

    private func deliver() {
        guard sendEnabled else { return }
        chat.submit()
        scroll()
    }

    private var picker: some View {
        PhotosPicker(selection: $selected, matching: .images) {
            Group {
                if importing { ProgressView() }
                else { Image(systemName: "photo").font(.system(size: 20, weight: .medium)) }
            }
            .foregroundStyle(Color.action)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(listening || !chat.canCompose || importing)
        .accessibilityLabel("Прикрепить фото").accessibilityIdentifier("chatPhoto")
    }

    private var mic: some View {
        Button {
            focused = false
            chat.notice = nil
            Task { await voice.start(draft: chat.draft) { chat.draft = $0 } }
        } label: {
            Image(systemName: "mic").font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.action).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(!chat.canCompose || importing)
        .accessibilityLabel("Надиктовать сообщение")
    }

    private var sendButton: some View {
        Button {
            if shouldStop { stopTarget = chat.run; confirmStop = true }
            else if chat.photo != nil { confirmImage = true }
            else if chat.running { confirmQueue = true }
            else { deliver() }
        } label: {
            ZStack {
                Circle().fill(shouldStop ? Color.primary : sendEnabled ? Color.orbit : Color.secondary.opacity(0.13))
                    .frame(width: 37, height: 37)
                if chat.pending != nil { ProgressView().controlSize(.small) }
                else if shouldStop {
                    RoundedRectangle(cornerRadius: 2.5).fill(Color(uiColor: .systemBackground)).frame(width: 13, height: 13)
                } else {
                    Image(systemName: chat.running ? "text.badge.plus" : "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(sendEnabled ? .white : Color.secondary.opacity(0.68))
                }
            }.frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(shouldStop ? "Остановить ответ" : chat.running ? "В очередь" : "Отправить")
        .accessibilityIdentifier(shouldStop ? "chatStop" : "chatSend")
        .disabled(shouldStop ? !chat.canCompose : !sendEnabled)
    }

    private var recording: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: voice.recording)
                .foregroundStyle(.red)
            Text(voice.starting ? "Подключаю микрофон" : voice.finishing ? "Распознаю…" : "Диктовка").font(.subheadline)
            if voice.recording { Text(String(format: "0:%02d", voice.seconds)).font(.caption.monospacedDigit()) }
            Spacer()
            Button(voice.recording ? "Готово" : "Отмена") {
                if voice.recording { voice.finish() } else { voice.stop() }
            }
                .font(.subheadline.bold()).foregroundStyle(Color.action).frame(minHeight: 44)
        }.padding(.horizontal, 14)
    }

    private func attachment(_ image: UIImage) -> some View {
        HStack {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 62, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text("Фото").font(.subheadline)
            Spacer()
            Button { chat.photo = nil } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Удалить фото").disabled(chat.pending != nil)
        }.padding(.top, 5).padding(.leading, 5)
    }
}
