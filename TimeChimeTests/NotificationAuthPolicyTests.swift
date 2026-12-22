import XCTest
@testable import TimeChime

/// 通知授权四态 / 声音与时间敏感设置 / 不虚报能力单测（手册 §8）。
final class NotificationAuthPolicyTests: XCTestCase {

    private func snapshot(level: NotificationAuthLevel,
                          sound: Bool = true,
                          alerts: Bool = true,
                          timeSensitive: Bool = true,
                          critical: Bool = false) -> NotificationSettingsSnapshot {
        NotificationSettingsSnapshot(level: level, soundEnabled: sound, alertsEnabled: alerts,
                                     timeSensitiveEnabled: timeSensitive, criticalEnabled: critical)
    }

    func testAuthorizedWithSoundIsFullSound() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .authorized))
        XCTAssertEqual(a.capability, .fullSound)
        XCTAssertTrue(a.canSchedule)
        XCTAssertTrue(a.claimsFullSoundAuthorization)
        XCTAssertFalse(a.requiresSettingsEntry)
        XCTAssertFalse(a.shouldRequestPermission)
        XCTAssertTrue(a.warnings.isEmpty)
    }

    func testAuthorizedButSoundDisabledWarnsAndDoesNotClaimFullSound() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .authorized, sound: false))
        XCTAssertEqual(a.capability, .soundDisabled)
        XCTAssertTrue(a.canSchedule, "仍可安排通知（静默送达）但必须提示声音被关闭")
        XCTAssertFalse(a.claimsFullSoundAuthorization, "声音关闭不得显示为完整声音报时授权成功")
        XCTAssertTrue(a.requiresSettingsEntry)
        XCTAssertTrue(a.message.contains("声音"))
        XCTAssertTrue(a.message.contains("静默") || a.message.contains("不播放"), "文案必须说明报时可能无声")
    }

    func testProvisionalIsQuietOnlyAndNotFullSoundAuthorization() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .provisional))
        XCTAssertEqual(a.capability, .provisionalQuiet)
        XCTAssertTrue(a.canSchedule)
        XCTAssertFalse(a.claimsFullSoundAuthorization, "provisional 不得显示为完整声音报时授权成功")
        XCTAssertTrue(a.requiresSettingsEntry)
        XCTAssertTrue(a.message.contains("安静"))
        XCTAssertFalse(a.message.contains("完整声音报时授权成功"))
        XCTAssertTrue(a.warnings.contains { $0.contains("临时授权") })
    }

    func testDeniedProvidesSettingsEntryAndBlocksScheduling() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .denied, sound: false))
        XCTAssertEqual(a.capability, .blocked)
        XCTAssertFalse(a.canSchedule)
        XCTAssertFalse(a.claimsFullSoundAuthorization)
        XCTAssertTrue(a.requiresSettingsEntry, "denied 必须提供前往系统设置入口")
        XCTAssertFalse(a.shouldRequestPermission, "已拒绝时系统不会再弹窗，应引导设置")
        XCTAssertTrue(a.message.contains("设置"))
    }

    func testNotDeterminedRequestsOnlyWhenUserEnables() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .notDetermined, sound: false))
        XCTAssertEqual(a.capability, .notDetermined)
        XCTAssertFalse(a.canSchedule)
        XCTAssertTrue(a.shouldRequestPermission, "notDetermined 时请求入口由用户明确启用动作触发")
        XCTAssertFalse(a.requiresSettingsEntry)
        XCTAssertFalse(a.claimsFullSoundAuthorization)
    }

    func testTimeSensitiveOffProducesWarningButNoBreakthroughClaim() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .authorized, timeSensitive: false))
        XCTAssertEqual(a.capability, .fullSound)
        XCTAssertTrue(a.claimsFullSoundAuthorization)
        XCTAssertTrue(a.warnings.contains { $0.contains("时间敏感") })
        XCTAssertTrue(a.warnings.contains { $0.contains("不代表一定能突破") },
                      "不得宣称时间敏感或通知级别一定能突破专注/静音模式")
    }

    func testCriticalAlertFlagDoesNotGrantAssumedCapability() {
        let withCritical = NotificationAuthPolicy.assess(snapshot(level: .authorized, critical: true))
        let withoutCritical = NotificationAuthPolicy.assess(snapshot(level: .authorized, critical: false))
        XCTAssertEqual(withCritical, withoutCritical, "不假设 Critical Alerts 资格，也不据此改变能力/文案")
        for text in [withCritical.title, withCritical.message] + withCritical.warnings {
            XCTAssertFalse(text.contains("突破静音") && !text.contains("不代表"))
        }
    }

    func testEphemeralHandledAsQuietTemporary() {
        let a = NotificationAuthPolicy.assess(snapshot(level: .ephemeral))
        XCTAssertEqual(a.capability, .provisionalQuiet)
        XCTAssertTrue(a.canSchedule)
        XCTAssertFalse(a.claimsFullSoundAuthorization)
        XCTAssertTrue(a.message.contains("临时"))
    }

    func testUnknownIsNotSchedulable() {
        let a = NotificationAuthPolicy.assess(.unknown)
        XCTAssertEqual(a.capability, .unknown)
        XCTAssertFalse(a.canSchedule)
        XCTAssertFalse(a.claimsFullSoundAuthorization)
        XCTAssertFalse(a.shouldRequestPermission)
    }
}
