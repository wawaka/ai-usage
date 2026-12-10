import AIUsageCore
import SwiftUI

/// Which window's chart is open in the dropdown (at most one at a time), and how many intervals
/// back from the latest it shows.
@MainActor
final class ChartSelection: ObservableObject {
    @Published var key: String?
    @Published var back = 0

    static func key(_ accountID: String, _ label: String) -> String { "\(accountID)|\(label)" }

    /// Opens `key`'s chart at the interval `back` steps before its latest (a link from another chart).
    func open(_ key: String, back: Int) {
        self.key = key
        self.back = back
    }

    func toggle(_ key: String) {
        if self.key == key {
            self.key = nil
        } else {
            self.key = key
            back = 0
        }
    }
}

/// Mouse position over a chart (x in the chart's coordinates), nil when the mouse is outside.
final class HoverLocation: ObservableObject {
    @Published var x: CGFloat?
}

/// Opened by clicking a window's bar: the chart of one interval of that window, ‹ › to step
/// through earlier intervals, and a strip with every recorded interval's peak to jump to one.
/// A long window ("7d") paired with a short one ("5h") shows each short interval as a band with
/// the long usage it spent; the short window's chart shows the long window's level and links back.
struct UsageChartPanel: View {
    /// Every recorded window of the account, by label.
    let windows: [String: WindowHistory]
    let label: String
    let accountID: String
    let now: Date
    let remaining: Bool
    @ObservedObject var selection: ChartSelection

    var body: some View {
        let intervals = windows[label]?.intervals() ?? []
        Group {
            if intervals.isEmpty {
                Text("No history yet. Usage is recorded from now on, at every update.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let index = intervals.count - 1 - min(max(selection.back, 0), intervals.count - 1)
                content(intervals, index)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }

    /// The short window's intervals drawn as bands on this (long) window's chart.
    private struct ShortSide {
        let label: String
        let intervals: [UsageInterval]
    }

    /// The long window whose level this (short) window's chart shows.
    private struct LongSide {
        let label: String
        let history: WindowHistory
        let intervals: [UsageInterval]

        /// The long usage spent by short interval `i` of `short`: until the next one starts, or now.
        func trace(_ short: [UsageInterval], _ i: Int, now: Date) -> WindowTrace? {
            let next = i + 1 < short.count ? short[i + 1].start : .distantFuture
            return history.trace(from: short[i].start, to: min(next, now), intervals: intervals)
        }
    }

    private func content(_ intervals: [UsageInterval], _ index: Int) -> some View {
        let interval = intervals[index]
        let end = interval.axisEnd(now: now)
        let short = WindowPair.shorter(than: label, in: windows).flatMap { l in
            windows[l].map { ShortSide(label: l, intervals: $0.intervals()) }
        }
        let long = WindowPair.longer(than: label, in: windows).flatMap { l in
            windows[l].map { LongSide(label: l, history: $0, intervals: $0.intervals()) }
        }
        let blocks = short.map { interval.blocks(of: $0.intervals, now: now) } ?? []
        let trace = long?.trace(intervals, index, now: now)
        let overlay: ChartOverlay? = if let short, !blocks.isEmpty {
            .blocks(blocks, label: short.label, longLabel: label)
        } else if let long, let trace {
            .longTrace(trace, label: long.label)
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                StepButton(symbol: "chevron.left", enabled: index > 0, help: "Previous interval") { selection.back += 1 }
                Text("\(Format.stamp(interval.start, now: now)) – \(Format.stamp(end, now: now))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                StepButton(symbol: "chevron.right", enabled: index < intervals.count - 1, help: "Next interval") { selection.back -= 1 }
                Spacer(minLength: 4)
                Text(summary(interval))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                if let long, let trace, let linked = interval.linkedIndex(in: long.intervals, now: now) {
                    // Jump to the long window's interval this one used, with this block highlighted there.
                    Button {
                        selection.open(ChartSelection.key(accountID, long.label), back: long.intervals.count - 1 - linked)
                    } label: {
                        Text("\(long.label) \(ChartOverlay.delta(trace.spent, remaining: remaining)) ›")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(ChartOverlay.longColor)
                    }
                    .buttonStyle(.plain)
                    .help("\(long.label) quota used during this \(label) window. Click to open the \(long.label) chart")
                }
            }
            UsageChart(interval: interval, now: now, remaining: remaining, overlay: overlay) { block in
                guard let short else { return }
                selection.open(ChartSelection.key(accountID, short.label), back: short.intervals.count - 1 - block.index)
            }
            .frame(height: overlay?.hasStrip == true ? 118 : 100)
            if let overlay { legend(overlay) }
            if intervals.count > 1 {
                IntervalStrip(intervals: intervals, selected: index, now: now) { i in
                    let peak = "\(Format.stamp(intervals[i].start, now: now)) – \(Format.stamp(intervals[i].axisEnd(now: now), now: now)) · peak \(Format.percent(intervals[i].peak))"
                    guard let long, let t = long.trace(intervals, i, now: now) else { return peak }
                    return "\(peak) · \(long.label) \(ChartOverlay.delta(t.spent, remaining: remaining))"
                } pick: { selection.back = intervals.count - 1 - $0 }
            }
        }
    }

    private func legend(_ overlay: ChartOverlay) -> some View {
        HStack(spacing: 4) {
            switch overlay {
            case .blocks(let blocks, let short, let long):
                RoundedRectangle(cornerRadius: 1).fill(ChartOverlay.blockColor.opacity(0.7)).frame(width: 8, height: 8)
                let total = blocks.compactMap(\.spent).reduce(0, +)
                Text("\(blocks.count) × \(short) windows · bars: \(long) used in each (\(ChartOverlay.delta(total, remaining: remaining)) in all) · click one to open it")
            case .longTrace(_, let long):
                RoundedRectangle(cornerRadius: 1).fill(ChartOverlay.longColor).frame(width: 8, height: 2)
                Text("\(long) \(remaining ? "left" : "used") over this window")
            }
        }
        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
    }

    private func summary(_ interval: UsageInterval) -> String {
        let peak = interval.peak
        let current = interval.isCurrent(now: now)
        if remaining { return "\(current ? "now" : "lowest") \(Format.percent(100 - (current ? interval.samples.last?.percent ?? peak : peak))) left" }
        return current ? "now \(Format.percent(interval.samples.last?.percent ?? peak))" : "peak \(Format.percent(peak))"
    }
}

/// What a chart draws besides its own usage.
enum ChartOverlay {
    /// On a long window's chart: the short window's intervals, each with the long usage it spent.
    case blocks([TracedBlock], label: String, longLabel: String)
    /// On a short window's chart: the long window's level meanwhile.
    case longTrace(WindowTrace, label: String)

    static let blockColor = Color(nsColor: .systemBlue)
    static let longColor = Color(nsColor: .systemPurple)

    var hasStrip: Bool { if case .blocks = self { true } else { false } }

    /// Usage spent, as "+8%" (or "−8%" when showing what's left).
    static func delta(_ spent: Double, remaining: Bool) -> String {
        "\(remaining ? "−" : "+")\(Format.percent(spent))"
    }
}

private struct StepButton: View {
    let symbol: String
    let enabled: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.secondary : Color.secondary.opacity(0.3))
        .disabled(!enabled)
        .help(help)
    }
}

/// One bar per recorded interval (height = its peak usage), separated so each interval reads as
/// its own block; the open one is highlighted. Click a bar to open that interval.
private struct IntervalStrip: View {
    let intervals: [UsageInterval]
    let selected: Int
    let now: Date
    let help: (Int) -> String
    let pick: (Int) -> Void
    private let shown = 30

    var body: some View {
        // Keep the open interval in view while stepping back through long histories.
        let hi = selected >= intervals.count - shown ? intervals.count : min(intervals.count, selected + shown / 2)
        let lo = max(0, hi - shown)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(lo..<hi, id: \.self) { i in
                let interval = intervals[i]
                let color = i == selected ? Color.accentColor
                    : interval.peak >= 100 ? Color(nsColor: Theme.exhausted).opacity(0.6) : Color.secondary.opacity(0.35)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 1.5).fill(color)
                        .frame(height: max(2, 16 * interval.peak / 100))
                }
                .frame(maxWidth: 14, minHeight: 18, maxHeight: 18)
                .contentShape(Rectangle())
                .onTapGesture { pick(i) }
                .help(help(i))
            }
            if hi - lo < shown { Spacer(minLength: 0) }
        }
        .frame(height: 18)
    }
}

/// Usage over one interval. The x axis spans exactly the interval (its start and reset are drawn as
/// solid bounds, days of a long window as faint separators); the dashed diagonal is the even pace
/// that would use the whole quota by the reset, and usage above it is drawn amber like the meters.
/// The part of a current interval still to come is shaded, with a "now" line.
///
/// With `.blocks`, each short interval is a blue band (hatched where it runs over the interval's
/// bounds) with a bar below the plot for the long usage it spent; hovering one brackets that rise on
/// the line and clicking opens it. With `.longTrace`, the long window's level is a purple line, with
/// a bracket at its end for what this interval spent of it.
struct UsageChart: View {
    let interval: UsageInterval
    let now: Date
    let remaining: Bool
    var overlay: ChartOverlay? = nil
    var openBlock: (TracedBlock) -> Void = { _ in }
    @StateObject private var hover = HoverLocation()

    var body: some View {
        let hoverX = hover.x
        GeometryReader { geo in
            Canvas { ctx, size in draw(&ctx, size: size, hoverX: hoverX) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover.x = p.x
                    case .ended: hover.x = nil
                    }
                }
                .onTapGesture(coordinateSpace: .local) { p in
                    if let block = self.layout(geo.size).block(at: p.x) { openBlock(block) }
                }
        }
    }

    private static let labelWidth: CGFloat = 26
    private static let stripHeight: CGFloat = 14

    /// Where things go in a chart of `size`.
    private struct Layout {
        let plot: CGRect
        let strip: CGRect?
        let start: Date
        let span: TimeInterval
        let blocks: [TracedBlock]

        func x(_ t: Date) -> CGFloat { plot.minX + CGFloat(min(max(t.timeIntervalSince(start) / span, 0), 1)) * plot.width }
        func time(_ x: CGFloat) -> Date { start.addingTimeInterval(Double((x - plot.minX) / plot.width) * span) }
        func block(at x: CGFloat) -> TracedBlock? {
            guard x >= plot.minX, x <= plot.maxX else { return nil }
            let t = time(x)
            return blocks.first { $0.visibleStart <= t && t < $0.visibleEnd }
        }
    }

    private func layout(_ size: CGSize) -> Layout {
        let blocks: [TracedBlock] = if case .blocks(let b, _, _) = overlay { b } else { [] }
        let strip = overlay?.hasStrip == true ? Self.stripHeight + 3 : 0
        let plot = CGRect(x: 0, y: 5, width: max(1, size.width - Self.labelWidth), height: max(1, size.height - 10 - strip))
        return Layout(plot: plot,
                      strip: strip > 0 ? CGRect(x: plot.minX, y: plot.maxY + 3, width: plot.width, height: Self.stripHeight) : nil,
                      start: interval.start, span: max(interval.axisEnd(now: now).timeIntervalSince(interval.start), 1),
                      blocks: blocks)
    }

    private func vline(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> Path {
        Path { $0.move(to: CGPoint(x: x, y: y0)); $0.addLine(to: CGPoint(x: x, y: y1)) }
    }

    /// A vertical bracket at `x` from `y0` to `y1`, ticks pointing left.
    private func bracket(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) -> Path {
        Path {
            $0.move(to: CGPoint(x: x - 3, y: y0)); $0.addLine(to: CGPoint(x: x, y: y0))
            $0.addLine(to: CGPoint(x: x, y: y1)); $0.addLine(to: CGPoint(x: x - 3, y: y1))
        }
    }

    /// A small label on a translucent box.
    private func tag(_ ctx: inout GraphicsContext, _ text: String, color: Color, at p: CGPoint, anchor: UnitPoint, in size: CGSize) {
        let resolved = ctx.resolve(Text(text).font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundColor(color))
        let m = resolved.measure(in: size)
        var box = CGRect(x: p.x - anchor.x * (m.width + 4), y: p.y - anchor.y * (m.height + 1), width: m.width + 4, height: m.height + 1)
        box.origin.x = min(max(box.minX, 0), size.width - box.width)
        box.origin.y = min(max(box.minY, 0), size.height - box.height)
        ctx.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
        ctx.draw(resolved, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, hoverX: CGFloat?) {
        let geo = self.layout(size)
        let plot = geo.plot
        let start = interval.start
        let end = interval.axisEnd(now: now)
        let span = geo.span
        func x(_ t: Date) -> CGFloat { geo.x(t) }
        func y(_ used: Double) -> CGFloat {
            let v = remaining ? 100 - used : used
            return plot.maxY - CGFloat(min(max(v, 0), 100) / 100) * plot.height
        }
        let faint = Color.primary.opacity(0.10)
        let label = Color.secondary
        let hovered = hoverX.flatMap { geo.block(at: $0) }

        // Short windows: a band each, hatched where it runs past this interval's bounds.
        if case .blocks(let blocks, _, _) = overlay {
            let blue = ChartOverlay.blockColor
            for b in blocks {
                let x0 = x(b.visibleStart), x1 = x(b.visibleEnd)
                let band = CGRect(x: x0, y: plot.minY, width: max(x1 - x0, 1), height: plot.height)
                let isHovered = hovered?.index == b.index
                ctx.fill(Path(band), with: .color(blue.opacity(isHovered ? 0.16 : 0.07)))
                if b.clippedStart || b.clippedEnd {
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(band))
                        var hatch = Path()
                        var hx = band.minX - band.height
                        while hx < band.maxX {
                            hatch.move(to: CGPoint(x: hx, y: band.maxY)); hatch.addLine(to: CGPoint(x: hx + band.height, y: band.minY))
                            hx += 4
                        }
                        layer.stroke(hatch, with: .color(blue.opacity(0.18)), lineWidth: 0.5)
                    }
                }
                if !b.clippedStart { ctx.stroke(vline(x0 + 0.25, plot.minY, plot.maxY), with: .color(blue.opacity(0.35)), lineWidth: 0.5) }
                if !b.clippedEnd { ctx.stroke(vline(x1 - 0.25, plot.minY, plot.maxY), with: .color(blue.opacity(0.35)), lineWidth: 0.5) }
            }
            // Below the plot: the long usage each spent, scaled to the largest (at least 5 %).
            if let strip = geo.strip {
                ctx.stroke(Path { $0.move(to: CGPoint(x: strip.minX, y: strip.maxY)); $0.addLine(to: CGPoint(x: strip.maxX, y: strip.maxY)) },
                           with: .color(faint), lineWidth: 0.5)
                let scale = max(5, blocks.compactMap(\.spent).max() ?? 0)
                for b in blocks {
                    guard let spent = b.spent, spent > 0 else { continue }
                    let x0 = x(b.visibleStart), x1 = x(b.visibleEnd)
                    let h = max(1.5, strip.height * CGFloat(spent / scale))
                    let color = b.interval.peak >= 100 ? Color(nsColor: Theme.exhausted) : blue
                    let isHovered = hovered?.index == b.index
                    ctx.fill(Path(roundedRect: CGRect(x: x0 + 0.5, y: strip.maxY - h, width: max(x1 - x0 - 1, 1.5), height: h), cornerRadius: 1),
                             with: .color(color.opacity(isHovered ? 1 : 0.6)))
                    // The amount itself where the bar is wide enough for it.
                    if x1 - x0 > 30 {
                        ctx.draw(Text(Format.percent(spent)).font(.system(size: 8).monospacedDigit()).foregroundColor(label),
                                 at: CGPoint(x: (x0 + x1) / 2, y: strip.maxY - h - 1), anchor: .bottom)
                    }
                }
            }
        }

        // Grid and y labels.
        for v in [0.0, 50, 100] {
            let yy = plot.maxY - CGFloat(v / 100) * plot.height
            ctx.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: yy)); $0.addLine(to: CGPoint(x: plot.maxX, y: yy)) },
                       with: .color(faint), lineWidth: 0.5)
            ctx.draw(Text("\(Int(v))%").font(.system(size: 9).monospacedDigit()).foregroundColor(label),
                     at: CGPoint(x: plot.maxX + 3, y: yy), anchor: .leading)
        }

        // Day separators for windows longer than a day, with the weekday at the top of each day.
        if span > 36 * 3600 {
            let calendar = Calendar.current
            var day = calendar.startOfDay(for: start)
            let weekday = DateFormatter()
            weekday.locale = Locale(identifier: "en_US_POSIX")
            weekday.dateFormat = "EEE"
            while day < end {
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? end
                if day > start {
                    ctx.stroke(vline(x(day), plot.minY, plot.maxY), with: .color(faint), lineWidth: 0.5)
                }
                let mid = x(max(day, start)) + (x(min(next, end)) - x(max(day, start))) / 2
                if x(min(next, end)) - x(max(day, start)) > 22 {
                    ctx.draw(Text(weekday.string(from: day)).font(.system(size: 8)).foregroundColor(label.opacity(0.7)),
                             at: CGPoint(x: mid, y: plot.minY + 1), anchor: .top)
                }
                day = next
            }
        }

        // Still to come in a current interval: shaded, after a "now" line.
        let current = interval.isCurrent(now: now) && now < end
        if current {
            let nx = x(now)
            ctx.fill(Path(CGRect(x: nx, y: plot.minY, width: plot.maxX - nx, height: plot.height)), with: .color(Color.primary.opacity(0.05)))
            ctx.stroke(vline(nx, plot.minY, plot.maxY),
                       with: .color(Color.primary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        }

        // Interval bounds: where the window started and where it resets.
        for xx in [plot.minX + 0.5, plot.maxX - 0.5] {
            ctx.stroke(vline(xx, plot.minY, plot.maxY), with: .color(Color.primary.opacity(0.4)), lineWidth: 1)
        }

        // Even pace: from nothing used at the start to everything used at the reset.
        let pace: Path? = interval.end != nil && interval.windowMinutes != nil ? Path {
            $0.move(to: CGPoint(x: plot.minX, y: y(0)))
            $0.addLine(to: CGPoint(x: plot.maxX, y: y(100)))
        } : nil
        if let pace {
            ctx.stroke(pace, with: .color(Color.primary.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        // The long window's level meanwhile, one run per long interval (it drops at its reset).
        let purple = ChartOverlay.longColor
        if case .longTrace(let trace, _) = overlay {
            for run in trace.segments {
                var path = Path()
                path.addLines(run.map { CGPoint(x: x($0.at), y: y($0.level)) })
                ctx.stroke(path, with: .color(purple.opacity(0.85)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
            // What this interval spent of it, bracketed where its line ends.
            if trace.spent > 0, let first = trace.segments.first?.first, let last = trace.segments.last?.last {
                let bx = min(x(last.at), plot.maxX - 1)
                if trace.segments.count == 1 {
                    ctx.stroke(bracket(bx, y(first.level), y(last.level)), with: .color(purple), lineWidth: 1)
                }
                tag(&ctx, "\(ChartOverlay.delta(trace.spent, remaining: remaining))", color: purple,
                    at: CGPoint(x: bx - 4, y: (y(first.level) + y(last.level)) / 2), anchor: .trailing, in: size)
            }
        }

        // Usage: each observation, held to now (current) or the reset (past) after the last one.
        let samples = interval.samples
        guard let first = samples.first, let last = samples.last else { return }
        var points = samples.map { CGPoint(x: x($0.at), y: y($0.percent)) }
        let tail = current ? now : end
        if tail > last.at { points.append(CGPoint(x: x(tail), y: y(last.percent))) }
        var line = Path()
        line.addLines(points)
        var area = line
        area.addLine(to: CGPoint(x: points.last!.x, y: y(remaining ? 100 : 0)))
        area.addLine(to: CGPoint(x: points[0].x, y: y(remaining ? 100 : 0)))
        area.closeSubpath()

        let exhausted = interval.peak >= 100
        let good = Color(nsColor: exhausted ? Theme.exhausted : Theme.ok)
        let ahead = Color(nsColor: exhausted ? Theme.exhausted : Theme.warning)
        ctx.fill(area, with: .color(good.opacity(0.16)))
        ctx.stroke(line, with: .color(good), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        if pace != nil {
            // Above the pace line (below it when showing what's left) the line turns amber.
            var aheadRegion = Path()
            aheadRegion.move(to: CGPoint(x: plot.minX, y: y(0)))
            aheadRegion.addLine(to: CGPoint(x: plot.maxX, y: y(100)))
            aheadRegion.addLine(to: CGPoint(x: plot.maxX, y: remaining ? plot.maxY + 2 : plot.minY - 2))
            aheadRegion.addLine(to: CGPoint(x: plot.minX, y: remaining ? plot.maxY + 2 : plot.minY - 2))
            aheadRegion.closeSubpath()
            ctx.drawLayer { layer in
                layer.clip(to: aheadRegion)
                layer.stroke(line, with: .color(ahead), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        if samples.count == 1 {
            ctx.fill(Path(ellipseIn: CGRect(x: points[0].x - 2, y: points[0].y - 2, width: 4, height: 4)), with: .color(good))
        }

        // The hovered short window: its rise on this line, bracketed at its end.
        if let b = hovered, let before = b.levelBefore, let after = b.levelAfter, after > before {
            let bx = min(x(min(b.visibleEnd, now)), plot.maxX - 1)
            ctx.stroke(bracket(bx, y(before), y(after)), with: .color(ChartOverlay.blockColor), lineWidth: 1.5)
            tag(&ctx, ChartOverlay.delta(after - before, remaining: remaining), color: ChartOverlay.blockColor,
                at: CGPoint(x: bx + 3, y: (y(before) + y(after)) / 2), anchor: .leading, in: size)
        }

        // Hover: the value at the mouse, as last observed at or before that moment.
        guard let hx = hoverX, hx >= plot.minX, hx <= plot.maxX else { return }
        let t = geo.time(hx)
        ctx.stroke(vline(hx, plot.minY, plot.maxY), with: .color(Color.primary.opacity(0.5)), lineWidth: 0.5)
        var text = Format.stamp(t, now: now)
        if t >= first.at, t <= max(tail, last.at), let sample = samples.last(where: { $0.at <= t }) {
            let v = remaining ? 100 - sample.percent : sample.percent
            text += " · \(Format.percent(v))\(remaining ? " left" : "")"
            ctx.fill(Path(ellipseIn: CGRect(x: hx - 2.5, y: y(sample.percent) - 2.5, width: 5, height: 5)), with: .color(good))
        }
        switch overlay {
        case .longTrace(let trace, let longLabel):
            if let level = trace.level(at: t), let spent = trace.spent(at: t) {
                text += "\n\(longLabel) \(Format.percent(remaining ? 100 - level : level))\(remaining ? " left" : "")"
                    + " · \(ChartOverlay.delta(spent, remaining: remaining)) since start"
                ctx.fill(Path(ellipseIn: CGRect(x: hx - 2, y: y(level) - 2, width: 4, height: 4)), with: .color(purple))
            }
        case .blocks(_, let shortLabel, let longLabel):
            if let b = hovered {
                let s = b.interval
                text += "\n\(shortLabel) \(Format.stamp(s.start, now: now))–\(Format.clock(s.axisEnd(now: now))) · peak \(Format.percent(s.peak))"
                if let spent = b.spent { text += " · \(longLabel) \(ChartOverlay.delta(spent, remaining: remaining))" }
                if b.clippedStart { text += "\nbegan in the previous \(longLabel) window" }
                if b.clippedEnd { text += "\nruns on into the next \(longLabel) window" }
            }
        case nil:
            break
        }
        let resolved = ctx.resolve(Text(text).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(.primary))
        let textSize = resolved.measure(in: size)
        let box = CGRect(x: min(max(hx - textSize.width / 2 - 4, 0), size.width - textSize.width - 8),
                         y: 0, width: textSize.width + 8, height: textSize.height + 2)
        ctx.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
        ctx.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(faint), lineWidth: 0.5)
        ctx.draw(resolved, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }
}
