import SwiftUI

// Breastfeeding on Home: one tap on a side starts it, one tap on Done logs it. See ``HomeLog``.

/// The two breast sides' colours: pink for left, blue for right, as on the Apple Watch.
enum SideColor {
    static func strong(_ side: BreastSide) -> Color {
        side == .left ? .adaptive(light: "C2468A", dark: "E89AC7") : .adaptive(light: "2F6FC2", dark: "8FB8F0")
    }

    static func tint(_ side: BreastSide) -> Color {
        side == .left ? .adaptive(light: "FBE6F1", dark: "3A1F2E") : .adaptive(light: "E3EEFC", dark: "1C2A3D")
    }

    /// Text on the tint.
    static func ink(_ side: BreastSide) -> Color {
        side == .left ? .adaptive(light: "7A2456", dark: "F2C3DE") : .adaptive(light: "1F4F8F", dark: "C3D9F7")
    }

    /// Text on the strong colour.
    static func onStrong(_ side: BreastSide) -> Color {
        .adaptive(light: "FFFFFF", dark: "111418")
    }
}

// MARK: - Start card

/// Home's breastfeeding card while none is running: a big button per side, the one to use next
/// marked, and a row for a bottle.
struct BreastfeedingStartCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The child's newest feeding, for the "Last" line.
    let lastFeeding: LocalEntity?
    let lastSide: BreastSide?
    let suggested: BreastSide?
    var onStart: (BreastSide) -> Void
    var onBottle: () -> Void

    var body: some View {
        BBCard {
            VStack(alignment: .leading, spacing: 14) {
                header
                sideButtons
                Text("One tap starts. You can fix the start time afterwards.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                Divider().overlay(BBColor.divider)
                bottleRow
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { ActivityTile(kind: .feeding, size: 40, glyph: 21) }
            VStack(alignment: .leading, spacing: 2) {
                Text("Breastfeeding").font(.headline)
                if let lastFeeding {
                    lastLine(lastFeeding).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func lastLine(_ feeding: LocalEntity) -> Text {
        let end = feeding.startEndDates.end ?? feeding.timestamp
        let what = lastSide.map(HomeLog.sideName)
            ?? (feeding.payloadObject["method"] as? String).flatMap(FeedingMethod.init(rawValue:))?.label
            ?? String(localized: "Feeding")
        return Text("Last: \(what), \(Text(end, format: .relative(presentation: .named)))")
    }

    private var sideButtons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            sideButton(.left)
            sideButton(.right)
        }
    }

    private func sideButton(_ side: BreastSide) -> some View {
        let isNext = side == suggested
        return Button { onStart(side) } label: {
            VStack(spacing: 4) {
                Text("Next")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(SideColor.onStrong(side))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(SideColor.strong(side), in: Capsule())
                    .opacity(isNext ? 1 : 0)
                    .accessibilityHidden(true)
                Text(HomeLog.sideLetter(side))
                    .font(.system(size: 46, weight: .heavy, design: .rounded))
                    .accessibilityHidden(true)
                Text(HomeLog.sideName(side)).font(.headline)
            }
            .foregroundStyle(SideColor.ink(side))
            .frame(maxWidth: .infinity, minHeight: 128)
            .padding(.vertical, 6)
            .background(SideColor.tint(side), in: RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous)
                    .strokeBorder(SideColor.strong(side), lineWidth: isNext ? 3 : 0)
            }
            .contentShape(RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(side == .left ? String(localized: "Start left") : String(localized: "Start right"))
        .accessibilityHint(isNext ? String(localized: "Suggested next") : "")
    }

    private var bottleRow: some View {
        Button(action: onBottle) {
            HStack(spacing: 10) {
                Image(systemName: "waterbottle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(BBColor.feeding)
                    .accessibilityHidden(true)
                Text("Log a bottle").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Running

/// A breastfeeding started on Home, while it runs: the time, the start (tap to fix it), a card
/// per side to switch, and Done, which logs it.
struct BreastfeedingHero: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: BreastfeedingSession
    var onChange: (BreastfeedingSession) -> Void
    var onEditStart: () -> Void
    var onRestart: () -> Void
    var onDone: () -> Void

    /// What the last tap did, with the way back. Shown under the side cards for a few seconds.
    private enum Notice: Equatable {
        /// Just started: offer the other side, in case the wrong one was tapped.
        case started
        /// The side was corrected right after the start, which is not a switch.
        case corrected(previous: BreastfeedingSession)
        /// Switched sides at `at`, or `back` minutes before it.
        case switched(previous: BreastfeedingSession, at: Date, back: Int)
    }

    @State private var notice: Notice?

    var body: some View {
        BBCard {
            VStack(alignment: .leading, spacing: 14) {
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 14) {
                        readout(now: context.date)
                        sideCards(now: context.date)
                    }
                }
                noticeView
                actions
            }
        }
        .onAppear {
            if notice == nil, !session.hasSwitched,
               Date.now.timeIntervalSince(session.start) < HomeLog.correctionWindow {
                notice = .started
            }
        }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { withAnimation(.snappy) { notice = nil } }
        }
        .animation(.snappy(duration: 0.2), value: notice)
        // A restart or a moved start makes the session the notice would undo to obsolete.
        .onChange(of: session.start) { notice = nil }
    }

    private func readout(now: Date) -> some View {
        let start = session.start.formatted(date: .omitted, time: .shortened)
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                if !typeSize.isAccessibilitySize { RunningDot().accessibilityHidden(true) }
                Text("Breastfeeding").font(.subheadline.weight(.semibold)).foregroundStyle(BBColor.success)
                Spacer()
            }
            Text(EntityFormatting.clock(now.timeIntervalSince(session.start)))
                .font(BBFont.timer)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(String(localized: "Breastfeeding, started \(start)"))
            Button(action: onEditStart) {
                Label {
                    Text("since \(start)")
                } icon: {
                    Image(systemName: "pencil")
                }
                .labelStyle(TrailingIconLabelStyle())
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BBColor.brandAccent)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(BBColor.brandTint, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Change start time, \(start)"))
        }
    }

    private func sideCards(now: Date) -> some View {
        let durations = session.durations(until: now)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            sideCard(.left, time: durations[.left] ?? 0)
            sideCard(.right, time: durations[.right] ?? 0)
        }
    }

    private func sideCard(_ side: BreastSide, time: TimeInterval) -> some View {
        let isCurrent = side == session.currentSide
        let early = isEarly
        let hint = isCurrent ? String(localized: "running")
            : early ? String(localized: "Instead") : String(localized: "Switch")
        return Button { tap(side) } label: {
            VStack(spacing: 3) {
                Text(HomeLog.sideLetter(side))
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .accessibilityHidden(true)
                Text(HomeLog.sideName(side)).font(.subheadline.weight(.semibold))
                Text(HomeLog.clock(time)).font(.title3.weight(.bold)).monospacedDigit()
                Text(hint).font(.caption.weight(.semibold))
            }
            .foregroundStyle(isCurrent ? SideColor.onStrong(side) : SideColor.ink(side))
            .frame(maxWidth: .infinity, minHeight: 132)
            .background(isCurrent ? SideColor.strong(side) : SideColor.tint(side),
                        in: RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sideLabel(side, isCurrent: isCurrent, early: early))
        .accessibilityValue(EntityFormatting.spokenDuration(time))
    }

    private func sideLabel(_ side: BreastSide, isCurrent: Bool, early: Bool) -> String {
        if isCurrent {
            return side == .left ? String(localized: "Left, running") : String(localized: "Right, running")
        }
        if early {
            return side == .left ? String(localized: "Started left instead") : String(localized: "Started right instead")
        }
        return side == .left ? String(localized: "Switch to left") : String(localized: "Switch to right")
    }

    /// Right after the start, a tap on the other side fixes a wrong start rather than switching.
    private var isEarly: Bool {
        !session.hasSwitched && Date.now.timeIntervalSince(session.start) < HomeLog.correctionWindow
    }

    private func tap(_ side: BreastSide) {
        guard side != session.currentSide else { return }
        let previous = session
        if isEarly {
            onChange(BreastfeedingSession(timerID: session.timerID, side: side, start: session.start))
            notice = .corrected(previous: previous)
        } else {
            let now = Date.now
            var next = session
            next.switchSide(at: now)
            onChange(next)
            notice = .switched(previous: previous, at: now, back: 0)
        }
    }

    // MARK: Notice

    @ViewBuilder private var noticeView: some View {
        if let notice {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(notice)).font(.subheadline.weight(.bold))
                        if let subtitle = subtitle(notice) {
                            Text(subtitle).font(.footnote).foregroundStyle(Color.white.opacity(0.75))
                        }
                    }
                    Spacer(minLength: 4)
                    noticeAction(notice)
                    Button { self.notice = nil } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Hide"))
                }
                if case let .switched(_, _, back) = notice {
                    Text("Switched earlier?").font(.footnote).foregroundStyle(Color.white.opacity(0.75))
                    HStack(spacing: 8) {
                        ForEach([1, 3, 5], id: \.self) { minutes in
                            chip(minutes: minutes, selected: back == minutes)
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 10)
            .background(Color(uiColor: UIColor(hex: "1F252C")),
                        in: RoundedRectangle(cornerRadius: BBRadius.tile, style: .continuous))
            .transition(.opacity.combined(with: .move(edge: .top)))
            .accessibilityElement(children: .contain)
        }
    }

    private func title(_ notice: Notice) -> String {
        let side = HomeLog.sideName(session.currentSide)
        switch notice {
        case .started: return String(localized: "\(side) started")
        case .corrected: return String(localized: "Corrected to \(side.lowercased())")
        case let .switched(_, at, back):
            if back > 0 {
                let time = at.addingTimeInterval(-Double(back) * 60).formatted(date: .omitted, time: .shortened)
                return String(localized: "\(side) since \(time)")
            }
            return String(localized: "Switched to \(side.lowercased())")
        }
    }

    private func subtitle(_ notice: Notice) -> String? {
        switch notice {
        case .started: return String(localized: "Wrong side? Fix it here.")
        case .corrected: return String(localized: "Counts from the start, not as a switch.")
        case .switched: return nil
        }
    }

    @ViewBuilder private func noticeAction(_ notice: Notice) -> some View {
        switch notice {
        case .started:
            let other = session.currentSide.other
            Button {
                tap(other)
            } label: {
                Text(other == .left ? String(localized: "Actually left") : String(localized: "Actually right"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(SideColor.onStrong(other))
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(SideColor.strong(other), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .fixedSize()
            }
            .buttonStyle(.plain)
        case let .corrected(previous), let .switched(previous, _, _):
            Button {
                onChange(previous)
                self.notice = nil
            } label: {
                Text("Undo")
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Undo side change"))
        }
    }

    private func chip(minutes: Int, selected: Bool) -> some View {
        Button {
            guard case let .switched(previous, at, back) = notice else { return }
            let chosen = back == minutes ? 0 : minutes
            var next = previous
            next.switchSide(at: at.addingTimeInterval(-Double(chosen) * 60))
            onChange(next)
            notice = .switched(previous: previous, at: at, back: chosen)
        } label: {
            Text("\(minutes) min ago")
                .font(.footnote.weight(selected ? .bold : .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.white.opacity(0.22) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(selected ? 0.8 : 0.25), lineWidth: selected ? 2 : 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 4) {
            Button(action: onDone) {
                Label("Done", systemImage: "checkmark")
            }
            .buttonStyle(BBFilledButton(background: BBColor.success, foreground: .white))
            .accessibilityLabel(String(localized: "Finish breastfeeding"))
            Button(action: onRestart) {
                Text("Not latched yet? Restart")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BBColor.brandAccent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Title first, icon after it.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - Start time

/// Fix the start of a running breastfeeding: started earlier than the tap.
struct BreastfeedingStartSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The start as it is now.
    let start: Date
    var onApply: (Date) -> Void

    @State private var minutesEarlier = 0

    private var newStart: Date { start.addingTimeInterval(-Double(minutesEarlier) * 60) }

    var body: some View {
        FittedSheet {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Started earlier?").font(.title3.weight(.bold))
                    Text("The timer keeps running.").font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    ForEach([2, 5, 10], id: \.self) { minutes in
                        let selected = minutesEarlier == minutes
                        Button { minutesEarlier = minutes } label: {
                            Text("\(minutes) min earlier")
                                .font(.subheadline.weight(selected ? .bold : .semibold))
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(selected ? BBColor.brandAccent : .primary)
                                .frame(maxWidth: .infinity, minHeight: 52)
                                .background(selected ? BBColor.brandTint : BBColor.nested,
                                            in: RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous)
                                        .strokeBorder(selected ? BBColor.brandAccent : BBColor.fieldStroke,
                                                      lineWidth: selected ? 2 : 0.5)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                MinuteStepper(title: String(localized: "Start"), time: newStart,
                              laterLabel: String(localized: "1 minute later"),
                              earlierLabel: String(localized: "1 minute earlier"),
                              canGoLater: minutesEarlier > 0, canGoEarlier: minutesEarlier < 180,
                              onLater: { minutesEarlier -= 1 }, onEarlier: { minutesEarlier += 1 })
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
        } actions: {
            HStack(spacing: 10) {
                Button("Cancel") { dismiss() }.buttonStyle(.bbNeutral)
                Button("Apply") {
                    onApply(newStart)
                    dismiss()
                }
                .buttonStyle(.bbPrimary)
                .disabled(minutesEarlier == 0)
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
    }
}

/// A time with a "−" and a "+" a minute either way, "−" first (later), "+" (earlier) after.
struct MinuteStepper: View {
    let title: String
    let time: Date
    var laterLabel: String
    var earlierLabel: String
    var canGoLater = true
    var canGoEarlier = true
    /// Whether "+" moves the time later rather than earlier.
    var plusIsLater = false
    var onLater: () -> Void
    var onEarlier: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            stepButton(symbol: "minus", label: plusIsLater ? earlierLabel : laterLabel,
                       enabled: plusIsLater ? canGoEarlier : canGoLater,
                       action: plusIsLater ? onEarlier : onLater, tinted: false)
            VStack(spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(time, format: .dateTime.hour().minute())
                    .font(.title2.weight(.bold)).monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            stepButton(symbol: "plus", label: plusIsLater ? laterLabel : earlierLabel,
                       enabled: plusIsLater ? canGoLater : canGoEarlier,
                       action: plusIsLater ? onLater : onEarlier, tinted: true)
        }
    }

    private func stepButton(symbol: String, label: String, enabled: Bool,
                            action: @escaping () -> Void, tinted: Bool) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.bold))
                .foregroundStyle(tinted ? BBColor.brandAccent : .primary)
                .frame(width: 56, height: 52)
                .background(tinted ? BBColor.brandTint : BBColor.controlFill,
                            in: RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

// MARK: - Saved

/// A breastfeeding Done logged, for the sheet that confirms it.
struct SavedFeeding: Identifiable {
    let recordID: UUID
    let childID: Int
    let session: BreastfeedingSession
    let end: Date
    var id: UUID { recordID }
}

/// After Done: what was saved, with a way to fix the sides, log a diaper at the same time, or
/// take the feeding back.
struct FeedingSavedSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let saved: SavedFeeding
    /// The record was edited or deleted, so the caller can sync.
    var onChange: () -> Void

    @State private var sides: HomeLog.Sides
    @State private var first: BreastSide
    @State private var switchAt: Date
    @State private var edited = false
    @State private var fixing = false
    @State private var diaper: (id: UUID, kind: HomeLog.Diaper)?

    init(saved: SavedFeeding, onChange: @escaping () -> Void) {
        self.saved = saved
        self.onChange = onChange
        let session = saved.session
        let method = session.method(until: saved.end)
        _sides = State(initialValue: method == .bothBreasts ? .both : (method.side == .right ? .right : .left))
        let first = session.side(at: session.start)
        _first = State(initialValue: first)
        let firstSwitch = session.segments.dropFirst().first?.start
        _switchAt = State(initialValue: firstSwitch.map { min($0, saved.end) }
            ?? session.start.addingTimeInterval(saved.end.timeIntervalSince(session.start) / 2))
    }

    private var start: Date { saved.session.start }

    /// The sides as they are now: as tracked, until someone fixes them here.
    private var session: BreastfeedingSession {
        edited ? HomeLog.session(start: start, end: saved.end, sides: sides, first: first, switchAt: switchAt)
            : saved.session
    }

    var body: some View {
        FittedSheet {
            VStack(alignment: .leading, spacing: 18) {
                header
                summary
                if fixing { sidesEditor }
                diaperRow
                Text("Next time: \(HomeLog.sideName(session.side(at: saved.end).other).lowercased())")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
        } actions: {
            HStack(spacing: 10) {
                Button("Undo") { undo() }
                    .buttonStyle(.bbNeutral)
                    .accessibilityLabel(String(localized: "Undo feeding"))
                Button("OK") { dismiss() }.buttonStyle(.bbPrimary)
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
    }

    private var header: some View {
        let total = HomeLog.minutes(saved.end.timeIntervalSince(start))
        let used = session.method(until: saved.end)
        let sidesText = used == .bothBreasts ? String(localized: "both sides")
            : HomeLog.sideName(used.side ?? first).lowercased()
        return HStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(BBColor.successAccent)
                .frame(width: 48, height: 48)
                .background(BBColor.success.opacity(0.18), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Feeding saved").font(.title3.weight(.bold))
                Text("\(total) · \(sidesText)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: some View {
        let durations = session.durations(until: saved.end)
        let range = "\(start.formatted(date: .omitted, time: .shortened))–\(saved.end.formatted(date: .omitted, time: .shortened))"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                sideTotal(.left, durations[.left] ?? 0)
                sideTotal(.right, durations[.right] ?? 0)
            }
            HStack {
                Label(range, systemImage: "clock").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button(fixing ? String(localized: "Close") : String(localized: "Fix sides")) {
                    withAnimation(.snappy) { fixing.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BBColor.brandAccent)
                .frame(minHeight: 44)
            }
        }
    }

    private func sideTotal(_ side: BreastSide, _ time: TimeInterval) -> some View {
        HStack(spacing: 8) {
            Text(HomeLog.sideLetter(side))
                .font(.headline.weight(.heavy))
                .foregroundStyle(SideColor.onStrong(side))
                .frame(width: 30, height: 30)
                .background(SideColor.strong(side), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(HomeLog.sideName(side)).font(.caption).foregroundStyle(.secondary)
                Text(time > 0 ? HomeLog.minutes(time) : "–").font(.headline)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(BBColor.nested, in: RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Fix sides

    private var sidesEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            BBSegmentedControl(selection: Binding(get: { sides }, set: { sides = $0; apply() }),
                               options: HomeLog.Sides.allCases) { $0.label }
            if sides == .both {
                Button {
                    first = first.other
                    apply()
                } label: {
                    Label(first == .left ? String(localized: "Started with right") : String(localized: "Started with left"),
                          systemImage: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BBColor.brandAccent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(BBColor.brandTint, in: RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                MinuteStepper(title: String(localized: "Switched at"), time: switchAt,
                              laterLabel: String(localized: "Switched 1 minute later"),
                              earlierLabel: String(localized: "Switched 1 minute earlier"),
                              canGoLater: switchAt.addingTimeInterval(60) < saved.end,
                              canGoEarlier: switchAt.addingTimeInterval(-60) > start,
                              plusIsLater: true,
                              onLater: { switchAt = switchAt.addingTimeInterval(60); apply() },
                              onEarlier: { switchAt = switchAt.addingTimeInterval(-60); apply() })
            }
        }
        .padding(14)
        .background(BBColor.nested, in: RoundedRectangle(cornerRadius: BBRadius.tile, style: .continuous))
    }

    /// Save the sides as now set on the record.
    private func apply() {
        edited = true
        guard let record = LocalStore.fetch(localID: saved.recordID, in: context) else { return }
        let payload = HomeLog.feedingPayload(childID: saved.childID, session: session, end: saved.end,
                                             keeping: record.payloadObject)
        LocalRepository(context: context).update(record, payload: payload)
        BreastfeedingSessions.shared.remember(session.side(at: saved.end), record: saved.recordID, child: saved.childID)
        onChange()
    }

    // MARK: Diaper

    @ViewBuilder private var diaperRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let diaper {
                HStack {
                    Label {
                        Text("Diaper: \(diaper.kind.label) · \(saved.end.formatted(date: .omitted, time: .shortened))")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(BBColor.success)
                    }
                    .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Undo") { undoDiaper(diaper.id) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BBColor.brandAccent)
                        .frame(minHeight: 44)
                        .accessibilityLabel(String(localized: "Undo diaper"))
                }
            } else {
                Text("Diaper too?").font(.subheadline.weight(.semibold))
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    ForEach(HomeLog.Diaper.allCases) { kind in
                        Button { logDiaper(kind) } label: {
                            Text(kind.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DiaperStyle.ink(kind))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(DiaperStyle.tint(kind),
                                            in: RoundedRectangle(cornerRadius: BBRadius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(kind.logLabel)
                        // Home's diaper card behind the sheet has the same buttons.
                        .accessibilityIdentifier("saved-diaper-\(kind.rawValue)")
                    }
                }
                Text("Logged at \(saved.end.formatted(date: .omitted, time: .shortened)), when the feeding ended.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(BBColor.change.opacity(0.08), in: RoundedRectangle(cornerRadius: BBRadius.tile, style: .continuous))
    }

    private func logDiaper(_ kind: HomeLog.Diaper) {
        let payload = HomeLog.changePayload(childID: saved.childID, time: saved.end, diaper: kind)
        guard let change = LocalRepository(context: context).create(kind: .change, payload: payload) else { return }
        UndoToastCenter.shared.dismiss(localID: change.localID)
        withAnimation(.snappy) { diaper = (change.localID, kind) }
        onChange()
    }

    private func undoDiaper(_ id: UUID) {
        if let change = LocalStore.fetch(localID: id, in: context) {
            LocalRepository(context: context).delete(change)
        }
        withAnimation(.snappy) { diaper = nil }
        onChange()
    }

    private func undo() {
        if let record = LocalStore.fetch(localID: saved.recordID, in: context) {
            LocalRepository(context: context).delete(record)
        }
        onChange()
        dismiss()
    }
}
