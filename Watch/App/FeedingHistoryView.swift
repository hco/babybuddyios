import SwiftUI

/// The last feedings, newest first: when each started, how long it took, which sides, and how
/// long after the one before it began.
struct FeedingHistoryView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        let feedings = store.child?.feedings ?? []
        List {
            if feedings.isEmpty {
                Text("Nothing logged yet").foregroundStyle(.secondary)
            }
            ForEach(Array(feedings.enumerated()), id: \.element.recordID) { index, feeding in
                FeedingHistoryRow(feeding: feeding,
                                  previous: index + 1 < feedings.count ? feedings[index + 1] : nil)
            }
        }
        .navigationTitle("Feedings")
    }
}

struct FeedingHistoryRow: View {
    let feeding: FeedingSummary
    /// The feeding before this one, for the gap between their starts.
    let previous: FeedingSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: WatchFormat.historyTime(feeding.start)).font(.headline)
                Spacer(minLength: 4)
                Text(verbatim: WatchFormat.minutes(feeding.end.timeIntervalSince(feeding.start)))
                    .font(.headline)
                    .foregroundStyle(WatchTheme.feeding)
            }
            HStack {
                Text(verbatim: WatchFormat.historySides(feeding))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let previous {
                    Text(verbatim: "+\(WatchFormat.compactAge(since: previous.start, now: feeding.start))")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(WatchFormat.gapDescription(from: previous.start, to: feeding.start))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
