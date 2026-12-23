import XCTest
@testable import TimeChime

/// 调度证据实例粒度测试（最新复审手册 §4）：
/// main/prelude 独立、不同星期/日期实例互不污染、旧版记录保守迁移、审计幂等。
final class ScheduleEvidenceTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!

    /// 2026-12-21 为周一，2026-12-23 为周三。
    private func ms(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Int64 {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let date = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func makeDefaults() -> (UserDefaults, String) {
        let name = "ScheduleEvidenceTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return (d, name)
    }

    private func makeItem(id: Int64 = 1, hour: Int = 8, minute: Int = 0,
                          days: Int = ChimeItem.allDaysMask) -> ChimeItem {
        ChimeItem(id: id, hour: hour, minute: minute, daysOfWeek: days)
    }

    private func desired(for items: [ChimeItem], leadSeconds: Int = 30) -> [PlannedChimeRequest] {
        var sounds: [Int64: String] = [:]
        for it in items { sounds[it.id] = "chime-\(it.id).wav" }
        return ChimeNotificationPlanner.desiredRequests(items: items, soundFileNames: sounds,
                                                        preludeSoundFileName: "chime-ding-prelude.wav",
                                                        leadSeconds: leadSeconds, quiet: .disabled,
                                                        fixedZone: utc)
    }

    private func failure(_ identifier: String, itemId: Int64 = 1,
                         kind: ScheduleFailureKind = .capacityLimit) -> ScheduleFailure {
        ScheduleFailure(identifier: identifier, itemId: itemId, kind: kind, detail: "测试注入失败")
    }

    private func nextFire(_ map: [Int64: Int64]) -> [Int64: Int64] { map }

    private func auditEntry(itemId: Int64 = 1, expected: Int64,
                            entries: [ScheduleEvidence],
                            legacy: LegacyScheduleEvidence? = nil) -> MissedAuditEntry {
        MissedAuditEntry(itemId: itemId, summary: "08:00（测试）",
                         expectedFireMillis: expected,
                         scheduleEvidence: MissedAuditor.mainEvidence(forItem: itemId,
                                                                      scheduledAtMillis: expected,
                                                                      in: entries),
                         inQuietPeriod: false,
                         legacyScheduleEvidence: legacy)
    }

    // MARK: - 手册 §4：main / prelude 与星期实例场景

    func testMainSuccessPreludeFailureDoesNotConfirmMainMissed() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let preId = ChimeNotificationPlanner.dailyPreludeId(1)
        let entries = ScheduleEvidenceBuilder.build(desired: reqs,
                                                    failures: [failure(preId)],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        XCTAssertEqual(entries.filter { $0.key.kind == .main }.map(\.succeeded), [true],
                       "main 预约成功，prelude 失败不得把 main 标为失败")
        XCTAssertEqual(entries.filter { $0.key.kind == .prelude }.map(\.succeeded), [false],
                       "prelude 失败应记录在 prelude 实例上")
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [])
        XCTAssertNotEqual(outcome.status, .confirmedMissed, "prelude 失败不能判主报时确定漏报")
        XCTAssertEqual(outcome.status, .possiblyMissed)
    }

    func testMainFailurePreludeSuccessConfirmsMainMissed() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let mainId = ChimeNotificationPlanner.dailyMainId(1)
        let entries = ScheduleEvidenceBuilder.build(desired: reqs,
                                                    failures: [failure(mainId, kind: .soundFileMissing)],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        XCTAssertEqual(entries.filter { $0.key.kind == .prelude }.map(\.succeeded), [true])
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [])
        XCTAssertEqual(outcome.status, .confirmedMissed)
        XCTAssertTrue(outcome.evidence.contains("soundFileMissing"))
        XCTAssertTrue(outcome.shouldRecord)
    }

    func testMainAndPreludeBothSuccessKeepsMainHealthy() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        XCTAssertTrue(entries.allSatisfy(\.succeeded))
        let missed = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                         nowMillis: expected + 300_000, delivered: [])
        XCTAssertEqual(missed.status, .possiblyMissed, "成功安排但无送达记录只能可能漏报")
        let delivered = DeliveredChimeEvidence(identifier: "chime-main-1-daily", itemId: 1,
                                               kind: "main", deliveredAtMillis: expected + 1_000)
        let ok = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                     nowMillis: expected + 300_000, delivered: [delivered])
        XCTAssertEqual(ok.status, .delivered)
    }

    func testMainAndPreludeBothFailUsesMainFailureOnly() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let mainId = ChimeNotificationPlanner.dailyMainId(1)
        let preId = ChimeNotificationPlanner.dailyPreludeId(1)
        let entries = ScheduleEvidenceBuilder.build(
            desired: reqs,
            failures: [failure(preId, kind: .capacityLimit), failure(mainId, kind: .soundFileMissing)],
            itemNextFireMillis: nextFire([1: expected]),
            fixedZoneId: "UTC", deviceZone: utc, nowMillis: now, recordedAtMillis: now)
        XCTAssertEqual(entries.first { $0.key.kind == .main && $0.key.itemId == 1 }?.failureKind, "soundFileMissing")
        XCTAssertEqual(entries.first { $0.key.kind == .prelude && $0.key.itemId == 1 }?.failureKind, "capacityLimit")
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [])
        XCTAssertEqual(outcome.status, .confirmedMissed)
        XCTAssertTrue(outcome.evidence.contains("soundFileMissing"), "只根据 main 的失败证据判断")
        XCTAssertFalse(outcome.evidence.contains("capacityLimit"), "不得把 prelude 失败原因当成 main 的")
    }

    func testMondayMainSuccessNotPollutedByWednesdayFailure() {
        let now = ms(2026, 12, 21, 7, 0) // 周一 07:00
        let monday = ms(2026, 12, 21, 8, 0)
        let wednesday = ms(2026, 12, 23, 8, 0)
        let mondayWednesdayMask = (1 << 0) | (1 << 2)
        let reqs = desired(for: [makeItem(days: mondayWednesdayMask)])
        let wedMainId = ChimeNotificationPlanner.mainId(1, androidDay: 3)
        let notes = nextFire([1: monday])
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [failure(wedMainId)],
                                                    itemNextFireMillis: notes,
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let monEv = entries.first { $0.key.kind == .main && $0.key.scheduledAtMillis == monday }
        let wedEv = entries.first { $0.key.kind == .main && $0.key.scheduledAtMillis == wednesday }
        XCTAssertEqual(monEv?.succeeded, true, "周一主报时预约成功")
        XCTAssertEqual(wedEv?.succeeded, false, "周三主报时失败记录在周三实例上")
        XCTAssertEqual(entries.first { $0.key.kind == .main }?.key.scheduledAtMillis, monday)
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: monday, entries: entries),
                                          nowMillis: monday + 300_000, delivered: [])
        XCTAssertNotEqual(outcome.status, .confirmedMissed, "周一不得被周三失败污染")
    }

    func testMondayMainFailureNotPollutedByWednesdaySuccess() {
        let now = ms(2026, 12, 21, 7, 0)
        let monday = ms(2026, 12, 21, 8, 0)
        let wednesday = ms(2026, 12, 23, 8, 0)
        let mondayWednesdayMask = (1 << 0) | (1 << 2)
        let reqs = desired(for: [makeItem(days: mondayWednesdayMask)])
        let monMainId = ChimeNotificationPlanner.mainId(1, androidDay: 1)
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [failure(monMainId)],
                                                    itemNextFireMillis: nextFire([1: monday]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let monOutcome = MissedAuditor.audit(entry: auditEntry(expected: monday, entries: entries),
                                             nowMillis: monday + 300_000, delivered: [])
        XCTAssertEqual(monOutcome.status, .confirmedMissed)
        let wedEv = entries.first { $0.key.kind == .main && $0.key.scheduledAtMillis == wednesday }
        XCTAssertEqual(wedEv?.succeeded, true, "周三主报时预约成功")
        let wedOutcome = MissedAuditor.audit(entry: auditEntry(expected: wednesday, entries: entries),
                                             nowMillis: wednesday + 300_000, delivered: [])
        XCTAssertNotEqual(wedOutcome.status, .confirmedMissed, "周三不得被周一失败污染")
    }

    func testLegacyItemLevelFailureRecordIsConservative() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        // 旧版 v1 格式：按 itemId 存 item 级 ok/failureKind
        let legacyJSON = """
        {"1":{"ok":false,"failureKind":"capacityLimit","recordedAtMillis":123}}
        """.data(using: .utf8)!
        d.set(legacyJSON, forKey: "schedule_evidence_v1")
        let legacy = ScheduleEvidenceStore.loadLegacy(d)
        XCTAssertEqual(legacy[1]?.ok, false)
        XCTAssertTrue(ScheduleEvidenceStore.load(d).isEmpty, "v1 不会被当作 v2 实例证据读取")
        let expected = ms(2026, 12, 21, 8, 0)
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: [],
                                                            legacy: legacy[1]),
                                          nowMillis: expected + 300_000, delivered: [])
        XCTAssertNotEqual(outcome.status, .confirmedMissed, "旧版 item 级失败记录不得制造确定漏报")
        XCTAssertEqual(outcome.status, .possiblyMissed)
        XCTAssertTrue(outcome.shouldRecord)
        XCTAssertTrue(outcome.evidence.contains("旧版"))
        XCTAssertTrue(outcome.evidence.contains("保守"))
    }

    func testRepeatedAuditWithInstanceEvidenceNoDuplicate() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let e = auditEntry(expected: expected, entries: entries)
        let a = MissedAuditor.audit(entry: e, nowMillis: expected + 300_000, delivered: [])
        MissedChimeStore.apply([a], nowMillis: expected + 300_000, d)
        MissedChimeStore.apply([a], nowMillis: expected + 310_000, d)
        MissedChimeStore.apply([a], nowMillis: expected + 320_000, d)
        XCTAssertEqual(MissedChimeStore.records(d).count, 1, "重复执行审计不产生重复记录")
    }

    func testPreludeDeliveredMainNoDeliveryNotSuccess() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let prelude = DeliveredChimeEvidence(identifier: "chime-pre-1-daily", itemId: 1,
                                             kind: "prelude", deliveredAtMillis: expected - 30_000)
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [prelude])
        XCTAssertNotEqual(outcome.status, .delivered, "prelude 已送达不能把 main 当作成功")
        XCTAssertEqual(outcome.status, .possiblyMissed)
    }

    func testMainDeliveredPreludeUndeliveredIsDelivered() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        let reqs = desired(for: [makeItem()])
        let preId = ChimeNotificationPlanner.dailyPreludeId(1)
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [failure(preId)],
                                                    itemNextFireMillis: nextFire([1: expected]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let main = DeliveredChimeEvidence(identifier: "chime-main-1-daily", itemId: 1,
                                          kind: "main", deliveredAtMillis: expected + 2_000)
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [main])
        XCTAssertEqual(outcome.status, .delivered, "main 已送达即判定主报时成功，不受 prelude 失败影响")
    }

    // MARK: - 实例键与匹配规则

    func testBuilderRecordsDistinctOccurrencePerWeekdayInstance() {
        let now = ms(2026, 12, 21, 7, 0)
        let monday = ms(2026, 12, 21, 8, 0)
        let wednesday = ms(2026, 12, 23, 8, 0)
        let reqs = desired(for: [makeItem(days: (1 << 0) | (1 << 2))])
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [],
                                                    itemNextFireMillis: nextFire([1: monday]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        let mainKeys = entries.filter { $0.key.kind == .main }.map(\.key.scheduledAtMillis).sorted()
        XCTAssertEqual(mainKeys, [monday, wednesday], "同一 item 不同星期各有独立的触发实例时刻")
        XCTAssertTrue(entries.allSatisfy { $0.key.timeZoneIdentifier == utc.identifier })
        XCTAssertEqual(Set(entries.filter { $0.key.kind == .main }.map(\.key)).count, 2)
    }

    func testDailyMidnightPreludeAndMainGetDistinctInstanceTimes() {
        let now = ms(2026, 12, 21, 23, 0) // 周一 23:00 UTC
        let mainNext = ms(2026, 12, 22, 0, 0) // 周二 00:00
        let preludeNext = ms(2026, 12, 21, 23, 59, 30) // 周一 23:59:30
        let reqs = desired(for: [makeItem(hour: 0, minute: 0)], leadSeconds: 30)
        let entries = ScheduleEvidenceBuilder.build(desired: reqs, failures: [],
                                                    itemNextFireMillis: nextFire([1: mainNext]),
                                                    fixedZoneId: "UTC", deviceZone: utc,
                                                    nowMillis: now, recordedAtMillis: now)
        XCTAssertEqual(entries.first { $0.key.kind == .main }?.key.scheduledAtMillis, mainNext)
        XCTAssertEqual(entries.first { $0.key.kind == .prelude }?.key.scheduledAtMillis, preludeNext)
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: mainNext, entries: entries),
                                          nowMillis: mainNext + 300_000, delivered: [])
        XCTAssertEqual(outcome.status, .possiblyMissed, "主报时证据命中自身实例，不因 prelude 时刻不同而错配")
        XCTAssertEqual(MissedAuditor.mainEvidence(forItem: 1, scheduledAtMillis: mainNext, in: entries)?.key.kind, .main)
    }

    func testBuilderMarksRenderFailureAsMainFailure() {
        let now = ms(2026, 12, 21, 7, 0)
        let expected = ms(2026, 12, 21, 8, 0)
        // 条目渲染失败：没有生成任何目标请求（desired 为空），失败列表带 identifier 为空 + itemId。
        let entries = ScheduleEvidenceBuilder.build(
            desired: [],
            failures: [ScheduleFailure(identifier: "", itemId: 1, kind: .soundFileMissing, detail: "语音渲染失败")],
            itemNextFireMillis: nextFire([1: expected]),
            fixedZoneId: "UTC", deviceZone: utc, nowMillis: now, recordedAtMillis: now)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].key, ScheduleEvidenceKey(itemId: 1, kind: .main,
                                                           scheduledAtMillis: expected,
                                                           timeZoneIdentifier: "UTC"))
        XCTAssertEqual(entries[0].succeeded, false)
        XCTAssertEqual(entries[0].failureKind, "soundFileMissing")
        let outcome = MissedAuditor.audit(entry: auditEntry(expected: expected, entries: entries),
                                          nowMillis: expected + 300_000, delivered: [])
        XCTAssertEqual(outcome.status, .confirmedMissed)
    }

    func testAuditRejectsMismatchedInstanceEvidence() {
        let expected = ms(2026, 12, 21, 8, 0)
        let nowAfter = expected + 300_000
        // 1) 传入 prelude 实例的失败证据：不得判本次 main 确定漏报
        let preludeFail = ScheduleEvidence(key: ScheduleEvidenceKey(itemId: 1, kind: .prelude,
                                                                    scheduledAtMillis: expected,
                                                                    timeZoneIdentifier: "UTC"),
                                           succeeded: false, failureKind: "capacityLimit",
                                           recordedAtMillis: expected - 60_000)
        let e1 = MissedAuditEntry(itemId: 1, summary: "s", expectedFireMillis: expected,
                                  scheduleEvidence: preludeFail, inQuietPeriod: false)
        XCTAssertEqual(MissedAuditor.audit(entry: e1, nowMillis: nowAfter, delivered: []).status, .possiblyMissed)
        // 2) 传入其他日期（昨天）的 main 失败证据：不匹配当前实例
        let otherDayFail = ScheduleEvidence.mainInstance(itemId: 1,
                                                         scheduledAtMillis: expected - 24 * 3_600_000,
                                                         succeeded: false, failureKind: "unknown",
                                                         recordedAtMillis: expected - 25 * 3_600_000)
        let e2 = MissedAuditEntry(itemId: 1, summary: "s", expectedFireMillis: expected,
                                  scheduleEvidence: otherDayFail, inQuietPeriod: false)
        XCTAssertEqual(MissedAuditor.audit(entry: e2, nowMillis: nowAfter, delivered: []).status, .possiblyMissed)
        // 3) 传入其他 item 的 main 失败证据
        let otherItemFail = ScheduleEvidence.mainInstance(itemId: 2, scheduledAtMillis: expected,
                                                          succeeded: false, failureKind: "unknown",
                                                          recordedAtMillis: expected - 60_000)
        let e3 = MissedAuditEntry(itemId: 1, summary: "s", expectedFireMillis: expected,
                                  scheduleEvidence: otherItemFail, inQuietPeriod: false)
        XCTAssertEqual(MissedAuditor.audit(entry: e3, nowMillis: nowAfter, delivered: []).status, .possiblyMissed)
    }

    func testMainEvidenceLookupMatchesInstanceAndTolerance() {
        let expected = ms(2026, 12, 21, 8, 0)
        let mainOk = ScheduleEvidence.mainInstance(itemId: 1, scheduledAtMillis: expected,
                                                   succeeded: true, failureKind: nil, recordedAtMillis: 1)
        let preludeFail = ScheduleEvidence(key: ScheduleEvidenceKey(itemId: 1, kind: .prelude,
                                                                    scheduledAtMillis: expected,
                                                                    timeZoneIdentifier: nil),
                                           succeeded: false, failureKind: "capacityLimit", recordedAtMillis: 1)
        let otherDayFail = ScheduleEvidence.mainInstance(itemId: 1,
                                                         scheduledAtMillis: expected - 24 * 3_600_000,
                                                         succeeded: false, failureKind: "unknown",
                                                         recordedAtMillis: 1)
        let all = [preludeFail, otherDayFail, mainOk]
        XCTAssertEqual(MissedAuditor.mainEvidence(forItem: 1, scheduledAtMillis: expected, in: all), mainOk)
        XCTAssertEqual(MissedAuditor.mainEvidence(forItem: 1, scheduledAtMillis: expected + 500, in: all), mainOk)
        XCTAssertNil(MissedAuditor.mainEvidence(forItem: 1, scheduledAtMillis: expected + 2_000, in: all))
        XCTAssertNil(MissedAuditor.mainEvidence(forItem: 2, scheduledAtMillis: expected, in: all))
        XCTAssertFalse(MissedAuditor.isMainEvidenceForOccurrence(preludeFail, itemId: 1, expectedFireMillis: expected))
        XCTAssertTrue(MissedAuditor.isMainEvidenceForOccurrence(mainOk, itemId: 1, expectedFireMillis: expected))
    }

    // MARK: - 存储 v2 与旧版 v1 迁移

    func testEvidenceStoreV2RoundTripPruneRemoveClearAndLegacyMigration() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let legacyJSON = """
        {"1":{"ok":false,"failureKind":"capacityLimit","recordedAtMillis":123},
         "9":{"ok":true,"recordedAtMillis":456}}
        """.data(using: .utf8)!
        d.set(legacyJSON, forKey: "schedule_evidence_v1")
        XCTAssertEqual(ScheduleEvidenceStore.loadLegacy(d).count, 2)

        let expected = ms(2026, 12, 21, 8, 0)
        let ev1 = ScheduleEvidence.mainInstance(itemId: 1, scheduledAtMillis: expected,
                                                timeZoneIdentifier: "Asia/Shanghai",
                                                succeeded: false, failureKind: "capacityLimit",
                                                recordedAtMillis: 123)
        let ev2 = ScheduleEvidence.mainInstance(itemId: 2, scheduledAtMillis: expected + 60_000,
                                                succeeded: true, failureKind: nil, recordedAtMillis: 456)
        ScheduleEvidenceStore.replaceAll(with: [ev1, ev2], d)
        XCTAssertEqual(ScheduleEvidenceStore.load(d), [ev1, ev2])
        XCTAssertTrue(ScheduleEvidenceStore.loadLegacy(d).isEmpty, "写入 v2 后旧版 v1 被清除（完成迁移）")

        ScheduleEvidenceStore.pruneKeeping(validItemIds: [2], d)
        XCTAssertEqual(ScheduleEvidenceStore.load(d), [ev2])
        ScheduleEvidenceStore.replaceAll(with: [ev1, ev2], d)
        ScheduleEvidenceStore.remove(itemId: 2, d)
        XCTAssertEqual(ScheduleEvidenceStore.load(d), [ev1])
        ScheduleEvidenceStore.clear(d)
        XCTAssertTrue(ScheduleEvidenceStore.load(d).isEmpty)
        XCTAssertTrue(ScheduleEvidenceStore.loadLegacy(d).isEmpty)
    }

    func testLegacyV1PruneAndRemoveOnlyAffectLegacyWhenNoV2() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let legacyJSON = """
        {"1":{"ok":false,"failureKind":"unknown","recordedAtMillis":1},
         "9":{"ok":false,"failureKind":"unknown","recordedAtMillis":2}}
        """.data(using: .utf8)!
        d.set(legacyJSON, forKey: "schedule_evidence_v1")
        ScheduleEvidenceStore.pruneKeeping(validItemIds: [1], d)
        XCTAssertEqual(Set(ScheduleEvidenceStore.loadLegacy(d).keys), [1])
        XCTAssertTrue(ScheduleEvidenceStore.load(d).isEmpty)
        ScheduleEvidenceStore.remove(itemId: 1, d)
        XCTAssertTrue(ScheduleEvidenceStore.loadLegacy(d).isEmpty)
    }
}
