import SwiftUI
import WidgetKit

/// Watch face complications. Each one shows how long ago something last happened (or the running
/// feeding) and opens the screen to log the next one with a single tap on the face.
@main
struct BabyBuddyComplications: WidgetBundle {
    var body: some Widget {
        FeedingComplication()
        DiaperComplication()
        StatusComplication()
    }
}

// MARK: - Timeline

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let child: WatchChildState?
    let lastSide: BreastSide?
    /// How long the last feeding spent on ``lastSide``, when known.
    var lastSideDuration: TimeInterval? = nil
    /// The side of the running feeding, when the watch knows it.
    let runningSide: BreastSide?
    /// Where the running feeding's time counts from: its start, not the last switch.
    var runningSince: Date? = nil

    static let placeholder = ComplicationEntry(date: .now, child: nil, lastSide: nil, runningSide: nil)
}

struct ComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(entry(at: .now, state: WatchStateFile.load()))
    }

    /// One entry a minute for three hours, so "2:10" moves on without waking the app. The watch
    /// app reloads the timeline whenever something changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let state = WatchStateFile.load()
        let start = Calendar.current.dateInterval(of: .minute, for: .now)?.start ?? .now
        let entries = (0..<180).map { entry(at: start.addingTimeInterval(TimeInterval($0 * 60)), state: state) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    private func entry(at date: Date, state: WatchPersistedState) -> ComplicationEntry {
        let child = state.selectedChild
        let lastSide = child.flatMap { WatchState.lastSide(of: $0.lastFeeding) }
        let lastSideDuration = child.flatMap { WatchState.lastSideDuration(of: $0.lastFeeding) }
        let runningSide = child?.feedingTimer.flatMap { state.sessions[$0.id]?.side(at: date) }
        let runningSince = child?.feedingTimer.map { WatchState.runningSince($0, session: state.sessions[$0.id]) }
        return ComplicationEntry(date: date, child: child, lastSide: lastSide, lastSideDuration: lastSideDuration,
                                 runningSide: runningSide, runningSince: runningSince)
    }
}

// MARK: - Feeding

struct FeedingComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BabyBuddyFeeding", provider: ComplicationProvider()) { entry in
            FeedingComplicationView(entry: entry)
                .widgetURL(URL(string: "babybuddy-watch://feeding"))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Breastfeed")
        .description("Time since the last feeding. Tap to start the next one.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct FeedingComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ComplicationEntry

    private var timer: TimerSummary? { entry.child?.feedingTimer }
    private var last: FeedingSummary? { entry.child?.lastFeeding }
    /// The running feeding's start, which stays put through side switches.
    private func since(_ timer: TimerSummary) -> Date { entry.runningSince ?? timer.start }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image("glyph_feeding").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 18, height: 18)
                        .foregroundStyle(WatchTheme.feeding)
                        .widgetAccentable()
                    valueText.font(.system(size: 13, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.6)
                    if let side = entry.runningSide ?? entry.lastSide {
                        Text(WatchFormat.sideLetter(side)).font(.system(size: 10, weight: .bold))
                    }
                }
            }
        case .accessoryCorner:
            Image("glyph_feeding").renderingMode(.template).resizable().scaledToFit()
                .padding(6)
                .foregroundStyle(WatchTheme.feeding)
                .widgetAccentable()
                .widgetLabel { cornerLabel }
        case .accessoryInline:
            inlineText
        default:
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image("glyph_feeding").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 14, height: 14)
                        .widgetAccentable()
                    Text(entry.child?.name ?? String(localized: "Breastfeed")).font(.headline).lineLimit(1)
                }
                .foregroundStyle(WatchTheme.feeding)
                rectangularLines
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var valueText: some View {
        if let timer {
            Text(since(timer), style: .timer).monospacedDigit()
        } else if let last {
            Text(WatchFormat.compactAge(since: last.end, now: entry.date))
        } else {
            Text(verbatim: "–")
        }
    }

    private var cornerLabel: Text {
        if let timer { return Text(since(timer), style: .timer) }
        guard let last else { return Text("Breastfeed") }
        let age = WatchFormat.compactAge(since: last.end, now: entry.date)
        if let side = entry.lastSide { return Text(verbatim: "\(WatchFormat.sideLetter(side)) \(age)") }
        return Text(verbatim: age)
    }

    @ViewBuilder
    private var inlineText: some View {
        if let timer {
            Text("Feeding \(Text(since(timer), style: .timer))")
        } else if let last {
            let age = WatchFormat.compactAge(since: last.end, now: entry.date)
            if let side = entry.lastSide {
                Text(verbatim: "\(WatchFormat.sideLetter(side)) · \(age)")
            } else {
                Text(verbatim: age)
            }
        } else {
            Text("Breastfeed")
        }
    }

    /// "Last side: Left · 12 min", or without the time when it isn't known.
    private func lastSideLine(_ side: BreastSide) -> String {
        let name = String(localized: "Last side: \(WatchFormat.sideName(side))")
        guard let duration = entry.lastSideDuration else { return name }
        return "\(name) · \(WatchFormat.minutes(duration))"
    }

    @ViewBuilder
    private var rectangularLines: some View {
        if let timer {
            Text(since(timer), style: .timer)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let side = entry.runningSide {
                Text(WatchFormat.sideName(side)).font(.footnote)
            }
        } else if let last {
            Text(WatchFormat.age(since: last.end, now: entry.date)).font(.body)
            if let side = entry.lastSide {
                Text(verbatim: lastSideLine(side))
                    .font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
        } else {
            Text("Tap to start").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Diaper

struct DiaperComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BabyBuddyDiaper", provider: ComplicationProvider()) { entry in
            DiaperComplicationView(entry: entry)
                .widgetURL(URL(string: "babybuddy-watch://diaper"))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Diaper")
        .description("Time since the last diaper change. Tap to log one.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct DiaperComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ComplicationEntry

    private var last: ChangeSummary? { entry.child?.lastChange }
    private var age: String {
        last.map { WatchFormat.compactAge(since: $0.time, now: entry.date) } ?? "–"
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    glyph.frame(width: 18, height: 18)
                    Text(verbatim: age).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.6)
                }
            }
        case .accessoryCorner:
            glyph.padding(6)
                .widgetLabel { Text(verbatim: age) }
        case .accessoryInline:
            if let last {
                Text(verbatim: "\(WatchFormat.diaperName(wet: last.wet, solid: last.solid)) · \(age)")
            } else {
                Text("Diaper")
            }
        default:
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    glyph.frame(width: 14, height: 14)
                    Text("Diaper").font(.headline)
                }
                .foregroundStyle(WatchTheme.change)
                if let last {
                    Text(WatchFormat.age(since: last.time, now: entry.date)).font(.body)
                    Text(WatchFormat.diaperName(wet: last.wet, solid: last.solid))
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Tap to log").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var glyph: some View {
        Image("glyph_change").renderingMode(.template).resizable().scaledToFit()
            .foregroundStyle(WatchTheme.change)
            .widgetAccentable()
    }
}

// MARK: - Status

/// Feeding and diaper on one rectangular complication. Opens Home.
struct StatusComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BabyBuddyStatus", provider: ComplicationProvider()) { entry in
            StatusComplicationView(entry: entry)
                .widgetURL(URL(string: "babybuddy-watch://home"))
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Baby Buddy")
        .description("Last feeding and diaper change at a glance.")
        .supportedFamilies([.accessoryRectangular])
    }
}

struct StatusComplicationView: View {
    let entry: ComplicationEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.child?.name ?? String(localized: "Baby Buddy"))
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            row(glyph: "glyph_feeding", tint: WatchTheme.feeding) {
                if let timer = entry.child?.feedingTimer {
                    Text(entry.runningSince ?? timer.start, style: .timer).monospacedDigit()
                } else if let last = entry.child?.lastFeeding {
                    Text(verbatim: feedingLine(last))
                } else {
                    Text(verbatim: "–")
                }
            }
            row(glyph: "glyph_change", tint: WatchTheme.change) {
                if let last = entry.child?.lastChange {
                    Text(verbatim: "\(WatchFormat.compactAge(since: last.time, now: entry.date)) · \(WatchFormat.diaperName(wet: last.wet, solid: last.solid))")
                } else {
                    Text(verbatim: "–")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func feedingLine(_ last: FeedingSummary) -> String {
        let age = WatchFormat.compactAge(since: last.end, now: entry.date)
        guard let side = entry.lastSide else { return age }
        return "\(age) · \(WatchFormat.sideName(side))"
    }

    private func row<Content: View>(glyph: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4) {
            Image(glyph).renderingMode(.template).resizable().scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundStyle(tint)
                .widgetAccentable()
            content().font(.system(.body, design: .rounded)).lineLimit(1)
        }
    }
}
