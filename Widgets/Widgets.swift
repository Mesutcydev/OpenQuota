import SwiftUI
import WidgetKit
import AppIntents

/// The Open Quota widget extension. Reads the board the app rebuilt after its
/// last refresh and lays it out for the Home Screen, the Lock Screen and Live
/// Activities. Each widget has one job:
///
/// - **Open Quota** — money, then the accounts closest to a limit.
/// - **All Providers** — every account as a ring, like the Batteries widget.
/// - **Single Account** — one account in depth.
///
/// Gauges are ink and only turn amber (75%) or red (90%) when a limit is at
/// stake; a provider's own colour appears in its glyph and nowhere else.
@main
struct OpenQuotaWidgets: WidgetBundle {
    var body: some Widget {
        BoardWidget()
        ProvidersWidget()
        AccountWidget()
        UsageLiveActivity()
        OpenControl()
    }
}

// MARK: - Timeline

struct BoardEntry: TimelineEntry {
    let date: Date
    let board: WidgetBoard
}

/// One timeline for every widget: an entry now, then one at each upcoming
/// limit reset, so a 5-hour window that rolls over shows "reset" on time
/// instead of its stale load until the app next runs.
enum BoardTimeline {
    /// The app reloads timelines after each refresh that changed the board;
    /// this is only the safety tick for days the app never runs.
    static let refreshInterval: TimeInterval = 6 * 3600

    /// Empty until the app has written a board: sample accounts belong in the
    /// gallery, never on someone's Home Screen.
    static var current: WidgetBoard { WidgetStore.load() ?? WidgetBoard(updatedAt: Date(), entries: []) }

    /// The widget gallery shows the user's own board once there is one.
    static func snapshot(isPreview: Bool) -> WidgetBoard {
        let board = current.asOf(Date())
        return isPreview && board.entries.isEmpty ? WidgetStore.sample : board
    }

    static func dates(for board: WidgetBoard, from now: Date = Date()) -> [Date] {
        let horizon = now.addingTimeInterval(refreshInterval)
        let resets = board.entries.flatMap { entry in
            [entry.resetsAt].compactMap { $0 } + (entry.windows ?? []).compactMap(\.resetsAt)
        }
        let upcoming = Set(resets.filter { $0 > now && $0 < horizon }).sorted().prefix(12)
        return [now] + upcoming
    }

    static func timeline<Entry: TimelineEntry>(make: (Date, WidgetBoard) -> Entry) -> Timeline<Entry> {
        let board = current
        let now = Date()
        let entries = dates(for: board, from: now).map { make($0, board.asOf($0)) }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(refreshInterval)))
    }
}

struct BoardProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry {
        BoardEntry(date: Date(), board: WidgetStore.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) {
        completion(BoardEntry(date: Date(), board: BoardTimeline.snapshot(isPreview: context.isPreview)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BoardEntry>) -> Void) {
        completion(BoardTimeline.timeline { BoardEntry(date: $0, board: $1) })
    }
}

// MARK: - Design tokens
// The widget extension does not compile the app's Theme, so the handful of
// tokens it needs are mirrored here with the same values.

enum WTheme {
    static let surface = adaptive(light: "FFFFFF", dark: "18181B")
    static let ink = adaptive(light: "15171A", dark: "F2F2F4")
    static let inkSecondary = adaptive(light: "5F6670", dark: "9E9EA4")
    static let gauge = adaptive(light: "23262B", dark: "E2E2E6")
    /// Translucent, not a solid grey: tinted and clear Home Screens keep only
    /// a colour's opacity, where a solid track would look as full as the fill.
    static let track = adaptive(light: "15171A1C", dark: "FFFFFF24")
    static let divider = adaptive(light: "10182817", dark: "FFFFFF14")

    static let watch = adaptive(light: "B86A00", dark: "EFB25A")
    static let critical = adaptive(light: "C2412F", dark: "F0907F")

    /// Margin of every Home Screen layout.
    static let inset: CGFloat = 15

    /// Calm ink while healthy, amber from 75%, red from 90% — the app's rule.
    static func severity(_ fraction: Double, calm: Color = gauge) -> Color {
        if fraction >= 0.90 { return critical }
        if fraction >= 0.75 { return watch }
        return calm
    }

    /// Figures are monospaced, like the app's; words are not.
    static func figure(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 9.99) * 100).rounded()))%"
    }

    static func adaptive(light: String, dark: String) -> Color {
        Color(UIColor { traits in
            uiColor(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    /// `RRGGBB` or `RRGGBBAA`.
    private static func uiColor(_ hex: String) -> UIColor {
        guard let value = UInt64(hex, radix: 16), hex.count == 6 || hex.count == 8 else { return .clear }
        let rgba = hex.count == 8 ? value : value << 8 | 0xFF
        func channel(_ shift: UInt64) -> Double { Double((rgba >> shift) & 0xFF) / 255 }
        return UIColor(red: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }
}

// MARK: - Building blocks

/// Ten blocks, one per 10% of the allowance; the last one fills partway, so
/// the bar reads at a glance and is still exact.
struct Meter: View {
    @Environment(\.widgetRenderingMode) private var mode

    let fraction: Double
    var height: CGFloat = 6

    var body: some View {
        // A sliver stays visible as soon as anything is used.
        let filled = fraction > 0 ? min(max(fraction, 0.03), 1) : 0
        Rectangle()
            .fill(WTheme.track)
            .overlay {
                Rectangle()
                    .fill(mode == .fullColor ? WTheme.severity(fraction) : .primary)
                    .scaleEffect(x: filled, anchor: .leading)
                    .widgetAccentable()
            }
            .mask {
                HStack(spacing: height > 8 ? 3 : 2) {
                    ForEach(0..<10, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: height * 0.28, style: .continuous)
                    }
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// The provider's symbol in its own colour — the only colour a calm widget
/// carries. Tinted and Lock Screen renderings keep only brightness, where a
/// dark brand colour would fade out, so there it is plain.
struct ProviderSymbol: View {
    @Environment(\.widgetRenderingMode) private var mode

    let entry: WidgetEntry
    var size: CGFloat

    var body: some View {
        ProviderMark(providerID: entry.providerID, symbol: entry.symbol, size: size)
            .foregroundStyle(mode == .fullColor ? entry.tint : .primary)
    }
}

/// `ProviderSymbol` on the app's soft wash tile.
struct Glyph: View {
    let entry: WidgetEntry
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(entry.tint.opacity(0.15))
            .frame(width: size, height: size)
            .overlay { ProviderSymbol(entry: entry, size: size * 0.6) }
    }
}

/// Allowance ring around the provider's symbol. Without a limit there is
/// nothing to fill, so only the track shows.
struct Ring: View {
    let entry: WidgetEntry
    var size: CGFloat

    var body: some View {
        let width = size * 0.12
        ZStack {
            Circle().stroke(WTheme.track, lineWidth: width)
            if let fraction = entry.fraction, fraction > 0 {
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0.03), 1))
                    .stroke(WTheme.severity(fraction), style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
            ProviderSymbol(entry: entry, size: size * 0.4)
        }
        .padding(width / 2)
        .frame(width: size, height: size)
    }
}

/// An account's figure, coloured only when its limit is at stake.
struct Figure: View {
    let entry: WidgetEntry
    var size: CGFloat

    var body: some View {
        Text(entry.headlineText ?? "—")
            .font(WTheme.figure(size))
            .foregroundStyle(entry.valueColor)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            // Shrink for width only: a tight column would scale it down too.
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Supporting line under a figure or name.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(WTheme.inkSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Refresh button (runs in the app's process — the extension only declares it).
struct RefreshButton: View {
    var body: some View {
        Button(intent: RefreshFromWidgetIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(WTheme.inkSecondary)
                .frame(width: 26, height: 26)
                .background(WTheme.track.opacity(0.6), in: Circle())
                .padding(9)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-9)
        .accessibilityLabel("Refresh")
    }
}

/// Name and figure over a full-width meter, for the narrow columns.
struct AccountRow: View {
    let entry: WidgetEntry

    var body: some View {
        Link(destination: entry.deepLink) {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    ProviderSymbol(entry: entry, size: 13)
                    Text(entry.nickname)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WTheme.ink)
                        .lineLimit(1)
                        // Any less and names in one column stop matching.
                        .minimumScaleFactor(0.9)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Figure(entry: entry, size: 12)
                        .layoutPriority(1)
                }
                if let fraction = entry.fraction {
                    Meter(fraction: fraction)
                } else {
                    Caption(entry.headlineTitle ?? entry.providerName)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 19)
                        .frame(height: 6)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

/// Rows spread evenly from top to bottom.
struct AccountColumn: View {
    let entries: [WidgetEntry]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { Spacer(minLength: 6) }
                AccountRow(entry: entry)
            }
        }
    }
}

/// One account with room to breathe: the large widget with only a few.
struct RoomyRow: View {
    let entry: WidgetEntry

    var body: some View {
        Link(destination: entry.deepLink) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Glyph(entry: entry, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.nickname)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(WTheme.ink)
                            .lineLimit(1)
                        Caption([entry.headlineTitle ?? entry.providerName, entry.detail]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Figure(entry: entry, size: 22).layoutPriority(1)
                }
                if let fraction = entry.fraction { Meter(fraction: fraction, height: 9) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

/// One account on one line, for the large widget.
struct TableRow: View {
    let entry: WidgetEntry

    var body: some View {
        Link(destination: entry.deepLink) {
            HStack(spacing: 9) {
                Glyph(entry: entry)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.nickname)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WTheme.ink)
                        .lineLimit(1)
                    Caption(entry.headlineTitle ?? entry.providerName)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let fraction = entry.fraction {
                    Meter(fraction: fraction).frame(width: 76)
                }
                Figure(entry: entry, size: 13)
                    .frame(width: 62, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

/// The last four weeks of spend, today in full ink.
struct SpendBars: View {
    let days: [Double]

    var body: some View {
        let peak = max(days.max() ?? 0, 0.01)
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, amount in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(index == days.count - 1 ? WTheme.gauge : WTheme.gauge.opacity(0.26))
                        .frame(height: max(proxy.size.height * amount / peak, 3))
                        .widgetAccentable(index == days.count - 1)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityElement()
        .accessibilityLabel("Daily spend, last \(days.count) days")
    }
}

struct EmptyBoard: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline, .accessoryCircular, .accessoryRectangular:
            Label("No accounts", systemImage: "gauge.with.dots.needle.33percent")
                .font(.system(size: 13, weight: .semibold))
        default:
            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(WTheme.inkSecondary)
                    .widgetAccentable()
                Spacer(minLength: 4)
                Text("No accounts yet")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WTheme.ink)
                Caption("Tap to connect one")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(WTheme.inset)
            .widgetURL(URL(string: "openquota://connect"))
        }
    }
}

// MARK: - Board widget

struct BoardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenQuotaBoard", provider: BoardProvider()) { entry in
            BoardView(board: entry.board)
        }
        .configurationDisplayName("Open Quota")
        .description("Credit, spend and the accounts closest to a limit.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryInline, .accessoryCircular, .accessoryRectangular,
        ])
        .contentMarginsDisabled()
    }
}

struct BoardView: View {
    @Environment(\.widgetFamily) private var family

    let board: WidgetBoard

    var body: some View {
        content.widgetCanvas()
    }

    @ViewBuilder
    private var content: some View {
        if board.entries.isEmpty {
            EmptyBoard()
        } else {
            let lone = board.entries.count == 1 && board.money == nil
            switch family {
            case .systemSmall where lone: AccountSmall(entry: board.entries[0])
            case .systemMedium where lone: AccountMedium(entry: board.entries[0], updatedAt: board.updatedAt)
            case .systemSmall: SmallBoard(board: board)
            case .systemMedium: MediumBoard(board: board)
            case .systemLarge: LargeBoard(board: board)
            case .accessoryInline: InlineAccessory(entry: board.byLoad[0])
            case .accessoryCircular: CircularAccessory(entry: board.byLoad[0])
            default: RectangularBoard(board: board)
            }
        }
    }
}

/// What the figure is, then the figure.
struct Hero: View {
    let money: WidgetBoard.Money
    var size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Caption(money.title)
            Text(Format.currency(money.amount))
                .font(WTheme.figure(size))
                .foregroundStyle(WTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Small: the money figure over the two most loaded accounts, or three
/// accounts when none of them deals in money.
struct SmallBoard: View {
    let board: WidgetBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let money = board.money {
                Hero(money: money, size: 28)
                Spacer(minLength: 6)
                VStack(spacing: 11) {
                    ForEach(board.byLoad.prefix(2)) { AccountRow(entry: $0) }
                }
            } else {
                AccountColumn(entries: Array(board.byLoad.prefix(3)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(WTheme.inset)
        .widgetURL(URL(string: "openquota://"))
    }
}

/// Medium: money — or, without any, the most loaded account — on the left,
/// the next three accounts on the right.
struct MediumBoard: View {
    let board: WidgetBoard

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                if let money = board.money {
                    Hero(money: money, size: 26)
                } else if let top = board.byLoad.first {
                    Caption("Closest to its limit")
                    Figure(entry: top, size: 30)
                    Caption(top.nickname)
                }
                Spacer(minLength: 4)
                HStack(alignment: .bottom, spacing: 6) {
                    footnote
                    Spacer(minLength: 0)
                    RefreshButton()
                }
            }
            .frame(width: 124, alignment: .leading)

            Rectangle().fill(WTheme.divider).frame(width: 1)

            AccountColumn(entries: Array(board.byLoad.dropFirst(board.money == nil ? 1 : 0).prefix(3)))
        }
        .padding(WTheme.inset)
        .widgetURL(URL(string: "openquota://"))
    }

    @ViewBuilder
    private var footnote: some View {
        VStack(alignment: .leading, spacing: 1) {
            if board.usdTotal != nil, let spend = board.monthSpend, spend > 0 {
                Caption("Spent this month")
                Text(Format.currency(spend))
                    .font(WTheme.figure(12))
                    .foregroundStyle(WTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Caption("Updated")
                Text(board.updatedAt, format: .dateTime.hour().minute())
                    .font(WTheme.figure(12))
                    .foregroundStyle(WTheme.ink)
            }
        }
    }
}

/// Large: money, four weeks of spend against the budget, then the accounts.
struct LargeBoard: View {
    let board: WidgetBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                if let money = board.money {
                    Hero(money: money, size: 34)
                } else {
                    Text("Closest to a limit")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(WTheme.ink)
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    Text(board.updatedAt, format: .dateTime.hour().minute())
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(WTheme.inkSecondary)
                    RefreshButton()
                }
            }
            if showsSpend {
                spend.padding(.top, 8)
            }
            Rectangle().fill(WTheme.divider).frame(height: 1)
                .padding(.vertical, 10)
            if !showsSpend, board.entries.count <= 4 {
                VStack(spacing: 0) {
                    ForEach(board.byLoad) { RoomyRow(entry: $0).frame(maxHeight: 82) }
                }
                Spacer(minLength: 0)
            } else {
                VStack(spacing: 0) {
                    ForEach(board.byLoad.prefix(rowLimit)) { TableRow(entry: $0).frame(maxHeight: 38) }
                }
                Spacer(minLength: 0)
                if board.entries.count > rowLimit {
                    Caption("+\(board.entries.count - rowLimit) more").padding(.top, 2)
                }
            }
        }
        .padding(WTheme.inset)
        .widgetURL(URL(string: "openquota://"))
    }

    private var days: [Double] {
        let days = board.recentDaily ?? []
        return days.contains { $0 > 0 } ? days : []
    }

    private var showsSpend: Bool { !days.isEmpty || board.budgetFraction != nil }

    private var rowLimit: Int {
        if !showsSpend { return board.money == nil ? 7 : 6 }
        return days.isEmpty ? 5 : 4
    }

    private var spend: some View {
        VStack(spacing: 6) {
            HStack {
                // The hero already says it when there is no balance to lead with.
                if board.usdTotal != nil, let month = board.monthSpend {
                    Caption("Spent this month \(Format.currency(month))")
                } else {
                    Caption("Last 4 weeks")
                }
                Spacer(minLength: 6)
                if let today = board.todaySpend { Caption("Today \(Format.currency(today))") }
            }
            if !days.isEmpty {
                SpendBars(days: days).frame(height: 34)
            } else if let fraction = board.budgetFraction {
                Meter(fraction: fraction, height: 10)
            }
            HStack {
                if let projected = board.projectedSpend {
                    Caption("On pace for \(Format.currency(projected))")
                }
                Spacer(minLength: 6)
                if let fraction = board.budgetFraction, let budget = board.budget {
                    Text("\(WTheme.percent(fraction)) of \(Format.currency(budget))")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(WTheme.severity(fraction, calm: WTheme.inkSecondary))
                        .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Lock Screen accessories

/// Inline: the account that matters, in a few words.
struct InlineAccessory: View {
    let entry: WidgetEntry

    var body: some View {
        Label {
            Text("\(entry.nickname) \(entry.headlineText ?? "—")")
        } icon: {
            ProviderMark.logo(entry.providerID) ?? Image(systemName: entry.symbol ?? "gauge")
        }
    }
}

/// Circular: the load as a ring around the provider's symbol and the number.
struct CircularAccessory: View {
    let entry: WidgetEntry

    var body: some View {
        if let fraction = entry.fraction {
            Gauge(value: min(max(fraction, 0), 1)) {
                Text(entry.nickname)
            } currentValueLabel: {
                VStack(spacing: -1) {
                    ProviderSymbol(entry: entry, size: 11)
                    Text("\(Int((fraction * 100).rounded()))")
                        .font(WTheme.figure(15))
                }
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
            .accessibilityLabel(entry.spoken)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    ProviderSymbol(entry: entry, size: 12)
                    Text(entry.headlineText ?? "—")
                        .font(WTheme.figure(13))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .padding(6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.spoken)
        }
    }
}

/// Name and load over a meter, sized for the Lock Screen.
struct AccessoryRow: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(entry.nickname)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(entry.headlineText ?? "—")
                    .font(WTheme.figure(13))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let fraction = entry.fraction { Meter(fraction: fraction) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

/// Rectangular: the two most loaded accounts.
struct RectangularBoard: View {
    let board: WidgetBoard

    var body: some View {
        VStack(spacing: 7) {
            ForEach(board.byLoad.prefix(2)) { AccessoryRow(entry: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Per-account configuration

/// A connected account, selectable in each widget's edit sheet.
struct AccountEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation =
        .init(name: "Connected account")
    static let defaultQuery = AccountQuery()

    var id: UUID
    var nickname: String
    var providerName: String
    var tintHex: String?

    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(nickname)", subtitle: "\(providerName)")
    }
}

/// Enumerates the accounts currently on the board.
struct AccountQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [AccountEntity] {
        let all = try await suggestedEntities()
        return all.filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [AccountEntity] {
        BoardTimeline.current.entries.map {
            AccountEntity(id: $0.id, nickname: $0.nickname,
                          providerName: $0.providerName, tintHex: $0.tintHex)
        }
    }
}

/// Selects one account; falls back to the first on the board.
struct SelectAccountIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Account"
    static let description = IntentDescription("Which connected account to show.")

    @Parameter(title: "Account")
    var account: AccountEntity?
}

/// Timeline entry for the configurable per-account widget.
struct AccountEntry: TimelineEntry {
    let date: Date
    let board: WidgetBoard
    let intent: SelectAccountIntent?
}

/// Timeline provider for the intent-configurable widget: reads the same
/// board, carries the user's account choice on the entry.
struct AccountIntentProvider: AppIntentTimelineProvider {
    typealias Intent = SelectAccountIntent
    typealias Entry = AccountEntry

    func placeholder(in context: Context) -> AccountEntry {
        AccountEntry(date: Date(), board: WidgetStore.sample, intent: nil)
    }

    func snapshot(for configuration: SelectAccountIntent, in context: Context) async -> AccountEntry {
        AccountEntry(date: Date(), board: BoardTimeline.snapshot(isPreview: context.isPreview), intent: configuration)
    }

    func timeline(for configuration: SelectAccountIntent, in context: Context) async -> Timeline<AccountEntry> {
        BoardTimeline.timeline { AccountEntry(date: $0, board: $1, intent: configuration) }
    }
}

// MARK: - All-providers widget

/// "All Providers": every account as a ring, like the Batteries widget.
/// Small is a grid of four; medium adds names for six.
struct ProvidersWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenQuotaProviders", provider: BoardProvider()) { entry in
            ProvidersView(board: entry.board)
        }
        .configurationDisplayName("All Providers")
        .description("Every connected account as a ring.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct ProvidersView: View {
    @Environment(\.widgetFamily) private var family

    let board: WidgetBoard

    var body: some View {
        Group {
            if board.entries.isEmpty {
                EmptyBoard()
            } else if family == .systemSmall {
                ProvidersSmall(entries: Array(board.entries.prefix(4)))
            } else {
                ProvidersMedium(entries: Array(board.entries.prefix(6)))
            }
        }
        .widgetCanvas()
    }
}

/// Rows of two, shared by both sizes.
private func pairs(_ entries: [WidgetEntry]) -> [[WidgetEntry]] {
    stride(from: 0, to: entries.count, by: 2).map { Array(entries[$0..<min($0 + 2, entries.count)]) }
}

struct ProvidersSmall: View {
    let entries: [WidgetEntry]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(pairs(entries), id: \.first?.id) { row in
                HStack(spacing: 8) {
                    ForEach(row) { entry in
                        Link(destination: entry.deepLink) {
                            VStack(spacing: 4) {
                                Ring(entry: entry, size: 46)
                                Figure(entry: entry, size: 11)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(entry.spoken)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .widgetURL(URL(string: "openquota://"))
    }
}

struct ProvidersMedium: View {
    let entries: [WidgetEntry]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(pairs(entries), id: \.first?.id) { row in
                HStack(spacing: 14) {
                    ForEach(row) { cell($0) }
                    if row.count == 1, entries.count > 1 { Color.clear }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, WTheme.inset)
        .padding(.vertical, 11)
        .widgetURL(URL(string: "openquota://"))
    }

    private func cell(_ entry: WidgetEntry) -> some View {
        Link(destination: entry.deepLink) {
            HStack(spacing: 9) {
                Ring(entry: entry, size: entries.count > 4 ? 38 : 48)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.nickname)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WTheme.ink)
                        .lineLimit(1)
                    Figure(entry: entry, size: 13)
                    if entries.count <= 4 {
                        Caption(entry.headlineTitle ?? entry.providerName)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

// MARK: - Single-account widget

/// Per-account widget: configurable in the edit sheet, one account's
/// headline and its limit windows as meters.
struct AccountWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "OpenQuotaAccount",
                              intent: SelectAccountIntent.self,
                              provider: AccountIntentProvider()) { entry in
            AccountConfigView(board: entry.board,
                              selected: entry.intent?.account?.id)
        }
        .configurationDisplayName("Single Account")
        .description("One account you pick, with every limit it reports.")
        .supportedFamilies([
            .systemSmall, .systemMedium,
            .accessoryInline, .accessoryCircular, .accessoryRectangular,
        ])
        .contentMarginsDisabled()
    }
}

struct AccountConfigView: View {
    @Environment(\.widgetFamily) private var family

    let board: WidgetBoard
    let selected: UUID?

    private var entry: WidgetEntry? {
        board.entries.first { $0.id == selected } ?? board.entries.first
    }

    var body: some View {
        Group {
            if let entry {
                switch family {
                case .systemSmall: AccountSmall(entry: entry)
                case .systemMedium: AccountMedium(entry: entry, updatedAt: board.updatedAt)
                case .accessoryInline: InlineAccessory(entry: entry)
                case .accessoryCircular: CircularAccessory(entry: entry)
                default: AccountRectangular(entry: entry)
                }
            } else {
                EmptyBoard()
            }
        }
        .widgetCanvas()
        .widgetURL(entry?.deepLink)
    }
}

/// Glyph and name — the title of every single-account layout.
struct AccountTitle: View {
    let entry: WidgetEntry

    var body: some View {
        HStack(spacing: 7) {
            Glyph(entry: entry, size: 24)
            Text(entry.nickname)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WTheme.ink)
                .lineLimit(1)
        }
    }
}

/// `64% used`, big. Money needs no suffix: its caption names it.
struct AccountFigure: View {
    let entry: WidgetEntry
    var size: CGFloat = 36

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Figure(entry: entry, size: size)
            if entry.isPercent { Caption("used") }
        }
    }
}

/// Small: name, figure, meter, and what it measures.
struct AccountSmall: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountTitle(entry: entry)
            Spacer(minLength: 4)
            AccountFigure(entry: entry)
            if let fraction = entry.fraction {
                Meter(fraction: fraction, height: 9)
                    .padding(.top, 3)
                    .padding(.bottom, 8)
            }
            Caption(entry.headlineTitle ?? entry.providerName)
            if let detail = entry.detail { Caption(detail) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(WTheme.inset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.spoken)
    }
}

/// Medium: two full-height columns. The headline sits on the left and the
/// account's other limits run down the right from the top edge; without other
/// limits the right column says when the headline resets and how it is pacing.
struct AccountMedium: View {
    let entry: WidgetEntry
    let updatedAt: Date

    /// The headline window leads the list and is already the big figure.
    private var others: [WidgetWindow] { Array((entry.windows ?? []).dropFirst().prefix(3)) }

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                AccountTitle(entry: entry)
                Spacer(minLength: 4)
                AccountFigure(entry: entry)
                if let fraction = entry.fraction {
                    Meter(fraction: fraction, height: 9)
                        .padding(.top, 3)
                        .padding(.bottom, 7)
                }
                Caption(entry.headlineTitle ?? entry.providerName)
                if !others.isEmpty, let detail = entry.detail { Caption(detail) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.spoken)

            VStack(alignment: .leading, spacing: 0) {
                if others.isEmpty {
                    facts
                } else {
                    // Three meters fill the column; fewer leave room for resets.
                    VStack(spacing: others.count > 2 ? 8 : 10) {
                        ForEach(others) { WindowMeter(window: $0, showsReset: others.count < 3) }
                    }
                }
                Spacer(minLength: 4)
                HStack {
                    Caption("Updated \(updatedAt.formatted(date: .omitted, time: .shortened))")
                    Spacer(minLength: 4)
                    RefreshButton()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(WTheme.inset)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 9) {
            Fact(title: "Provider", value: entry.providerName)
            if let resetsAt = entry.resetsAt {
                Fact(title: "Resets", value: WidgetEntry.resetTime(resetsAt))
            } else if let detail = entry.detail {
                Fact(title: "Limit", value: detail)
            }
            if let pace = entry.paceText {
                // "At this pace, empty tomorrow" under its own title.
                Fact(title: "At this pace", value: pace.replacingOccurrences(of: "At this pace, ", with: ""))
            }
        }
    }
}

/// A caption over its value.
struct Fact: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Caption(title)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A secondary limit as a labelled meter.
struct WindowMeter: View {
    let window: WidgetWindow
    var showsReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(window.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text(window.valueText)
                    .font(WTheme.figure(12))
                    .foregroundStyle(WTheme.severity(window.fraction, calm: WTheme.ink))
                    .lineLimit(1)
            }
            Meter(fraction: window.fraction)
            if showsReset, let resetsAt = window.resetsAt { Caption(WidgetEntry.resetText(resetsAt)) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Rectangular Lock Screen accessory: the load and when it resets.
struct AccountRectangular: View {
    let entry: WidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AccessoryRow(entry: entry)
            Text(entry.detail ?? entry.headlineTitle ?? entry.providerName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Control

/// Opens the app from Control Center, the Lock Screen or the Action button.
struct OpenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "OpenQuotaOpen") {
            ControlWidgetButton(action: OpenOverviewIntent()) {
                Label("Open Quota", systemImage: "gauge.with.dots.needle.67percent")
            }
        }
        .displayName("Open Quota")
        .description("Opens your usage overview.")
    }
}

// MARK: - Live Activity

/// One account's allowance on the Lock Screen and in the Dynamic Island,
/// started from the account's page in the app.
struct UsageLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: UsageActivityAttributes.self) { context in
            LiveActivityBanner(entry: .init(context.attributes, context.state),
                               paceText: context.state.paceText,
                               updatedAt: context.state.updatedAt,
                               isStale: context.isStale)
                .activityBackgroundTint(WTheme.surface)
                .activitySystemActionForegroundColor(WTheme.ink)
                .widgetURL(WidgetEntry(context.attributes, context.state).deepLink)
        } dynamicIsland: { context in
            let entry = WidgetEntry(context.attributes, context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AccountTitle(entry: entry).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Figure(entry: entry, size: 20).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 7) {
                        Meter(fraction: context.state.fraction, height: 9)
                        HStack {
                            Caption(context.state.title)
                            Spacer(minLength: 6)
                            ResetCountdown(date: context.state.resetsAt)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ProviderSymbol(entry: entry, size: 16)
            } compactTrailing: {
                Figure(entry: entry, size: 13)
            } minimal: {
                Ring(entry: entry, size: 22)
            }
            .widgetURL(entry.deepLink)
        }
    }
}

struct LiveActivityBanner: View {
    let entry: WidgetEntry
    let paceText: String?
    let updatedAt: Date
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                AccountTitle(entry: entry)
                Spacer(minLength: 8)
                AccountFigure(entry: entry, size: 24)
            }
            Meter(fraction: entry.fraction ?? 0, height: 10)
            HStack {
                if isStale {
                    Caption("Last read \(updatedAt.formatted(date: .omitted, time: .shortened))")
                } else {
                    Caption(paceText ?? entry.headlineTitle ?? entry.providerName)
                }
                Spacer(minLength: 8)
                ResetCountdown(date: entry.resetsAt)
            }
        }
        .padding(16)
        .opacity(isStale ? 0.6 : 1)
    }
}

/// Live `Resets in 1:42:10`; a date once it is more than a day away, where a
/// running clock would read "73:12:08".
struct ResetCountdown: View {
    let date: Date?

    var body: some View {
        if let date, date > Date() {
            if date.timeIntervalSinceNow > 86_400 {
                Caption(WidgetEntry.resetText(date))
            } else {
                HStack(spacing: 3) {
                    Caption("Resets in")
                    Text(timerInterval: Date()...date, countsDown: true)
                        .font(WTheme.figure(11))
                        .foregroundStyle(WTheme.ink)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        // A timer text claims all the width it is offered.
                        .frame(width: date.timeIntervalSinceNow >= 36_000 ? 58 : 51, alignment: .trailing)
                }
            }
        }
    }
}

// MARK: - Canvas

extension View {
    /// The widget canvas: the app's plain card surface — no tint wash.
    /// Balances are private: a locked iPhone redacts them when its Face ID &
    /// Passcode settings keep widgets hidden.
    func widgetCanvas() -> some View {
        privacySensitive().containerBackground(for: .widget) { WTheme.surface }
    }
}

// MARK: - Model helpers

extension WidgetBoard {
    /// The one dollar figure a board leads with.
    struct Money {
        let title: String
        let amount: Double
    }

    /// Credit left when any account holds a balance, else spend this month;
    /// nil when every account is a plan with percentages only.
    var money: Money? {
        if let usdTotal { return Money(title: "Credit left", amount: usdTotal) }
        if let monthSpend, monthSpend > 0 { return Money(title: "Spent this month", amount: monthSpend) }
        return nil
    }

    /// The board as it stands at `date`: any window whose reset has passed
    /// reads as freshly reset rather than showing its old load.
    func asOf(_ date: Date) -> WidgetBoard {
        var copy = self
        copy.entries = entries.map { $0.asOf(date) }
        return copy
    }

    /// Accounts with a limit first, most loaded first; the rest keep their order.
    var byLoad: [WidgetEntry] {
        let limited = entries.filter { $0.fraction != nil }
            .sorted { ($0.fraction ?? 0) > ($1.fraction ?? 0) }
        return limited + entries.filter { $0.fraction == nil }
    }

    var budgetFraction: Double? {
        guard let budget, budget > 0, let monthSpend else { return nil }
        return monthSpend / budget
    }
}

extension WidgetEntry {
    /// A Live Activity drawn with the same parts as the widgets.
    init(_ attributes: UsageActivityAttributes, _ state: UsageActivityAttributes.ContentState) {
        self.init(id: attributes.accountID, nickname: attributes.nickname,
                  providerName: attributes.providerName, fraction: state.fraction,
                  tintHex: attributes.tintHex, tintHexDark: attributes.tintHexDark,
                  providerID: attributes.providerID, symbol: attributes.symbol, headlineText: state.valueText,
                  headlineTitle: state.title, resetsAt: state.resetsAt)
    }

    func asOf(_ date: Date) -> WidgetEntry {
        var copy = self
        if let reset = resetsAt, reset <= date, fraction != nil {
            copy.fraction = 0
            copy.headlineText = isPercent ? "0%" : "Reset"
            copy.resetsAt = nil
            copy.paceText = nil
        }
        copy.windows = windows?.map { window in
            guard let reset = window.resetsAt, reset <= date else { return window }
            var fresh = window
            fresh.fraction = 0
            fresh.valueText = window.valueText.hasSuffix("%") ? "0%" : "Reset"
            fresh.resetsAt = nil
            return fresh
        }
        return copy
    }

    var deepLink: URL {
        URL(string: "openquota://account/\(id.uuidString)")!
    }

    var isPercent: Bool { headlineText?.hasSuffix("%") ?? false }

    /// The provider's colour, lifted on dark where the brand is near-black.
    var tint: Color {
        guard let tintHex else { return WTheme.inkSecondary }
        return WTheme.adaptive(light: tintHex, dark: tintHexDark ?? tintHex)
    }

    /// Ink while healthy, amber/red once the headline allowance is at stake.
    var valueColor: Color {
        fraction.map { WTheme.severity($0, calm: WTheme.ink) } ?? WTheme.ink
    }

    /// Second caption line: the reset, or how much of a money limit is gone.
    var detail: String? {
        if let resetsAt { return Self.resetText(resetsAt) }
        guard let fraction, !isPercent else { return nil }
        return "\(WTheme.percent(fraction)) used"
    }

    /// `Resets 18:06`, `Resets Mon 09:00`, `Resets 14 Jan`. A clock time stays
    /// true however long the system keeps the rendered widget around.
    static func resetText(_ date: Date, now: Date = Date()) -> String { "Resets \(resetTime(date, now: now))" }

    static func resetTime(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// VoiceOver: "Claude Max, 64% used, 5-hour window, Resets 18:06".
    var spoken: String {
        let figure = (headlineText ?? "no data") + (isPercent ? " used" : "")
        return [nickname, figure, headlineTitle, detail].compactMap { $0 }.joined(separator: ", ")
    }
}
