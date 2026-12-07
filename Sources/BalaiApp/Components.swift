import BalaiCore
import SwiftUI

/// The macOS 27 SDK turns a bare `@State` into a macro whose compiler plugin only
/// ships with Xcode. Naming the property wrapper type through an alias keeps the
/// app buildable with the command line tools alone.
typealias LocalState = SwiftUI.State

/// The look: a white page, serif page titles, white cards with a hairline border and a soft shadow,
/// rounded icon tiles, capsule buttons and a floating bar for the main action.
enum Style {
    /// The page behind the content: white, or near-black in dark mode.
    static let page = Color(nsColor: .textBackgroundColor)
    /// Cards and the floating bar: white too in light mode, raised a step in dark mode.
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color.primary.opacity(0.09)
    static let tile = Color.primary.opacity(0.05)
    static let cardRadius: CGFloat = 16

    static func title(_ size: CGFloat = 30) -> Font { .system(size: size, weight: .regular, design: .serif) }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Style.surface, in: RoundedRectangle(cornerRadius: Style.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Style.cardRadius, style: .continuous).strokeBorder(Style.hairline))
            .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
    }
}

/// A page's title, set in a serif face, with optional controls on its right.
struct PageTitle<Trailing: View>: View {
    var text: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing
    init(_ text: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.text = text; self.subtitle = subtitle; self.trailing = trailing()
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(Style.title())
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 10)
    }
}

extension PageTitle where Trailing == EmptyView {
    init(_ text: String, subtitle: String? = nil) { self.init(text, subtitle: subtitle) { EmptyView() } }
}

/// A small grey heading over a group of rows ("Safe to clean", "This Mac").
struct GroupHeading<Trailing: View>: View {
    var text: String
    @ViewBuilder var trailing: Trailing
    init(_ text: String, @ViewBuilder trailing: () -> Trailing) { self.text = text; self.trailing = trailing() }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
            trailing
        }
        .padding(.horizontal, 10)
    }
}

extension GroupHeading where Trailing == EmptyView {
    init(_ text: String) { self.init(text) { EmptyView() } }
}

/// The rounded square that carries a row's symbol.
struct IconTile: View {
    var symbol: String
    var tint: Color = .secondary
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .regular))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Style.tile, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(Style.hairline))
    }
}

/// A list row: icon tile, a title over a grey subtitle, and what goes on the right.
struct ItemRow<Leading: View, Trailing: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .contentShape(Rectangle())
    }
}

/// Capsule buttons: `prominent` is filled with the text colour (black in light mode), the others are outlined.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(large ? .body.weight(.medium) : .callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, large ? 20 : 14)
            .padding(.vertical, large ? 10 : 6)
            .foregroundStyle(prominent ? Style.page : Color.primary)
            .background {
                if prominent {
                    Capsule().fill(Color.primary)
                } else {
                    OutlinedCapsule(border: Color.primary.opacity(0.12))
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static var pillProminent: PillButtonStyle { PillButtonStyle(prominent: true) }
    static var pillLarge: PillButtonStyle { PillButtonStyle(prominent: true, large: true) }
}

/// A capsule with a 1 pt outline, drawn as two fills: a stroked capsule leaves ticks at its ends
/// when the window is drawn into an image (`--snapshot`).
struct OutlinedCapsule: View {
    var border: Color
    var body: some View {
        ZStack {
            Capsule().fill(border)
            Capsule().fill(Style.surface).padding(1)
        }
    }
}

/// The floating bar at the bottom of a page, for its main action.
struct FloatingBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 12) { content }
            .padding(.leading, 24)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background { OutlinedCapsule(border: Style.hairline) }
            .shadow(color: .black.opacity(0.08), radius: 16, y: 4)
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
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
            // A chip never wraps or squeezes: the text next to it truncates instead.
            .lineLimit(1)
            .fixedSize()
    }
}

enum Layout {
    /// Past this width, lines get too long to read across: content is centred instead.
    static let maxContentWidth: CGFloat = 880

    /// What an inset list is drawn on: its side margins get the same.
    static let listBackground = Style.page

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
            Text(title).font(Style.title(26))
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
            Text(text).font(Style.title(20))
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}
