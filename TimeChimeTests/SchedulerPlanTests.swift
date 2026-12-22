import XCTest
@testable import TimeChime

/// 条目语义与调度决策单测（对应 Android `ChimeItemTest` / 总开关决策 / 静默调度判定）。
final class SchedulerPlanTests: XCTestCase {

    func testWeekdayMask() {
        XCTAssertTrue(ChimeItem.isEnabledDay(ChimeItem.allDaysMask, 1))
        XCTAssertTrue(ChimeItem.isEnabledDay(ChimeItem.weekdayMask, 5))
        XCTAssertFalse(ChimeItem.isEnabledDay(ChimeItem.weekdayMask, 6))
        XCTAssertTrue(ChimeItem.isEnabledDay(ChimeItem.weekendMask, 6))
        XCTAssertTrue(ChimeItem.isEnabledDay(ChimeItem.weekendMask, 7))
    }

    func testDaysDisplayText() {
        XCTAssertEqual(ChimeItem(hour: 8, minute: 0).daysDisplayText(), "每天")
        XCTAssertEqual(ChimeItem(hour: 8, minute: 0, daysOfWeek: ChimeItem.weekdayMask).daysDisplayText(),
                       "仅工作日")
        XCTAssertEqual(ChimeItem(hour: 8, minute: 0, daysOfWeek: ChimeItem.weekendMask).daysDisplayText(),
                       "仅周末")
        // 周一 + 周三：bit0 + bit2 = 0b101。
        XCTAssertEqual(ChimeItem(hour: 8, minute: 0, daysOfWeek: 0b0000101).daysDisplayText(),
                       "周一、周三")
    }

    func testDuplicateDetection() {
        let items = [ChimeItem(id: 1, hour: 8, minute: 0), ChimeItem(id: 2, hour: 9, minute: 30)]
        XCTAssertTrue(ChimeStore.containsTime(items, hour: 8, minute: 0))
        XCTAssertFalse(ChimeStore.containsTime(items, hour: 8, minute: 1))
        // 编辑自身不算重复。
        XCTAssertFalse(ChimeStore.containsTime(items, hour: 8, minute: 0, ignoring: 1))
    }

    /// iOS 调度时静默判定：报时时刻落在静默区间内 → 不排通知。
    func testQuietSkipDecision() {
        let quietStart = 21 * 60, quietEnd = 6 * 60
        // 23:00 在静默内 → 不排。
        XCTAssertTrue(ChimeTimeMath.isInQuietPeriod(23 * 60, quietStartMinute: quietStart, quietEndMinute: quietEnd))
        // 08:00 不在 → 排。
        XCTAssertFalse(ChimeTimeMath.isInQuietPeriod(8 * 60, quietStartMinute: quietStart, quietEndMinute: quietEnd))
        // 06:00 边界：区间是 [start, end)，end 本身不在静默内。
        XCTAssertFalse(ChimeTimeMath.isInQuietPeriod(6 * 60, quietStartMinute: quietStart, quietEndMinute: quietEnd))
    }

    /// 提前响铃的秒域换算与跨午夜（对应 NotificationScheduler 的 wrapped 逻辑）。
    func testPreludeCrossMidnight() {
        // 00:00 整点，提前 60 秒 → 前一天 23:59。
        let prelude = 0 * 60 - 60
        XCTAssertTrue(prelude < 0, "提前后落到前一天")
        let normalizedSec = ((prelude % 86400) + 86400) % 86400
        XCTAssertEqual(normalizedSec / 60, 23 * 60 + 59)
        // 不跨午夜：08:00 提前 30 秒 → 分钟对齐到 07:59。
        let sameDay = 8 * 3600 - 30
        XCTAssertGreaterThanOrEqual(sameDay, 0)
        XCTAssertEqual(((sameDay % 86400) + 86400) % 86400 / 60, 7 * 60 + 59)
    }

    /// 测试报时文案使用触发时刻（不是点击时刻）。
    func testTestChimeUsesTriggerTime() {
        // 锚点 10:00:00 CST；点击 10:57:03 → 触发 11:00:00 → 文案说「上午11点整」。
        let t0: Int64 = 1_797_904_800_000 // 2026-12-22 10:00:00 CST
        let now: Int64 = t0 + 57 * 60_000 + 3_000
        let trigger = ChimeTimeMath.nextTestTriggerMillis(nowMillis: now)
        let minutes = (trigger - t0) / 60_000 // 距 10:00 的整分数
        let hour = (10 + Int(minutes / 60)) % 24
        let minute = Int(minutes % 60)
        XCTAssertEqual(ChimeTexts.defaultText(hour: hour, minute: minute, zoneName: ""), "现在是上午11点整。")
    }
}
