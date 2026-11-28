import SwiftUI
import SwiftData

/// Colours of the three diaper buttons: blue for wet, the diaper tan for solid, a neutral brown for
/// both.
enum DiaperStyle {
    static func strong(_ kind: HomeLog.Diaper) -> Color {
        switch kind {
        case .wet: return .adaptive(light: "2F6FC2", dark: "8FB8F0")
        case .solid: return .adaptive(light: "8A6D3B", dark: "C9AF83")
        case .both: return .adaptive(light: "5B5246", dark: "BDB3A5")
        }
    }

    static func tint(_ kind: HomeLog.Diaper) -> Color {
        switch kind {
        case .wet: return .adaptive(light: "E6F0FB", dark: "1C2A3D")
        case .solid: return .adaptive(light: "F4EEE3", dark: "2E2618")
        case .both: return .adaptive(light: "EFEDEA", dark: "2A2723")
        }
    }

    static func ink(_ kind: HomeLog.Diaper) -> Color {
        switch kind {
        case .wet: return .adaptive(light: "1F4F8F", dark: "C3D9F7")
        case .solid: return .adaptive(light: "5E4A26", dark: "E6D6BA")
        case .both: return .adaptive(light: "3F3A33", dark: "E2DCD3")
        }
    }

    static func onStrong(_ kind: HomeLog.Diaper) -> Color { .adaptive(light: "FFFFFF", dark: "111418") }

    static func symbol(_ kind: HomeLog.Diaper) -> String {
        switch kind {
        case .wet: return "drop.fill"
        case .solid: return "circle.fill"
        case .both: return "circle.lefthalf.filled"
        }
    }

    /// Swatches for Baby Buddy's four stool colours.
    static func swatch(_ color: DiaperColor) -> Color {
        switch color {
        case .black: return Color(uiColor: UIColor(hex: "2B2724"))
        case .brown: return Color(uiColor: UIColor(hex: "7A5230"))
        case .green: return Color(uiColor: UIColor(hex: "6E8B3D"))
        case .yellow: return Color(uiColor: UIColor(hex: "E0B53A"))
        }
    }
}

/// Home's diaper card: one tap on Wet, Solid or Both logs a change now. Under the buttons, the
/// change just logged can be moved back in time, given a colour, opened for more, or taken back;
/// while it shows, another button changes that same entry instead of logging a second one.
struct DiaperQuickCard: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    let childID: Int
    /// The child's newest change, for the "Last" line.
    let lastChange: LocalEntity?
    /// Open the editor for the change, for amount, notes and tags.
    var onDetails: (LocalEntity) -> Void
    /// Something was logged, changed or removed, so the caller can sync.
    var onChange: () -> Void

    /// The change logged from this card that is still open for fixes.
    @State private var logged: Logged?
    /// Bumped on every tap in the open entry, so it stays open while someone is using it.
    @State private var touches = 0

    private struct Logged: Equatable {
        let localID: UUID
        var kind: HomeLog.Diaper
        /// When the button was tapped; "10 min ago" counts back from here.
        let tappedAt: Date
        var minutesBack: Int = 0
        var color: DiaperColor?
        /// A tap on another kind changed it.
        var corrected = false

        var time: Date { tappedAt.addingTimeInterval(-Double(minutesBack) * 60) }
    }

    var body: some View {
        BBCard {
            VStack(alignment: .leading, spacing: 14) {
                header
                buttons
                if let logged {
                    panel(logged)
                } else {
                    Text("One tap logs it. Time and color afterwards.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: logged)
        .task(id: touches) {
            guard logged != nil else { return }
            try? await Task.sleep(for: .seconds(90))
            if !Task.isCancelled { logged = nil }
        }
        .onChange(of: childID) { logged = nil }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { ActivityTile(kind: .change, size: 40, glyph: 21) }
            VStack(alignment: .leading, spacing: 2) {
                Text("Diaper").font(.headline)
                if let lastChange, let kind = HomeLog.Diaper(payload: lastChange.payloadObject) {
                    Text("Last: \(kind.label), \(Text(lastChange.timestamp, format: .relative(presentation: .named)))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(HomeLog.Diaper.allCases) { kind in kindButton(kind) }
        }
    }

    private func kindButton(_ kind: HomeLog.Diaper) -> some View {
        let selected = logged?.kind == kind
        let hint: String? = logged == nil ? nil : selected ? String(localized: "logged") : String(localized: "Instead")
        return Button { tap(kind) } label: {
            VStack(spacing: 6) {
                Image(systemName: DiaperStyle.symbol(kind))
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityHidden(true)
                Text(kind.label).font(.headline)
                if let hint { Text(hint).font(.caption.weight(.semibold)) }
            }
            .foregroundStyle(selected ? DiaperStyle.onStrong(kind) : DiaperStyle.ink(kind))
            .frame(maxWidth: .infinity, minHeight: logged == nil ? 104 : 88)
            .background(selected ? DiaperStyle.strong(kind) : DiaperStyle.tint(kind),
                        in: RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: BBRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(buttonLabel(kind, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func buttonLabel(_ kind: HomeLog.Diaper, selected: Bool) -> String {
        guard logged != nil, !selected else { return kind.logLabel }
        switch kind {
        case .wet: return String(localized: "Change to wet")
        case .solid: return String(localized: "Change to solid")
        case .both: return String(localized: "Change to wet and solid")
        }
    }

    // MARK: Panel

    private func panel(_ entry: Logged) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.corrected
                         ? String(localized: "Changed to \(entry.kind.label.lowercased())")
                         : String(localized: "\(entry.kind.label) logged · \(entry.time.formatted(date: .omitted, time: .shortened))"))
                        .font(.subheadline.weight(.bold))
                    Text(entry.corrected ? String(localized: "Still one entry, not a second.")
                                         : String(localized: "Wrong one? Tap another above."))
                        .font(.footnote).foregroundStyle(Color.white.opacity(0.75))
                }
                Spacer(minLength: 4)
                Button { undo(entry) } label: {
                    Text("Undo")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Undo diaper"))
                Button { logged = nil } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Hide"))
            }

            Text("When?").font(.footnote).foregroundStyle(Color.white.opacity(0.75))
            HStack(spacing: 8) {
                ForEach([0, 10, 30], id: \.self) { minutes in
                    chip(minutes == 0 ? String(localized: "Now") : String(localized: "\(minutes) min ago"),
                         selected: entry.minutesBack == minutes) { setMinutesBack(minutes) }
                }
            }

            if entry.kind.isSolid {
                Text("Color (optional)").font(.footnote).foregroundStyle(Color.white.opacity(0.75))
                let columns = typeSize.isAccessibilitySize ? 2 : 4
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    ForEach(DiaperColor.allCases) { color in swatch(color, selected: entry.color == color) }
                }
            }

            Button {
                // The editor can change anything this panel shows, so the panel closes rather than
                // write stale values over the editor's later.
                logged = nil
                if let change = LocalStore.fetch(localID: entry.localID, in: context) { onDetails(change) }
            } label: {
                HStack {
                    Text("Amount, notes, tags…").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).accessibilityHidden(true)
                }
                .foregroundStyle(Color(uiColor: UIColor(hex: "9EC2F5")))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 10)
        .background(Color(uiColor: UIColor(hex: "1F252C")),
                    in: RoundedRectangle(cornerRadius: BBRadius.tile, style: .continuous))
        .accessibilityElement(children: .contain)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .bold : .semibold))
                .lineLimit(1).minimumScaleFactor(0.75)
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

    private func swatch(_ color: DiaperColor, selected: Bool) -> some View {
        Button { setColor(selected ? nil : color) } label: {
            VStack(spacing: 4) {
                Circle()
                    .fill(DiaperStyle.swatch(color))
                    .frame(width: 30, height: 30)
                    .overlay { Circle().strokeBorder(Color.white.opacity(selected ? 1 : 0.3), lineWidth: selected ? 3 : 1) }
                Text(color.label).font(.caption2.weight(selected ? .bold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Writes

    private func tap(_ kind: HomeLog.Diaper) {
        if var entry = logged, let change = LocalStore.fetch(localID: entry.localID, in: context) {
            guard entry.kind != kind else { return touch() }
            entry.kind = kind
            entry.corrected = true
            if !kind.isSolid { entry.color = nil }
            save(entry, to: change)
            logged = entry
            touch()
            return
        }
        let now = Date.now
        let payload = HomeLog.changePayload(childID: childID, time: now, diaper: kind)
        guard let change = LocalRepository(context: context).create(kind: .change, payload: payload) else { return }
        // This card confirms it, with its own Undo.
        UndoToastCenter.shared.dismiss(localID: change.localID)
        logged = Logged(localID: change.localID, kind: kind, tappedAt: now)
        touch()
        onChange()
    }

    private func setMinutesBack(_ minutes: Int) {
        guard var entry = logged, let change = LocalStore.fetch(localID: entry.localID, in: context) else { return }
        entry.minutesBack = minutes
        save(entry, to: change)
        logged = entry
        touch()
    }

    private func setColor(_ color: DiaperColor?) {
        guard var entry = logged, let change = LocalStore.fetch(localID: entry.localID, in: context) else { return }
        entry.color = color
        save(entry, to: change)
        logged = entry
        touch()
    }

    /// Write the entry's kind, time and colour, keeping anything else the record has (notes and
    /// tags from the editor).
    private func save(_ entry: Logged, to change: LocalEntity) {
        let payload = HomeLog.changePayload(childID: childID, time: entry.time, diaper: entry.kind,
                                            color: entry.color, keeping: change.payloadObject)
        LocalRepository(context: context).update(change, payload: payload)
        onChange()
    }

    private func undo(_ entry: Logged) {
        if let change = LocalStore.fetch(localID: entry.localID, in: context) {
            LocalRepository(context: context).delete(change)
        }
        logged = nil
        onChange()
    }

    private func touch() { touches += 1 }
}
