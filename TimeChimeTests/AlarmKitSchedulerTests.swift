import XCTest
@testable import TimeChime

/// AlarmKit 技术验证骨架与双通道解析单测（手册 §10）。
final class AlarmKitSchedulerTests: XCTestCase {

    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "test_alarmkit_scheduler")
        testDefaults.removePersistentDomain(forName: "test_alarmkit_scheduler")
    }

    // MARK: - 可用性守卫（§10.3.9：不支持时不崩溃、不伪造可用）

    /// 可用性结果必须与编译期 SDK 探测一致；SDK 缺失时一切预约明确失败。
    func testAvailabilityMatchesSDKProbe() {
        let a = AlarmKitScheduler.availability()
        if AlarmKitScheduler.isSDKAvailable {
            XCTAssertTrue(a == .verificationPending
                          || a == .osTooOld(minRequired: 26)
                          || a == .ready,
                          "SDK 存在时只可能是验证未完成/系统过旧/已就绪三种状态之一，实际 \(a)")
        } else {
            XCTAssertEqual(a, .sdkUnavailable, "容器/旧 SDK 上必须报 sdkUnavailable")
        }
    }

    /// 手册 §10.3.4：清单未完成前任何 schedule 都不得返回成功。
    func testScheduleFailsHonestlyWhileUnverified() async {
        let plan = AlarmKitScheduler.Plan(itemId: 1, hour: 7, minute: 30, daysMask: 127,
                                          soundFileName: "chime-1-abcdef12.wav", leadSeconds: 0)
        let result = await AlarmKitScheduler.schedule(plan)
        guard case .failure(let error) = result else {
            XCTFail("验证清单未完成前绝不允许返回成功（§10.3.4 不得显示成功）")
            return
        }
        switch AlarmKitScheduler.availability() {
        case .sdkUnavailable:
            XCTAssertEqual(error, .sdkUnavailable, "SDK 缺失时失败原因应为 sdkUnavailable")
        case .osTooOld(let min):
            XCTAssertEqual(error, .osTooOld(minRequired: min))
        case .verificationPending, .ready:
            XCTAssertEqual(error, .verificationPending, "SDK/系统满足时失败原因应为 verificationPending")
        }
    }

    /// 取消接口在骨架阶段必须安全无操作（不抛错、不崩溃）。
    func testCancelPathsAreSafeNoOps() async {
        await AlarmKitScheduler.cancel(systemAlarmId: "alarm-1")
        await AlarmKitScheduler.cancelAll(systemAlarmIds: ["a", "b"])
        await AlarmKitScheduler.cancelAll(systemAlarmIds: [])
    }

    /// AlarmKit 授权独立于通知授权（§10.3.7）；骨架阶段如实返回未授权。
    func testAuthorizationIsSeparateAndHonest() async {
        let granted = await AlarmKitScheduler.requestAuthorization()
        XCTAssertFalse(granted, "真机验证（§10.2.2）完成前不得宣称已获得 AlarmKit 授权")
    }

    // MARK: - 双通道解析（§10.1/§10.3.9）

    func testNormalNotificationModeAlwaysResolvesToNotifications() {
        let availabilities: [AlarmKitScheduler.Availability] = [
            .sdkUnavailable, .osTooOld(minRequired: 26), .verificationPending, .ready
        ]
        for a in availabilities {
            let r = AlarmKitScheduler.resolveChannel(mode: .normalNotification, availability: a)
            XCTAssertEqual(r, .notifications, "普通通知模式下无论可用性如何都走通知方案")
        }
    }

    func testAlarmLevelModeFallsBackWithReasonWhenUnavailable() {
        let cases: [(AlarmKitScheduler.Availability, String)] = [
            (.sdkUnavailable, "AlarmKit"),
            (.osTooOld(minRequired: 26), "26"),
            (.verificationPending, "验证"),
        ]
        for (a, fragment) in cases {
            guard case .notificationsFallback(let reason) =
                    AlarmKitScheduler.resolveChannel(mode: .alarmLevel, availability: a) else {
                XCTFail("闹钟级在 \(a) 下必须回退通知方案")
                continue
            }
            XCTAssertTrue(reason.contains(fragment), "回退原因应说明实际原因：\(reason)")
        }
    }

    func testAlarmKitRequiresChecklistFullyValidatedEvenWhenReady() {
        // availability = .ready 但清单未全过 → 仍回退（防跳步启用）。
        let r1 = AlarmKitScheduler.resolveChannel(mode: .alarmLevel, availability: .ready, checklistValidated: false)
        XCTAssertEqual(r1, .notificationsFallback(reason: "AlarmKit 真机验证清单未全部完成"))
        // 全部通过后才允许真正启用 AlarmKit。
        let r2 = AlarmKitScheduler.resolveChannel(mode: .alarmLevel, availability: .ready, checklistValidated: true)
        XCTAssertEqual(r2, .alarmKit)
        // 普通通知模式不受清单影响。
        let r3 = AlarmKitScheduler.resolveChannel(mode: .normalNotification, availability: .ready, checklistValidated: true)
        XCTAssertEqual(r3, .notifications)
    }

    // MARK: - §10.2 十二项清单

    func testChecklistHasTwelvePendingItems() {
        XCTAssertEqual(AlarmKitVerificationChecklist.items.count, 12, "手册 §10.2 固定十二项")
        XCTAssertEqual(Set(AlarmKitVerificationChecklist.items.map(\.id)), Set(1...12), "编号 1…12 连续无重复")
        for item in AlarmKitVerificationChecklist.items {
            XCTAssertEqual(item.state, .pendingValidation, "第 \(item.id) 项未真机验证，不得标已完成")
            XCTAssertFalse(item.title.isEmpty)
        }
        XCTAssertFalse(AlarmKitVerificationChecklist.allValidated, "清单未跑完真机验证前 allValidated 必须为 false")
    }

    // MARK: - 通道模式持久化

    func testChannelModeDefaultsToNormalNotification() {
        XCTAssertEqual(ChimeSettings.channelMode(testDefaults), .normalNotification,
                       "默认必须是普通通知（§10.4 不得未经用户选择启用 AlarmKit）")
    }

    func testChannelModePersistsAndClampsInvalidRawValue() {
        ChimeSettings.setChannelMode(.alarmLevel, testDefaults)
        XCTAssertEqual(ChimeSettings.channelMode(testDefaults), .alarmLevel)
        ChimeSettings.setChannelMode(.normalNotification, testDefaults)
        XCTAssertEqual(ChimeSettings.channelMode(testDefaults), .normalNotification)
        // 非法原始值回退默认，绝不崩溃。
        testDefaults.set(99, forKey: "alarm_channel_mode")
        XCTAssertEqual(ChimeSettings.channelMode(testDefaults), .normalNotification)
    }
}
