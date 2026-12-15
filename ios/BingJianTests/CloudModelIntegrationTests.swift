import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif
@testable import BingJian

/// URLSession仍走真实APIClient；仅此测试显式注入协议，所有响应均为合成夹具。
private final class CloudModelHTTPFixture: @unchecked Sendable {
    let host = "cloud-model-" + UUID().uuidString.lowercased() + ".invalid"
    let instance = "fixture-" + UUID().uuidString.lowercased()
    private let lock = NSLock()
    private var user = "basic"
    private var svip = false
    private var consent = true
    private var revision = 1
    private var failedRights = false
    private var deniedRights = false
    private var failedRevocation = false
    private var failedPreferences = false
    private var aiAllowed = true
    private var reportedTier: String?
    private var validity = Date().addingTimeInterval(3600)
    private var rightsDelay: TimeInterval = 0
    private var paths: [String] = []
    private var remainingSyncFailures = 0
    private var deletionDelay: TimeInterval = 0
    var url: URL { URL(string: "https://" + host)! }

    func setSVIP(_ allowed: Bool) { lock.lock(); svip = allowed; lock.unlock() }
    func failRights(_ failed: Bool) { lock.lock(); failedRights = failed; lock.unlock() }
    func denyRights(_ denied: Bool) { lock.lock(); deniedRights = denied; lock.unlock() }
    func failRevocation(_ failed: Bool) { lock.lock(); failedRevocation = failed; lock.unlock() }
    func failPreferences(_ failed: Bool) { lock.lock(); failedPreferences = failed; lock.unlock() }
    func setAIAllowed(_ allowed: Bool) { lock.lock(); aiAllowed = allowed; lock.unlock() }
    func reportTier(_ tier: String?) { lock.lock(); reportedTier = tier; lock.unlock() }
    func setValidity(_ seconds: TimeInterval) { lock.lock(); validity = Date().addingTimeInterval(seconds); lock.unlock() }
    func delayRights(_ seconds: TimeInterval) { lock.lock(); rightsDelay = seconds; lock.unlock() }
    func requestedPaths() -> [String] { lock.lock(); defer { lock.unlock() }; return paths }
    func failNextSyncs(_ count: Int) { lock.lock(); remainingSyncFailures = count; lock.unlock() }
    func delayDeletion(_ seconds: TimeInterval) { lock.lock(); deletionDelay = seconds; lock.unlock() }

    func response(_ request: URLRequest) -> (Int, Data) {
        lock.lock(); defer { lock.unlock() }
        let path = request.url?.path ?? ""
        paths.append(path)
        let body = (try? JSONDecoder().decode(JSONObject.self, from: bodyData(request))) ?? [:]
        func result(_ value: JSONValue, status: Int = 200) -> (Int, Data) {
            (status, (try? JSONEncoder().encode(value)) ?? Data())
        }
        func failure(_ code: String) -> (Int, Data) {
            result(.object(["code": .string(code), "message": .string("测试服务暂不可用")]), status: 503)
        }
        switch path {
        case "/api/v1/health": return result(.object(["fixture": .bool(true)]))
        case "/api/v1/app/config": return result(.object(["deployment_mode": .string("cloud")]))
        case "/api/v1/auth/login":
            let name = body.text("username")
            user = name.hasPrefix("svip") ? "svip" : name.hasPrefix("second") ? "second" : "basic"
            svip = user == "svip"
            let credentials = SessionCredentials(accessToken: "fixture-access-" + user, refreshToken: "fixture-refresh-" + user,
                expiresIn: 3600, userId: user, displayName: "合成测试账号", deviceId: body.text("device_id"),
                generation: 1, epoch: "fixture-epoch", instanceId: instance)
            return (200, (try? Codec.encoder().encode(credentials)) ?? Data())
        case "/api/v1/identity/bind", "/api/v1/auth/logout": return result(.object([:]))
        case "/api/v1/account/data":
            let delay = deletionDelay
            lock.unlock(); Thread.sleep(forTimeInterval: delay); lock.lock()
            return result(.object(["id": body["request_key"] ?? .null, "receipt": body["receipt_secret"] ?? .null]))
        case "/api/v1/capabilities":
            if remainingSyncFailures > 0 {
                remainingSyncFailures -= 1
                return result(.object(["code": .string("TEMPORARY"), "message": .string("合成超时"),
                    "retryable": .bool(true)]), status: 503)
            }
            return result(.object(["instance_id": .string(instance), "deployment_mode": .string("cloud"), "epoch": .string("fixture-epoch")]))
        case "/api/v1/sync/pull":
            return result(.object(["entities": .array([]), "cursor": .string("fixture-cursor"), "has_more": .bool(false)]))
        case "/api/v1/sync/push":
            let receipts = body.objects("changes").map { mutation -> JSONValue in
                var entity = mutation
                entity["id"] = mutation["entity_id"]
                entity["version"] = .number((mutation.number("base_version") ?? 0) + 1)
                entity["updated_at"] = .string(TimeFormat.iso())
                entity["device_id"] = .string("fixture-device")
                return .object(["change_id": mutation["change_id"] ?? .null, "status": .string("accepted"), "entity": .object(entity)])
            }
            return result(.object(["results": .array(receipts)]))
        case "/api/v1/challenges": return result(.array([]))
        case "/api/v1/me": return result(.object(["user_id": .string(user), "email": .string(user + "@example.invalid")]))
        case "/api/v1/me/entitlements":
            if rightsDelay > 0 { Thread.sleep(forTimeInterval: rightsDelay) }
            if deniedRights { return result(.object(["code": .string("DEVICE_REVOKED"), "message": .string("设备已撤销")]), status: 403) }
            if failedRights { return failure("TEMPORARY") }
            return result(.object(["tier": .string(reportedTier ?? (svip ? "svip" : "basic")), "ai_food_recognition": .bool(svip && aiAllowed),
                "server_time": .string(TimeFormat.iso()), "valid_until": .string(TimeFormat.iso(validity))]))
        case "/api/v1/me/ai-consent":
            if request.httpMethod == "PUT" {
                if !body.flag("allowed"), failedRevocation { return failure("TEMPORARY") }
                consent = body.flag("allowed"); revision += 1
            }
            return result(.object(["allowed": .bool(consent), "revision": .number(Double(revision)), "provider_revision": .number(1)]))
        case "/api/v1/me/ai-preferences":
            if failedPreferences { return failure("TEMPORARY") }
            guard svip else { return failure("UNEXPECTED_BASIC_AI_REQUEST") }
            return result(.object(["model_id": .string("fixture-model"), "provider_revision": .number(1),
                "provider_name": .string("合成模型"), "models": .array([.object(["id": .string("fixture-model"), "name": .string("合成模型")])])]))
        default: return failure("UNEXPECTED_TEST_REQUEST")
        }
    }

    private func bodyData(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= 1024 * 1024 {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}

private final class CloudModelTestProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [String: CloudModelHTTPFixture] = [:]
    static func install(_ fixture: CloudModelHTTPFixture) { lock.lock(); fixtures[fixture.host] = fixture; lock.unlock() }
    static func remove(_ fixture: CloudModelHTTPFixture) { lock.lock(); fixtures[fixture.host] = nil; lock.unlock() }
    private static func fixture(_ request: URLRequest) -> CloudModelHTTPFixture? {
        lock.lock(); defer { lock.unlock() }; return fixtures[request.url?.host ?? ""]
    }
    override class func canInit(with request: URLRequest) -> Bool { fixture(request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let fixture = Self.fixture(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let (status, data) = fixture.response(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class CloudModelIntegrationTests: XCTestCase {
    func testExplicitSessionInjectionUsesOnlySyntheticResponses() async throws {
        let fixture = CloudModelHTTPFixture()
        CloudModelTestProtocol.install(fixture)
        defer { CloudModelTestProtocol.remove(fixture) }
        let name = "cloud-protocol-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(fixture.url.absoluteString, forKey: "server_url")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudModelTestProtocol.self]
        let api = APIClient(defaults: defaults, persistCredentials: false, sessionConfiguration: configuration)
        let result = try await api.send("health", authenticated: false)
        XCTAssertTrue(result.object?.flag("fixture") == true)
        XCTAssertEqual(fixture.requestedPaths(), ["/api/v1/health"])
    }

    #if os(iOS)
    @MainActor
    func testLoginReturnsBeforeQueuedRecordsUpload() async throws {
        try await withModel { model, fixture, _ in
            let store = try model.requireStore()
            let record = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 72))
            try await store.setMetadata("epoch", value: "fixture-epoch")
            try await store.save(record, deviceId: model.deviceId)
            model.syncEnabled = true
            defer { model.syncEnabled = false }
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "",
                emailCode: "", register: false, mergeLocal: true, acceptedRulesVersion: nil)
            XCTAssertNotNil(model.session)
            XCTAssertFalse(fixture.requestedPaths().contains("/api/v1/sync/push"), "登录应在积压记录上传之前完成")
            for _ in 0..<50 {
                if try await store.pendingCount() == 0, !model.syncing { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let pending = try await store.pendingCount()
            XCTAssertEqual(pending, 0)
            XCTAssertTrue(fixture.requestedPaths().contains("/api/v1/sync/push"))
            XCTAssertNil(model.errorMessage)
        }
    }

    @MainActor
    func testPendingDeletionCannotQueryReceiptOrClearSessionAfterAccountChanges() async throws {
        try await withModel { model, fixture, api in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            let store = try model.requireStore(), original = try XCTUnwrap(model.session)
            let namespace = await store.directory.lastPathComponent
            let key = "pending_delete:" + namespace
            let request: JSONObject = ["user_id": .string(original.userId), "instance_id": .string(original.instanceId),
                "server_url": .string(model.serverURL), "path": .string("account/data"),
                "body": .object(["password": .string("synthetic-deletion-password"), "request_key": .string(UUID().uuidString),
                                  "receipt_secret": .string("synthetic-deletion-receipt")])]
            let saved = try JSONEncoder().encode(request)
            try KeychainStore.save(saved, key: key)
            defer { KeychainStore.delete(key); model.deletionPending = false }
            model.deletionPending = true
            fixture.delayDeletion(0.5)
            let deletion = Task { try await model.processPendingDeletion() }
            for _ in 0..<100 {
                if fixture.requestedPaths().contains("/api/v1/account/data") { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(fixture.requestedPaths().contains("/api/v1/account/data"))
            var replacement = original
            replacement.userId = "second"; replacement.deviceId = "second-device"
            replacement.accessToken = "synthetic-second-access"; replacement.refreshToken = "synthetic-second-refresh"
            try await api.setSession(replacement)
            model.session = replacement
            do { try await deletion.value; XCTFail("旧账号删除响应必须被丢弃") }
            catch { XCTAssertEqual((error as? APIError)?.code, "SESSION_CHANGED") }
            let current = await api.currentSession()
            XCTAssertEqual(current?.userId, "second"); XCTAssertEqual(model.session?.userId, "second")
            XCTAssertFalse(fixture.requestedPaths().contains { $0.hasPrefix("/api/v1/data/deletions/") }, "旧删除回执secret不得向新身份发请求")
            XCTAssertEqual(KeychainStore.read(key), saved, "旧账号待确认请求保留，不能当成新账号已删除")
            XCTAssertTrue(model.deletionPending)
        }
    }

    @MainActor
    func testAutomaticSyncFailureIsSilentAndRecoversWithoutDiscardingConflicts() async throws {
        try await withModel { model, fixture, _ in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            let store = try model.requireStore()
            try await store.setMetadata("epoch", value: "fixture-epoch")
            let local = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 70))
            var remote = local; remote.version = 2; remote.payload = try Codec.object(WeightEntry(weightKg: 72))
            try await store.save(local, deviceId: model.deviceId)
            try await store.addConflict(entityId: local.id, remote: remote, message: "合成版本差异")
            fixture.failNextSyncs(1)
            model.notice = nil; model.errorMessage = nil
            model.syncEnabled = true
            defer { model.syncEnabled = false }
            await model.sync()
            XCTAssertNil(model.errorMessage); XCTAssertNil(model.notice)
            XCTAssertTrue(model.hasRecordVersionConflicts)
            let attempts = fixture.requestedPaths().filter { $0 == "/api/v1/capabilities" }.count
            // 继续下拉/保存不能绕过退避，也不应让页面等候网络请求。
            model.requestBackgroundSync()
            await model.sync()
            XCTAssertEqual(fixture.requestedPaths().filter { $0 == "/api/v1/capabilities" }.count, attempts)
            for _ in 0..<80 {
                if fixture.requestedPaths().contains("/api/v1/sync/pull"), !model.syncing { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(fixture.requestedPaths().contains("/api/v1/sync/pull"), "五秒退避后应自动恢复，无需诊断页重试按钮")
            XCTAssertNil(model.errorMessage); XCTAssertNil(model.notice)
            XCTAssertTrue(model.hasRecordVersionConflicts)
            let versions = try await store.conflict(local.id)
            XCTAssertEqual(versions?.local.payload, local.payload)
            XCTAssertEqual(versions?.remote, remote)
            let pending = try await store.pendingCount()
            XCTAssertEqual(pending, 1)
        }
    }

    @MainActor
    func testDisablingSyncCancelsScheduledRetryWithoutDeletingLocalData() async throws {
        try await withModel { model, fixture, _ in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            let store = try model.requireStore()
            let record = try AppRecord(kind: "weight", day: "2026-11-21", value: WeightEntry(weightKg: 70))
            try await store.setMetadata("epoch", value: "fixture-epoch")
            try await store.save(record, deviceId: model.deviceId)
            fixture.failNextSyncs(10)
            model.notice = nil; model.errorMessage = nil
            model.syncEnabled = true
            defer { model.syncEnabled = false }
            await model.sync()
            let requests = fixture.requestedPaths().count
            model.syncEnabled = false
            try await Task.sleep(for: .milliseconds(5_200))
            XCTAssertEqual(fixture.requestedPaths().count, requests, "撤销上传许可后不能继续隐形重试")
            let current = try await store.record(record.id), pending = try await store.pendingCount()
            XCTAssertEqual(current?.payload, record.payload); XCTAssertEqual(pending, 1)
            XCTAssertNil(model.notice); XCTAssertNil(model.errorMessage)
            fixture.failNextSyncs(0)
            model.syncEnabled = true
            // 只重新授权，不手动调用sync，也不切换前后台，旧积压应自行补传。
            for _ in 0..<40 {
                if try await store.pendingCount() == 0, !model.syncing { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let uploaded = try await store.record(record.id), remaining = try await store.pendingCount()
            XCTAssertEqual(remaining, 0)
            XCTAssertEqual(uploaded?.payload, record.payload)
            XCTAssertEqual(uploaded?.version, 1)
            XCTAssertTrue(fixture.requestedPaths().contains("/api/v1/sync/push"))
            XCTAssertNil(model.notice); XCTAssertNil(model.errorMessage)
        }
    }

    @MainActor
    func testActualModelClosesBasicAndFailedEntitlementsAndIsolatesAccounts() async throws {
        try await withModel { model, fixture, _ in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertTrue(model.cloudReady)
            XCTAssertEqual(model.session?.userId, "basic")
            XCTAssertFalse(model.canUseAI)
            XCTAssertFalse(fixture.requestedPaths().contains("/api/v1/me/ai-preferences"))
            let meal = try AppRecord(kind: "meal", day: TimeFormat.day(), value: MealEntry(photoIds: [UUID().uuidString.lowercased()]))
            for mode in ["device", "server"] {
                model.aiMode = mode; model.aiConfiguration.execution = "direct"
                do { _ = try await model.recognize(record: meal); XCTFail("普通账号不得进入任何AI实现") }
                catch { XCTAssertEqual((error as? APIError)?.code, "SVIP_REQUIRED") }
            }
            try await model.recordWeight(70, unit: .kg, measuredAt: Date(), note: "基础账号可记录", representative: false)
            let originalIds = Set(model.records.map(\.id))
            let originalStore = try model.requireStore()
            fixture.setSVIP(true)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.canUseAI)
            XCTAssertEqual(model.cloudAI.text("model_id"), "fixture-model")
            fixture.failRights(true)
            await model.refreshCloudAccount()
            XCTAssertFalse(model.canUseAI, "刷新失败不能继续复用旧权益")
            fixture.failRights(false)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.canUseAI)
            let oldContext = model.localDataContext
            try await model.authenticateCloud(email: "second@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertNotEqual(model.localDataContext, oldContext)
            XCTAssertFalse(model.canUseAI)
            XCTAssertTrue(model.records.isEmpty)
            let retained = try await originalStore.allRecords()
            XCTAssertEqual(Set(retained.map(\.id)), originalIds)
            XCTAssertFalse(fixture.requestedPaths().contains { $0.contains("food-recognition") || $0.contains("upload-init") })
        }
    }

    @MainActor
    func testActualModelRetainsOfflineRevocationAfterRecreationUntilServerConfirmation() async throws {
        try await withModel { model, fixture, api in
            try await model.authenticateCloud(email: "svip@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertTrue(model.canUseAI)
            XCTAssertTrue(model.cloudConsent.flag("allowed"))
            fixture.failRevocation(true)
            do { try await model.setCloudAIConsent(false); XCTFail("模拟离线撤回不能被当成服务端已确认") }
            catch { XCTAssertEqual((error as? APIError)?.code, "TEMPORARY") }
            XCTAssertTrue(model.cloudAIRevocationPending)
            XCTAssertFalse(model.canUseAI)
            let reopened = AppModel(cloudServerURL: fixture.url, api: api)
            reopened.session = await api.currentSession()
            await reopened.refreshCloudAccount()
            XCTAssertTrue(reopened.cloudAIRevocationPending)
            XCTAssertFalse(reopened.canUseAI)
            XCTAssertFalse(reopened.cloudConsent.flag("allowed"))
            fixture.failRevocation(false)
            await reopened.refreshCloudAccount()
            XCTAssertFalse(reopened.cloudAIRevocationPending)
            XCTAssertFalse(reopened.cloudConsent.flag("allowed"))
            XCTAssertTrue(reopened.canUseAI, "SVIP资格仍在，但照片处理授权需要用户重新同意")
        }
    }

    @MainActor
    func testMembershipIdentityIgnoresAIGatesAndExpiresWithoutPageInteraction() async throws {
        try await withModel { model, fixture, api in
            XCTAssertFalse(model.hasSVIPIdentity, "尚未读取真实会员身份时不得点亮徽章")
            try await model.authenticateCloud(email: "svip@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertTrue(model.hasSVIPIdentity)
            fixture.setAIAllowed(false)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity, "会员等级与 AI 资格独立")
            XCTAssertFalse(model.canUseAI)
            fixture.setAIAllowed(true); fixture.failPreferences(true)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity, "模型服务失败不能抹掉已验证的会员身份")
            XCTAssertFalse(model.canUseAI)
            fixture.failPreferences(false)
            fixture.reportTier("basic")
            let previousCalls = fixture.requestedPaths().filter { $0.hasSuffix("/me/ai-preferences") }.count
            await model.refreshCloudAccount()
            XCTAssertFalse(model.hasSVIPIdentity)
            XCTAssertFalse(model.canUseAI, "普通等级与识图标记相互矛盾时不应开放识图")
            XCTAssertEqual(fixture.requestedPaths().filter { $0.hasSuffix("/me/ai-preferences") }.count, previousCalls)
            fixture.reportTier(nil)
            fixture.setValidity(1)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity)
            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertFalse(model.hasSVIPIdentity, "有效期到达后自动刷新展示，不依赖页面再次出现")
            let reopened = AppModel(cloudServerURL: fixture.url, api: api)
            reopened.session = await api.currentSession()
            XCTAssertFalse(reopened.hasSVIPIdentity, "冷启动不能从旧会话推断 SVIP")
        }
    }

    @MainActor
    func testMembershipIdentityRejectsLateResponseAfterSessionChanges() async throws {
        try await withModel { model, fixture, _ in
            try await model.authenticateCloud(email: "svip@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertTrue(model.hasSVIPIdentity)
            fixture.delayRights(0.2)
            let refresh = Task { await model.refreshCloudAccount() }
            try await Task.sleep(for: .milliseconds(30))
            model.session = SessionCredentials(accessToken: "other", refreshToken: "other", expiresIn: 3600,
                userId: "second", displayName: "第二个合成账号", deviceId: "other", generation: 1, epoch: "fixture-epoch", instanceId: fixture.instance)
            XCTAssertFalse(model.hasSVIPIdentity)
            await refresh.value
            XCTAssertFalse(model.hasSVIPIdentity, "旧账号迟到响应不能点亮新账号徽章")
        }
    }

    @MainActor
    func testMembershipTemporaryFailurePreservesOnlyOriginalLeaseAndDenialClears() async throws {
        try await withModel { model, fixture, _ in
            fixture.failRights(true)
            await model.refreshCloudAccount()
            XCTAssertFalse(model.hasSVIPIdentity, "从未确认过的会员身份不能因故障点亮")
            fixture.failRights(false)
            try await model.authenticateCloud(email: "svip@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            fixture.setValidity(2)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity)
            fixture.failRights(true)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity, "同账号临时服务失败保留原已验证身份")
            XCTAssertFalse(model.canUseAI, "身份展示缓冲不得延续 AI 接口权限")
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity)
            try await Task.sleep(for: .milliseconds(2200))
            XCTAssertFalse(model.hasSVIPIdentity, "失败刷新不可续期，原期限到达立即失效")
            fixture.failRights(false); fixture.setValidity(3600)
            await model.refreshCloudAccount()
            XCTAssertTrue(model.hasSVIPIdentity)
            fixture.denyRights(true)
            await model.refreshCloudAccount()
            XCTAssertFalse(model.hasSVIPIdentity, "明确的账号或设备拒绝不能沿用旧身份")
            XCTAssertFalse(model.canUseAI)
        }
    }

    @MainActor
    func testClearingSameLocalSpaceImmediatelyResetsPersonalInformation() async throws {
        try await withModel { model, _, _ in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).jpegData(withCompressionQuality: 0.8) { context in
                UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            }
            let context = model.localDataContext
            try await model.savePersonalInformation(displayName: "清理前昵称", sex: "female", avatarData: image,
                                                     avatarChanged: true, expectedContext: context)
            let store = try model.requireStore()
            let saved = try await store.personalInformation()
            XCTAssertNotNil(model.personalAvatarData); XCTAssertEqual(model.personalSexDisplayName, "女")
            let unchanged = try await store.personalInformation(ifChangedSince: saved.revision)
            XCTAssertNil(unchanged, "无变化的同步不重复读取或解码头像")
            try await store.clearLocalData()
            await model.reload()
            XCTAssertEqual(model.localDataContext, context, "覆盖同空间清理，不依赖退出或切号使缓存失效")
            XCTAssertNil(model.personalAvatarData); XCTAssertEqual(model.personalSexDisplayName, "未填写")
            XCTAssertNotEqual(model.personalDisplayName, "清理前昵称")
            let cleared = try await store.personalInformation(ifChangedSince: saved.revision)
            XCTAssertNotNil(cleared); XCTAssertNil(cleared?.avatarData)
            XCTAssertEqual(cleared?.sex, "unspecified")
        }
    }

    @MainActor
    func testPersonalInformationPreservesBodyAndIsolatesAvatarAndSexByAccount() async throws {
        try await withModel { model, fixture, api in
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            var body = BodyProfile(displayName: "旧昵称", age: 35, sexForFormula: "male", heightCm: 175, activityFactor: 1.55)
            body.effectiveAt = TimeFormat.iso(Date().addingTimeInterval(-60))
            var current = try AppRecord(kind: "profile", day: TimeFormat.day(), value: body)
            current.payload["future_compatible_field"] = .string("必须保留")
            body.routineMeals = ["breakfast", "dinner"]; body.effectiveAt = TimeFormat.iso(Date().addingTimeInterval(86400))
            let scheduled = try AppRecord(kind: "profile", day: TimeFormat.day(Date().addingTimeInterval(86400)), value: body)
            let store = try model.requireStore()
            try await store.save([current, scheduled], deviceId: model.deviceId); await model.reload()
            XCTAssertEqual(model.personalSexDisplayName, "未填写", "旧的男性公式不等于用户主动填写的性别")
            let image = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).jpegData(withCompressionQuality: 1) { context in
                UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
            }
            let oldContext = model.localDataContext
            try await model.savePersonalInformation(displayName: "  新昵称  ", sex: "female", avatarData: image, avatarChanged: true, expectedContext: oldContext)
            XCTAssertEqual(model.personalDisplayName, "新昵称"); XCTAssertEqual(model.personalSexDisplayName, "女")
            XCTAssertEqual(model.profile.sexForFormula, "male")
            let avatar = try XCTUnwrap(model.personalAvatarData)
            let decoded = try XCTUnwrap(UIImage(data: avatar)?.cgImage)
            XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 512)
            for expected in [current, scheduled] {
                let stored = try await store.record(expected.id)
                var expectedPayload = expected.payload; expectedPayload["display_name"] = .string("新昵称")
                XCTAssertEqual(stored?.payload, expectedPayload, "只能修改昵称，不得覆盖身体数据和未来生效字段")
            }
            let reopened = AppModel(cloudServerURL: fixture.url, api: api)
            reopened.session = await api.currentSession(); await reopened.reload()
            XCTAssertEqual(reopened.personalAvatarData, avatar); XCTAssertEqual(reopened.personalSexDisplayName, "女")
            try await model.authenticateCloud(email: "second@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertNil(model.personalAvatarData); XCTAssertEqual(model.personalSexDisplayName, "未填写")
            do {
                try await model.savePersonalInformation(displayName: "旧页面迟到", sex: "male", avatarData: image, avatarChanged: true, expectedContext: oldContext)
                XCTFail("切号后旧个人资料页不得写入新空间")
            } catch { XCTAssertEqual((error as? APIError)?.code, "SESSION_CHANGED") }
            try await model.authenticateCloud(email: "basic@example.invalid", password: "fixture-password", displayName: "", emailCode: "", register: false, mergeLocal: false, acceptedRulesVersion: nil)
            XCTAssertEqual(model.personalAvatarData, avatar); XCTAssertEqual(model.personalDisplayName, "新昵称")
            try await model.savePersonalInformation(displayName: "新昵称", sex: "female", avatarData: nil, avatarChanged: true, expectedContext: model.localDataContext)
            XCTAssertNil(model.personalAvatarData)
            let persisted = try await store.personalInformation(); XCTAssertNil(persisted.avatarData)
        }
    }

    @MainActor
    private func withModel(_ action: (AppModel, CloudModelHTTPFixture, APIClient) async throws -> Void) async throws {
        let fixture = CloudModelHTTPFixture(), defaults = UserDefaults.standard
        let namespace = "cloud-model-test-" + UUID().uuidString.lowercased()
        let users = ["basic", "svip", "second"]
        let scopes = users.map { CloudAIRevocationStore.scope(server: fixture.url.absoluteString, instance: fixture.instance, user: $0) }
        let keys = ["local_namespace", "anonymous_namespace", "server_url", "sync_enabled", "health_enabled", "setup_completed", "device_id", "last_username", "ai_mode", AppModel.weightUnitPreferenceKey,
                    "server_deployment:" + fixture.url.absoluteString]
            + users.map { "namespace:" + fixture.instance + ":" + $0 }
            + users.map { "device:" + fixture.url.absoluteString + ":" + $0 + "@example.invalid" } + scopes
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
            CloudModelTestProtocol.remove(fixture)
        }
        defaults.set(namespace, forKey: "local_namespace")
        defaults.set(namespace + "-anonymous", forKey: "anonymous_namespace")
        defaults.set(fixture.url.absoluteString, forKey: "server_url")
        defaults.set(false, forKey: "sync_enabled"); defaults.set(false, forKey: "health_enabled")
        defaults.set(true, forKey: "setup_completed")
        for user in users {
            let target = namespace + "-" + user
            defaults.set(target, forKey: "namespace:" + fixture.instance + ":" + user)
            try await LocalDatabase(namespace: target).setMetadata("automatic_backup", value: "off")
        }
        CloudModelTestProtocol.install(fixture)
        let suite = "cloud-model-api-" + UUID().uuidString
        let isolated = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { isolated.removePersistentDomain(forName: suite) }
        isolated.set(fixture.url.absoluteString, forKey: "server_url")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudModelTestProtocol.self]
        let api = APIClient(defaults: isolated, persistCredentials: false, sessionConfiguration: configuration)
        let model = AppModel(cloudServerURL: fixture.url, api: api)
        try await model.requireStore().setMetadata("automatic_backup", value: "off")
        try await action(model, fixture, api)
    }
    #endif
}
