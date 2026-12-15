import Foundation
import XCTest
@testable import BingJian

/// 只用本机 TCP、随机测试库与内存凭据；不读取真实 Keychain 或连接配置中的云服务。
private actor SyncBacklogProbe {
    var commands: [String] = []
    var photos: [String] = []
    var pulls = 0
    var failPath: String?
    var failureUsed = false

    init(failPath: String? = nil) { self.failPath = failPath }

    func response(_ request: LocalHTTPRequest) -> LocalHTTPResponse {
        if request.path == "/api/v1/capabilities" {
            return reply("{\"instance_id\":\"fixture-instance\",\"epoch\":\"fixture-epoch\"}")
        }
        if request.path.hasPrefix("/api/v1/fixture/") {
            if request.path == failPath, !failureUsed {
                failureUsed = true
                return reply("{\"code\":\"TEMPORARY\",\"message\":\"模拟短暂断网\",\"retryable\":true}", status: 503)
            }
            commands.append(request.path)
            return reply("{}")
        }
        if request.path == "/api/v1/media/upload-init" {
            let body = (try? JSONDecoder().decode(JSONObject.self, from: request.body)) ?? [:]
            photos.append(body.text("id"))
            return reply("{\"status\":\"ready\",\"received_size\":0}")
        }
        if request.path.hasPrefix("/api/v1/sync/pull") {
            pulls += 1
            return reply("{\"entities\":[],\"cursor\":\"fixture-cursor\",\"has_more\":false}")
        }
        return reply("{\"code\":\"UNEXPECTED_TEST_REQUEST\"}", status: 500)
    }

    private func reply(_ value: String, status: Int = 200) -> LocalHTTPResponse {
        LocalHTTPResponse(status: status, body: Data(value.utf8))
    }
}

private actor SyncBacklogGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        if !released { await withCheckedContinuation { continuation = $0 } }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private actor SyncRecordRecoveryProbe {
    let accepted: AppRecord
    var changeIDs: [String] = []
    init(accepted: AppRecord) { self.accepted = accepted }

    func response(_ request: LocalHTTPRequest) throws -> LocalHTTPResponse {
        var result: JSONValue
        switch request.path {
        case "/api/v1/capabilities":
            result = .object(["instance_id": .string("fixture-instance"), "epoch": .string("fixture-epoch")])
        case "/api/v1/sync/push":
            let body = try JSONDecoder().decode(JSONObject.self, from: request.body)
            let mutation = try XCTUnwrap(body.objects("changes").first)
            changeIDs.append(mutation.text("change_id"))
            let receipt: JSONObject = changeIDs.count == 1
                ? ["change_id": .string(mutation.text("change_id")), "status": .string("rejected"),
                   "message": .string("合成临时失败"), "retryable": .bool(true)]
                : ["change_id": .string(mutation.text("change_id")), "status": .string("accepted"),
                   "entity": .object(try Codec.object(accepted))]
            result = .object(["results": .array([.object(receipt)])])
        case let path where path.hasPrefix("/api/v1/sync/pull"):
            result = .object(["entities": .array([]), "cursor": .string("fixture-cursor"), "has_more": .bool(false)])
        default: return LocalHTTPResponse(status: 500, body: Data())
        }
        return LocalHTTPResponse(status: 200, body: try JSONEncoder().encode(result))
    }
}

private final class SyncBacklogSession {
    let api: APIClient
    private let defaults: UserDefaults
    private let name = "sync-backlog-" + UUID().uuidString.lowercased()

    init(port: UInt16) throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set("http://127.0.0.1:\(port)", forKey: "server_url")
        api = APIClient(defaults: defaults, persistCredentials: false)
    }

    deinit { defaults.removePersistentDomain(forName: name) }

    func prepare(_ store: LocalDatabase) async throws {
        try await api.setSession(SessionCredentials(accessToken: "fixture-access", refreshToken: "fixture-refresh",
            expiresIn: 3600, userId: "fixture-user", displayName: "测试", deviceId: "fixture-device",
            generation: 1, epoch: "fixture-epoch", instanceId: "fixture-instance"))
        try await store.setMetadata("bound_user", value: "fixture-instance:fixture-user")
        try await store.setMetadata("epoch", value: "fixture-epoch")
    }
}

final class SyncBacklogTests: XCTestCase {
    func testOnlyTransientErrorsScheduleBoundedAutomaticRetry() {
        XCTAssertTrue(AutomaticSyncRetry.permits(URLError(.timedOut)))
        XCTAssertTrue(AutomaticSyncRetry.permits(URLError(.notConnectedToInternet)))
        XCTAssertTrue(AutomaticSyncRetry.permits(APIError(code: "TEMPORARY", message: "", retryable: true)))
        for error in [URLError(.cancelled), URLError(.serverCertificateUntrusted), URLError(.badURL)] {
            XCTAssertFalse(AutomaticSyncRetry.permits(error))
        }
        for code in ["AUTH_REQUIRED", "ACCOUNT_CHANGED", "GENERATION_CHANGED", "SERVER_CHANGED", "VALIDATION_FAILED"] {
            XCTAssertFalse(AutomaticSyncRetry.permits(APIError(code: code, message: "")))
        }
        XCTAssertEqual(AutomaticSyncRetry.delay(afterFailures: 1), 5)
        XCTAssertGreaterThan(AutomaticSyncRetry.delay(afterFailures: 2), AutomaticSyncRetry.delay(afterFailures: 1))
        XCTAssertEqual(AutomaticSyncRetry.delay(afterFailures: 10_000), 300)
    }

    func testRetryableReceiptPreservesMutationAndUnresolvedVersionsUntilSuccessfulRetry() async throws {
        let fixture = try await LocalSQLiteFixture()
        let local = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 70))
        var remote = local; remote.version = 2; remote.payload = try Codec.object(WeightEntry(weightKg: 75))
        try await fixture.store.save(local, deviceId: "fixture-device")
        try await fixture.store.addConflict(entityId: local.id, remote: remote, message: "合成两端修改")
        let conflictingQueue = try fixture.texts("SELECT change_id||document FROM outbox WHERE state='conflict'")
        var incoming = try AppRecord(kind: "weight", day: "2026-11-20", value: WeightEntry(weightKg: 72))
        try await fixture.store.save(incoming, deviceId: "fixture-device")
        let pendingQueue = try fixture.texts("SELECT change_id||document FROM outbox WHERE state='pending'")
        incoming.version = 1
        let probe = SyncRecordRecoveryProbe(accepted: incoming)
        let server = try LocalHTTPTestServer(handler: { request in
            do { return try await probe.response(request) }
            catch { return LocalHTTPResponse(status: 500, body: Data()) }
        })
        defer { server.stop() }
        let session = try SyncBacklogSession(port: await server.start())
        try await session.prepare(fixture.store)
        let engine = SyncEngine(api: session.api, store: fixture.store)
        let first = try await engine.synchronize()
        XCTAssertTrue(first.hasRetryableFailure)
        XCTAssertEqual(first.failed, 1)
        XCTAssertEqual(try fixture.texts("SELECT change_id||document FROM outbox WHERE state='pending'"), pendingQueue)
        let second = try await engine.synchronize()
        XCTAssertFalse(second.hasRetryableFailure)
        XCTAssertEqual(second.uploaded, 1)
        let ids = await probe.changeIDs
        XCTAssertEqual(ids.count, 2); XCTAssertEqual(Set(ids).count, 1, "重试沿用幂等变更标识")
        XCTAssertEqual(try fixture.texts("SELECT change_id||document FROM outbox WHERE state='conflict'"), conflictingQueue)
        let preserved = try await fixture.store.conflict(local.id)
        XCTAssertEqual(preserved?.local.payload, local.payload)
        XCTAssertEqual(preserved?.remote, remote)
        let hasConflicts = try await fixture.store.hasRecordVersionConflicts()
        XCTAssertTrue(hasConflicts)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM records"), 2)
    }

    func testStaleVersionChoiceCannotOverwriteNewEditsAndExplicitMergeRemainsPossible() async throws {
        let fixture = try await LocalSQLiteFixture()
        var local = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 70))
        local.version = 1
        var remote = local; remote.version = 2; remote.payload = try Codec.object(WeightEntry(weightKg: 71))
        try await fixture.store.save(local, deviceId: "fixture-device")
        try await fixture.store.addConflict(entityId: local.id, remote: remote, message: "合成修改")
        let openedValue = try await fixture.store.conflict(local.id)
        let opened = try XCTUnwrap(openedValue)
        local.payload = try Codec.object(WeightEntry(weightKg: 72))
        try await fixture.store.save(local, deviceId: "fixture-device")
        let beforeRows = try fixture.texts("SELECT id||document FROM records")
        let beforeQueue = try fixture.texts("SELECT change_id||document||state FROM outbox ORDER BY change_id")
        for keepLocal in [false, true] {
            do { try await fixture.store.resolve(opened, keepLocal: keepLocal, deviceId: "fixture-device"); XCTFail("过期选择必须被拒绝") }
            catch { XCTAssertEqual((error as? APIError)?.code, "RECORD_VERSION_CHANGED") }
        }
        XCTAssertEqual(try fixture.texts("SELECT id||document FROM records"), beforeRows)
        XCTAssertEqual(try fixture.texts("SELECT change_id||document||state FROM outbox ORDER BY change_id"), beforeQueue)
        let updatedValue = try await fixture.store.conflict(local.id)
        let updated = try XCTUnwrap(updatedValue)
        remote.version = 3
        try await fixture.store.addConflict(entityId: local.id, remote: remote, message: "合成又一次修改")
        do { try await fixture.store.resolve(updated, keepLocal: false, deviceId: "fixture-device"); XCTFail("云端版本变化也不能静默覆盖") }
        catch { XCTAssertEqual((error as? APIError)?.code, "RECORD_VERSION_CHANGED") }
        let currentValue = try await fixture.store.conflict(local.id)
        var current = try XCTUnwrap(currentValue)
        let expected = current.local
        current.local.payload = try Codec.object(WeightEntry(weightKg: 73))
        try await fixture.store.resolve(current, keepLocal: true, deviceId: "fixture-device", expectedLocal: expected)
        let saved = try await fixture.store.record(local.id)
        XCTAssertEqual(saved?.decode(WeightEntry.self)?.weightKg, 73)
        XCTAssertEqual(saved?.version, 3)
        let hasConflicts = try await fixture.store.hasRecordVersionConflicts()
        XCTAssertFalse(hasConflicts)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(change_id) FROM outbox WHERE state='pending'"), 1)
    }

    func testPermanentRejectionRetainsRecordAndEditingCreatesFreshMutation() async throws {
        let fixture = try await LocalSQLiteFixture()
        var record = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 70))
        try await fixture.store.save(record, deviceId: "fixture-device")
        let first = try await fixture.store.nextBatch()
        let rejected = try XCTUnwrap(first.first)
        try await fixture.store.reject(changeId: rejected.changeId, message: "合成字段规则不通过", retryable: false)
        let automatic = try await fixture.store.nextBatch()
        XCTAssertTrue(automatic.isEmpty, "永久失败不能无限自动重试")
        let kept = try await fixture.store.record(record.id)
        XCTAssertEqual(kept?.payload, record.payload)
        record.payload = try Codec.object(WeightEntry(weightKg: 71))
        try await fixture.store.save(record, deviceId: "fixture-device")
        let edited = try await fixture.store.nextBatch()
        XCTAssertEqual(edited.count, 1)
        XCTAssertNotEqual(edited.first?.changeId, rejected.changeId)
        XCTAssertEqual(edited.first?.payload, record.payload)
    }

    func testLargeExecutionQueriesOnlyDecodeBoundedBodiesAndEligiblePhotos() async throws {
        let fixture = try await LocalSQLiteFixture()
        try fixture.execute("""
        WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM numbers WHERE n<99999)
        INSERT INTO commands(id,path,method,body,priority,created_at)
        SELECT printf('command-%06d',n),'/fixture/'||n,'POST',
               CASE WHEN n=99999 THEN '本批次之外的损坏正文' ELSE json_object('ordinal',n) END,
               n%3,'2026-11-19T00:00:00Z' FROM numbers
        """)
        let start = ContinuousClock.now
        let first = try await fixture.store.pendingCommands(limit: 100_000)
        print("十万命令中执行正文首批 \(first.count) 条：\(start.duration(to: .now))")
        XCTAssertEqual(first.count, 100)
        XCTAssertEqual(first.map { $0["body"]?.object?.number("ordinal") }, (0..<100).map { Double(2 + 3 * $0) })
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM commands"), 100_000)
        try fixture.plan("SELECT id,path,method,body,priority FROM commands ORDER BY priority DESC,created_at,id LIMIT 50", expectedIndex: "idx_commands_page")

        let shared = try AppRecord(kind: "meal", day: "2026-11-19", value: MealEntry(syncPhotos: true))
        let local = try AppRecord(kind: "meal", day: "2026-11-19", value: MealEntry(syncPhotos: false))
        try await fixture.store.save(shared, deviceId: "fixture-device", sync: false)
        try await fixture.store.save(local, deviceId: "fixture-device", sync: false)
        try fixture.execute("""
        WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM numbers WHERE n<99999)
        INSERT INTO media(id,meal_id,uploaded)
        SELECT printf('photo-%06d',n),CASE WHEN n%1000=0 THEN ? ELSE ? END,0 FROM numbers
        """, [shared.id, local.id])
        let photoStart = ContinuousClock.now
        let photos = try await fixture.store.pendingPhotos()
        print("十万照片中筛选可同步首批 \(photos.items.count) 条：\(photoStart.duration(to: .now))")
        XCTAssertEqual(photos.items.map(\.id), (0..<50).map { String(format: "photo-%06d", $0 * 1000) })
        let remainder = try await fixture.store.pendingPhotos(after: photos.nextCursor)
        XCTAssertEqual(remainder.items.map(\.id), (50..<100).map { String(format: "photo-%06d", $0 * 1000) })
        XCTAssertNil(remainder.nextCursor)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM media WHERE uploaded=0"), 100_000,
                       "筛选或翻页不得将未授权照片标为已上传或删除")
        try fixture.plan("SELECT m.id,m.meal_id FROM media m JOIN records r ON r.id=m.meal_id WHERE m.uploaded=0 AND m.id>'photo-050000' ORDER BY m.id LIMIT 51", expectedIndex: "idx_media_pending")
    }

    func testSnapshotReconciliationUsesBatchesAndPreservesDirtyRecordsAcrossRestart() async throws {
        let fixture = try await LocalSQLiteFixture()
        try fixture.execute("""
        WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM numbers WHERE n<99999)
        INSERT INTO records(id,kind,business_date,document)
        SELECT printf('removed-%06d',n),'weight','2026-11-19','{"version":1}' FROM numbers
        """)
        // 大量旧正文故意不含完整封套，核对只需要id/version，不能重新解码全库。
        var dirty = try AppRecord(kind: "weight", day: "2026-11-19", value: WeightEntry(weightKg: 70))
        dirty.version = 3
        let local = try AppRecord(kind: "weight", day: "2026-11-19", value: WeightEntry(weightKg: 71))
        let remote = try AppRecord(kind: "weight", day: "2026-11-19", value: WeightEntry(weightKg: 72))
        let abandoned = try AppRecord(kind: "weight", day: "2026-11-19", value: WeightEntry(weightKg: 73))
        try await fixture.store.save(dirty, deviceId: "fixture-device")
        try await fixture.store.save(local, deviceId: "fixture-device")
        let queues = try fixture.texts("SELECT change_id||document FROM outbox ORDER BY change_id")
        try await fixture.store.setMetadata("sync_cursor", value: "before-snapshot")
        try await fixture.store.beginSnapshot()
        try await fixture.store.applySnapshotPage([abandoned])
        let first = try await fixture.store.finishSnapshot(cursor: "must-not-commit", limit: 100_000)
        XCTAssertNotNil(first)
        let partialCursor = try await fixture.store.metadata("sync_cursor")
        XCTAssertEqual(partialCursor, "before-snapshot")
        XCTAssertGreaterThanOrEqual(try fixture.scalar("SELECT COUNT(id) FROM records"), 99_903,
                                    "一次核对的硬上限为100，不能在单次事务清理整库")

        // 模拟快照中途取消/重试：新集合不继承上一轮已见id。
        try await fixture.store.beginSnapshot()
        try await fixture.store.applySnapshotPage([remote])
        let cleanupStart = ContinuousClock.now
        var boundary: String?, batches = 0
        repeat {
            boundary = try await fixture.store.finishSnapshot(cursor: "complete-snapshot", after: boundary)
            batches += 1
            XCTAssertLessThan(batches, 1_010)
        } while boundary != nil
        print("十万旧记录快照核对 \(batches) 个有界事务：\(cleanupStart.duration(to: .now))")
        let finalCursor = try await fixture.store.metadata("sync_cursor")
        XCTAssertEqual(finalCursor, "complete-snapshot")
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM records"), 3)
        let retained = try await fixture.store.allRecords()
        XCTAssertEqual(Set(retained.map(\.id)), Set([dirty.id, local.id, remote.id]))
        XCTAssertEqual(try fixture.texts("SELECT change_id||document FROM outbox ORDER BY change_id"), queues,
                       "冲突可调整队列状态，但不能丢弃变更正文或替换幂等标识")
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(change_id) FROM outbox WHERE state='conflict'"), 1)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(change_id) FROM outbox WHERE state='pending'"), 1)
        let conflict = try await fixture.store.conflict(dirty.id)
        XCTAssertNotNil(conflict)
        XCTAssertNil(conflict?.remote)
        let localConflict = try await fixture.store.conflict(local.id)
        XCTAssertNil(localConflict, "从未上传的本地新增记录不应被当成服务器删除冲突")
    }

    func testCommandExecutionContinuesInPriorityOrderWithoutSkippingFailure() async throws {
        let fixture = try await LocalSQLiteFixture()
        try fixture.execute("""
        WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM numbers WHERE n<450)
        INSERT INTO commands(id,path,method,body,priority,created_at)
        SELECT printf('command-%06d',n),'fixture/'||n,'POST','{}',
               CASE WHEN n<10 THEN 100 ELSE 0 END,'2026-11-19T00:00:00Z' FROM numbers
        """)
        let probe = SyncBacklogProbe(failPath: "/api/v1/fixture/7")
        let server = try LocalHTTPTestServer(handler: { await probe.response($0) })
        defer { server.stop() }
        let session = try SyncBacklogSession(port: await server.start())
        try await session.prepare(fixture.store)
        let engine = SyncEngine(api: session.api, store: fixture.store)
        do { _ = try await engine.synchronize(); XCTFail("中途失败必须保留失败及其后的命令") }
        catch { XCTAssertEqual((error as? APIError)?.code, "TEMPORARY") }
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM commands"), 444)
        var calls = await probe.commands
        XCTAssertEqual(calls, (0..<7).map { "/api/v1/fixture/\($0)" })
        let earlyPulls = await probe.pulls
        XCTAssertEqual(earlyPulls, 0, "命令尚未完成时不得越过队列进入数据同步")

        let first = try await engine.synchronize()
        XCTAssertTrue(first.needsContinuation)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM commands"), 244)
        // 下一轮读取队首，刚加入的撤权优先于剩余普通命令。
        try await fixture.store.enqueueCommand(path: "fixture/new-revoke", method: "POST", body: [:], priority: 100)
        let second = try await engine.synchronize()
        XCTAssertTrue(second.needsContinuation)
        calls = await probe.commands
        XCTAssertEqual(calls[207], "/api/v1/fixture/new-revoke")
        let last = try await engine.synchronize()
        XCTAssertFalse(last.needsContinuation)
        calls = await probe.commands
        XCTAssertEqual(calls.filter { $0 != "/api/v1/fixture/new-revoke" }, (0...450).map { "/api/v1/fixture/\($0)" })
        XCTAssertEqual(Set(calls).count, 452)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM commands"), 0)
        let pulls = await probe.pulls
        XCTAssertEqual(pulls, 1)
    }

    func testPhotoExecutionContinuesPastMissingFilesWithoutDiscardingThem() async throws {
        let fixture = try await LocalSQLiteFixture()
        let meal = try AppRecord(kind: "meal", day: "2026-11-19", value: MealEntry(syncPhotos: true))
        try await fixture.store.save(meal, deviceId: "fixture-device", sync: false)
        try fixture.execute("""
        WITH RECURSIVE numbers(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM numbers WHERE n<200)
        INSERT INTO media(id,meal_id,uploaded) SELECT '00000000-0000-0000-0000-'||printf('%012d',n),?,0 FROM numbers
        """, [meal.id])
        let availablePhoto = "00000000-0000-0000-0000-000000000200"
        try await fixture.store.savePhoto(Data("fixture-photo".utf8), id: availablePhoto, mealId: meal.id)
        let probe = SyncBacklogProbe()
        let server = try LocalHTTPTestServer(handler: { await probe.response($0) })
        defer { server.stop() }
        let session = try SyncBacklogSession(port: await server.start())
        try await session.prepare(fixture.store)
        let engine = SyncEngine(api: session.api, store: fixture.store)
        let first = try await engine.synchronize()
        XCTAssertTrue(first.needsContinuation)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM media WHERE uploaded=0"), 201)
        let second = try await engine.synchronize()
        XCTAssertFalse(second.needsContinuation)
        let uploads = await probe.photos
        XCTAssertEqual(uploads, [availablePhoto], "缺文件条目不能让后面的可用照片永远得不到处理")
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM media WHERE uploaded=0"), 200)
        XCTAssertEqual(try fixture.scalar("SELECT COUNT(id) FROM media"), 201)
    }

    func testCancellationKeepsTheUnacknowledgedCommandAndBlocksAnotherIdentity() async throws {
        let fixture = try await LocalSQLiteFixture()
        try await fixture.store.enqueueCommand(path: "fixture/held", method: "POST", body: ["preserve": .bool(true)])
        let before = try fixture.texts("SELECT id||body FROM commands ORDER BY id")
        let received = expectation(description: "命令已经发送，服务器尚未确认")
        let gate = SyncBacklogGate(), probe = SyncBacklogProbe()
        let server = try LocalHTTPTestServer(handler: { request in
            if request.path == "/api/v1/fixture/held" { received.fulfill(); await gate.wait() }
            return await probe.response(request)
        })
        defer { server.stop(); Task { await gate.release() } }
        let session = try SyncBacklogSession(port: await server.start())
        try await session.prepare(fixture.store)
        let engine = SyncEngine(api: session.api, store: fixture.store)
        let operation = Task { try await engine.synchronize() }
        await fulfillment(of: [received], timeout: 5)
        operation.cancel()
        let result = await operation.result
        await gate.release()
        if case .success = result { XCTFail("已取消的同步不能报告完成") }
        XCTAssertEqual(try fixture.texts("SELECT id||body FROM commands ORDER BY id"), before)

        try await session.api.setSession(SessionCredentials(accessToken: "other-access", refreshToken: "other-refresh",
            expiresIn: 3600, userId: "another-user", displayName: "另一个账号", deviceId: "other-device",
            generation: 1, epoch: "fixture-epoch", instanceId: "fixture-instance"))
        do { _ = try await engine.synchronize(); XCTFail("旧数据库不能由新账号继续发送") }
        catch { XCTAssertEqual((error as? APIError)?.code, "ACCOUNT_CHANGED") }
        XCTAssertEqual(try fixture.texts("SELECT id||body FROM commands ORDER BY id"), before)
    }
}
