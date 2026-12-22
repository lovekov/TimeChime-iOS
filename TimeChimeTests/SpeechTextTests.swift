import XCTest
@testable import TimeChime

/// 文案与显示格式单测（对应 Android `ChimeTextsTest` 核心用例）。
final class SpeechTextTests: XCTestCase {

    func testDefaultText24h() {
        XCTAssertEqual(ChimeTexts.defaultText(hour: 8, minute: 0, zoneName: "北京时间"),
                       "现在是北京时间，上午8点整。")
        XCTAssertEqual(ChimeTexts.defaultText(hour: 20, minute: 0, zoneName: ""),
                       "现在是晚上8点整。")
        XCTAssertEqual(ChimeTexts.defaultText(hour: 7, minute: 5, zoneName: ""),
                       "现在是上午7点5分。")
    }

    func testPeriodBoundaries() {
        XCTAssertEqual(ChimeTexts.periodLabel(0), "凌晨")
        XCTAssertEqual(ChimeTexts.periodLabel(5), "凌晨")
        XCTAssertEqual(ChimeTexts.periodLabel(6), "上午")
        XCTAssertEqual(ChimeTexts.periodLabel(12), "中午")
        XCTAssertEqual(ChimeTexts.periodLabel(13), "下午")
        XCTAssertEqual(ChimeTexts.periodLabel(17), "下午")
        XCTAssertEqual(ChimeTexts.periodLabel(18), "晚上")
        XCTAssertEqual(ChimeTexts.periodLabel(23), "晚上")
    }

    func testHour12Number() {
        XCTAssertEqual(ChimeTexts.hour12Number(0), 12)
        XCTAssertEqual(ChimeTexts.hour12Number(12), 12)
        XCTAssertEqual(ChimeTexts.hour12Number(13), 1)
        XCTAssertEqual(ChimeTexts.hour12Number(23), 11)
    }

    func testFormatDisplayTime12h() {
        XCTAssertEqual(ChimeTexts.formatDisplayTime(hour: 0, minute: 5, is12Hour: true), "凌晨12:05")
        XCTAssertEqual(ChimeTexts.formatDisplayTime(hour: 7, minute: 5, is12Hour: true), "上午7:05")
        XCTAssertEqual(ChimeTexts.formatDisplayTime(hour: 12, minute: 5, is12Hour: true), "中午12:05")
        XCTAssertEqual(ChimeTexts.formatDisplayTime(hour: 19, minute: 30, is12Hour: true), "晚上7:30")
        XCTAssertEqual(ChimeTexts.formatDisplayTime(hour: 19, minute: 30, is12Hour: false), "19:30")
    }

    func testSplitAnnounceDefaultTemplate() {
        let split = ChimeTexts.splitAnnounce("爸，现在是北京时间上午8点整")
        XCTAssertEqual(split?.head, "爸，现在是北京时间")
        XCTAssertEqual(split?.tail, "上午8点整")
    }

    func testSplitAnnounceEndTimeFallback() {
        let split = ChimeTexts.splitAnnounce("北京时间12点整")
        XCTAssertEqual(split?.head, "北京时间")
        XCTAssertEqual(split?.tail, "12点整")
    }

    func testSplitAnnouncePunctuationFallback() {
        let split = ChimeTexts.splitAnnounce("请注意，现在是12点整。")
        XCTAssertEqual(split?.head, "请注意，")
        XCTAssertEqual(split?.tail, "现在是12点整。")
    }

    func testSplitAnnounceNoSplit() {
        XCTAssertNil(ChimeTexts.splitAnnounce("开会了"))
        XCTAssertNil(ChimeTexts.splitAnnounce(""))
        // 时间在开头：Android v4.9.6 的标点兜底同样拆出「时间，+ 后续」，口径保持一致。
        let split = ChimeTexts.splitAnnounce("上午8点整，该吃药了")
        XCTAssertEqual(split?.head, "上午8点整，")
        XCTAssertEqual(split?.tail, "该吃药了")
    }

    func testBulkPreview() {
        let times: [(Int, Int)] = [(7, 0), (8, 0), (9, 0), (10, 0), (11, 0), (12, 0)]
        XCTAssertEqual(ChimeTexts.bulkPreview(times),
                       "07:00、08:00、09:00、…、11:00、12:00")
    }

    func testCountdownText() {
        XCTAssertEqual(ChimeTexts.countdownText(nowMillis: 0, targetMillis: 59_000), "还有 59 秒")
        XCTAssertEqual(ChimeTexts.countdownText(nowMillis: 0, targetMillis: 125_000), "还有 2 分钟")
        XCTAssertEqual(ChimeTexts.countdownText(nowMillis: 0, targetMillis: 3_600_000), "还有 1 小时")
        XCTAssertEqual(ChimeTexts.countdownText(nowMillis: 0, targetMillis: 3_660_000), "还有 1 小时 1 分")
    }

    func testZoneDisplayName() {
        XCTAssertEqual(ChimeTexts.zoneDisplayName("Asia/Shanghai"), "北京时间")
        XCTAssertEqual(ChimeTexts.zoneDisplayName("Mars/Phobos"), "当地时间")
    }
}
