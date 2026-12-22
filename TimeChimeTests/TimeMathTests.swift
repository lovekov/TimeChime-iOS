import XCTest
@testable import TimeChime

/// 时间计算单测（对应 Android `ChimeTimeMathTest` 核心用例）。
final class TimeMathTests: XCTestCase {

    /// 固定时区（东八区，无夏令时）便于断言。
    private let zone = TimeZone(identifier: "Asia/Shanghai")!

    /// 锚点：2026-12-22（周二）10:00:00 CST = 1_797_904_800_000 毫秒。
    private let t0: Int64 = 1_797_904_800_000

    func testNextTriggerSameDayFuture() {
        let next = ChimeTimeMath.nextTriggerMillis(hour: 15, minute: 0, nowMillis: t0, zone: zone)
        // 15:00 CST = 1_797_922_800_000
        XCTAssertEqual(next, 1_797_922_800_000)
    }

    func testNextTriggerTodayPastGoesTomorrow() {
        let now: Int64 = 1_797_922_800_000 // 15:00 整
        let next = ChimeTimeMath.nextTriggerMillis(hour: 15, minute: 0, nowMillis: now, zone: zone)
        XCTAssertEqual(next, now + 86_400_000)
    }

    func testNextTriggerRespectsWeekdayMask() {
        // 2026-12-22 是周二。仅周末掩码 → 下一次应是 12-26（周六）08:00。
        let next = ChimeTimeMath.nextTriggerMillis(hour: 8, minute: 0, nowMillis: t0,
                                                   zone: zone, daysMask: ChimeItem.weekendMask)
        let expected = t0 + (4 * 86_400_000) + (-2 * 3_600_000) // 12-26 08:00
        XCTAssertEqual(next, expected)
    }

    func testQuietPeriodNormalAndCrossMidnight() {
        // 当日区间 [1260, 360) 无意义（start>end）；这里测跨午夜 21:00–06:00。
        XCTAssertTrue(ChimeTimeMath.isInQuietPeriod(23 * 60, quietStartMinute: 1260, quietEndMinute: 360))
        XCTAssertTrue(ChimeTimeMath.isInQuietPeriod(5 * 60, quietStartMinute: 1260, quietEndMinute: 360))
        XCTAssertFalse(ChimeTimeMath.isInQuietPeriod(12 * 60, quietStartMinute: 1260, quietEndMinute: 360))
        // 相等视为未启用。
        XCTAssertFalse(ChimeTimeMath.isInQuietPeriod(300, quietStartMinute: 300, quietEndMinute: 300))
    }

    func testMissedDetection() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertTrue(ChimeTimeMath.isMissed(savedNextFire: now - 121_000, now: now))
        XCTAssertFalse(ChimeTimeMath.isMissed(savedNextFire: now - 60_000, now: now))
        XCTAssertFalse(ChimeTimeMath.isMissed(savedNextFire: 0, now: now))
    }

    func testTestTriggerAlignedToMinute() {
        let now: Int64 = t0 + 3_000 // 10:00:03
        let trigger = ChimeTimeMath.nextTestTriggerMillis(nowMillis: now)
        // 至少 +2 分钟（10:02:03）再向上对齐整分 → 10:03:00。
        XCTAssertEqual(trigger % 60_000, 0)
        XCTAssertEqual(trigger - now, 177_000)
        // 恰为整分时严格晚于现在。
        let atMinute = ChimeTimeMath.nextTestTriggerMillis(nowMillis: t0)
        XCTAssertEqual(atMinute, t0 + 120_000)
    }

    func testBulkTimes() {
        let times = ChimeTimeMath.generateBulkTimes(startMinute: 7 * 60, endMinute: 8 * 60, intervalMinutes: 30)
        // 元组数组不满足 Equatable，逐字段断言。
        XCTAssertEqual(times.count, 3)
        XCTAssertEqual(times.map(\.0), [7, 7, 8])
        XCTAssertEqual(times.map(\.1), [0, 30, 0])
        XCTAssertTrue(ChimeTimeMath.generateBulkTimes(startMinute: 700, endMinute: 600, intervalMinutes: 10).isEmpty)
    }

    func testNearestChimeCrossesMidnight() {
        // 23:59 的报时在次日 00:01 审计：最近候选是昨天 23:59。
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-12-23 00:01 CST
        let now: Int64 = 1_797_955_260_000
        let nearest = ChimeTimeMath.resolveNearestChimeMillis(hour: 23, minute: 59, nowMillis: now, zone: zone)
        XCTAssertLessThan(nearest, now)
    }
}
