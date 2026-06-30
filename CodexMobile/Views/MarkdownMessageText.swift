import CodexConnectionKit
import Foundation
import Highlightr
import Markdown
import SwiftUI
import UIKit

struct MarkdownMessageText: View {
    private let blocks: [MarkdownBlock]
    private let fillsAvailableWidth: Bool

    init(_ text: String, fillsAvailableWidth: Bool = true) {
        var renderer = MarkdownBlockRenderer()
        self.blocks = renderer.render(text)
        self.fillsAvailableWidth = fillsAvailableWidth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                MarkdownBlockView(block: block, fillsAvailableWidth: fillsAvailableWidth)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MarkdownBlock: Identifiable, Equatable {
    let id: Int
    let content: MarkdownBlockContent
}

private indirect enum MarkdownBlockContent: Equatable {
    case paragraph(AttributedString)
    case heading(level: Int, text: AttributedString)
    case unorderedList([MarkdownListItem])
    case orderedList(start: Int, items: [MarkdownListItem])
    case code(language: String?, code: String)
    case quote([MarkdownBlock])
    case table(header: MarkdownTableRow?, rows: [MarkdownTableRow])
    case thematicBreak
}

private struct MarkdownListItem: Identifiable, Equatable {
    let id: Int
    let text: AttributedString
}

private struct MarkdownTableRow: Identifiable, Equatable {
    let id: Int
    let cells: [MarkdownTableCell]
}

private struct MarkdownTableCell: Identifiable, Equatable {
    let id: Int
    let text: AttributedString
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let fillsAvailableWidth: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch block.content {
            case .paragraph(let text):
                SwiftUI.Text(text)
                    .lineSpacing(2)

            case .heading(let level, let text):
                SwiftUI.Text(text)
                    .font(headingFont(for: level))
                    .lineSpacing(2)
                    .padding(.top, level == 1 ? 2 : 0)

            case .unorderedList(let items):
                MarkdownListView(items: items, orderedStart: nil)

            case .orderedList(let start, let items):
                MarkdownListView(items: items, orderedStart: start)

            case .code(let language, let code):
                MarkdownCodeBlockView(language: language, code: code)

            case .quote(let blocks):
                MarkdownQuoteView(blocks: blocks, fillsAvailableWidth: fillsAvailableWidth)

            case .table(let header, let rows):
                MarkdownTableView(header: header, rows: rows)

            case .thematicBreak:
                Divider()
            }
        }
        .frame(maxWidth: fillsAvailableWidth ? .infinity : nil, alignment: .leading)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1:
            .title3.weight(.semibold)
        case 2:
            .headline.weight(.semibold)
        default:
            .subheadline.weight(.semibold)
        }
    }
}

private struct MarkdownListView: View {
    let items: [MarkdownListItem]
    let orderedStart: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.enumerated(), id: \.element.id) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SwiftUI.Text(verbatim: marker(for: index))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: orderedStart == nil ? 12 : 28, alignment: .trailing)

                    SwiftUI.Text(item.text)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func marker(for index: Int) -> String {
        if let orderedStart {
            "\(orderedStart + index)."
        } else {
            "•"
        }
    }
}

private struct MarkdownCodeBlockView: View {
    @Environment(\.colorScheme) private var colorScheme

    let language: String?
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let language {
                SwiftUI.Text(verbatim: language.uppercased())
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                SwiftUI.Text(highlightedCode)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, language == nil ? 0 : 2)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu {
            Button {
                UIPasteboard.general.string = code
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
    }

    private var highlightedCode: AttributedString {
        MarkdownSyntaxHighlighter.shared.highlightedCode(
            code,
            language: language,
            colorScheme: colorScheme
        )
    }
}

private struct MarkdownQuoteView: View {
    let blocks: [MarkdownBlock]
    let fillsAvailableWidth: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(.secondary.opacity(0.35))
                .frame(width: 3)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    MarkdownBlockView(block: block, fillsAvailableWidth: fillsAvailableWidth)
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct MarkdownTableView: View {
    let header: MarkdownTableRow?
    let rows: [MarkdownTableRow]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if let header {
                    MarkdownTableRowView(row: header, isHeader: true)
                    Divider()
                }

                ForEach(rows) { row in
                    MarkdownTableRowView(row: row, isHeader: false)
                    if row.id != rows.last?.id {
                        Divider()
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
            }
        }
    }
}

private struct MarkdownTableRowView: View {
    let row: MarkdownTableRow
    let isHeader: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(row.cells) { cell in
                SwiftUI.Text(cell.text)
                    .font(isHeader ? .caption.weight(.semibold) : .caption)
                    .lineLimit(nil)
                    .frame(minWidth: 96, maxWidth: 180, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)

                if cell.id != row.cells.last?.id {
                    Divider()
                }
            }
        }
        .background(isHeader ? Color(.tertiarySystemFill) : .clear)
    }
}

private struct MarkdownBlockRenderer: MarkupVisitor {
    typealias Result = [MarkdownBlock]

    private var nextID = 0

    mutating func render(_ text: String) -> [MarkdownBlock] {
        let document = Markdown.Document(parsing: text)
        let blocks = visit(document)
        return blocks.isEmpty ? [makeBlock(.paragraph(attributedText("")))] : blocks
    }

    mutating func defaultVisit(_ markup: Markup) -> [MarkdownBlock] {
        renderChildren(of: markup)
    }

    mutating func visitDocument(_ document: Markdown.Document) -> [MarkdownBlock] {
        renderChildren(of: document)
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> [MarkdownBlock] {
        [makeBlock(.paragraph(renderInline(paragraph)))]
    }

    mutating func visitHeading(_ heading: Heading) -> [MarkdownBlock] {
        [makeBlock(.heading(level: heading.level, text: renderInline(heading, font: headingInlineFont(for: heading.level))))]
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> [MarkdownBlock] {
        [
            makeBlock(
                .code(
                    language: normalizedLanguage(codeBlock.language),
                    code: codeBlock.code.trimmingCharacters(in: .newlines)
                )
            )
        ]
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> [MarkdownBlock] {
        [makeBlock(.quote(renderChildren(of: blockQuote)))]
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> [MarkdownBlock] {
        var items: [MarkdownListItem] = []
        for item in unorderedList.listItems {
            items.append(MarkdownListItem(id: makeID(), text: renderInline(item)))
        }
        return [makeBlock(.unorderedList(items))]
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> [MarkdownBlock] {
        var items: [MarkdownListItem] = []
        for item in orderedList.listItems {
            items.append(MarkdownListItem(id: makeID(), text: renderInline(item)))
        }

        return [
            makeBlock(
                .orderedList(
                    start: Int(orderedList.startIndex),
                    items: items
                )
            )
        ]
    }

    mutating func visitTable(_ table: Markdown.Table) -> [MarkdownBlock] {
        let header = table.head.isEmpty ? nil : renderTableRow(table.head)
        var rows: [MarkdownTableRow] = []
        for row in table.body.children {
            if let tableRow = row as? Markdown.Table.Row {
                rows.append(renderTableRow(tableRow))
            }
        }

        return [makeBlock(.table(header: header, rows: rows))]
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> [MarkdownBlock] {
        [makeBlock(.thematicBreak)]
    }

    private mutating func renderChildren(of markup: Markup) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        for child in markup.children {
            blocks.append(contentsOf: visit(child))
        }
        return blocks
    }

    private mutating func renderTableRow<Row: TableCellContainer>(_ row: Row) -> MarkdownTableRow {
        var cells: [MarkdownTableCell] = []
        for cell in row.cells {
            cells.append(MarkdownTableCell(id: makeID(), text: renderInline(cell, font: .caption)))
        }
        return MarkdownTableRow(id: makeID(), cells: cells)
    }

    private func renderInline(_ markup: Markup, font: Font = .body) -> AttributedString {
        var renderer = MarkdownInlineRenderer(baseFont: font)
        return renderer.render(markup)
    }

    private func attributedText(_ string: String, font: Font = .body) -> AttributedString {
        var text = AttributedString(string)
        text.font = font
        return text
    }

    private func headingInlineFont(for level: Int) -> Font {
        switch level {
        case 1:
            .title3.weight(.semibold)
        case 2:
            .headline.weight(.semibold)
        default:
            .subheadline.weight(.semibold)
        }
    }

    private func normalizedLanguage(_ language: String?) -> String? {
        guard let token = language?.split(whereSeparator: { character in
            character.isWhitespace || character == ","
        }).first else {
            return nil
        }
        return String(token)
    }

    private mutating func makeBlock(_ content: MarkdownBlockContent) -> MarkdownBlock {
        MarkdownBlock(id: makeID(), content: content)
    }

    private mutating func makeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }
}

private struct MarkdownInlineRenderer: MarkupVisitor {
    typealias Result = AttributedString

    let baseFont: Font

    mutating func render(_ markup: Markup) -> AttributedString {
        renderChildren(of: markup)
    }

    mutating func defaultVisit(_ markup: Markup) -> AttributedString {
        renderChildren(of: markup)
    }

    mutating func visitText(_ text: Markdown.Text) -> AttributedString {
        attributedText(text.string)
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> AttributedString {
        attributedText(" ")
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> AttributedString {
        attributedText("\n")
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> AttributedString {
        var text = attributedText(inlineCode.code, font: .body.monospaced())
        text.foregroundColor = .secondary
        text.backgroundColor = Color(.tertiarySystemFill)
        return text
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> AttributedString {
        attributedText(codeBlock.code, font: .body.monospaced())
    }

    mutating func visitStrong(_ strong: Strong) -> AttributedString {
        var text = renderChildren(of: strong)
        text.font = baseFont.bold()
        return text
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> AttributedString {
        var text = renderChildren(of: emphasis)
        text.font = baseFont.italic()
        return text
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> AttributedString {
        var text = renderChildren(of: strikethrough)
        text.strikethroughStyle = .single
        return text
    }

    mutating func visitLink(_ link: Markdown.Link) -> AttributedString {
        var text = renderChildren(of: link)
        text.foregroundColor = .accentColor
        text.underlineStyle = .single

        if let destination = link.destination, let url = URL(string: destination) {
            text.link = url
        }

        return text
    }

    mutating func visitImage(_ image: Markdown.Image) -> AttributedString {
        var text = renderChildren(of: image)
        if text.characters.isEmpty {
            text = attributedText(image.title ?? "Image")
        }
        text.foregroundColor = .secondary
        return text
    }

    private mutating func renderChildren(of markup: Markup) -> AttributedString {
        var text = AttributedString()
        for child in markup.children {
            text += visit(child)
        }
        return text
    }

    private func attributedText(_ string: String, font: Font? = nil) -> AttributedString {
        var text = AttributedString(string)
        text.font = font ?? baseFont
        return text
    }
}

@MainActor
private final class MarkdownSyntaxHighlighter {
    static let shared = MarkdownSyntaxHighlighter()

    private let highlightr: Highlightr?
    private var currentThemeName: String?

    private init() {
        self.highlightr = Highlightr()
        self.highlightr?.ignoreIllegals = true
    }

    func highlightedCode(
        _ code: String,
        language: String?,
        colorScheme: ColorScheme
    ) -> AttributedString {
        guard let highlightr else {
            return fallbackCode(code)
        }

        let themeName = colorScheme == .dark ? "atom-one-dark" : "atom-one-light"
        if currentThemeName != themeName, highlightr.setTheme(to: themeName) {
            currentThemeName = themeName
            highlightr.theme.setCodeFont(UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        }

        guard let highlighted = highlightr.highlight(code, as: normalizedLanguage(language), fastRender: true) else {
            return fallbackCode(code)
        }

        return AttributedString(highlighted)
    }

    private func normalizedLanguage(_ language: String?) -> String? {
        switch language?.lowercased() {
        case "js", "javascript":
            "javascript"
        case "py", "python":
            "python"
        case "rb", "ruby":
            "ruby"
        case "ts", "typescript":
            "typescript"
        case "sh", "bash", "shell", "zsh":
            "bash"
        case "yml":
            "yaml"
        case "objc", "objective-c":
            "objectivec"
        case .some(let language):
            language
        case nil:
            nil
        }
    }

    private func fallbackCode(_ code: String) -> AttributedString {
        var text = AttributedString(code)
        text.font = .system(.caption, design: .monospaced)
        return text
    }
}

struct MarkdownChatPreviewView: View {
    private let messages: [CodexMessage] = [
        CodexMessage(
            id: "preview-user",
            role: .user,
            text: "Can you review this `CodexConversationTimeline` change and show the risky part?"
        ),
        CodexMessage(
            id: "preview-reasoning",
            role: .reasoning,
            title: "Thinking",
            text: """
            Need to inspect:

            - message ordering
            - status transitions
            - code block readability
            """,
            status: "completed"
        ),
        CodexMessage(
            id: "preview-assistant",
            role: .assistant,
            text: """
            ## Review

            The shape looks good, but I would keep the reducer behavior in the shared package so streaming state stays testable.

            1. Preserve the existing item `id` when appending deltas.
            2. Treat command output as a tool message.
            3. Keep collapsed reasoning separate from assistant text.

            > The important bit is that UI state should be derived from the timeline, not reimplemented inside the view model.

            ```swift
            mutating func appendDelta(_ delta: String, to id: String) {
                guard let index = messages.firstIndex(where: { $0.id == id }) else {
                    return
                }
                messages[index].text += delta
            }
            ```

            | Stream | Bubble |
            | --- | --- |
            | `agentMessage` | Assistant |
            | `reasoning` | Thinking |
            | `commandExecution` | Command |

            See [Swift Markdown](https://github.com/swiftlang/swift-markdown) for the parser details.
            """
        ),
        CodexMessage(
            id: "preview-tool",
            role: .tool,
            title: "Command",
            text: """
            swift test --filter CodexConversationTimelineTests

            ```
            Test Suite 'Selected tests' started
            Test Case '- preserves streaming assistant deltas' passed
            ```
            """,
            status: "running"
        )
    ]

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { message in
                        MessageBubble(message: message)
                    }
                }
                .padding()
            }
        }
    }
}

#Preview("Markdown Chat") {
    MarkdownChatPreviewView()
}
