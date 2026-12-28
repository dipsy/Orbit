import SwiftUI
import UIKit

enum ChatBlock: Equatable {
    case prose(String)
    case heading(String, Int)
    case list(String, String)
    case quote(String)
    case code(String, String)
    case rule

    static func parse(_ text: String) -> [Self] {
        var blocks: [Self] = []
        var paragraph: [String] = []
        var code: [String] = []
        var fence: String?
        var language = ""
        func flush() {
            if paragraph.isEmpty { return }
            blocks.append(.prose(paragraph.joined(separator: "\n")))
            paragraph.removeAll(keepingCapacity: true)
        }
        for line in text.components(separatedBy: "\n") {
            let clean = line.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if clean.hasPrefix(marker) && clean.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) {
                    blocks.append(.code(language, code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    fence = nil
                } else { code.append(line) }
                continue
            }
            if clean.hasPrefix("~~~") || clean.hasPrefix("```") {
                flush()
                let marker = String(clean.prefix { $0 == clean.first })
                fence = marker
                language = String(clean.dropFirst(marker.count).split(whereSeparator: \.isWhitespace).first?.prefix(30) ?? "")
            } else if clean.isEmpty {
                flush()
            } else if ["---", "***", "___"].contains(clean) {
                flush()
                blocks.append(.rule)
            } else if clean.hasPrefix("> ") {
                flush()
                blocks.append(.quote(String(clean.dropFirst(2))))
            } else if let space = clean.firstIndex(of: " ") {
                let leading = String(clean[..<space])
                let rest = String(clean[clean.index(after: space)...])
                let prefix = leading.dropLast()
                if (1...6).contains(leading.count), leading.allSatisfy({ $0 == "#" }) {
                    flush()
                    blocks.append(.heading(rest, leading.count))
                } else if ["-", "*", "+"].contains(leading) {
                    flush()
                    blocks.append(.list("•", rest))
                } else if leading.last == ".", (1...5).contains(prefix.count), prefix.allSatisfy(\.isNumber) {
                    flush()
                    blocks.append(.list(leading, rest))
                } else { paragraph.append(line) }
            } else { paragraph.append(line) }
        }
        flush()
        if fence != nil { blocks.append(.code(language, code.joined(separator: "\n"))) }
        return blocks
    }
}

struct ChatRichText: View {
    let bodyText: String
    var live = false

    var body: some View {
        let parts = ChatBlock.parse(bodyText)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .prose(let text):
                    inline(text)
                case .heading(let text, let level):
                    inline(text).font(level <= 2 ? .title3.bold() : .headline)
                case .quote(let text):
                    inline(text).foregroundStyle(.secondary).padding(.leading, 12)
                        .overlay(alignment: .leading) { Capsule().fill(Color.action.opacity(0.45)).frame(width: 3) }
                case .list(let mark, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(mark).monospacedDigit().foregroundStyle(Color.action).frame(minWidth: 13)
                        inline(text)
                    }
                case .code(let language, let value):
                    ChatCode(text: value, language: language, live: live)
                case .rule: Divider()
                }
            }
        }
        .lineSpacing(3)
        .textSelection(.enabled)
        .tint(Color.action)
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  url.host != nil, url.user == nil, url.password == nil else { return .discarded }
            return .systemAction
        })
    }

    private func inline(_ text: String) -> Text {
        guard text.utf8.count <= 32000, let value = try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return Text(verbatim: text) }
        return Text(value)
    }
}

struct ChatCopy: View {
    let value: String
    @State private var copied = false
    var body: some View {
        Button {
            UIPasteboard.general.setItems([["public.utf8-plain-text": value]],
                                           options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 38, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Скопировано" : "Скопировать")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            copied = false
        }
    }
}

struct ChatCode: View {
    let text: String
    let language: String
    var live = false
    private var diff: Bool { ["diff", "patch"].contains(language.lowercased()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: diff ? "plus.forwardslash.minus" : "chevron.left.forwardslash.chevron.right")
                Text(language.isEmpty ? "Код" : language).lineLimit(1)
                Spacer(minLength: 4)
                ChatCopy(value: text)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.white.opacity(0.74))
            .padding(.leading, 14).padding(.trailing, 3)
            .background(.white.opacity(0.065))
            ScrollView(.horizontal, showsIndicators: true) {
                Text(styled).font(.system(.footnote, design: .monospaced)).lineSpacing(4)
                    .fixedSize().textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color(white: 0.94))
        .background(Color(red: 0.071, green: 0.090, blue: 0.137), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private static let tokens = try? NSRegularExpression(
        pattern: #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|//[^\n]*|#[^\n]*|\b(?:func|return|if|else|guard|class|struct|enum|let|var|const|true|false|nil|null|async|await|try|throw|for|while|import|from|export|public|private|static|switch|case|break|default|fn|def|in|as|self|this|new|void|function|do|catch|pass|with|yield|raise|throws|print)\b|\b\d+(?:\.\d+)?\b"#
    )

    private var styled: AttributedString {
        guard !live, text.utf8.count <= 32000 else { return AttributedString(text) }
        let result = NSMutableAttributedString(string: text)
        let full = NSRange(location: 0, length: result.length)
        if diff {
            let string = result.string as NSString
            var start = 0
            while start < string.length {
                let range = string.lineRange(for: NSRange(location: start, length: 0))
                let first = string.character(at: start)
                let color: UIColor? = first == 43 ? .systemMint : first == 45 ? .systemPink : first == 64 ? .cyan : nil
                if let color { result.addAttribute(.foregroundColor, value: color, range: range) }
                start = NSMaxRange(range)
            }
        } else if !language.isEmpty && language.lowercased() != "text" {
            Self.tokens?.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let range = match?.range, range.length > 0 else { return }
                let first = (text as NSString).character(at: range.location)
                let color: UIColor
                switch first {
                case 34, 39: color = UIColor(red: 0.64, green: 0.90, blue: 0.7, alpha: 1)
                case 35, 47: color = .lightGray
                case 48...57: color = .systemOrange
                default: color = UIColor(red: 0.68, green: 0.76, blue: 1, alpha: 1)
                }
                result.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
        return (try? AttributedString(result, including: \.uiKit)) ?? AttributedString(text)
    }
}
