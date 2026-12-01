import SwiftUI

/// Pick a side and the feeding is running: one tap. The side the last feeding ended on is marked.
struct FeedingStartView: View {
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let line = lastLine {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    SideButton(side: .left, isLast: store.lastSide == .left) { start(.left) }
                    SideButton(side: .right, isLast: store.lastSide == .right) { start(.right) }
                }
                Text("The timer starts at the tap. Not latched yet? You can restart it.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .navigationTitle("Breastfeed")
    }

    private var lastLine: String? {
        guard let last = store.child?.lastFeeding else { return nil }
        let age = WatchFormat.age(since: last.end)
        if let side = store.lastSide {
            return String(localized: "Last: \(WatchFormat.sideName(side)), \(age)")
        }
        return String(localized: "Last: \(age)")
    }

    private func start(_ side: BreastSide) {
        guard let timerID = store.startFeeding(side: side) else { return }
        Haptics.start()
        router.replaceTop(with: .feeding(timerID))
    }
}

private struct SideButton: View {
    let side: BreastSide
    let isLast: Bool
    let action: () -> Void

    var body: some View {
        let tint = WatchTheme.color(for: side)
        Button(action: action) {
            VStack(spacing: 2) {
                Text(WatchFormat.sideLetter(side))
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                Text(WatchFormat.sideName(side))
                    .font(.footnote.weight(.semibold))
                Text("Last")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(tint.opacity(0.35), in: Capsule())
                    .opacity(isLast ? 1 : 0)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 110)
            .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchFormat.sideName(side))
        .accessibilityValue(isLast ? String(localized: "Last side") : "")
        .accessibilityAddTraits(.isButton)
    }
}

/// A feeding in progress: side, elapsed time, and the few things one does mid-feed.
struct FeedingView: View {
    let timerID: UUID
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var adjustingStart = false
    @State private var confirmingDiscard = false

    /// How long "Latched just now" stays on screen.
    private static let restartWindow: TimeInterval = 3 * 60

    var body: some View {
        if let timer = store.timer(timerID) {
            running(timer)
        } else {
            TimerEndedView()
        }
    }

    private func running(_ timer: TimerSummary) -> some View {
        let session = store.session(for: timerID)
        return ScrollView {
            VStack(spacing: 8) {
                if let session {
                    Text(WatchFormat.sideName(session.currentSide))
                        .font(.title3.bold())
                        .foregroundStyle(WatchTheme.color(for: session.currentSide))
                }
                // The whole feeding: the timer itself starts again at every switch.
                Text(WatchState.runningSince(timer, session: session), style: .timer)
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(WatchTheme.feeding)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let session, session.hasSwitched {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(totals(session, at: context.date))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if !dimmed {
                    controls(timer, session: session)
                }
            }
        }
        .navigationTitle("Breastfeed")
        .sheet(isPresented: $adjustingStart) {
            // After a switch this moves the first side's record, so it shows that start.
            let start = session?.start ?? timer.start
            TimeAdjustView(title: "Started at", original: start,
                           range: startRange(start, session: session)) { date in
                store.moveStart(timerID: timerID, to: date)
            }
        }
        .alert("Discard this feeding?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) {
                store.discard(timerID: timerID)
                Haptics.stop()
                router.popToRoot()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if session?.loggedRecordIDs.isEmpty == false {
                Text("Sides already saved are deleted too.")
            } else {
                Text("Nothing is saved.")
            }
        }
    }

    @ViewBuilder
    private func controls(_ timer: TimerSummary, session: BreastfeedingSession?) -> some View {
        if let session {
            if !session.hasSwitched {
                TimelineView(.periodic(from: session.start, by: 5)) { context in
                    if context.date.timeIntervalSince(session.start) < Self.restartWindow {
                        BigButton(title: "Latched just now", systemImage: "arrow.counterclockwise",
                                  tint: WatchTheme.feeding, prominent: false) {
                            store.restartFeeding(timerID: timerID)
                            Haptics.start()
                        }
                    }
                }
            }
            BigButton(title: session.currentSide == .left ? "Switch to right" : "Switch to left",
                      systemImage: "arrow.left.arrow.right",
                      tint: WatchTheme.color(for: session.currentSide.other), prominent: false) {
                if store.switchSide(timerID: timerID) { Haptics.click() }
            }
        } else {
            Text("Which side?").font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(BreastSide.allCases, id: \.self) { side in
                    BigButton(title: LocalizedStringKey(WatchFormat.sideName(side)),
                              tint: WatchTheme.color(for: side), prominent: false) {
                        store.setSide(side, for: timer)
                        Haptics.click()
                    }
                }
            }
        }
        BigButton(title: "Done", systemImage: "checkmark", tint: WatchTheme.feeding) {
            router.path.append(.finishFeeding(timerID))
        }
        .primaryHandGesture()
        Button("Change start time") { adjustingStart = true }
            .font(.footnote)
        Button("Discard", role: .destructive) { confirmingDiscard = true }
            .font(.footnote)
    }

    /// The first record ends a second before the next one starts at the latest, so the picker
    /// never offers a time that gets clamped.
    private func startRange(_ start: Date, session: BreastfeedingSession?) -> ClosedRange<Date> {
        var latest = Date.now
        if let session, session.segments.count >= 2, session.segments[0].recordID != nil {
            latest = min(latest, session.segments[1].start.addingTimeInterval(-1))
        }
        return min(start, latest).addingTimeInterval(-60 * 60)...latest
    }

    private func totals(_ session: BreastfeedingSession, at date: Date) -> String {
        let durations = session.durations(until: date)
        return BreastSide.allCases
            .map { "\(WatchFormat.sideLetter($0)) \(WatchFormat.minutes(durations[$0] ?? 0))" }
            .joined(separator: " · ")
    }
}

/// Check and save: duration, side, end time. Save is the default, a double tap away.
struct FeedingFinishView: View {
    let timerID: UUID
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router
    @State private var end = Date.now
    @State private var side: BreastSide?
    @State private var adjustingEnd = false
    @State private var saved: String?

    var body: some View {
        if let saved {
            SavedView(title: String(localized: "Feeding saved"), detail: saved, done: { router.popToRoot() })
        } else if let timer = store.timer(timerID) {
            form(timer)
        } else {
            TimerEndedView()
        }
    }

    private func form(_ timer: TimerSummary) -> some View {
        let session = store.session(for: timerID)
        // Sides left earlier are already saved: this saves the one that is running.
        let start = session?.currentSegmentStart ?? timer.start
        let chosen = side ?? session?.currentSide
        return ScrollView {
            VStack(spacing: 8) {
                Text(WatchFormat.minutes(end.timeIntervalSince(start)))
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(WatchTheme.feeding)
                Text("\(start, style: .time) – \(end, style: .time)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                SidePicker(selection: Binding(get: { chosen }, set: { side = $0 }))
                Button { adjustingEnd = true } label: {
                    Label(endLabel, systemImage: "clock").font(.footnote)
                }
                .buttonStyle(.bordered)
                BigButton(title: "Save", systemImage: "checkmark", tint: WatchTheme.feeding) {
                    save(timer, side: chosen)
                }
                .primaryHandGesture()
                .disabled(chosen == nil)
                .opacity(chosen == nil ? 0.4 : 1)
                Button("Keep feeding") { router.pop() }
                    .font(.footnote)
            }
        }
        .navigationTitle("Finish")
        .sheet(isPresented: $adjustingEnd) {
            TimeAdjustView(title: "Ended at", original: end, range: min(start, .now)...Date.now) { end = $0 }
        }
    }

    private var endLabel: String {
        abs(end.timeIntervalSinceNow) < 60
            ? String(localized: "Ended now")
            : String(localized: "Ended \(end.formatted(date: .omitted, time: .shortened))")
    }

    private func save(_ timer: TimerSummary, side: BreastSide?) {
        let start = store.session(for: timerID)?.currentSegmentStart ?? timer.start
        guard let side, store.finishFeeding(timer: timer, end: end, side: side) != nil else { return }
        Haptics.success()
        saved = [WatchFormat.minutes(max(0, end.timeIntervalSince(start))), WatchFormat.sideName(side)]
            .joined(separator: " · ")
    }
}

private struct SidePicker: View {
    @Binding var selection: BreastSide?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(BreastSide.allCases, id: \.self) { option($0) }
        }
    }

    private func option(_ side: BreastSide) -> some View {
        let isOn = selection == side
        let tint = WatchTheme.color(for: side)
        return Button {
            selection = side
            Haptics.click()
        } label: {
            Text(WatchFormat.sideLetter(side))
                .font(.headline)
                .foregroundStyle(isOn ? Color.black : tint)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(isOn ? tint : tint.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(WatchFormat.sideName(side))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A sleep, tummy time or pumping timer: stop and save the ones the watch can log.
struct TimerView: View {
    let timerID: UUID
    @Environment(WatchStore.self) private var store
    @Environment(WatchRouter.self) private var router
    @State private var confirmingDiscard = false
    @State private var saved: String?

    var body: some View {
        if let saved {
            SavedView(title: saved, done: { router.popToRoot() })
        } else if let timer = store.timer(timerID) {
            content(timer)
        } else {
            TimerEndedView()
        }
    }

    private func content(_ timer: TimerSummary) -> some View {
        let tint = WatchTheme.color(for: timer.activity)
        return ScrollView {
            VStack(spacing: 8) {
                Image(systemName: WatchTheme.symbol(for: timer.activity))
                    .font(.title2)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(timer.start, style: .timer)
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                if timer.activity?.isLoggableFromWatch == true && timer.activity != .feeding {
                    BigButton(title: "Stop and save", systemImage: "stop.fill", tint: tint) {
                        guard store.finishTimer(timer) != nil else { return }
                        Haptics.success()
                        saved = String(localized: "\(WatchFormat.timerName(timer)) saved")
                    }
                    .primaryHandGesture()
                } else {
                    Text("Finish this timer on your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button("Discard", role: .destructive) { confirmingDiscard = true }
                    .font(.footnote)
            }
        }
        .navigationTitle(WatchFormat.timerName(timer))
        .alert("Discard this timer?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) {
                store.discard(timerID: timerID)
                Haptics.stop()
                router.popToRoot()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
