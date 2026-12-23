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
        // 秒级精度（复审手册第一阶段）：08:00 提前 60s → 07:59:00；提前 120s → 07:58:00。
        let p60 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 60)
        XCTAssertEqual(p60.hour, 7)
        XCTAssertEqual(p60.minute, 59)
        XCTAssertEqual(p60.second, 0)
        XCTAssertFalse(p60.crossedMidnight)

        let p120 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 120)
        XCTAssertEqual(p120.hour, 7)
        XCTAssertEqual(p120.minute, 58)
        XCTAssertEqual(p120.second, 0)

        // 08:00 提前 30s → 07:59:30（保留真实秒位，不再截断到整分）。
        let p30 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 30)
        XCTAssertEqual(p30.hour, 7)
        XCTAssertEqual(p30.minute, 59)
        XCTAssertEqual(p30.second, 30)

        // 08:00 提前 10s → 07:59:50。
        let p10 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 0, leadSeconds: 10)
        XCTAssertEqual(p10.hour, 7)
        XCTAssertEqual(p10.minute, 59)
        XCTAssertEqual(p10.second, 50)

        // 08:01 提前 10s → 08:00:50。
        let p801 = ChimeNotificationPlanner.preludeWallTime(hour: 8, minute: 1, leadSeconds: 10)
        XCTAssertEqual(p801.hour, 8)
        XCTAssertEqual(p801.minute, 0)
        XCTAssertEqual(p801.second, 50)

        // 00:00 提前 30s → 前一天 23:59:30；00:00 提前 60s → 前一天 23:59:00。
        let wrap30 = ChimeNotificationPlanner.preludeWallTime(hour: 0, minute: 0, leadSeconds: 30)
        XCTAssertEqual(wrap30.hour, 23)
        XCTAssertEqual(wrap30.minute, 59)
        XCTAssertEqual(wrap30.second, 30)
        XCTAssertTrue(wrap30.crossedMidnight)
        let wrap60 = ChimeNotificationPlanner.preludeWallTime(hour: 0, minute: 0, leadSeconds: 60)
        XCTAssertEqual(wrap60.hour, 23)
        XCTAssertEqual(wrap60.minute, 59)
        XCTAssertEqual(wrap60.second, 0)
        XCTAssertTrue(wrap60.crossedMidnight)
    }

    /// 复审手册第一阶段：请求模型在 DateComponents/指纹中保留真实秒位。
    func testPreludeRequestKeepsSecondsInComponentsAndFingerprint() {
        let item = makeItem(id: 9, hour: 8, minute: 0)
        let reqs = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                     preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                     quiet: .disabled, fixedZone: shanghai)
        let pre = reqs.first { $0.kind == .prelude }!
        XCTAssertEqual(pre.second, 30, "提前 30s 的请求必须携带秒位 30")
        XCTAssertEqual(pre.hour, 7)
        XCTAssertEqual(pre.minute, 59)

        let comps = ChimeNotificationPlanner.dateComponents(for: pre)
        XCTAssertEqual(comps.second, 30, "DateComponents.second 必须保留请求秒位（不再硬编码 0）")
        XCTAssertEqual(comps.hour, 7)
        XCTAssertEqual(comps.minute, 59)
        XCTAssertEqual(comps.calendar?.timeZone.identifier, "Asia/Shanghai")
        XCTAssertEqual(comps.timeZone?.identifier, "Asia/Shanghai")

        let main = reqs.first { $0.kind == .main }!
        XCTAssertEqual(main.second, 0, "主报时秒恒为 0")
        XCTAssertEqual(ChimeNotificationPlanner.dateComponents(for: main).second, 0)

        // 指纹包含秒：提前量 10s → 30s 的变化必须使指纹不同（旧请求被替换）。
        let pre10 = ChimeNotificationPlanner.requests(for: item, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 10,
                                                      quiet: .disabled, fixedZone: shanghai)
            .first { $0.kind == .prelude }!
        XCTAssertNotEqual(pre10.fingerprint, pre.fingerprint,
                          "提前量 10s→30s 只差秒位，指纹必须不同才能触发对账替换")
        XCTAssertEqual(pre10.identifier, pre.identifier, "同一条目同一启用日标识不变（同 ID 先删后建）")

        // 跨午夜固定时区：周一 00:00 提前 30s → 周日 23:59:30，weekday 仍回退一天。
        let midnight = makeItem(id: 10, hour: 0, minute: 0, days: 0b0000001)
        let midReqs = ChimeNotificationPlanner.requests(for: midnight, soundFileName: "c.wav",
                                                        preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                        quiet: .disabled, fixedZone: shanghai)
        let midPre = midReqs.first { $0.kind == .prelude }!
        XCTAssertEqual(midPre.hour, 23)
        XCTAssertEqual(midPre.minute, 59)
        XCTAssertEqual(midPre.second, 30)
        XCTAssertEqual(midPre.weekday, 1, "跨午夜提前提醒星期回退一天（周日）")
        let midNext = ChimeNotificationPlanner.nextTriggerMillis(for: midPre, afterMillis: anchor, deviceZone: tokyo)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let midDate = Date(timeIntervalSince1970: Double(midNext) / 1000)
        XCTAssertEqual(cal.component(.second, from: midDate), 30, "nextTriggerMillis 复算也应落在 :30 秒")
        XCTAssertEqual(cal.component(.minute, from: midDate), 59)
    }

    /// 复审手册第二阶段：提前提醒独立静默判断。
    func testPreludeQuietPeriodIsIndependentFromMain() {
        let quiet = QuietConfig(enabled: true, startMinute: 21 * 60, endMinute: 6 * 60)

        // 06:00 主报时 + 30s 提前 → 05:59:30 在静默内：主报时保留，提前提醒取消。
        let atBoundary = makeItem(id: 1, hour: 6, minute: 0)
        let reqs1 = ChimeNotificationPlanner.requests(for: atBoundary, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                      quiet: quiet, fixedZone: nil)
        XCTAssertEqual(reqs1.map(\.kind), [.main], "05:59:30 的提前叮咚被单独取消，主报时 06:00 保留")

        // 06:01 主报时 + 30s 提前 → 06:00:30 已离开静默：两者均保留。
        let afterBoundary = makeItem(id: 2, hour: 6, minute: 1)
        let reqs2 = ChimeNotificationPlanner.requests(for: afterBoundary, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                      quiet: quiet, fixedZone: nil)
        XCTAssertEqual(Set(reqs2.map(\.kind)), [.main, .prelude], "06:00:30 不在静默内，主/提前均保留")

        // 05:59 主报时（静默内）→ 主/提前均不生成。
        let inside = makeItem(id: 3, hour: 5, minute: 59)
        XCTAssertTrue(ChimeNotificationPlanner.requests(for: inside, soundFileName: "c.wav",
                                                        preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                        quiet: quiet, fixedZone: nil).isEmpty)

        // 21:00 主报时恰在静默开始边界（[21:00, 06:00) 含 21:00）→ 主报时被取消；
        // 20:59:30 提前叮咚不在静默内，但计划整体已静默 → 不生成任何请求（主报时优先级判定在先）。
        let eveningEdge = makeItem(id: 4, hour: 21, minute: 0)
        XCTAssertTrue(ChimeNotificationPlanner.requests(for: eveningEdge, soundFileName: "c.wav",
                                                        preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                        quiet: quiet, fixedZone: nil).isEmpty,
                      "21:00 属静默区间 [21:00,06:00)，整条计划不生成")
        // 20:30 主报时 + 30s 提前 = 20:29:30：两者均不在静默内，均保留（各自独立判断通过）。
        let eveningBefore = makeItem(id: 8, hour: 20, minute: 30)
        let reqs8 = ChimeNotificationPlanner.requests(for: eveningBefore, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                      quiet: quiet, fixedZone: nil)
        XCTAssertEqual(Set(reqs8.map(\.kind)), [.main, .prelude], "20:29:30 与 20:30 均不在静默内")

        // 静默关闭：任意时间两种请求均生成。
        let anyTime = makeItem(id: 5, hour: 23, minute: 30)
        let reqs5 = ChimeNotificationPlanner.requests(for: anyTime, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 30,
                                                      quiet: .disabled, fixedZone: nil)
        XCTAssertEqual(Set(reqs5.map(\.kind)), [.main, .prelude], "静默关闭时不受限制")

        // 秒级边界：05:59:59（提前 1s）仍在静默内被取消；06:00:00 主报时保留。
        let edge1s = makeItem(id: 6, hour: 6, minute: 0)
        let reqs6 = ChimeNotificationPlanner.requests(for: edge1s, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 1,
                                                      quiet: quiet, fixedZone: nil)
        XCTAssertEqual(reqs6.map(\.kind), [.main], "05:59:59 仍属静默分钟，提前叮咚取消")

        // 06:00:59（提前 59s？否）——用 06:01 主报时 + 59s 提前 = 06:00:01，已离开静默。
        let edgeAfter = makeItem(id: 7, hour: 6, minute: 1)
        let reqs7 = ChimeNotificationPlanner.requests(for: edgeAfter, soundFileName: "c.wav",
                                                      preludeSoundFileName: "p.wav", leadSeconds: 59,
                                                      quiet: quiet, fixedZone: nil)
        XCTAssertEqual(Set(reqs7.map(\.kind)), [.main, .prelude], "06:00:01 已离开静默（结束边界分钟之后）")
    }

    /// 复审手册第三阶段：下次报时排除静默计划（纯逻辑直接测 ChimeTimeMath）。
    func testNextValidTriggerSkipsQuietPlans() {
        let quietStart = 21 * 60, quietEnd = 6 * 60
        // 锚点：2026-12-23（周三）上海 10:00 = 02:00 UTC = 1_797_991_200_000。
        let anchor10am: Int64 = 1_797_991_200_000
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let anchorDate = Date(timeIntervalSince1970: Double(anchor10am) / 1000)
        XCTAssertEqual(cal.component(.weekday, from: anchorDate), 4, "锚点应为周三（iOS weekday 4）")

        // 案例A：计划 06:00（静默结束边界，生效）——与 nextTriggerMillis 一致。
        let a = ChimeTimeMath.nextValidTriggerMillis(hour: 6, minute: 0, nowMillis: anchor10am,
                                                     zone: shanghai, quietEnabled: true,
                                                     quietStartMinute: quietStart, quietEndMinute: quietEnd)
        XCTAssertEqual(a, ChimeTimeMath.nextTriggerMillis(hour: 6, minute: 0, nowMillis: anchor10am, zone: shanghai))

        // 案例B：计划 23:30（静默内）→ 跳过，落到次日 23:30 也静默 → 一直静默 → 返回 0（空态）。
        let b = ChimeTimeMath.nextValidTriggerMillis(hour: 23, minute: 30, nowMillis: anchor10am,
                                                     zone: shanghai, quietEnabled: true,
                                                     quietStartMinute: quietStart, quietEndMinute: quietEnd)
        XCTAssertEqual(b, 0, "整条计划都在静默时段内时无有效触发")

        // 案例C：未启用静默时与 nextTriggerMillis 完全一致。
        let c = ChimeTimeMath.nextValidTriggerMillis(hour: 23, minute: 30, nowMillis: anchor10am,
                                                     zone: shanghai, quietEnabled: false)
        XCTAssertEqual(c, ChimeTimeMath.nextTriggerMillis(hour: 23, minute: 30, nowMillis: anchor10am, zone: shanghai))

        // 案例D：仅周五启用的 23:30（静默内周五不生效）→ 返回 0；关闭静默则命中下个周五。
        let fridayOnly = 0b0010000
        let d = ChimeTimeMath.nextValidTriggerMillis(hour: 23, minute: 30, nowMillis: anchor10am,
                                                     zone: shanghai, daysMask: fridayOnly,
                                                     quietEnabled: true,
                                                     quietStartMinute: quietStart, quietEndMinute: quietEnd)
        XCTAssertEqual(d, 0)
        let dOff = ChimeTimeMath.nextValidTriggerMillis(hour: 23, minute: 30, nowMillis: anchor10am,
                                                        zone: shanghai, daysMask: fridayOnly,
                                                        quietEnabled: false)
        XCTAssertGreaterThan(dOff, 0)
        let dOffDate = Date(timeIntervalSince1970: Double(dOff) / 1000)
        XCTAssertEqual(cal.component(.weekday, from: dOffDate), 6, "静默关闭时命中周五 23:30")

        // 案例E：跨午夜静默 22:00–01:00，计划 00:30（静默内）→ 0；计划 01:30（刚离开静默）→ 正常。
        let nightQuiet = (quietEnabled: true, start: 22 * 60, end: 1 * 60)
        let e1 = ChimeTimeMath.nextValidTriggerMillis(hour: 0, minute: 30, nowMillis: anchor10am,
                                                      zone: shanghai, quietEnabled: true,
                                                      quietStartMinute: nightQuiet.start, quietEndMinute: nightQuiet.end)
        XCTAssertEqual(e1, 0, "00:30 在跨午夜静默 22:00–01:00 内")
        let e2 = ChimeTimeMath.nextValidTriggerMillis(hour: 1, minute: 30, nowMillis: anchor10am,
                                                      zone: shanghai, quietEnabled: true,
                                                      quietStartMinute: nightQuiet.start, quietEndMinute: nightQuiet.end)
        XCTAssertGreaterThan(e2, 0, "01:30 已离开跨午夜静默")
        // 固定时区一致性：东京时区计划 01:30，跟随系统（东京）与固定东京结果一致。
        let e2Fixed = ChimeTimeMath.nextValidTriggerMillis(hour: 1, minute: 30, nowMillis: anchor10am,
                                                           zone: tokyo, quietEnabled: true,
                                                           quietStartMinute: nightQuiet.start, quietEndMinute: nightQuiet.end)
        XCTAssertGreaterThan(e2Fixed, 0)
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
