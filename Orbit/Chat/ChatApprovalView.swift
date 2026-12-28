import SwiftUI

struct ChatApprovalBar: View {
    let chat: ChatStore
    let host: String
    let showTerminal: () -> Void
    private struct Review: Identifiable {
        let id = UUID()
        let epoch: UUID
        let item: ChatApproval
    }
    @State private var review: Review?

    var body: some View {
        if let first = chat.approvals.first {
            Button {
                if let epoch = chat.epoch { review = Review(epoch: epoch, item: first) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Требуется подтверждение").font(.subheadline.weight(.semibold))
                        Text(verbatim: first.name).font(.caption.monospaced()).lineLimit(1)
                    }
                    Spacer(minLength: 3)
                    Text("Проверить").font(.subheadline.bold()).foregroundStyle(Color.action)
                }.padding(14).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain).accessibilityIdentifier("reviewApproval")
            .disabled(chat.pending != nil)
            .sheet(item: $review) { snapshot in
                NavigationStack {
                    approval(snapshot.item, epoch: snapshot.epoch)
                        .navigationTitle("Запрос OMP")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { review = nil } }
                        }
                }.privateWhileInactive()
            }
            .onChange(of: chat.approvals) {
                if let review, !chat.approvals.contains(review.item) { self.review = nil }
            }
            .onChange(of: chat.epoch) { review = nil }
        } else if chat.waiting, let prompt = chat.panel?.plan ?? chat.panel?.question {
            let isPlan = chat.panel?.plan != nil
            Button { chat.show(isPlan ? .review : .question) } label: {
                HStack(spacing: 12) {
                    Image(systemName: isPlan ? ChatPane.plan.icon : ChatPane.question.icon)
                        .font(.title3).foregroundStyle(Color.action)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isPlan ? "Согласовать план" : "Вопрос OMP").font(.subheadline.bold())
                        Text(verbatim: prompt.title).font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.action)
                }.padding(14).background(Color.action.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain).disabled(chat.changing)
            .accessibilityIdentifier(isPlan ? "chatReview" : "chatQuestion")
        } else if chat.waiting {
            Button("Ответить в терминале", systemImage: "questionmark.bubble", action: showTerminal)
                .buttonStyle(ActionStyle())
        }
    }

    private func approval(_ item: ChatApproval, epoch: UUID) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(host + " · " + chat.workspace.name, systemImage: "desktopcomputer")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: item.name).font(.title2.bold())
                Text(verbatim: item.text).font(.system(.body, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if !item.command.isEmpty && !item.text.contains(item.command) {
                    ChatCode(text: item.command, language: "sh")
                }
                if !item.answerable {
                    Text("На этот запрос можно ответить только в терминале.").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 9) {
                if item.answerable, chat.epoch == epoch, chat.approvals.contains(item) {
                    Button("Разрешить один раз") {
                        chat.decide(item, allow: true, in: epoch)
                        review = nil
                    }.buttonStyle(ActionStyle()).accessibilityIdentifier("chatAllowOnce")
                    Button("Отклонить", role: .destructive) {
                        chat.decide(item, allow: false, in: epoch)
                        review = nil
                    }.buttonStyle(ActionStyle(primary: false)).accessibilityIdentifier("chatDeny")
                } else {
                    Button("В терминал") { review = nil; showTerminal() }.buttonStyle(ActionStyle())
                }
            }
            .disabled(!chat.online || chat.pending != nil)
            .padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial)
        }
    }
}
