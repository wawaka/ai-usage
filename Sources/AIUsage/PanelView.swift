import AIUsageCore
import SwiftUI

struct PanelActions {
    var openAccounts: () -> Void
    var openSettings: () -> Void
    var signInAgain: (Account) -> Void
    var quit: () -> Void
}

/// The dropdown card, modelled on coding-usage-bar's: one section per account with a state badge,
/// the headline percentage, 5h/7d meters (usage + elapsed time) with time left, and data age.
struct PanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings
    /// Every tick (each minute, on wake, when the dropdown opens) redraws the time-dependent values.
    @ObservedObject var clock: Clock
    let actions: PanelActions
    @StateObject private var chart = ChartSelection()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.statuses.isEmpty {
                emptyState.padding(16)
            } else {
                if model.statuses.count > 5 {
                    ScrollView { sections }.frame(height: 560)
                } else {
                    sections
                }
            }
            Divider()
            footer.padding(.horizontal, 8).padding(.vertical, 6)
        }
        .frame(width: 380)
    }

    private var sections: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.statuses.enumerated()), id: \.element.id) { index, status in
                if index > 0 { Divider().padding(.horizontal, 16) }
                AccountSection(status: status, now: clock.now, remaining: settings.showRemaining,
                               showName: settings.showAccountNames,
                               refreshing: model.refreshingIDs.contains(status.id),
                               history: model.history.windows(status.id), chart: chart,
                               inMenuBar: Binding(get: { !model.notInMenuBarIDs.contains(status.id) },
                                                  set: { model.setInMenuBar(status.account, $0) }),
                               hide: { model.setHidden(status.account, true) },
                               reload: { model.refresh(status.account) },
                               signIn: { actions.signInAgain(status.account) })
                    .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .padding(.vertical, 4)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No accounts found").font(.headline)
            Text("AI Usage looks for Claude Code, Codex, OpenCode and Pi logins on this Mac (read-only). You can also sign in or add API keys yourself.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add account…", action: actions.openAccounts).padding(.top, 4)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuRow(title: "Refresh all now", shortcut: "R") { model.refresh() }
                .keyboardShortcut("r")
            ToggleRow(title: "Show remaining", shortcut: "I", isOn: $settings.showRemaining)
            Picker("Style", selection: $settings.displayStyle.style) {
                ForEach(TitleStyle.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .font(.system(size: 13))
            .padding(.horizontal, 8).padding(.vertical, 4)
            ToggleRow(title: "Account names", shortcut: "N", isOn: $settings.showAccountNames)
            Divider().padding(.vertical, 4).padding(.horizontal, 8)
            MenuRow(title: "Accounts…", shortcut: nil, action: actions.openAccounts)
            MenuRow(title: "Settings…", shortcut: ",", action: actions.openSettings)
                .keyboardShortcut(",")
            MenuRow(title: "Quit AI Usage", shortcut: "Q", secondary: true, action: actions.quit)
                .keyboardShortcut("q")
        }
    }
}

struct MenuRow: View {
    let title: String
    let shortcut: String?
    var secondary = false
    let action: () -> Void
    @StateObject private var hover = Flag()
    private var hovering: Bool { hover.value }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut { Text("⌘\(shortcut)").foregroundStyle(.tertiary) }
            }
            .font(.system(size: 13))
            .foregroundStyle(hovering ? Color.white : secondary ? Color.secondary : Color.primary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Color.accentColor : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
    }
}

/// A setting in the dropdown: label, shortcut hint and a switch. Clicking anywhere on the row
/// (or pressing ⌘<shortcut>) flips it.
struct ToggleRow: View {
    let title: String
    let shortcut: Character
    @Binding var isOn: Bool
    @StateObject private var hover = Flag()

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text("⌘\(String(shortcut))").foregroundStyle(.tertiary)
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hover.value ? 0.06 : 0)))
        .onTapGesture { isOn.toggle() }
        .onHover { hover.value = $0 }
        // Invisible button that carries the keyboard shortcut.
        .background(Button(title) { isOn.toggle() }.keyboardShortcut(KeyEquivalent(shortcut)).opacity(0).allowsHitTesting(false))
    }
}

struct AccountSection: View {
    let status: AccountStatus
    let now: Date
    let remaining: Bool
    let showName: Bool
    let refreshing: Bool
    /// Recorded usage of this account's windows, by label.
    let history: [String: WindowHistory]
    @ObservedObject var chart: ChartSelection
    @Binding var inMenuBar: Bool
    let hide: () -> Void
    let reload: () -> Void
    let signIn: () -> Void

    private var state: UsageState? { status.analysis?.state }
    private var tint: Color { Color(nsColor: Theme.color(for: state)) }

    private var message: String? {
        let text = status.error ?? status.analysis?.message
        return text?.isEmpty == false ? text : nil
    }

    private var windows: [UsageWindow] { (status.snapshot?.windows ?? []) + (status.snapshot?.extraWindows ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                ProviderMark(provider: status.account.provider, size: 20).padding(.top, 1)
                VStack(alignment: .leading, spacing: 0) {
                    // Title and plan get their own line so the badge stays readable.
                    HStack(alignment: .center, spacing: 6) {
                        Text(status.account.provider.displayName).font(.system(size: 14, weight: .semibold))
                            .lineLimit(1).layoutPriority(1)
                        if state != .unavailable, let badge = state?.badge { StateBadge(text: badge, color: tint).fixedSize() }
                        if let plan = Format.planLabel(status.snapshot?.plan) {
                            StateBadge(text: plan, color: .secondary).fixedSize()
                        }
                        Spacer(minLength: 0)
                    }
                    if showName {
                        Text(status.account.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Text(status.account.sourceDescription).font(.system(size: 10)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            // Keep controls out of the title's width budget: plan badges must never truncate.
            HStack { Spacer(minLength: 0); controls }
            let labelWidth: CGFloat = windows.contains { $0.label.count > 3 } ? 58 : 20
            ForEach(Array(windows.enumerated()), id: \.offset) { _, w in
                let key = ChartSelection.key(status.id, w.label)
                // Clicking a bar opens (or closes) the chart of its window's usage right below it.
                WindowRow(window: w, now: now, muted: state == .unavailable, remaining: remaining, labelWidth: labelWidth,
                          expanded: chart.key == key)
                    .contentShape(Rectangle())
                    .onTapGesture { chart.toggle(key) }
                if chart.key == key {
                    UsageChartPanel(windows: history, label: w.label, accountID: status.id, now: now, remaining: remaining, selection: chart)
                        .padding(.bottom, 2)
                }
            }
            let resets = Format.resetCredits(status.snapshot?.resetCredits, now: now)
            if !resets.isEmpty {
                HStack(spacing: 6) {
                    Text("Resets").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text(resets).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                .help("Saved usage-limit resets you can redeem in \(status.account.provider.displayName)")
            }
            if let balance = status.snapshot?.balance {
                HStack(spacing: 6) {
                    Text("Balance").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text(balance.formatted).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(tint)
                }
            }
            if status.requiresSignIn {
                HStack(spacing: 8) {
                    Text("Claude session expired.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Sign in again…", action: signIn).controlSize(.small)
                }
            } else if let message {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(status.error != nil ? Color(nsColor: Theme.alert) : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Menu bar checkbox, Hide, and the data age / refresh button (a spinner while loading).
    private var controls: some View {
        HStack(spacing: 8) {
            Toggle("Menu bar", isOn: $inMenuBar)
                .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 11)).fixedSize()
                .help("Show this account in the menu bar title")
            Button("Hide", action: hide)
                .buttonStyle(.link).controlSize(.small).font(.system(size: 11)).fixedSize()
                .help("Hide from the list (bring it back in Accounts…)")
            ZStack(alignment: .trailing) {
                if refreshing {
                    ProgressView().controlSize(.small)
                } else {
                    RefreshButton(updated: status.snapshot?.observedAt, next: status.nextRefresh, now: now, action: reload)
                }
            }
            .frame(minWidth: 20, alignment: .trailing)
            .fixedSize()
        }
    }
}

/// "5m ago ⟳": age of the data; click to update this account now.
struct RefreshButton: View {
    let updated: Date?
    let next: Date?
    let now: Date
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let updated {
                    Text(Format.ago(updated, now: now)).monospacedDigit()
                }
                Image(systemName: "arrow.clockwise")
            }
            .font(.system(size: 11))
            .foregroundStyle(hover.value ? Color.primary : Color.secondary.opacity(0.7))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hover.value ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
        .help([updated.map { "Updated at \(Format.clock($0))" }, "click to update now",
               next.map { "next automatic update at \(Format.clock($0))" }].compactMap { $0 }.joined(separator: " · "))
    }
}

struct StateBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}

struct WindowRow: View {
    let window: UsageWindow
    let now: Date
    /// Stale data (the last fetch failed): drawn grey instead of green/amber.
    let muted: Bool
    let remaining: Bool
    /// Same for every row of an account, so their bars line up.
    var labelWidth: CGFloat = 20
    /// Its usage chart is open below it.
    var expanded = false

    var body: some View {
        let shown = window.display(remaining: remaining, now: now)
        let idle = window.isUntouched
        let split = window.paceSplit(remaining: remaining, now: now)
        let flat = idle || muted
        let exhausted = window.usedPercent >= 100
        let good = exhausted ? Color(nsColor: Theme.exhausted) : flat ? Color.secondary.opacity(idle ? 0.5 : 1) : Color(nsColor: Theme.ok)
        let ahead = exhausted || flat ? good : Color(nsColor: Theme.warning)
        let color = flat ? Color.secondary : split.fill > split.onPace ? ahead : good
        // The bar takes all the width between the label and the percent + time-left columns.
        // An untouched window is a plain grey bar: no cursor, no countdown (its clock hasn't started).
        HStack(spacing: 6) {
            Text(window.label).font(.system(size: 11, weight: .medium))
                .foregroundStyle(expanded ? Color.accentColor : Color.secondary)
                .lineLimit(1).frame(width: labelWidth, alignment: .leading)
            Meter(value: exhausted ? 100 : shown.percent, onPace: split.onPace, time: shown.time, good: good, ahead: ahead)
                .help([idle ? "Not used yet. The window starts with the first request." : timeHelp(shown.time),
                       expanded ? "Click to close the chart" : "Click for the usage chart"].filter { !$0.isEmpty }.joined(separator: ". "))
            Text(Format.percent(shown.percent)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(color).frame(width: 34, alignment: .trailing)
            Text(idle ? "" : Format.countdown(window.resetsAt, now: now)).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1).frame(width: 48, alignment: .trailing)
                .help(Format.reset(window.resetsAt, now: now))
        }
    }

    private func timeHelp(_ time: Double?) -> String {
        guard let time else { return "" }
        return "\(Int((time * 100).rounded()))% of the window's time \(remaining ? "left" : "elapsed")"
    }
}

/// Usage bar with the usage refresh guide: an I-beam cursor where the window's time has got to.
/// Usage reaching past the cursor means quota is being used faster than the window elapses.
struct Meter: View {
    let value: Double
    /// Part of `value` that is on pace (`good`); the rest is ahead of it (`ahead`).
    let onPace: Double
    var time: Double?
    let good: Color
    let ahead: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.22)).frame(height: 6)
                if value > 0 {
                    let fill = max(6, w * min(value, 100) / 100)
                    let goodWidth = onPace >= value ? fill : w * min(onPace, 100) / 100
                    ZStack(alignment: .leading) {
                        Rectangle().fill(ahead)
                        Rectangle().fill(good).frame(width: goodWidth)
                    }
                    .frame(width: fill, height: 6).clipShape(Capsule())
                }
                if let time {
                    IBeam().stroke(Color.primary.opacity(0.45), lineWidth: 1)
                        .frame(width: 4, height: 9).offset(x: w * min(max(time, 0), 1) - 2)
                }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: 10)
    }
}

/// An "I": vertical stem with short serifs at both ends.
struct IBeam: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}
