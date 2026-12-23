import XCTest
@testable import TimeChime

/// iOS 27「闹钟与计时器」独立音量适配边界与引导文案测试（最新复审手册 §5/§6）。
final class VolumeGuidanceTests: XCTestCase {

    func testGuidanceShownOnlyOnIOS27AndLater() {
        XCTAssertFalse(VolumeGuidance.shouldShowGuidance(osMajorVersion: 18))
        XCTAssertFalse(VolumeGuidance.shouldShowGuidance(osMajorVersion: 26))
        XCTAssertTrue(VolumeGuidance.shouldShowGuidance(osMajorVersion: 27))
        XCTAssertTrue(VolumeGuidance.shouldShowGuidance(osMajorVersion: 28))
    }

    func testNoProgrammaticSystemAlarmVolumeControlClaimed() {
        XCTAssertFalse(VolumeGuidance.canProgrammaticallySetSystemAlarmVolume,
                       "Apple 未提供第三方 App 修改系统“闹钟与计时器”音量的公开 API")
        XCTAssertFalse(VolumeGuidance.allowsInAppSystemVolumeSlider,
                       "不得提供看起来能调系统音量、实际无效的 App 内滑块")
        let all = [VolumeGuidance.notificationsPathNote, VolumeGuidance.alarmKitPathNote,
                   VolumeGuidance.shortcutsNote, VolumeGuidance.settingsEntryNote,
                   VolumeGuidance.diagnosticSummary].joined(separator: "\n")
        XCTAssertFalse(all.contains("已支持独立音量"))
        XCTAssertFalse(all.contains("可直接设置系统音量"))
        XCTAssertFalse(all.contains("setAlarmVolume"))
    }

    func testNotificationsGuidancePointsToSystemSettingsAndMarksUnverified() {
        let note = VolumeGuidance.notificationsPathNote
        XCTAssertTrue(note.contains("设置 → 声音与触感 → 闹钟与计时器"))
        XCTAssertTrue(note.contains("普通通知"))
        XCTAssertTrue(note.contains("不作承诺"), "普通通知是否跟随独立音量在真机验证前不得宣称")
    }

    func testAlarmKitGuidanceMarksUnimplemented() {
        let note = VolumeGuidance.alarmKitPathNote
        XCTAssertTrue(note.contains("尚未实现"))
        XCTAssertTrue(note.contains("普通通知"))
        XCTAssertTrue(note.contains("验证"))
    }

    func testShortcutsGuidanceIsInformationalOnly() {
        let note = VolumeGuidance.shortcutsNote
        XCTAssertTrue(note.contains("快捷指令"))
        XCTAssertTrue(note.contains("Set Volume"))
        XCTAssertTrue(note.contains("不会"), "不得声称 App 内自动执行或自动创建快捷指令自动化")
    }

    func testSettingsEntryDoesNotClaimDirectVolumeSubpage() {
        let note = VolumeGuidance.settingsEntryNote
        XCTAssertTrue(note.contains("仅打开本 App 的系统设置"))
        XCTAssertTrue(note.contains("未提供直达"))
        XCTAssertFalse(note.contains("可直接打开"))
    }
}
