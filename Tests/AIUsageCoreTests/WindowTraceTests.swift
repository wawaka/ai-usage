import XCTest
@testable import AIUsageCore

final class WindowTraceTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let h: TimeInterval = 3600

    func at(_ hours: Double) -> Date { t0.addingTimeInterval(hours * h) }

    /// 7d window starting at t0 (reset at +168h), 5h blocks at 0–5h and 10–15h.
    func history() -> [String: WindowHistory] {
        let week = at(168)
        let long = WindowHistory(windowMinutes: 10080, samples: [
            UsageSample(at: at(1), percent: 3, resetsAt: week),
            UsageSample(at: at(4), percent: 8, resetsAt: week),
            UsageSample(at: at(11), percent: 10, resetsAt: week),
            UsageSample(at: at(14), percent: 15, resetsAt: week),
        ])
        let short = WindowHistory(windowMinutes: 300, samples: [
            UsageSample(at: at(1), percent: 30, resetsAt: at(5)),
            UsageSample(at: at(4), percent: 80, resetsAt: at(5)),
            UsageSample(at: at(11), percent: 20, resetsAt: at(15)),
            UsageSample(at: at(14), percent: 60, resetsAt: at(15)),
        ])
        return ["7d": long, "7d Opus": WindowHistory(windowMinutes: 10080), "5h": short]
    }

    func testPairsShortAndLongWindows() {
        let w = history()
        XCTAssertEqual(WindowPair.shorter(than: "7d", in: w), "5h")
        XCTAssertEqual(WindowPair.shorter(than: "7d Opus", in: w), "5h")
        XCTAssertEqual(WindowPair.longer(than: "5h", in: w), "7d")
        XCTAssertNil(WindowPair.shorter(than: "5h", in: w))
        XCTAssertNil(WindowPair.longer(than: "7d", in: w))
    }

    func testBlocksCarryTheLongUsageTheySpent() {
        let w = history()
        let long = w["7d"]!.intervals()[0]
        let blocks = long.blocks(of: w["5h"]!.intervals(), now: at(20))
        XCTAssertEqual(blocks.map(\.index), [0, 1])
        // From the window's start (0) to 8 %, then from 8 % to 15 %.
        XCTAssertEqual(blocks.map(\.spent), [8, 7])
        XCTAssertEqual(blocks.map(\.levelBefore), [0, 8])
        XCTAssertEqual(blocks.map(\.levelAfter), [8, 15])
        XCTAssertFalse(blocks[0].clippedStart || blocks[0].clippedEnd)
    }

    func testTraceOfAShortIntervalAndTheLinkBack() {
        let w = history()
        let short = w["5h"]!.intervals()[1]
        let trace = w["7d"]!.trace(from: short.start, to: at(20))!
        XCTAssertEqual(trace.spent, 7)
        XCTAssertEqual(trace.level(at: at(12)), 10)
        XCTAssertEqual(trace.spent(at: at(12)), 2)
        XCTAssertEqual(short.linkedIndex(in: w["7d"]!.intervals(), now: at(20)), 0)
    }

    func testABlockAcrossTheLongResetIsClippedAndSumsBothSides() {
        let r = at(3)
        let long = WindowHistory(windowMinutes: 10080, samples: [
            UsageSample(at: at(1), percent: 90, resetsAt: r),
            UsageSample(at: at(2.5), percent: 95, resetsAt: r),
            UsageSample(at: at(4), percent: 4, resetsAt: r.addingTimeInterval(168 * h)),
        ])
        let short = WindowHistory(windowMinutes: 300, samples: [
            UsageSample(at: at(1), percent: 10, resetsAt: at(5)),
            UsageSample(at: at(4), percent: 50, resetsAt: at(5)),
        ]).intervals()
        let longIntervals = long.intervals()
        XCTAssertEqual(longIntervals.count, 2)
        let before = longIntervals[0].blocks(of: short, now: at(6))
        XCTAssertEqual(before.count, 1)
        XCTAssertTrue(before[0].clippedEnd)
        XCTAssertFalse(before[0].clippedStart)
        XCTAssertEqual(before[0].spent, 5)
        let after = longIntervals[1].blocks(of: short, now: at(6))
        XCTAssertTrue(after[0].clippedStart)
        XCTAssertEqual(after[0].spent, 4)
        let trace = long.trace(from: short[0].start, to: at(6))!
        XCTAssertEqual(trace.segments.count, 2)
        XCTAssertEqual(trace.spent, 9)
    }
}
