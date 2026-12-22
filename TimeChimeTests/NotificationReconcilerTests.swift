import XCTest
@testable import TimeChime

/// 对账执行器端到端纯逻辑测试（内存假后端模拟系统 pending 队列，手册 §2.4 / §4.3 场景）。
final class NotificationReconcilerTests: XCTestCase {

    /// 内存假后端：支持容量上限、静默丢弃（add 不报错但未保留）、添加报错、移除未生效。
    final class FakeBackend: PendingNotificationBackend {
        var store: [String: RequestFingerprint] = [:]
        var otherPending: Set<String> = []
        var soundFiles: Set<String> = ["c1.wav", "c2.wav", "p.wav"]
        /// 总容量（app-owned + otherPending）；超过时 add 被接受但不保留（模拟系统丢弃）。
        var capacity = Int.max
        var addErrors: [String: ScheduleFailureKind] = [:]
        var removeNoop: Set<String> = []
        var addCalls: [String] = []
        var removeCalls: [String] = []

        func existingFingerprints() async -> [String: RequestFingerprint] { store }

        func removePending(identifiers: [String]) async {
            removeCalls += identifiers
            for id in identifiers where !removeNoop.contains(id) {
                store.removeValue(forKey: id)
            }
        }

        func addRequest(_ request: PlannedChimeRequest) async -> ScheduleFailureKind? {
            addCalls.append(request.identifier)
            if let err = addErrors[request.identifier] { return err }
            // 已存在同 ID → 系统覆盖（不额外占容量）。
            let replacing = store.keys.contains(request.identifier)
            let currentCount = store.count + otherPending.count
            if !replacing && currentCount >= capacity {
                return nil // 不报错，但系统不保留 → 由对账后复核识别为容量限制
            }
            store[request.identifier] = request.fingerprint
            return nil
        }

        func pendingIdentifiers() async -> Set<String> { Set(store.keys).union(otherPending) }
        func totalPendingCount() async -> Int { store.count + otherPending.count }
        func soundFileExists(_ fileName: String) -> Bool { soundFiles.contains(fileName) }
    }

    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let anchor: Int64 = 1_797_854_400_000

    private func item(id: Int64 = 1, hour: Int = 8, minute: Int = 0, label: String = "",
                      days: Int = ChimeItem.allDaysMask) -> ChimeItem {
        ChimeItem(id: id, hour: hour, minute: minute, label: label, daysOfWeek: days)
    }

    private func desired(_ items: [(ChimeItem, String)], prelude: String? = nil, lead: Int = 0,
                         quiet: QuietConfig = .disabled, fixedZone: TimeZone? = nil) -> [PlannedChimeRequest] {
        var sounds: [Int64: String] = [:]
        for (i, s) in items { sounds[i.id] = s }
        return ChimeNotificationPlanner.desiredRequests(items: items.map(\.0), soundFileNames: sounds,
                                                        preludeSoundFileName: prelude, leadSeconds: lead,
                                                        quiet: quiet, fixedZone: fixedZone)
    }

    // MARK: - 基本对账

    func testInitialScheduleAddsAllMissingRequests() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let reqs = desired([(item(id: 1), "c1.wav")], prelude: "p.wav", lead: 60)
        XCTAssertEqual(reqs.count, 2)

        let report = await reconciler.reconcile(desired: reqs)
        XCTAssertEqual(report.desiredCount, 2)
        XCTAssertEqual(report.addedCount, 2)
        XCTAssertEqual(report.removedCount, 0)
        XCTAssertEqual(report.unchangedCount, 0)
        XCTAssertEqual(report.pendingAfter, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(report.isFullyScheduled)
        XCTAssertEqual(Set(backend.store.keys), ["chime-main-1-daily", "chime-pre-1-daily"])
        XCTAssertEqual(backend.removeCalls, [])
    }

    func testUnchangedPlanDoesNothing() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let reqs = desired([(item(id: 1), "c1.wav")], prelude: "p.wav", lead: 60)
        _ = await reconciler.reconcile(desired: reqs)

        backend.addCalls.removeAll()
        backend.removeCalls.removeAll()
        let report = await reconciler.reconcile(desired: reqs)
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(report.removedCount, 0)
        XCTAssertEqual(report.unchangedCount, 2)
        XCTAssertTrue(backend.addCalls.isEmpty, "未变化不得重复 add")
        XCTAssertTrue(backend.removeCalls.isEmpty, "未变化不得误删")
    }

    // MARK: - 手册 §2.4 场景

    func testWeekdaysAfterEveryDayRemovesOld() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        // 原来每天（每日重复 1 主 + 1 提前）。
        let old = desired([(item(id: 1), "c1.wav")], prelude: "p.wav", lead: 60)
        _ = await reconciler.reconcile(desired: old)
        XCTAssertEqual(backend.store.count, 2)

        // 改为周一至周五。
        let new = desired([(item(id: 1, days: ChimeItem.weekdayMask), "c1.wav")], prelude: "p.wav", lead: 60)
        XCTAssertEqual(new.count, 10)
        let report = await reconciler.reconcile(desired: new)
        XCTAssertEqual(report.removedCount, 2)
        XCTAssertEqual(report.addedCount, 10)
        XCTAssertEqual(report.pendingAfter, 10)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertNil(backend.store["chime-main-1-daily"], "旧每日请求必须已被移除")
        XCTAssertNil(backend.store["chime-pre-1-daily"])
        XCTAssertNotNil(backend.store["chime-main-1-w5"])
        XCTAssertNil(backend.store["chime-main-1-w6"], "周六不应有请求")
        XCTAssertNil(backend.store["chime-main-1-w7"], "周日不应有请求")
    }

    func testWeekdaysToWeekendOnly() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let weekdays = desired([(item(id: 1, days: ChimeItem.weekdayMask), "c1.wav")])
        _ = await reconciler.reconcile(desired: weekdays)
        XCTAssertEqual(backend.store.count, 5)

        let weekend = desired([(item(id: 1, days: ChimeItem.weekendMask), "c1.wav")])
        let report = await reconciler.reconcile(desired: weekend)
        XCTAssertEqual(report.removedCount, 5)
        XCTAssertEqual(report.addedCount, 2)
        XCTAssertEqual(Set(backend.store.keys), ["chime-main-1-w6", "chime-main-1-w7"])
    }

    func testPreludeToggleOffRemovesAllPreludeRequests() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let on = desired([(item(id: 1, days: ChimeItem.weekdayMask), "c1.wav")], prelude: "p.wav", lead: 30)
        _ = await reconciler.reconcile(desired: on)
        XCTAssertEqual(backend.store.count, 10)

        let off = desired([(item(id: 1, days: ChimeItem.weekdayMask), "c1.wav")], prelude: nil, lead: 0)
        backend.addCalls.removeAll()
        let report = await reconciler.reconcile(desired: off)
        XCTAssertEqual(report.removedCount, 5)
        XCTAssertEqual(report.addedCount, 0, "主报时不变，不重建")
        XCTAssertEqual(report.unchangedCount, 5)
        XCTAssertTrue(backend.store.keys.allSatisfy { !$0.hasPrefix("chime-pre-") }, "旧 prelude 必须全部消失")
        XCTAssertEqual(backend.addCalls, [])
    }

    func testQuietOnRemovesNotificationsAndQuietOffRestores() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let night = item(id: 1, hour: 23, minute: 0)
        let normal = desired([(night, "c1.wav")], prelude: "p.wav", lead: 60)
        _ = await reconciler.reconcile(desired: normal)
        XCTAssertEqual(backend.store.count, 2)

        let quiet = QuietConfig(enabled: true, startMinute: 21 * 60, endMinute: 6 * 60)
        let sleeping = desired([(night, "c1.wav")], prelude: "p.wav", lead: 60, quiet: quiet)
        let offReport = await reconciler.reconcile(desired: sleeping)
        XCTAssertTrue(sleeping.isEmpty)
        XCTAssertEqual(offReport.removedCount, 2)
        XCTAssertEqual(offReport.addedCount, 0)
        XCTAssertTrue(backend.store.isEmpty, "开启静默后静默范围内旧通知必须被清除")

        // 关闭静默后重新安排。
        let restored = await reconciler.reconcile(desired: normal)
        XCTAssertEqual(restored.addedCount, 2)
        XCTAssertEqual(backend.store.count, 2)
    }

    func testTimeChangeRemovesOldAndAddsNew() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        _ = await reconciler.reconcile(desired: desired([(item(id: 1, hour: 8, minute: 0), "c1.wav")]))

        backend.removeCalls.removeAll()
        backend.addCalls.removeAll()
        let report = await reconciler.reconcile(desired: desired([(item(id: 1, hour: 9, minute: 15), "c1.wav")]))
        XCTAssertEqual(backend.removeCalls, ["chime-main-1-daily"], "同 ID 旧时间必须先移除")
        XCTAssertEqual(backend.addCalls, ["chime-main-1-daily"])
        XCTAssertEqual(report.removedCount, 1)
        XCTAssertEqual(report.addedCount, 1)
        XCTAssertEqual(backend.store["chime-main-1-daily"]?.hour, 9)
        XCTAssertEqual(backend.store["chime-main-1-daily"]?.minute, 15)
    }

    func testDeleteItemRemovesItsRequestsOnly() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let a = item(id: 1, hour: 8, minute: 0)
        let b = item(id: 2, hour: 9, minute: 0)
        _ = await reconciler.reconcile(desired: desired([(a, "c1.wav"), (b, "c2.wav")], prelude: "p.wav", lead: 60))
        XCTAssertEqual(backend.store.count, 4)

        let report = await reconciler.reconcile(desired: desired([(b, "c2.wav")], prelude: "p.wav", lead: 60))
        XCTAssertEqual(report.removedCount, 2)
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(Set(backend.store.keys), ["chime-main-2-daily", "chime-pre-2-daily"])
    }

    func testUpdatePlanADoesNotAffectPlanB() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let aOld = item(id: 1, hour: 8, minute: 0, label: "旧")
        let aNew = item(id: 1, hour: 8, minute: 0, label: "新")
        let b = item(id: 2, hour: 9, minute: 0)
        _ = await reconciler.reconcile(desired: desired([(aOld, "c1.wav"), (b, "c2.wav")]))

        backend.addCalls.removeAll()
        backend.removeCalls.removeAll()
        let report = await reconciler.reconcile(desired: desired([(aNew, "c1.wav"), (b, "c2.wav")]))
        XCTAssertEqual(backend.removeCalls, ["chime-main-1-daily"])
        XCTAssertEqual(backend.addCalls, ["chime-main-1-daily"])
        XCTAssertEqual(report.unchangedCount, 1)
        XCTAssertEqual(backend.store["chime-main-2-daily"]?.body, "到点了，09:00", "B 计划完全不受影响")
    }

    // MARK: - 失败分类与不虚报成功（手册 §2.2.9 / §4.2）

    func testSoundFileMissingFailsAndFlagsItem() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let reqs = desired([(item(id: 1), "missing.wav")])
        let report = await reconciler.reconcile(desired: reqs)
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.failures[0].kind, .soundFileMissing)
        XCTAssertEqual(report.failures[0].itemId, 1)
        XCTAssertEqual(report.failedItemIds, [1])
        XCTAssertFalse(report.isFullyScheduled)
        XCTAssertTrue(backend.addCalls.isEmpty, "声音文件缺失不应调用系统 add")
        XCTAssertTrue(report.summaryText().contains("失败 1 项"))
        XCTAssertTrue(report.summaryText().contains("声音文件"))
    }

    func testNotAuthorizedErrorClassified() async {
        let backend = FakeBackend()
        backend.addErrors["chime-main-1-daily"] = .notAuthorized
        let reconciler = NotificationReconciler(backend: backend)
        let report = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav")]))
        XCTAssertEqual(report.failures.first?.kind, .notAuthorized)
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(report.scheduledCount, 0)
        XCTAssertTrue(report.summaryText().contains("通知权限不足"))
        XCTAssertTrue(report.summaryText().contains("已安排 0/1 项"))
    }

    func testAPIErrorUnknownClassifiedWithDetail() async {
        let backend = FakeBackend()
        backend.addErrors["chime-main-1-daily"] = .unknown
        let reconciler = NotificationReconciler(backend: backend)
        let report = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav")]))
        XCTAssertEqual(report.failures.first?.kind, .unknown)
        XCTAssertTrue(report.summaryText().contains("未知错误"))
    }

    func testCapacityLimitDetectedWhenSystemSilentlyDrops() async {
        let backend = FakeBackend()
        backend.capacity = 2
        let reconciler = NotificationReconciler(backend: backend)
        // 两条计划各 1 主 1 提前 = 4 个请求，容量只有 2。
        let reqs = desired([(item(id: 1), "c1.wav"), (item(id: 2, hour: 9), "c2.wav")], prelude: "p.wav", lead: 60)
        XCTAssertEqual(reqs.count, 4)
        let report = await reconciler.reconcile(desired: reqs)
        XCTAssertEqual(report.addedCount, 2)
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertTrue(report.failures.allSatisfy { $0.kind == .capacityLimit })
        XCTAssertEqual(report.failedItemIds, [2], "第二条计划未成功必须被标记")
        XCTAssertTrue(report.summaryText().contains("系统容量"))
        XCTAssertTrue(report.summaryText().contains("已安排 2/4 项"))
    }

    func testStaleRemovalNotEffectiveIsReported() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        _ = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav")]))
        backend.removeNoop = ["chime-main-1-daily"]
        let report = await reconciler.reconcile(desired: [])
        XCTAssertEqual(report.removedCount, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.failures[0].kind, .identifierConflict)
        XCTAssertEqual(report.failures[0].itemId, 1)
        XCTAssertTrue(report.summaryText().contains("移除未生效"))
    }

    func testExtraRenderFailuresMergedIntoReport() async {
        let backend = FakeBackend()
        let reconciler = NotificationReconciler(backend: backend)
        let extra = [ScheduleFailure(identifier: "", itemId: 9, kind: .soundFileMissing,
                                     detail: "「10:00」语音渲染失败，未安排报时")]
        let report = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav")]), extraFailures: extra)
        XCTAssertEqual(report.addedCount, 1)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.failedItemIds, [9], "渲染失败的条目同样不能被显示为已成功启用")
        XCTAssertFalse(report.isFullyScheduled)
    }

    // MARK: - 96 点 × 提前提醒压力（容量 64 模拟）

    func test96PointStressWith64CapacityNoSilentLoss() async {
        let backend = FakeBackend()
        backend.capacity = 64
        backend.otherPending = Set((0..<3).map { "system-other-\($0)" })
        let reconciler = NotificationReconciler(backend: backend)

        let times = ChimeTimeMath.generateBulkTimes(startMinute: 0, endMinute: 23 * 60 + 59, intervalMinutes: 15)
        XCTAssertEqual(times.count, 96)
        let all = times.enumerated().map { entry in
            ChimeItem(id: Int64(entry.offset + 1), hour: entry.element.0,
                      minute: entry.element.1, daysOfWeek: ChimeItem.allDaysMask)
        }
        var pairs: [(ChimeItem, String)] = []
        for i in all {
            let name = i.id <= 32 ? "c1.wav" : "c2.wav"
            pairs.append((i, name))
        }
        let reqs = desired(pairs, prelude: "p.wav", lead: 60)
        XCTAssertEqual(reqs.count, 192, "96 点 × (主 + 提前)")

        let report = await reconciler.reconcile(desired: reqs)
        // 系统已有 3 条其他通知，剩余 61 个容量：前 30 条计划完整（60 个请求），第 31 条只成功 1 个。
        XCTAssertEqual(report.pendingAfter, 64)
        XCTAssertEqual(report.addedCount, 61)
        XCTAssertEqual(report.failures.count, 131)
        XCTAssertTrue(report.failures.allSatisfy { $0.kind == .capacityLimit })
        XCTAssertTrue(report.failedItemIds.count >= 65, "未成功安排的条目必须全部被标记，不能静默丢失")
        XCTAssertTrue(report.scheduledCount + report.failures.count == report.desiredCount,
                      "已安排 + 失败 必须等于目标总数，不允许出现未追踪的静默丢弃")
        XCTAssertTrue(report.summaryText().contains("已安排 61/192 项"))
        // 其他系统通知未被触碰。
        let pendingNow = await backend.pendingIdentifiers()
        XCTAssertTrue(backend.otherPending.isSubset(of: pendingNow))
    }

    func testEditOrDeleteFreesCapacityForReschedule() async {
        let backend = FakeBackend()
        backend.capacity = 4
        let reconciler = NotificationReconciler(backend: backend)
        // 填满 4 个（2 条计划 × 主+提前）。
        let full = desired([(item(id: 1), "c1.wav"), (item(id: 2, hour: 9), "c2.wav")], prelude: "p.wav", lead: 60)
        let first = await reconciler.reconcile(desired: full)
        XCTAssertTrue(first.failures.isEmpty)
        // 删除一条后腾出 2 个容量，可新增另一条。
        _ = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav")], prelude: "p.wav", lead: 60))
        let addNew = await reconciler.reconcile(desired: desired([(item(id: 1), "c1.wav"), (item(id: 3, hour: 10), "c1.wav")],
                                                                prelude: "p.wav", lead: 60))
        XCTAssertEqual(addNew.addedCount, 2)
        XCTAssertTrue(addNew.failures.isEmpty, "释放容量后重新安排应全部成功")
    }
}
