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

    // MARK: - source(4) 收尾手册 §3：区分两类系统音量 / 不越权承诺

    func testNotificationsGuidanceDistinguishesTwoSystemVolumeCategories() {
        let note = VolumeGuidance.notificationsPathNote
        XCTAssertTrue(note.contains("闹钟与计时器（Alarms and Timers）"),
                      "需明确标注「闹钟与计时器（Alarms and Timers）」类别")
        XCTAssertTrue(note.contains("提醒与系统声音（Alerts and System Sounds）"),
                      "需明确标注「提醒与系统声音（Alerts and System Sounds）」类别")
        XCTAssertEqual(VolumeGuidance.alarmCategoryName, "闹钟与计时器（Alarms and Timers）")
        XCTAssertEqual(VolumeGuidance.alertsCategoryName, "提醒与系统声音（Alerts and System Sounds）")
        // 两类必须同时出现且被分别说明用途，不能混为一谈
        let alarmRange = note.range(of: "闹钟与计时器（Alarms and Timers）")
        let alertsRange = note.range(of: "提醒与系统声音（Alerts and System Sounds）")
        XCTAssertNotNil(alarmRange)
        XCTAssertNotNil(alertsRange)
        // 普通通知不得被描述为一定使用「闹钟与计时器」独立音量
        XCTAssertTrue(note.contains("不能断定"))
        XCTAssertFalse(note.contains("一定使用“闹钟与计时器”"))
        XCTAssertFalse(note.contains("一定使用\"闹钟与计时器\""))
    }

    func testOrdinaryNotificationGuidanceSuggestsCheckingAlertSoundAndListening() {
        let note = VolumeGuidance.notificationsPathNote
        XCTAssertTrue(note.contains("提醒/通知声音设置"),
                      "应建议用户检查 iPhone 提醒/通知声音设置")
        XCTAssertTrue(note.contains("实际试听"), "应建议用户实际试听效果")
        XCTAssertTrue(note.contains("设置 → 声音与触感 → 提醒与系统声音"),
                      "应指出提醒与系统声音的入口")
    }

    func testGuidanceDoesNotPromiseBypassingSystemLimits() {
        let all = [VolumeGuidance.notificationsPathNote, VolumeGuidance.alarmKitPathNote,
                   VolumeGuidance.shortcutsNote, VolumeGuidance.settingsEntryNote,
                   VolumeGuidance.diagnosticSummary].joined(separator: "\n")
        XCTAssertTrue(VolumeGuidance.notificationsPathNote.contains("不保证"))
        XCTAssertTrue(VolumeGuidance.notificationsPathNote.contains("静音"))
        XCTAssertTrue(VolumeGuidance.notificationsPathNote.contains("专注模式"))
        XCTAssertTrue(VolumeGuidance.notificationsPathNote.contains("系统音量限制"))
        XCTAssertFalse(all.contains("一定能突破"))
        XCTAssertFalse(all.contains("保证突破"))
    }

    func testAudioSessionOutputVolumeDocumentedAsReadOnly() {
        let summary = VolumeGuidance.diagnosticSummary
        XCTAssertTrue(summary.contains("AVAudioSession.outputVolume"),
                      "诊断摘要需明确记录 outputVolume 的能力边界")
        XCTAssertTrue(summary.contains("只读"), "outputVolume 只能描述为只读系统音量信息")
        XCTAssertFalse(summary.contains("可写系统音量"))
        XCTAssertFalse(summary.contains("写入系统音量成功"))
    }

    func testShortcutsNotDescribedAsInAppPublicAPI() {
        let note = VolumeGuidance.shortcutsNote
        XCTAssertTrue(note.contains("不是本 App 内可直接调用的公开 API"),
                      "快捷指令音量操作未经验证不得描述为 App 内公开 API")
        XCTAssertTrue(note.contains("未经真机验证不作承诺"))
        XCTAssertTrue(note.contains("闹钟与计时器"), "快捷指令说明需按类别区分")
    }

    func testNoPrivateAPIClaimOrAlarmKitAvailabilityClaim() {
        let all = [VolumeGuidance.notificationsPathNote, VolumeGuidance.alarmKitPathNote,
                   VolumeGuidance.shortcutsNote, VolumeGuidance.settingsEntryNote,
                   VolumeGuidance.diagnosticSummary].joined(separator: "\n")
        XCTAssertFalse(all.contains("私有 API 可调"))
        XCTAssertFalse(all.contains("已接入 AlarmKit"))
        XCTAssertFalse(all.contains("AlarmKit 已可用"))
        XCTAssertFalse(all.contains("AlarmKit 已支持"))
        XCTAssertTrue(VolumeGuidance.alarmKitPathNote.contains("尚未实现"))
    }
}
