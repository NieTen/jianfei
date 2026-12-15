import XCTest
@testable import BingJian

final class CloudAccessTests: XCTestCase {
    func testOfficialServerKeepsHTTPSValidationAndRejectsCredentials() {
        XCTAssertNil(CloudDeployment.validatedURL("http://cloud.example.test"))
        XCTAssertNil(CloudDeployment.validatedURL("https://user:password@cloud.example.test"))
        XCTAssertNil(CloudDeployment.validatedURL("https://cloud.example.test?api_key=value"))
        XCTAssertNil(CloudDeployment.validatedURL("https://cloud.example.test#fragment"))
        XCTAssertEqual(CloudDeployment.validatedURL("https://cloud.example.test/api/v1")?.absoluteString, "https://cloud.example.test")
    }

    func testOfficialServerAllowsOnlyTheSpecifiedLocalHTTPRoot() {
        for address in ["http://192.168.50.146:8000", " HTTP://192.168.50.146:8000/api/v1/ "] {
            XCTAssertEqual(CloudDeployment.validatedURL(address), CloudDeployment.localHTTPServerURL)
        }
        for address in [
            "http://192.168.50.146", "http://192.168.50.146:8001",
            "http://192.168.50.229:8000", "http://192.168.50.145:8000", "http://192.168.50.146.evil.test:8000",
            "http://192.168.50.146:8000/other", "http://127.0.0.1:8000", "http://10.0.0.1:8000",
            "http://user:password@192.168.50.146:8000", "http://192.168.50.146:8000?api_key=value",
            "http://192.168.50.146:8000#fragment", ""
        ] {
            XCTAssertNil(CloudDeployment.validatedURL(address), "不应接受未明确允许的云地址：\(address)")
        }
    }

    func testEntitlementLeaseUsesServerRemainingTimeAndFailsClosed() {
        let active: JSONObject = ["tier": .string("svip"), "ai_food_recognition": .bool(true),
            "server_time": .string("2026-11-13T00:00:00+00:00"), "valid_until": .string("2026-11-14T00:00:00+00:00")]
        XCTAssertEqual(CloudEntitlementLease.duration(active), 300)
        var inconsistent = active
        inconsistent["tier"] = .string("basic")
        XCTAssertEqual(CloudEntitlementLease.duration(inconsistent), 0, "普通账号即使收到错误的识图标记也不能开放 AI")
        inconsistent["tier"] = nil
        XCTAssertEqual(CloudEntitlementLease.duration(inconsistent), 0)
        var short = active
        short["valid_until"] = .string("2026-11-13T00:00:10+00:00")
        XCTAssertEqual(CloudEntitlementLease.duration(short), 10)
        short["valid_until"] = .string("2026-11-12T00:00:00+00:00")
        XCTAssertEqual(CloudEntitlementLease.duration(short), 0)
        short["valid_until"] = .null
        XCTAssertEqual(CloudEntitlementLease.duration(short), 0)
        short = active
        short["ai_food_recognition"] = .bool(false)
        XCTAssertEqual(CloudEntitlementLease.duration(short), 0)
        XCTAssertEqual(CloudEntitlementLease.duration([:]), 0)
    }

    func testMembershipIdentityUsesTierAndExpirationInsteadOfAIPermission() {
        var member: JSONObject = ["tier": .string("svip"), "ai_food_recognition": .bool(false),
            "server_time": .string("2026-11-21T00:00:00Z"), "valid_until": .string("2026-11-22T00:00:00Z")]
        XCTAssertEqual(MembershipIdentityLease.duration(member), 300)
        member["tier"] = .string("private"); member["ai_food_recognition"] = .bool(true)
        XCTAssertEqual(MembershipIdentityLease.duration(member), 0, "私有 AI 可用不等于 SVIP")
        member["tier"] = .string("svip"); member["valid_until"] = .string("2026-11-20T00:00:00Z")
        XCTAssertEqual(MembershipIdentityLease.duration(member), 0)
        member["valid_until"] = .null
        XCTAssertEqual(MembershipIdentityLease.duration(member), 0)
        XCTAssertEqual(MembershipIdentityLease.duration([:]), 0)
    }

    func testMembershipGraceAcceptsOnlyTemporaryErrors() {
        for status in [408, 429, 500, 502, 503, 504] {
            let error = APIError.response(status: status, object: ["code": .string("TEMPORARY")])
            XCTAssertEqual(error.httpStatus, status)
            XCTAssertTrue(MembershipIdentityLease.isTemporaryFailure(error))
        }
        for status in [400, 401, 403, 404, 409, 422] {
            XCTAssertFalse(MembershipIdentityLease.isTemporaryFailure(
                APIError.response(status: status, object: ["retryable": .bool(true)])))
        }
        XCTAssertTrue(MembershipIdentityLease.isTemporaryFailure(URLError(.timedOut)))
        XCTAssertFalse(MembershipIdentityLease.isTemporaryFailure(URLError(.serverCertificateUntrusted)))
        XCTAssertFalse(MembershipIdentityLease.isTemporaryFailure(CancellationError()))
        XCTAssertFalse(MembershipIdentityLease.isTemporaryFailure(
            APIError(code: "DEVICE_REVOKED", message: "已撤销", retryable: true, httpStatus: 503)))
    }

    func testOfflineConsentRevocationSurvivesRestartAndOverridesOldServerConsent() throws {
        let name = "cloud-revocation-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let scope = CloudAIRevocationStore.scope(server: "https://example.invalid", instance: "server", user: "user")
        let original = CloudAIRevocationStore(defaults: defaults)
        let token = original.request(for: scope)
        let reopened = CloudAIRevocationStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertEqual(reopened.pendingToken(for: scope), token)
        let oldServer: JSONObject = ["allowed": .bool(true), "revision": .number(1)]
        XCTAssertFalse(reopened.applyingLocalDenial(to: oldServer, scope: scope).flag("allowed"))
        reopened.acknowledge(scope: scope, token: token)
        XCTAssertNil(original.pendingToken(for: scope))
        XCTAssertTrue(original.applyingLocalDenial(to: oldServer, scope: scope).flag("allowed"))
    }

    func testConsentRevocationIsIsolatedByAccountAndIgnoresStaleAcknowledgements() throws {
        let name = "cloud-revocation-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = CloudAIRevocationStore(defaults: defaults)
        let scope = CloudAIRevocationStore.scope(server: "https://example.invalid", instance: "server", user: "user")
        let oldToken = store.request(for: scope)
        let currentToken = store.request(for: scope)
        store.acknowledge(scope: scope, token: oldToken)
        XCTAssertEqual(store.pendingToken(for: scope), currentToken)
        for parts in [("https://other.invalid", "server", "user"),
                      ("https://example.invalid", "other", "user"),
                      ("https://example.invalid", "server", "other")] {
            let other = CloudAIRevocationStore.scope(server: parts.0, instance: parts.1, user: parts.2)
            XCTAssertNil(store.pendingToken(for: other))
            store.acknowledge(scope: other, token: currentToken)
            XCTAssertEqual(store.pendingToken(for: scope), currentToken)
        }
        store.acknowledge(scope: scope, token: currentToken)
        XCTAssertNil(store.pendingToken(for: scope))
    }

    #if os(iOS)
    @MainActor
    func testCloudCannotUseDeviceDirectOrSavedProviderWithoutEntitlement() async throws {
        let defaults = UserDefaults.standard
        let keys = ["local_namespace", "anonymous_namespace", "server_url", "sync_enabled", "health_enabled", "ai_mode", AppModel.weightUnitPreferenceKey]
        let previousSession = KeychainStore.read("active_session")
        let prior = keys.map { defaults.object(forKey: $0) }
        let namespace = "cloud-access-test-" + UUID().uuidString.lowercased()
        defaults.set(namespace, forKey: "local_namespace")
        defaults.set(namespace + "-anonymous", forKey: "anonymous_namespace")
        KeychainStore.delete("active_session")
        defaults.removeObject(forKey: "server_url")
        defaults.set(false, forKey: "sync_enabled")
        defaults.set(false, forKey: "health_enabled")
        defer {
            for (key, value) in zip(keys, prior) { defaults.set(value, forKey: key) }
            if let previousSession { try? KeychainStore.save(previousSession, key: "active_session") }
            else { KeychainStore.delete("active_session") }
        }
        let model = AppModel(cloudServerURL: URL(string: "https://cloud.example.test")!)
        XCTAssertTrue(model.isCloudMode)
        XCTAssertFalse(model.canUseAI)
        let record = try AppRecord(kind: "meal", day: "2026-11-13",
                                   value: MealEntry(photoIds: [UUID().uuidString.lowercased()]))
        for mode in ["device", "server"] {
            model.aiMode = mode
            model.aiConfiguration.execution = "direct"
            model.aiConfiguration.allowOutsideLan = true
            do {
                _ = try await model.recognize(record: record)
                XCTFail("云端账号没有权益时不应进入任何识别分支")
            } catch let error as APIError { XCTAssertEqual(error.code, "SVIP_REQUIRED") }
        }
        do {
            _ = try await model.loadAIModels(configuration: model.aiConfiguration, apiKey: "test-key")
            XCTFail("云端不应执行用户自定义接口请求")
        } catch let error as APIError { XCTAssertEqual(error.code, "CLOUD_AI_MANAGED") }
        try await model.recordWeight(70, unit: .kg, measuredAt: Date(), note: "基础记录", representative: false)
        let stored = try await model.requireStore().allRecords()
        XCTAssertEqual(stored.filter { $0.kind == "weight" }.count, 1)
        let original = model.localDataContext
        await model.logout()
        XCTAssertNotEqual(model.localDataContext, original)
        XCTAssertThrowsError(try model.checkLocalContext(original))
        XCTAssertFalse(model.canUseAI)
    }
    #endif
}
