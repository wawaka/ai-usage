import Foundation

/// Links a short window ("5h") with a long one ("7d") of the same account, so each chart can show
/// the other: how much of the long quota every short interval used, and the long window's level
/// while a short interval ran.
public enum WindowPair {
    /// A long window must be at least this many times the short one to pair them.
    static let minRatio = 4

    /// The window the short-interval bands of `label`'s chart come from: the longest window that is
    /// still at most a quarter of `label`'s length ("5h" for "7d" and "7d Opus").
    public static func shorter(than label: String, in windows: [String: WindowHistory]) -> String? {
        guard let minutes = windows[label]?.windowMinutes else { return nil }
        return windows.filter { $0.key != label && ($0.value.windowMinutes ?? 0) > 0 && ($0.value.windowMinutes ?? 0) * minRatio <= minutes }
            .max { a, b in (a.value.windowMinutes!, b.key.count, b.key) < (b.value.windowMinutes!, a.key.count, a.key) }?.key
    }

    /// The window whose level `label`'s chart shows: the shortest window at least four times as long,
    /// preferring the plainest label ("7d" over "7d Opus").
    public static func longer(than label: String, in windows: [String: WindowHistory]) -> String? {
        guard let minutes = windows[label]?.windowMinutes, minutes > 0 else { return nil }
        return windows.filter { $0.key != label && ($0.value.windowMinutes ?? 0) >= minutes * minRatio }
            .min { a, b in (a.value.windowMinutes!, a.key.count, a.key) < (b.value.windowMinutes!, b.key.count, b.key) }?.key
    }
}

/// One moment of a long window seen from a span of time: its level then, and how much of it was
/// used since the span began (adding up across the long window's resets).
public struct TracePoint: Equatable, Sendable {
    public var at: Date
    public var level: Double
    public var spent: Double
}

/// A long window over a span of time: one run of points per long interval it overlaps (the level
/// drops back at each reset, so the runs aren't joined), and the total used over the span.
public struct WindowTrace: Equatable, Sendable {
    public var segments: [[TracePoint]]
    public var spent: Double

    /// Spent so far at `t`: the last point at or before it.
    public func spent(at t: Date) -> Double? { segments.joined().last { $0.at <= t }?.spent }
    /// The long window's level at `t`, inside one of its intervals.
    public func level(at t: Date) -> Double? {
        for run in segments.reversed() where (run.first?.at ?? .distantFuture) <= t && t <= (run.last?.at ?? .distantPast) {
            return run.last { $0.at <= t }?.level
        }
        return nil
    }
}

extension WindowHistory {
    /// The long window from `from` to `to`. Its level at a moment is the last sample at or before it;
    /// at the very start of an interval it is 0 (the window starts on first use); before the first
    /// recorded sample (history began mid-interval) it is taken as that sample, so nothing is
    /// attributed to time nobody watched. Nil when no interval overlaps the span.
    public func trace(from: Date, to: Date, intervals: [UsageInterval]? = nil) -> WindowTrace? {
        guard to > from else { return nil }
        var segments: [[TracePoint]] = []
        var spent = 0.0
        for interval in intervals ?? self.intervals() {
            let intervalEnd = interval.end ?? .distantFuture
            guard interval.start < to, intervalEnd > from, !interval.samples.isEmpty else { continue }
            let s = max(from, interval.start), e = min(to, intervalEnd)
            guard s < e else { continue }
            let base = interval.level(at: s)
            var run = [TracePoint(at: s, level: base, spent: spent)]
            for sample in interval.samples where sample.at > s && sample.at <= e {
                run.append(TracePoint(at: sample.at, level: sample.percent, spent: spent + max(0, sample.percent - base)))
            }
            let top = interval.level(at: e)
            spent += max(0, top - base)
            if let last = run.last, last.at < e { run.append(TracePoint(at: e, level: top, spent: spent)) }
            segments.append(run)
        }
        return segments.isEmpty ? nil : WindowTrace(segments: segments, spent: spent)
    }
}

extension UsageInterval {
    /// Usage at `t` (see `WindowHistory.trace`).
    func level(at t: Date) -> Double {
        if let sample = samples.last(where: { $0.at <= t }) { return sample.percent }
        if t <= start, end != nil, windowMinutes != nil { return 0 }
        return samples.first?.percent ?? 0
    }
}

/// One short interval as drawn on a long interval's chart.
public struct TracedBlock: Equatable, Sendable {
    /// Index of the short interval in the short window's `intervals()`.
    public var index: Int
    public var interval: UsageInterval
    /// The part of the short interval inside the long one's axis.
    public var visibleStart: Date
    public var visibleEnd: Date
    /// The short interval began before the long one (in the previous long interval).
    public var clippedStart: Bool
    /// The short interval runs past the long one's reset (on into the next).
    public var clippedEnd: Bool
    /// Long-window usage spent during the visible part, and the long level before and after it.
    public var spent: Double?
    public var levelBefore: Double?
    public var levelAfter: Double?
}

extension UsageInterval {
    /// The `short` intervals that overlap this (long) interval, with the long usage each one spent.
    /// A short interval's spend runs until the next one starts (nothing is used in between, so a late
    /// poll after its reset still counts for it), up to `now` and this interval's reset.
    public func blocks(of short: [UsageInterval], now: Date) -> [TracedBlock] {
        let axisEnd = axisEnd(now: now)
        let own = [self]
        var result: [TracedBlock] = []
        for (i, s) in short.enumerated() {
            let sEnd = s.axisEnd(now: now)
            guard s.start < axisEnd, sEnd > start else { continue }
            let vs = max(s.start, start), ve = min(sEnd, axisEnd)
            guard ve > vs else { continue }
            let next = i + 1 < short.count ? short[i + 1].start : .distantFuture
            let bound = min(next, now, end ?? .distantFuture)
            let trace = bound > vs ? WindowHistory(windowMinutes: windowMinutes, samples: samples).trace(from: vs, to: bound, intervals: own) : nil
            result.append(TracedBlock(index: i, interval: s, visibleStart: vs, visibleEnd: ve,
                                      clippedStart: s.start < start, clippedEnd: sEnd > axisEnd,
                                      spent: trace?.spent,
                                      levelBefore: trace?.segments.first?.first?.level,
                                      levelAfter: trace?.segments.last?.last?.level))
        }
        return result
    }

    /// The long interval (index into `long`) that a chart of this short interval links to: the one
    /// holding its latest usage.
    public func linkedIndex(in long: [UsageInterval], now: Date) -> Int? {
        let t = samples.last?.at ?? start
        return long.lastIndex { $0.start <= t && t < ($0.end ?? .distantFuture) }
            ?? long.lastIndex { $0.start < axisEnd(now: now) && ($0.end ?? .distantFuture) > start }
    }
}
