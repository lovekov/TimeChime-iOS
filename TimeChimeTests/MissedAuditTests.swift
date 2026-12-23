import XCTest
@testable import TimeChime

/// 漏报审计三态 / 送达证据 / 去重清理单测（手册 §5）。
final class MissedAuditTests: XCTestCase {

    private let expected: Int64 = 1_000_000_000
    private var now: Int64 { expected + 5 * 60_000 }

    private func entry(itemId: Int64 = 1,
                       expectedMillis: Int64? = nil,
                       evidence: ScheduleEvidence? = nil,
                       quiet: Bool = false) -> MissedAuditEntry {
        MissedAuditEntry(itemId: itemId,
                         summary: "08:00（每天）",
                         expectedFireMillis: expectedMillis ?? expected,
                         scheduleEvidence: evidence,
                         inQuietPeriod: quiet)
    }

    private func delivered(id: String = "chime-main-1-daily", itemId: Int64? = 1,
                           at millis: Int64) -> DeliveredChimeEvidence {
        DeliveredChimeEvidence(identifier: id, itemId: itemId, kind: "main", deliveredAtMillis: millis)
    }

    private func mainEv(ok: Bool, kind: String? = nil, atMillis: Int64? = nil,
                        itemId: Int64 = 1, recorded: Int64? = nil) -> ScheduleEvidence {
        ScheduleEvidence.mainInstance(itemId: itemId,
                                      scheduledAtMillis: atMillis ?? expected,
                                      succeeded: ok,
                                      failureKind: ok ? nil : kind,
                                      recordedAtMillis: recorded ?? now)
    }

    // MARK: - 三态判定

    func testDeliveredNearExpectedIsNotMissed() {
        let outcome = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                          nowMillis: now,
                                          delivered: [delivered(at: expected + 3_000)])
        XCTAssertEqual(outcome.status, .delivered)
        XCTAssertFalse(outcome.shouldRecord, "通知已送达，App 后来启动不得报漏报")
        XCTAssertTrue(outcome.evidence.contains("系统已送达主报时通知"))
    }

    // MARK: - main / prelude 证据区分（复审 §1：prelude 不能冒充 main）

    func testPreludeDeliveredAloneDoesNotProveMainDelivered() {
        // 07:58 提前叮咚送达、08:00 主语音未送达 → 不得判定主报时已送达，漏报不得被 prelude 掩盖。
        let prelude = DeliveredChimeEvidence(identifier: "chime-pre-1-daily", itemId: 1,
                                             kind: "prelude", deliveredAtMillis: expected - 120_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [prelude])
        XCTAssertNotEqual(outcome.status, .delivered, "prelude 送达只证明提前提醒已送达")
        XCTAssertEqual(outcome.status, .possiblyMissed)
        XCTAssertTrue(outcome.shouldRecord, "main 漏报必须记录")
    }

    func testPreludeWithinMainAuditWindowStillDoesNotImpersonateMain() {
        // prelude 送达时刻落在 main 审计窗口内（窗口 ±），仍不得冒充 main。
        let prelude = DeliveredChimeEvidence(identifier: "chime-pre-1-daily", itemId: 1,
                                             kind: "prelude", deliveredAtMillis: expected - 30_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [prelude])
        XCTAssertEqual(outcome.status, .possiblyMissed)
        XCTAssertNotEqual(outcome.status, .delivered)
    }

    func testPreludePlusScheduleFailureIsConfirmedMissed() {
        // prelude 送达但 main 未送达，且调度证据显示 main 失败 → 确定漏报仍成立。
        let prelude = DeliveredChimeEvidence(identifier: "chime-pre-1-daily", itemId: 1,
                                             kind: "prelude", deliveredAtMillis: expected - 30_000)
        let fail = mainEv(ok: false, kind: ScheduleFailureKind.capacityLimit.rawValue, recorded: expected - 60_000)
        let outcome = MissedAuditor.audit(entry: entry(evidence: fail), nowMillis: now, delivered: [prelude])
        XCTAssertEqual(outcome.status, .confirmedMissed)
        XCTAssertTrue(outcome.shouldRecord)
    }

    func testMainAndPreludeBothDeliveredIsDeliveredWithoutDuplicateRecord() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let main = delivered(at: expected + 1_000)
        let prelude = DeliveredChimeEvidence(identifier: "chime-pre-1-daily", itemId: 1,
                                             kind: "prelude", deliveredAtMillis: expected - 30_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [prelude, main])
        XCTAssertEqual(outcome.status, .delivered)
        MissedChimeStore.apply([outcome], nowMillis: now, d)
        MissedChimeStore.apply([outcome], nowMillis: now + 1_000, d)
        XCTAssertTrue(MissedChimeStore.records(d).isEmpty, "主报时已送达不生成漏报记录，多次审计不重复")
    }

    func testMainFromDifferentDayDoesNotMatchCurrentOccurrence() {
        // 同 itemId 但前一天的 main 送达记录不能匹配当前日期的预期时刻。
        let yesterday = delivered(at: expected - 24 * 3_600_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [yesterday])
        XCTAssertEqual(outcome.status, .possiblyMissed)
    }

    func testUnrecognizableLegacyNotificationIsNotMainEvidence() {
        // 无 kind、identifier 无法识别 main/prelude 的旧通知：即使 itemId 对得上也不算 main 成功证据。
        let legacy = DeliveredChimeEvidence(identifier: "legacy-1", itemId: 1, kind: nil,
                                            deliveredAtMillis: expected + 2_000)
        XCTAssertNil(MissedAuditor.deliveryKind(of: legacy))
        XCTAssertFalse(MissedAuditor.isMainDeliveryEvidence(legacy, itemId: 1))
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [legacy])
        XCTAssertEqual(outcome.status, .possiblyMissed)
    }

    func testLegacyIdentifierPrefixFallbackIdentifiesKind() {
        // 无 kind 字段的历史通知按稳定 identifier 前缀识别：main 前缀可用，prelude 前缀不算 main。
        let legacyMain = DeliveredChimeEvidence(identifier: "chime-main-7-w3", itemId: nil, kind: nil,
                                                deliveredAtMillis: expected + 500)
        XCTAssertEqual(MissedAuditor.deliveryKind(of: legacyMain), .main)
        let legacyPrelude = DeliveredChimeEvidence(identifier: "chime-pre-7-w3", itemId: nil, kind: nil,
                                                   deliveredAtMillis: expected - 30_000)
        XCTAssertEqual(MissedAuditor.deliveryKind(of: legacyPrelude), .prelude)
        let outcome = MissedAuditor.audit(entry: entry(itemId: 7), nowMillis: now, delivered: [legacyPrelude])
        XCTAssertEqual(outcome.status, .possiblyMissed, "prelude 前缀的旧通知不得冒充 main")
        let hit = MissedAuditor.audit(entry: entry(itemId: 7), nowMillis: now, delivered: [legacyMain])
        XCTAssertEqual(hit.status, .delivered)
    }

    func testKindFieldWinsOverContradictoryIdentifier() {
        // kind 与 identifier 前缀矛盾时以字段为准：显式 prelude 即使带 main 前缀也不算 main。
        let contradictory = DeliveredChimeEvidence(identifier: "chime-main-1-daily", itemId: 1,
                                                   kind: "prelude", deliveredAtMillis: expected + 1_000)
        XCTAssertEqual(MissedAuditor.deliveryKind(of: contradictory), .prelude)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [contradictory])
        XCTAssertEqual(outcome.status, .possiblyMissed)
        // 反之：显式 test 类型同样不算 main。
        let testNote = DeliveredChimeEvidence(identifier: "chime-test", itemId: nil, kind: "test",
                                              deliveredAtMillis: expected + 1_000)
        XCTAssertNil(MissedAuditor.deliveryKind(of: testNote))
    }

    func testDuplicateMainEvidenceCountsOnce() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let main = delivered(at: expected + 1_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [main, main, main])
        XCTAssertEqual(outcome.status, .delivered)
        XCTAssertEqual(outcome.evidence.components(separatedBy: "chime-main-1-daily").count - 1, 1,
                       "重复出现的同一 main 证据只计一次送达")
        MissedChimeStore.apply([outcome], nowMillis: now, d)
        XCTAssertTrue(MissedChimeStore.records(d).isEmpty, "不生成漏报记录，也不重复记录")
    }

    func testNoDeliveredRecordIsPossiblyMissedNotConfirmed() {
        let outcome = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                          nowMillis: now,
                                          delivered: [])
        XCTAssertEqual(outcome.status, .possiblyMissed, "没有送达记录只能标记可能漏报，不能虚报确定漏报")
        XCTAssertTrue(outcome.shouldRecord)
        XCTAssertNotEqual(outcome.status, .confirmedMissed)
    }

    func testUserClearedDeliveredNotificationsDoesNotCreateConfirmedMiss() {
        // 用户把通知清掉了：delivered 为空，只能「可能漏报」。
        let outcome = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                          nowMillis: now,
                                          delivered: [])
        XCTAssertEqual(outcome.status, .possiblyMissed)
        XCTAssertTrue(outcome.evidence.contains("可能已被清除"))
    }

    func testExplicitScheduleFailureIsConfirmedMissed() {
        let fail = mainEv(ok: false, kind: ScheduleFailureKind.capacityLimit.rawValue, recorded: expected - 60_000)
        let outcome = MissedAuditor.audit(entry: entry(evidence: fail), nowMillis: now, delivered: [])
        XCTAssertEqual(outcome.status, .confirmedMissed, "有明确未成功安排证据才可判定确定漏报")
        XCTAssertTrue(outcome.evidence.contains("未成功安排"))
        XCTAssertTrue(outcome.shouldRecord)
    }

    func testDeliveredEvidenceOverridesScheduleFailure() {
        // 即使上次记录有失败，但系统确实送达了 → 不是漏报。
        let fail = mainEv(ok: false, kind: "soundFileMissing")
        let outcome = MissedAuditor.audit(entry: entry(evidence: fail), nowMillis: now,
                                          delivered: [delivered(at: expected + 1_000)])
        XCTAssertEqual(outcome.status, .delivered)
    }

    func testDeliveredQueryUnavailableIsUnknown() {
        let outcome = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                          nowMillis: now,
                                          delivered: [],
                                          deliveredAvailable: false)
        XCTAssertEqual(outcome.status, .unknown)
        XCTAssertFalse(outcome.shouldRecord, "无法确认时不虚报漏报")
    }

    func testLaterDeliveredOccurrenceIsUnknown() {
        // 预期时刻附近无记录，但之后有同计划的送达记录（说明通道正常，本次无法确认）。
        let outcome = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                          nowMillis: now,
                                          delivered: [delivered(at: expected + 3_600_000)])
        XCTAssertEqual(outcome.status, .unknown)
        XCTAssertFalse(outcome.shouldRecord)
        XCTAssertTrue(outcome.evidence.contains("之后有主报时送达记录"))
    }

    func testQuietPeriodIsSkipped() {
        let outcome = MissedAuditor.audit(entry: entry(quiet: true), nowMillis: now, delivered: [])
        XCTAssertEqual(outcome.status, .skipped)
        XCTAssertFalse(outcome.shouldRecord)
    }

    func testNotDueYetIsOnTime() {
        let outcome = MissedAuditor.audit(entry: entry(expectedMillis: now - 60_000, quiet: false),
                                          nowMillis: now, delivered: [])
        XCTAssertEqual(outcome.status, .onTime)
        XCTAssertFalse(outcome.shouldRecord)
    }

    func testMissingExpectedFireIsUnknown() {
        let outcome = MissedAuditor.audit(entry: entry(expectedMillis: 0), nowMillis: now, delivered: [])
        XCTAssertEqual(outcome.status, .unknown)
        XCTAssertFalse(outcome.shouldRecord)
    }

    func testOtherItemDeliveryDoesNotCount() {
        let other = DeliveredChimeEvidence(identifier: "chime-main-2-daily", itemId: 2, kind: "main",
                                           deliveredAtMillis: expected + 1_000)
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [other])
        XCTAssertEqual(outcome.status, .possiblyMissed)
    }

    func testDeliveredMatchWindowBoundaries() {
        // 延后容忍 5 分钟：恰好在边界内算送达，超过边界不算。
        let inside = MissedAuditor.audit(entry: entry(), nowMillis: now,
                                         delivered: [delivered(at: expected + MissedAuditor.deliveredMatchLateMillis)])
        XCTAssertEqual(inside.status, .delivered)
        let outside = MissedAuditor.audit(entry: entry(), nowMillis: now,
                                          delivered: [delivered(at: expected + MissedAuditor.deliveredMatchLateMillis + 1)])
        XCTAssertEqual(outside.status, .unknown,
                       "边界外只有同一计划的后续送达记录：无法确认，不得判为确定漏报")
        // 提前 120 秒边界内算送达（提前提醒提前量上限）。
        let early = MissedAuditor.audit(entry: entry(), nowMillis: now,
                                        delivered: [delivered(at: expected - MissedAuditor.deliveredMatchEarlyMillis)])
        XCTAssertEqual(early.status, .delivered)
    }

    func testEvidenceItemIdParsedFromIdentifierWhenMissing() {
        let ev = DeliveredChimeEvidence(identifier: "chime-main-7-w3", itemId: nil, kind: nil,
                                        deliveredAtMillis: expected + 500)
        let outcome = MissedAuditor.audit(entry: entry(itemId: 7), nowMillis: now, delivered: [ev])
        XCTAssertEqual(outcome.status, .delivered)
    }

    // MARK: - 存储去重 / 清理

    private func makeDefaults() -> (UserDefaults, String) {
        let name = "MissedAuditTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return (d, name)
    }

    func testRepeatedAuditDoesNotDuplicateSameRecord() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let outcome = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [])
        MissedChimeStore.apply([outcome], nowMillis: now, d)
        MissedChimeStore.apply([outcome], nowMillis: now + 10_000, d)
        MissedChimeStore.apply([outcome], nowMillis: now + 20_000, d)
        let records = MissedChimeStore.records(d)
        XCTAssertEqual(records.count, 1, "同一计划同一预期时刻多次审计不得重复生成记录")
        XCTAssertEqual(records[0].status, .possibly)
    }

    func testPossiblyUpgradesToConfirmedWithoutDuplication() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let possible = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: true)),
                                           nowMillis: now, delivered: [])
        MissedChimeStore.apply([possible], nowMillis: now, d)
        let confirmed = MissedAuditor.audit(entry: entry(evidence: mainEv(ok: false, kind: "notAuthorized")),
                                            nowMillis: now + 1_000, delivered: [])
        MissedChimeStore.apply([confirmed], nowMillis: now + 1_000, d)
        let records = MissedChimeStore.records(d)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].status, .confirmed)
        // 反向不降级。
        MissedChimeStore.apply([possible], nowMillis: now + 2_000, d)
        XCTAssertEqual(MissedChimeStore.records(d)[0].status, .confirmed)
    }

    func testDeliveredOutcomeRemovesPreviousRecord() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let possible = MissedAuditor.audit(entry: entry(), nowMillis: now, delivered: [])
        MissedChimeStore.apply([possible], nowMillis: now, d)
        XCTAssertEqual(MissedChimeStore.records(d).count, 1)
        let delivered = MissedAuditOutcome(itemId: 1, scheduledAtMillis: expected, summary: "08:00（每天）",
                                           status: .delivered, evidence: "系统已送达通知")
        MissedChimeStore.apply([delivered], nowMillis: now + 1_000, d)
        XCTAssertTrue(MissedChimeStore.records(d).isEmpty, "确认已送达后应清除对应漏报记录")
    }

    func testRemoveRecordsWhenItemDeleted() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        MissedChimeStore.apply([MissedAuditor.audit(entry: entry(itemId: 1), nowMillis: now, delivered: [])], nowMillis: now, d)
        MissedChimeStore.apply([MissedAuditor.audit(entry: entry(itemId: 2), nowMillis: now, delivered: [])], nowMillis: now, d)
        XCTAssertEqual(MissedChimeStore.records(d).count, 2)
        MissedChimeStore.removeRecords(forItem: 1, d)
        XCTAssertEqual(MissedChimeStore.records(d).map(\.itemId), [2])
    }

    func testPruneKeepingRemovesDeletedItemsAndLegacyRecords() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        MissedChimeStore.apply([MissedAuditor.audit(entry: entry(itemId: 1), nowMillis: now, delivered: [])], nowMillis: now, d)
        MissedChimeStore.apply([MissedAuditor.audit(entry: entry(itemId: 9), nowMillis: now, delivered: [])], nowMillis: now, d)
        // 旧版本记录（无 itemId）会被解码为 -1。
        let legacyJSON = """
        [{"scheduledAtMillis":1000,"summary":"旧记录","capturedAtMillis":2000}]
        """.data(using: .utf8)!
        d.set(legacyJSON, forKey: "missed_chime_records_v1")
        let decoded = MissedChimeStore.records(d)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].itemId, -1)
        XCTAssertEqual(decoded[0].status, .possibly, "旧记录证据不足，不得冒充确定漏报")
        XCTAssertTrue(decoded[0].evidence.contains("legacy"))
        // prune 清掉无效 itemId。
        MissedChimeStore.pruneKeeping(validItemIds: [1, 2], d)
        XCTAssertTrue(MissedChimeStore.records(d).isEmpty)
    }

    func testMaxRecordsCap() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        for i in 0..<25 {
            let o = MissedAuditOutcome(itemId: Int64(i), scheduledAtMillis: expected + Int64(i) * 60_000,
                                       summary: "s\(i)", status: .possiblyMissed, evidence: "e")
            MissedChimeStore.apply([o], nowMillis: now, d)
        }
        XCTAssertEqual(MissedChimeStore.records(d).count, 20)
        XCTAssertEqual(MissedChimeStore.records(d).first?.itemId, 5)
    }

    func testScheduleEvidenceStoreRoundTripAndPrune() {
        let (d, name) = makeDefaults()
        defer { d.removePersistentDomain(forName: name) }
        let ev1 = ScheduleEvidence.mainInstance(itemId: 1, scheduledAtMillis: expected,
                                                timeZoneIdentifier: "Asia/Shanghai",
                                                succeeded: false, failureKind: "capacityLimit",
                                                recordedAtMillis: 123)
        let ev2 = ScheduleEvidence.mainInstance(itemId: 2, scheduledAtMillis: expected + 60_000,
                                                succeeded: true, failureKind: nil,
                                                recordedAtMillis: 456)
        ScheduleEvidenceStore.replaceAll(with: [ev1, ev2], d)
        XCTAssertEqual(ScheduleEvidenceStore.load(d), [ev1, ev2])
        ScheduleEvidenceStore.pruneKeeping(validItemIds: [2], d)
        XCTAssertEqual(ScheduleEvidenceStore.load(d), [ev2])
        ScheduleEvidenceStore.remove(itemId: 2, d)
        XCTAssertTrue(ScheduleEvidenceStore.load(d).isEmpty)
        ScheduleEvidenceStore.replaceAll(with: [ev1], d)
        ScheduleEvidenceStore.clear(d)
        XCTAssertTrue(ScheduleEvidenceStore.load(d).isEmpty)
        XCTAssertTrue(ScheduleEvidenceStore.loadLegacy(d).isEmpty)
    }
}
