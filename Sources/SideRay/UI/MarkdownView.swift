import AppKit
import SwiftUI

/// Zero-dependency Markdown splitter & inline formatter for ChatWindow (SwiftUI) and InputBar (NSTextView).
enum MarkdownParser {
    enum Block: Equatable, Sendable {
        case text(String)
        case code(language: String, code: String)
    }

    /// Splits Markdown into alternating text and fenced code blocks (handles unclosed fences while streaming).
    static func blocks(_ input: String) -> [Block] {
        let lines = input.components(separatedBy: "\n")
        var out: [Block] = []
        var textLines: [String] = []
        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []

        func flushText() {
            let joined = textLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { out.append(.text(joined)) }
            textLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inCode {
                if trimmed.hasPrefix("```") {
                    flushText()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLines.removeAll()
                } else {
                    textLines.append(line)
                }
            } else {
                if trimmed == "```" {
                    out.append(.code(language: codeLang, code: codeLines.joined(separator: "\n")))
                    inCode = false
                    codeLang = ""
                    codeLines.removeAll()
                } else {
                    codeLines.append(line)
                }
            }
        }
        if inCode {
            out.append(.code(language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushText()
        }
        return out
    }

    /// Lightweight NSAttributedString Markdown formatter for `InputBar`'s `NSTextView`.
    /// Supports fenced code blocks (with optional one-click copy link), inline `code`, and **bold**.
    static func attributed(
        _ input: String,
        bodyFont: NSFont,
        baseAttrs: [NSAttributedString.Key: Any],
        copyScheme: String?,
        codeStore: inout [String]
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let codeFont = NSFont.monospacedSystemFont(ofSize: max(11, bodyFont.pointSize - 1), weight: .regular)
        let boldFont = NSFont.boldSystemFont(ofSize: bodyFont.pointSize)
        let codeBg = NSColor.labelColor.withAlphaComponent(0.08)

        let parsed = blocks(input)
        for (idx, block) in parsed.enumerated() {
            if idx > 0 { out.append(NSAttributedString(string: "\n", attributes: baseAttrs)) }
            switch block {
            case .text(let s):
                out.append(renderInline(s, baseAttrs: baseAttrs, boldFont: boldFont, codeFont: codeFont, codeBg: codeBg))
            case .code(let lang, let code):
                var headerAttrs = baseAttrs
                headerAttrs[.font] = NSFont.systemFont(ofSize: 11, weight: .medium)
                headerAttrs[.foregroundColor] = NSColor.secondaryLabelColor
                let label = lang.isEmpty ? "code" : lang
                out.append(NSAttributedString(string: label, attributes: headerAttrs))
                if let copyScheme {
                    let codeIndex = codeStore.count
                    codeStore.append(code)
                    var linkAttrs = headerAttrs
                    linkAttrs[.link] = URL(string: "\(copyScheme)://\(codeIndex)")
                    out.append(NSAttributedString(string: "  ", attributes: headerAttrs))
                    out.append(NSAttributedString(string: L10n.s("复制代码", "Copy"), attributes: linkAttrs))
                }
                out.append(NSAttributedString(string: "\n", attributes: baseAttrs))
                var blockAttrs = baseAttrs
                blockAttrs[.font] = codeFont
                blockAttrs[.backgroundColor] = codeBg
                out.append(NSAttributedString(string: code + "\n", attributes: blockAttrs))
            }
        }
        return out
    }

    /// Inline parser for `code` and **bold** inside plain paragraphs.
    private static func renderInline(
        _ s: String,
        baseAttrs: [NSAttributedString.Key: Any],
        boldFont: NSFont,
        codeFont: NSFont,
        codeBg: NSColor
    ) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var i = s.startIndex
        var plain = ""

        func flush() {
            if !plain.isEmpty {
                out.append(NSAttributedString(string: plain, attributes: baseAttrs))
                plain = ""
            }
        }

        while i < s.endIndex {
            if s[i] == "`", let end = s[s.index(after: i)...].firstIndex(of: "`") {
                flush()
                let content = String(s[s.index(after: i)..<end])
                var attrs = baseAttrs
                attrs[.font] = codeFont
                attrs[.backgroundColor] = codeBg
                out.append(NSAttributedString(string: content, attributes: attrs))
                i = s.index(after: end)
                continue
            }
            if s[i...].hasPrefix("**") {
                let afterOpen = s.index(i, offsetBy: 2)
                if let closeRange = s[afterOpen...].range(of: "**"), closeRange.lowerBound > afterOpen {
                    flush()
                    let content = String(s[afterOpen..<closeRange.lowerBound])
                    var attrs = baseAttrs
                    attrs[.font] = boldFont
                    out.append(NSAttributedString(string: content, attributes: attrs))
                    i = closeRange.upperBound
                    continue
                }
            }
            plain.append(s[i])
            i = s.index(after: i)
        }
        flush()
        return out
    }
}

/// Renders Markdown blocks in SwiftUI: inline styles + fenced code cards with one-click copy.
struct MarkdownView: View {
    let text: String

    var body: some View {
        let parsed = MarkdownParser.blocks(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(parsed.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let s):
                    inlineText(s)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let lang, let code):
                    CodeBlockView(language: lang, code: code)
                }
            }
        }
    }

    @ViewBuilder
    private func inlineText(_ raw: String) -> some View {
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attr)
        } else {
            Text(raw)
        }
    }
}

private struct CodeBlockView: View {
    let language: String
    let code: String
    @StateObject private var copied = Local(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied.v = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied.v = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied.v ? "checkmark" : "doc.on.doc")
                        Text(copied.v ? L10n.s("已复制", "Copied") : L10n.s("复制", "Copy"))
                    }
                    .font(.caption2)
                    .foregroundStyle(copied.v ? .green : .secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    }
}
