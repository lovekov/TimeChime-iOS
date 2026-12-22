import XCTest
@testable import TimeChime

/// 通知目标计划 / 对账模型 / 时区语义 / 容量压力纯逻辑单测（手册 §2、§3、§4）。
final class NotificationPlanTests: XCTestCase {

    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let newYork = TimeZone(identifier: "America/New_York")!

    private func makeItem(id: Int64 = 1, hour: Int = 8, minute: Int = 0,
                          label: String = "", days: Int = ChimeItem.allDaysMask) -> ChimeItem {
        ChimeItem(id: id, hour: hour, minute: minute, label: label, daysOfWeek: days)
    }

    private func fingerprints(_ requests: [PlannedChimeRequest]) -> [String: RequestFingerprint] {
        var out: [String: RequestFingerprint] = [:]
        for r in requests { out[r.identifier] = r.fingerprint }
        return out
    }

    // MARK: - 请求生成

    func testEveryDayUsesSingleDailyTrigger() {
        let item = makeItem(id: 7, hour: 8, minute: 30)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-7.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(reqs.count, 1, "每天启用应压缩为 1 个每日重复请求（而非 7 个按星期请求）")
        let r = reqs[0]
        XCTAssertEqual(r.identifier, "chime-main-7-daily")
        XCTAssertEqual(r.kind, .main)
        XCTAssertEqual(r.hour, 8)
        XCTAssertEqual(r.minute, 30)
        XCTAssertEqual(r.weekday, 0, "每日重复不带 weekday")
        XCTAssertEqual(r.soundFileName, "chime-7.wav")
        XCTAssertEqual(r.body, "到点了，08:30")
        XCTAssertEqual(r.title, "准点报时")
        XCTAssertNil(r.timeZoneId, "跟随系统时区时不固定 timeZoneId")

        let comps = ChimeNotificationPlanner.dateComponents(for: r)
        XCTAssertNil(comps.weekday)
        XCTAssertEqual(comps.hour, 8)
        XCTAssertEqual(comps.minute, 30)
        XCTAssertEqual(comps.second, 0)
        XCTAssertNil(comps.timeZone)
        XCTAssertNil(comps.calendar, "跟随系统模式必须留空，由系统按触发时的设备时区解析")
    }

    func testWeekdayMaskGeneratesPerDayWeeklyRequests() {
        let item = makeItem(id: 3, hour: 7, minute: 5, days: ChimeItem.weekdayMask)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-3.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(reqs.count, 5)
        XCTAssertEqual(reqs.map(\.identifier), [
            "chime-main-3-w1", "chime-main-3-w2", "chime-main-3-w3", "chime-main-3-w4", "chime-main-3-w5"
        ])
        // Android 口径 1(周一)…5(周五) → iOS weekday 2…6；周日为 1。
        XCTAssertEqual(reqs.map(\.weekday), [2, 3, 4, 5, 6])
        XCTAssertEqual(reqs.map(\.androidDay), [1, 2, 3, 4, 5])
    }

    func testWeekendMaskMapsSundayToWeekdayOne() {
        let item = makeItem(id: 4, hour: 9, minute: 0, days: ChimeItem.weekendMask)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-4.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(reqs.count, 2)
        XCTAssertEqual(reqs[0].identifier, "chime-main-4-w6") // 周六 → iOS weekday 7
        XCTAssertEqual(reqs[0].weekday, 7)
        XCTAssertEqual(reqs[1].identifier, "chime-main-4-w7") // 周日 → iOS weekday 1
        XCTAssertEqual(reqs[1].weekday, 1)
    }

    func testPreludeWallTimeSecondsDomain() {
        // 08:00 提前 60s → 07:59；提前 120s → 07:58。
        XCTAssertEqual(ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 60).hour, 7)
        XCTAssertEqual(ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 60).minute, 59)
        XCTAssertFalse(ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 60).crossedMidnight)

        let p120 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 120)
        XCTAssertEqual(p120.hour, 7)
        XCTAssertEqual(p120.minute, 58)

        // 08:00 提前 30s → 触发器分钟粒度向下取整到 07:59（iOS 日历触发器无法在 07:59:30 触发）。
        let p30 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 30)
        XCTAssertEqual(p30.hour, 7)
        XCTAssertEqual(p30.minute, 59)

        // 00:00 提前 60s → 前一天 23:59。
        let wrap = ChimeNotificationPlanner.preludeWallTime(hour: 0, minute: 0, leadSeconds: 60)
        XCTAssertEqual(wrap.hour, 23)
        XCTAssertEqual(wrap.minute, 59)
        XCTAssertTrue(wrap.crossedMidnight)
    }

    func testPreludeWeekdayShiftsBackAcrossMidnight() {
        // 周一 00:00 提前 60s → 周日 23:59：主报时 weekday=2（周一），提前提醒 weekday=1（周日）。
        let item = makeItem(id: 5, hour: 0, minute: 0, days: 0b0000001) // 仅周一
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-5.wav",
                                                     preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                     quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(reqs.count, 2)
        let main = reqs.first { $0.kind == .main }!
        let pre = reqs.first { $0.kind == .prelude }!
        XCTAssertEqual(main.hour, 0)
        XCTAssertEqual(main.weekday, 2)
        XCTAssertEqual(pre.hour, 23)
        XCTAssertEqual(pre.minute, 59)
        XCTAssertEqual(pre.weekday, 1, "跨午夜提前提醒星期回退一天")
        XCTAssertEqual(pre.identifier, "chime-pre-5-w1", "标识仍归属目标日，便于按条目整体清理")
        XCTAssertEqual(pre.soundFileName, "pre.wav")
        XCTAssertEqual(pre.body, "00:00 快到了")
    }

    func testEveryDayPreludeCrossMidnightStaysDaily() {
        let item = makeItem(id: 6, hour: 0, minute: 0)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-6.wav",
                                                     preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                     quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(reqs.map(\.identifier), ["chime-main-6-daily", "chime-pre-6-daily"])
        let pre = reqs[1]
        XCTAssertEqual(pre.hour, 23)
        XCTAssertEqual(pre.minute, 59)
        XCTAssertEqual(pre.weekday, 0, "每日提前提醒无需 weekday，跨午夜由每日重复自然覆盖")
    }

    func testPreludeDisabledWhenLeadZeroOrFileMissing() {
        let item = makeItem(id: 1)
        let noLead = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                       preludeSoundFileName: "pre.wav", leadSeconds: 0,
                                                       quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(noLead.count, 1)
        let noFile = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                       preludeSoundFileName: nil, leadSeconds: 60,
                                                       quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(noFile.count, 1)
    }

    func testQuietPeriodSuppressesItemRequests() {
        let quiet = QuietConfig(enabled: true, startMinute: 21 * 60, endMinute: 6 * 60)
        let night = makeItem(id: 1, hour: 23, minute: 0)
        XCTAssertTrue(ChimeNotificationPlanner.requests(for: night, soundFileName: "c.wav",
                                                        preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                        quiet: quiet, fixedZone: nil).isEmpty)
        let boundary = makeItem(id: 2, hour: 6, minute: 0) // 结束边界 06:00 不在静默内
        XCTAssertFalse(ChimeNotificationPlanner.requests(for: boundary, soundFileName: "c.wav",
                                                         preludeSoundFileName: nil, leadSeconds: 0,
                                                         quiet: quiet, fixedZone: nil).isEmpty)
        let day = makeItem(id: 3, hour: 12, minute: 0)
        XCTAssertEqual(ChimeNotificationPlanner.requests(for: day, soundFileName: "c.wav",
                                                         preludeSoundFileName: nil, leadSeconds: 0,
                                                         quiet: quiet, fixedZone: nil).count, 1)
        // 静默关闭时夜间计划正常生成。
        XCTAssertEqual(ChimeNotificationPlanner.requests(for: night, soundFileName: "c.wav",
                                                         preludeSoundFileName: nil, leadSeconds: 0,
                                                         quiet: .disabled, fixedZone: nil).count, 1)
    }

    // MARK: - 对账场景（手册 §2.4）

    func testReconcileAllDaysToWeekdaysRemovesWeekend() {
        let everyDay = makeItem(id: 1, hour: 8, minute: 0)
        let oldReqs = ChimeNotificationPlanner.requests(for: everyDay, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let existing = fingerprints(oldReqs)

        let weekdays = makeItem(id: 1, hour: 8, minute: 0, days: ChimeItem.weekdayMask)
        let newReqs = ChimeNotificationPlanner.requests(for: weekdays, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(newReqs.count, 5)
        let plan = ChimeNotificationPlanner.reconcile(desired: newReqs, existing: existing)
        XCTAssertEqual(plan.stale, ["chime-main-1-daily"], "旧的每日请求必须被标记删除")
        XCTAssertEqual(plan.toAdd.count, 5)
        XCTAssertTrue(plan.unchanged.isEmpty)
        XCTAssertTrue(plan.toRemove.contains("chime-main-1-daily"))
    }

    func testReconcileWeekdaysToWeekendOnly() {
        let weekdays = makeItem(id: 1, hour: 8, minute: 0, days: ChimeItem.weekdayMask)
        let oldReqs = ChimeNotificationPlanner.requests(for: weekdays, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let weekend = makeItem(id: 1, hour: 8, minute: 0, days: ChimeItem.weekendMask)
        let newReqs = ChimeNotificationPlanner.requests(for: weekend, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: newReqs, existing: fingerprints(oldReqs))
        XCTAssertEqual(Set(plan.stale), Set(oldReqs.map(\.identifier)), "旧工作日 5 个请求全部消失")
        XCTAssertEqual(Set(plan.toAdd.map(\.identifier)), ["chime-main-1-w6", "chime-main-1-w7"])
    }

    func testReconcilePreludeOffRemovesOnlyPrelude() {
        let item = makeItem(id: 2)
        let withPrelude = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-2.wav",
                                                            preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                            quiet: .disabled, fixedZone: nil)
        let withoutPrelude = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-2.wav",
                                                               preludeSoundFileName: nil, leadSeconds: 0,
                                                               quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: withoutPrelude, existing: fingerprints(withPrelude))
        XCTAssertEqual(plan.stale, ["chime-pre-2-daily"])
        XCTAssertEqual(plan.unchanged, ["chime-main-2-daily"], "主报时未变化不应重建")
        XCTAssertTrue(plan.toAdd.isEmpty)
    }

    func testReconcileQuietOnRemovesAllOldRequests() {
        let item = makeItem(id: 1, hour: 23, minute: 0)
        let oldReqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                        quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(oldReqs.count, 2)
        let quiet = QuietConfig(enabled: true, startMinute: 21 * 60, endMinute: 6 * 60)
        let newReqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                        quiet: quiet, fixedZone: nil)
        XCTAssertTrue(newReqs.isEmpty)
        let plan = ChimeNotificationPlanner.reconcile(desired: newReqs, existing: fingerprints(oldReqs))
        XCTAssertEqual(Set(plan.stale), Set(oldReqs.map(\.identifier)), "开启静默后旧通知必须作为 stale 清除")
        XCTAssertTrue(plan.toAdd.isEmpty)
        // 关闭静默后（existing 已为空）重新完整安排。
        let restored = ChimeNotificationPlanner.reconcile(desired: oldReqs, existing: [:])
        XCTAssertEqual(restored.toAdd.count, 2)
        XCTAssertTrue(restored.stale.isEmpty)
    }

    func testReconcileTimeChangeMarksSameIdentifierChanged() {
        let oldItem = makeItem(id: 1, hour: 8, minute: 0)
        let newItem = makeItem(id: 1, hour: 9, minute: 30)
        let oldReqs = ChimeNotificationPlanner.requests(for: oldItem, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let newReqs = ChimeNotificationPlanner.requests(for: newItem, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: newReqs, existing: fingerprints(oldReqs))
        XCTAssertEqual(plan.changed, ["chime-main-1-daily"])
        XCTAssertTrue(plan.stale.isEmpty)
        XCTAssertEqual(plan.toRemove, ["chime-main-1-daily"], "同 ID 变更必须先从系统移除再重建")
        XCTAssertEqual(plan.toAdd.count, 1)
        XCTAssertEqual(plan.toAdd[0].hour, 9)
        XCTAssertEqual(plan.toAdd[0].minute, 30)
        XCTAssertEqual(plan.toAdd[0].body, "到点了，09:30")
    }

    func testReconcileSoundOrTextChangeMarksChanged() {
        let item = makeItem(id: 1, label: "")
        let base = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-1.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: nil)
        let soundChanged = ChimeNotificationPlanner.requests(for: item, soundFileName: "chime-1-v2.wav",
                                                             preludeSoundFileName: nil, leadSeconds: 0,
                                                             quiet: .disabled, fixedZone: nil)
        let plan1 = ChimeNotificationPlanner.reconcile(desired: soundChanged, existing: fingerprints(base))
        XCTAssertEqual(plan1.changed, ["chime-main-1-daily"], "声音文件变化必须重建请求")

        let textChanged = makeItem(id: 1, label: "吃药时间到了")
        let newReqs = ChimeNotificationPlanner.requests(for: textChanged, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let plan2 = ChimeNotificationPlanner.reconcile(desired: newReqs, existing: fingerprints(base))
        XCTAssertEqual(plan2.changed, ["chime-main-1-daily"], "播报内容变化必须更新通知 body")
        XCTAssertEqual(plan2.toAdd[0].body, "吃药时间到了")
    }

    func testReconcileDeleteItemRemovesAllItsNotificationsOnly() {
        let a = makeItem(id: 1, hour: 8, minute: 0)
        let b = makeItem(id: 2, hour: 9, minute: 0)
        let oldReqs = ChimeNotificationPlanner.requests(for: a, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                        quiet: .disabled, fixedZone: nil)
                  + ChimeNotificationPlanner.requests(for: b, soundFileName: "chime-2.wav",
                                                      preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                      quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(oldReqs.count, 4)
        let desiredB = ChimeNotificationPlanner.requests(for: b, soundFileName: "chime-2.wav",
                                                         preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                         quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: desiredB, existing: fingerprints(oldReqs))
        XCTAssertEqual(Set(plan.stale), ["chime-main-1-daily", "chime-pre-1-daily"])
        XCTAssertEqual(Set(plan.unchanged), ["chime-main-2-daily", "chime-pre-2-daily"])
        XCTAssertTrue(plan.toAdd.isEmpty, "删除 A 不得影响 B")
    }

    func testReconcileUpdateADoesNotTouchB() {
        let aOld = makeItem(id: 1, hour: 8, minute: 0, label: "旧文本")
        let aNew = makeItem(id: 1, hour: 8, minute: 0, label: "新文本")
        let b = makeItem(id: 2, hour: 9, minute: 0)
        let existing = fingerprints(
            ChimeNotificationPlanner.requests(for: aOld, soundFileName: "chime-1.wav",
                                              preludeSoundFileName: nil, leadSeconds: 0,
                                              quiet: .disabled, fixedZone: nil)
            + ChimeNotificationPlanner.requests(for: b, soundFileName: "chime-2.wav",
                                                preludeSoundFileName: nil, leadSeconds: 0,
                                                quiet: .disabled, fixedZone: nil)
        )
        let desired = ChimeNotificationPlanner.requests(for: aNew, soundFileName: "chime-1.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
                    + ChimeNotificationPlanner.requests(for: b, soundFileName: "chime-2.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: desired, existing: existing)
        XCTAssertEqual(plan.toRemove, ["chime-main-1-daily"], "只重建 A 的请求")
        XCTAssertEqual(plan.toAdd.map(\.identifier), ["chime-main-1-daily"])
        XCTAssertEqual(plan.unchanged, ["chime-main-2-daily"], "B 保持不变")
        XCTAssertFalse(plan.toRemove.contains("chime-main-2-daily"))
    }

    func testReconcileLegacyRequestWithoutFingerprintIsRebuilt() {
        let desired = ChimeNotificationPlanner.requests(for: makeItem(id: 1), soundFileName: "c.wav",
                                                        preludeSoundFileName: nil, leadSeconds: 0,
                                                        quiet: .disabled, fixedZone: nil)
        let plan = ChimeNotificationPlanner.reconcile(desired: desired,
                                                      existing: ["chime-main-1-daily": .legacy])
        XCTAssertEqual(plan.changed, ["chime-main-1-daily"])
        XCTAssertEqual(plan.toAdd.count, 1)
    }

    func testIdentifierParsingAndNamespace() {
        XCTAssertEqual(ChimeNotificationPlanner.itemId(from: "chime-main-42-w3"), 42)
        XCTAssertEqual(ChimeNotificationPlanner.itemId(from: "chime-pre-42-daily"), 42)
        XCTAssertNil(ChimeNotificationPlanner.itemId(from: "chime-test"))
        XCTAssertNil(ChimeNotificationPlanner.itemId(from: "other-app-id"))
        XCTAssertTrue(ChimeNotificationPlanner.isAppChimeIdentifier("chime-main-1-daily"))
        XCTAssertTrue(ChimeNotificationPlanner.isAppChimeIdentifier("chime-pre-9-w7"))
        XCTAssertFalse(ChimeNotificationPlanner.isAppChimeIdentifier("chime-test"))
        XCTAssertFalse(ChimeNotificationPlanner.isAppChimeIdentifier("system-notification"))
    }

    // MARK: - 时区语义（手册 §3.3）

    func testFixedTimezoneSetsGregorianCalendarAndTimeZone() {
        let item = makeItem(id: 1, hour: 8, minute: 15, days: ChimeItem.weekdayMask)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: "p.wav", leadSeconds: 60,
                                                     quiet: .disabled, fixedZone: shanghai)
        XCTAssertEqual(reqs.count, 10)
        for r in reqs {
            XCTAssertEqual(r.timeZoneId, "Asia/Shanghai", "主报时与提前提醒必须使用一致的固定时区")
            let comps = ChimeNotificationPlanner.dateComponents(for: r)
            XCTAssertEqual(comps.calendar?.identifier, .gregorian, "必须显式使用 Gregorian Calendar")
            XCTAssertEqual(comps.calendar?.timeZone.identifier, "Asia/Shanghai")
            XCTAssertEqual(comps.timeZone?.identifier, "Asia/Shanghai", "触发器必须显式携带所选 TimeZone")
        }
        let main = reqs.first { $0.kind == .main && $0.androidDay == 1 }!
        let pre = reqs.first { $0.kind == .prelude && $0.androidDay == 1 }!
        XCTAssertEqual(main.hour, 8)
        XCTAssertEqual(main.minute, 15)
        XCTAssertEqual(pre.hour, 8, "提前 60 秒：08:15 → 08:14")
        XCTAssertEqual(pre.minute, 14)
        XCTAssertEqual(main.weekday, pre.weekday, "同一启用日主/提前 weekday 一致")
    }

    func testFollowSystemTimezoneLeavesTriggerUnpinned() {
        let item = makeItem(id: 1, hour: 8, minute: 15)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: nil)
        let r = reqs[0]
        XCTAssertNil(r.timeZoneId)
        let comps = ChimeNotificationPlanner.dateComponents(for: r)
        XCTAssertNil(comps.timeZone, "跟随系统模式不得固定创建时的旧时区")
        XCTAssertNil(comps.calendar)
        XCTAssertEqual(comps.hour, 8)
        XCTAssertEqual(comps.minute, 15)
    }

    /// 锚点：2026-12-21 12:00:00 UTC（周一），12-22 周二。
    /// - 东京 08:00 = 12-21 23:00 UTC = 1_797_894_000_000
    /// - 上海 08:00 = 12-22 00:00 UTC = 1_797_897_600_000
    private let anchor: Int64 = 1_797_854_400_000

    private func tuesdayRequest(fixedZone: TimeZone?) -> PlannedChimeRequest {
        // 仅周二的计划：androidDay 2 → iOS weekday 3。
        let item = makeItem(id: 1, hour: 8, minute: 0, days: 0b0000010)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: fixedZone)
        return reqs.first { $0.kind == .main }!
    }

    func testFixedZoneIgnoresDeviceZoneChange() {
        let fixedReq = tuesdayRequest(fixedZone: shanghai)
        // 设备在东京：固定上海时区 → 仍按上海 08:00 触发 = 12-22 00:00 UTC。
        let inTokyo = ChimeNotificationPlanner.nextTriggerMillis(for: fixedReq, afterMillis: anchor, deviceZone: tokyo)
        XCTAssertEqual(inTokyo, 1_797_897_600_000)
        // 设备切到上海：固定时区结果不变。
        let inShanghai = ChimeNotificationPlanner.nextTriggerMillis(for: fixedReq, afterMillis: anchor, deviceZone: shanghai)
        XCTAssertEqual(inShanghai, 1_797_897_600_000)
        XCTAssertEqual(inTokyo, inShanghai, "固定时区模式下设备换时区不改变目标时区的墙上时间")
    }

    func testFollowSystemZoneFollowsDeviceZoneChange() {
        let followReq = tuesdayRequest(fixedZone: nil)
        // 设备在东京：按东京 08:00 触发 = 12-21 23:00 UTC。
        let inTokyo = ChimeNotificationPlanner.nextTriggerMillis(for: followReq, afterMillis: anchor, deviceZone: tokyo)
        XCTAssertEqual(inTokyo, 1_797_894_000_000)
        // 设备切到上海：按上海 08:00 触发 = 12-22 00:00 UTC，比东京晚 1 小时。
        let inShanghai = ChimeNotificationPlanner.nextTriggerMillis(for: followReq, afterMillis: anchor, deviceZone: shanghai)
        XCTAssertEqual(inShanghai, 1_797_897_600_000)
        XCTAssertEqual(inShanghai - inTokyo, 3_600_000, "从东京切到上海：跟随系统模式应晚 1 小时（东九→东八）")
    }

    func testFixedZoneCrossMidnightWeekdayBoundary() {
        // 仅周一的 00:00，提前 60s → 提前提醒为周日 23:59：固定上海时区下周一 00:00 CST。
        let item = makeItem(id: 1, hour: 0, minute: 0, days: 0b0000001)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: "p.wav", leadSeconds: 60,
                                                     quiet: .disabled, fixedZone: shanghai)
        let main = reqs.first { $0.kind == .main }!
        let pre = reqs.first { $0.kind == .prelude }!
        // 锚点 2026-12-21 12:00 UTC 是周一（上海时间周一 20:00），下一次周一 00:00 为 12-28 00:00 CST = 12-27 16:00 UTC。
        let mainNext = ChimeNotificationPlanner.nextTriggerMillis(for: main, afterMillis: anchor, deviceZone: tokyo)
        let preNext = ChimeNotificationPlanner.nextTriggerMillis(for: pre, afterMillis: anchor, deviceZone: tokyo)
        // 主 = 2026-12-27 16:00 UTC（周一 00:00 上海）；提前 = 12-27 15:59 UTC（周日 23:59 上海）。
        XCTAssertEqual(mainNext, 1_797_897_600_000 + 5 * 86_400_000 + 16 * 3_600_000)
        XCTAssertEqual(preNext, mainNext - 60_000)
        // 提前提醒的本地星期应为周日（iOS weekday 1）。
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let preDate = Date(timeIntervalSince1970: Double(preNext) / 1000)
        XCTAssertEqual(cal.component(.weekday, from: preDate), 1)
        XCTAssertEqual(cal.component(.hour, from: preDate), 23)
        XCTAssertEqual(cal.component(.minute, from: preDate), 59)
    }

    func testPreludeMainDeltaMatchesLeadMinutes() {
        for lead in [60, 120] {
            let item = makeItem(id: 1, hour: 8, minute: 0)
            let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                         preludeSoundFileName: "p.wav", leadSeconds: lead,
                                                         quiet: .disabled, fixedZone: shanghai)
            let main = reqs.first { $0.kind == .main }!
            let pre = reqs.first { $0.kind == .prelude }!
            let m = ChimeNotificationPlanner.nextTriggerMillis(for: main, afterMillis: anchor, deviceZone: tokyo)
            let p = ChimeNotificationPlanner.nextTriggerMillis(for: pre, afterMillis: anchor, deviceZone: tokyo)
            XCTAssertEqual(m - p, Int64(lead) * 1000, "提前提醒与主报时相差 \(lead) 秒")
        }
    }

    func testDSTSpringForwardFixedZone() {
        // 美国 2026-03-08 02:00 进入夏令时，02:30 不存在：下一次触发必须落在合法的 03:00–04:00 本地时间。
        let item = makeItem(id: 1, hour: 2, minute: 30)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: nil, leadSeconds: 0,
                                                     quiet: .disabled, fixedZone: newYork)
        let main = reqs[0]
        let after: Int64 = 1_772_884_800_000 // 2026-03-07 12:00 UTC
        let next = ChimeNotificationPlanner.nextTriggerMillis(for: main, afterMillis: after, deviceZone: tokyo)
        // 03:00 EST→EDT 切换后：2026-03-08 07:00 UTC ~ 08:00 UTC。
        XCTAssertGreaterThanOrEqual(next, 1_772_953_200_000)
        XCTAssertLessThanOrEqual(next, 1_772_956_800_000)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = newYork
        let d = Date(timeIntervalSince1970: Double(next) / 1000)
        XCTAssertEqual(cal.component(.day, from: d), 8)
        XCTAssertGreaterThanOrEqual(cal.component(.hour, from: d), 3)
        // 次日（正常日）恢复到 02:30。
        let nextDay = ChimeNotificationPlanner.nextTriggerMillis(for: main, afterMillis: next, deviceZone: tokyo)
        let d2 = Date(timeIntervalSince1970: Double(nextDay) / 1000)
        XCTAssertEqual(cal.component(.hour, from: d2), 2)
        XCTAssertEqual(cal.component(.minute, from: d2), 30)
    }

    func testChimeTimeMathDSTFallbackNonExistentLocalTime() {
        // ChimeTimeMath 的本地时刻构造在夏令时空档时不得返回过去/非法时间。
        let after: Int64 = 1_772_884_800_000 // 2026-03-07 12:00 UTC（EST 07:00）
        let next = ChimeTimeMath.nextTriggerMillis(hour: 2, minute: 30, nowMillis: after, zone: newYork)
        XCTAssertGreaterThanOrEqual(next, 1_772_953_200_000)
        XCTAssertLessThanOrEqual(next, 1_772_956_800_000)
    }

    // MARK: - 容量压力矩阵（手册 §4.3，纯逻辑计数）

    private func items(intervalMinutes: Int, days: Int = ChimeItem.allDaysMask) -> [ChimeItem] {
        let times = ChimeTimeMath.generateBulkTimes(startMinute: 0, endMinute: 23 * 60 + 59,
                                                    intervalMinutes: intervalMinutes)
        return times.enumerated().map { entry in
            ChimeItem(id: Int64(entry.offset + 1), hour: entry.element.0,
                      minute: entry.element.1, daysOfWeek: days)
        }
    }

    func testCapacityMatrixCountsEveryDayDailyCompression() {
        // 每小时 24 点 / 每半小时 48 点 / 每 15 分钟 96 点：每日重复压缩后 = 计划数 × 1（主）。
        let hourly = items(intervalMinutes: 60)
        XCTAssertEqual(hourly.count, 24)
        let halfHour = items(intervalMinutes: 30)
        XCTAssertEqual(halfHour.count, 48)
        let quarter = items(intervalMinutes: 15)
        XCTAssertEqual(quarter.count, 96)

        for (list, expected) in [(hourly, 24), (halfHour, 48), (quarter, 96)] {
            let sounds = Dictionary(uniqueKeysWithValues: list.map { ($0.id, "chime-\($0.id).wav") })
            let mainOnly = ChimeNotificationPlanner.desiredRequests(items: list, soundFileNames: sounds,
                                                                    preludeSoundFileName: nil, leadSeconds: 0,
                                                                    quiet: .disabled, fixedZone: nil)
            XCTAssertEqual(mainOnly.count, expected, "每天启用时主请求数 = 时间点数（每日重复压缩）")
            let withPrelude = ChimeNotificationPlanner.desiredRequests(items: list, soundFileNames: sounds,
                                                                       preludeSoundFileName: "pre.wav", leadSeconds: 60,
                                                                       quiet: .disabled, fixedZone: nil)
            XCTAssertEqual(withPrelude.count, expected * 2, "追加提前提醒后总量翻倍")
        }
        // 对比：不压缩按星期拆 7 个请求时 96 点会膨胀到 672。
        let naiveQuarter = items(intervalMinutes: 15, days: ChimeItem.weekdayMask)
        let sounds = Dictionary(uniqueKeysWithValues: naiveQuarter.map { ($0.id, "chime-\($0.id).wav") })
        let weekdayReqs = ChimeNotificationPlanner.desiredRequests(items: naiveQuarter, soundFileNames: sounds,
                                                                   preludeSoundFileName: nil, leadSeconds: 0,
                                                                   quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(weekdayReqs.count, 96 * 5, "非连续星期掩码无法用每日重复压缩，96 点×5 工作日 = 480 请求")
    }

    func testCapacityMultiPlanAggregate() {
        // 场景：96 个每 15 分钟（每天）+ 5 个工作日每小时计划。
        let quarter = items(intervalMinutes: 15)
        let extra = (0..<5).map { i in
            ChimeItem(id: Int64(1000 + i), hour: 7 + i, minute: 0, daysOfWeek: ChimeItem.weekdayMask)
        }
        let all = quarter + extra
        let sounds = Dictionary(uniqueKeysWithValues: all.map { ($0.id, "chime-\($0.id).wav") })
        let desired = ChimeNotificationPlanner.desiredRequests(items: all, soundFileNames: sounds,
                                                               preludeSoundFileName: nil, leadSeconds: 0,
                                                               quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(desired.count, 96 + 5 * 5)
        // 标识唯一，无冲突。
        XCTAssertEqual(Set(desired.map(\.identifier)).count, desired.count)
    }
}
