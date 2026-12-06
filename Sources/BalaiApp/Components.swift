import BalaiCore
import SwiftUI

/// The macOS 27 SDK turns a bare `@State` into a macro whose compiler plugin only
/// ships with Xcode. Naming the property wrapper type through an alias keeps the
/// app buildable with the command line tools alone.
typealias LocalState = SwiftUI.State

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
    }
}

struct Meter: View {
    var value: Double  // 0...1
    var tint: Color = .accentColor
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint).frame(width: max(4, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 6)
    }
}

struct SizeText: View {
    var bytes: Int64
    var body: some View {
        Text(bytes > 0 ? formatBytes(bytes) : "–")
            .monospacedDigit()
            .foregroundStyle(bytes > 0 ? .primary : .tertiary)
    }
}

struct Badge: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
            // A chip never wraps or squeezes: the text next to it truncates instead.
            .lineLimit(1)
            .fixedSize()
    }
}

enum Layout {
    /// Past this width, lines get too long to read across: content is centred instead.
    static let maxContentWidth: CGFloat = 1000

    /// What an inset list is drawn on: its side margins get the same.
    static let listBackground = Color(nsColor: .textBackgroundColor)

    static func sideMargin(for width: CGFloat) -> CGFloat { max(0, (width - maxContentWidth) / 2) }
}

/// Hands its content the side margin that keeps it within `Layout.maxContentWidth`.
/// For scroll views and lists, pass it to `contentMargins`, so the scroll bar stays at the window's edge.
struct ReadableWidth<Content: View>: View {
    @ViewBuilder var content: (CGFloat) -> Content
    var body: some View {
        GeometryReader { geo in
            content(Layout.sideMargin(for: geo.size.width))
        }
    }
}

extension View {
    /// Centres the content of a `ScrollView` in a readable column; the scroll bar stays at the window's edge.
    func readableWidth() -> some View {
        ReadableWidth { margin in
            self.contentMargins(.horizontal, margin, for: .scrollContent)
        }
    }

    /// The same for a `List`, which ignores content margins on macOS: the list itself is narrowed.
    func readableListWidth() -> some View {
        ReadableWidth { margin in
            self.padding(.horizontal, margin).background(Layout.listBackground)
        }
    }
}

/// Text from the core (tips, notes) uses backticks for commands and file names: render them as code.
func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}

/// A number with the user's decimal separator, like the sizes next to it.
func formatNumber(_ value: Double, decimals: Int = 2) -> String {
    value.formatted(.number.precision(.fractionLength(decimals)))
}

extension Verdict {
    var color: Color {
        switch self {
        case .done, .prunable: return .green
        case .stale: return .orange
        case .review: return .yellow
        case .dirty: return .red
        case .locked: return .purple
        case .active: return .secondary
        }
    }
    var label: String {
        switch self {
        case .done: return "done"
        case .prunable: return "gone"
        case .stale: return "stale"
        case .review: return "to review"
        case .dirty: return "uncommitted"
        case .locked: return "locked"
        case .active: return "active"
        }
    }
    /// Can be removed without `--force` and without losing commits.
    var isRemovable: Bool { [.done, .prunable, .stale, .review].contains(self) }
}

extension BackupSafety.Level {
    var color: Color {
        switch self {
        case .recoverable: return .green
        case .partly: return .orange
        case .localOnly: return .secondary
        }
    }
    var label: String {
        switch self {
        case .recoverable: return "recoverable"
        case .partly: return "local-only work"
        case .localOnly: return "no remote"
        }
    }
}

extension CacheEntry.Safety {
    var color: Color {
        switch self {
        case .safe: return .green
        case .careful: return .orange
        case .info: return .secondary
        }
    }
    var label: String {
        switch self {
        case .safe: return "safe"
        case .careful: return "slow to rebuild"
        case .info: return "info"
        }
    }
}

struct EmptyState: View {
    var icon: String
    var title: String
    var message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct SectionTitle: View {
    var text: String
    var trailing: String?
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline)
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}
