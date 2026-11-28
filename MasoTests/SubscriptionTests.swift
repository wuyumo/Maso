import XCTest
import StoreKit
import StoreKitTest
import SwiftUI
@testable import Maso

@MainActor
final class SubscriptionTests: XCTestCase {
    /// Explicitly opt-in on the owner's test phone; normal test runs never hit production.
    func testLiveReferralCodeOnOwnerTestDevice() async throws {
        guard ProcessInfo.processInfo.environment["MASO_REFERRAL_LIVE_PROBE"] == "1" else {
            throw XCTSkip("Requires explicit live referral probe")
        }
        do {
            let offer = try await PartnerReferral.claim("YUMOREDEEM20")
            XCTAssertEqual(offer.code, "YUMOREDEEM20")
            XCTAssertEqual(offer.redemptionURL.host, "apps.apple.com")
            print("REFERRAL_LIVE_PROBE: claim succeeded; no redemption or purchase initiated")
        } catch {
            XCTFail("REFERRAL_LIVE_PROBE: " + PartnerReferral.diagnostic(for: error))
        }
    }

    func testReferralDiagnosticDoesNotEchoResponseOrCredentials() {
        XCTAssertEqual(PartnerReferral.diagnostic(for: URLError(.cannotFindHost)), "referral: NSURLErrorDomain -1003")
        XCTAssertEqual(PartnerReferral.diagnostic(for: PartnerReferral.Failure.keychain(-25299)), "referral: keychain -25299")
    }

    func testReferralRedemptionCancellationIsNotAServiceFailure() {
        XCTAssertTrue(PartnerReferral.isCancellation(StoreKitError.userCancelled))
        XCTAssertTrue(PartnerReferral.isCancellation(NSError(domain: SKErrorDomain, code: SKError.paymentCancelled.rawValue)))
        XCTAssertFalse(PartnerReferral.isCancellation(URLError(.notConnectedToInternet)))
        XCTAssertFalse(PartnerReferral.isCancellation(NSError(domain: SKErrorDomain, code: SKError.unknown.rawValue)))
    }

    func testFreeTierDoesNotDependOnStorefrontAndKeepsHistory() {
        for country in [nil, "USA", "CHN", "JPN", "DEU"] as [String?] {
            var settings = UserSettings()
            settings.appStoreCountry = country
            XCTAssertFalse(settings.isPro)
            XCTAssertTrue(settings.showProUpsell)
            let data = DataStore(exercises: [], plans: [], sets: [], settings: settings)
            XCTAssertTrue(data.canSaveMorePlans)
            XCTAssertEqual(DataStore.freeSavedPlansLimit, 5)
        }
    }

    func testExpiredAndLegacyEntitlements() {
        var settings = UserSettings()
        settings.proSubscription = .init(tier: .monthly, startedAt: .now, renewsAt: Date(timeIntervalSinceNow: -10))
        XCTAssertFalse(settings.isPro)
        settings.proSubscription = .init(tier: .yearly, startedAt: .now, renewsAt: Date(timeIntervalSinceNow: 3600))
        XCTAssertTrue(settings.isPro)
        settings.proSubscription = nil
        settings.polarProActive = true
        settings.polarValidatedAt = .now
        XCTAssertTrue(settings.isPro, "Earlier paid web subscribers retain access")
        settings.polarValidatedAt = Date(timeIntervalSinceNow: -PolarEntitlement.offlineGrace - 1)
        XCTAssertFalse(settings.isPro)
        settings.polarValidatedAt = .now
        settings.polarExpiresAt = Date(timeIntervalSinceNow: -1)
        XCTAssertFalse(settings.isPro)
    }

    func testStoreKitPurchaseRecreationExpiryAndRefund() async throws {
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let monthly = try XCTUnwrap(manager.product(for: .monthly))
        XCTAssertEqual(monthly.price, Decimal(string: "4.99"))
        XCTAssertEqual(monthly.subscription?.introductoryOffer?.paymentMode, .freeTrial)
        let eligible = await manager.isEligibleForIntroOffer(.monthly)
        XCTAssertTrue(eligible)
        let purchased = await manager.purchase(monthly)
        XCTAssertTrue(purchased)
        XCTAssertEqual(manager.currentSubscription?.tier, .monthly)

        // A new manager must restore from verified StoreKit history, not app JSON.
        let recreated = SubscriptionManager()
        await recreated.refreshEntitlements()
        XCTAssertEqual(recreated.currentSubscription?.tier, .monthly)
        await recreated.restore()
        XCTAssertNil(recreated.lastError)
        XCTAssertEqual(recreated.currentSubscription?.tier, .monthly,
                       "Restore Purchases must recover the verified subscription")
        try session.expireSubscription(productIdentifier: SubscriptionManager.monthlyProductID)
        let expired = try await waitForEntitlement(recreated) { $0 == nil }
        XCTAssertTrue(expired)
        XCTAssertNil(recreated.currentSubscription)

        let yearly = try XCTUnwrap(manager.product(for: .yearly))
        XCTAssertEqual(yearly.price, Decimal(string: "29.99"))
        let boughtYearly = await manager.purchase(yearly)
        XCTAssertTrue(boughtYearly)
        let yearlyTransaction = try XCTUnwrap(session.allTransactions().last(where: { $0.productIdentifier == SubscriptionManager.yearlyProductID }))
        try session.refundTransaction(identifier: yearlyTransaction.identifier)
        let refunded = try await waitForEntitlement(recreated) { $0 == nil }
        XCTAssertTrue(refunded)
        XCTAssertNil(recreated.currentSubscription)
    }

    func testRestoreWithoutSubscriptionReportsTheExistingFailure() async throws {
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.restore()
        XCTAssertNil(manager.currentSubscription)
        XCTAssertEqual(manager.lastError, "No active subscription found")
    }

    func testStoreKitCancelledAndFailedPurchasesDoNotUnlock() async throws {
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.resetToDefaultState(); session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let monthly = try XCTUnwrap(manager.product(for: .monthly))

        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        let cancelled = await manager.purchase(monthly)
        XCTAssertFalse(cancelled)
        XCTAssertNil(manager.currentSubscription)
        XCTAssertNil(manager.lastError, "A cancelled purchase must not display a failure alert")

        try await session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .purchase)
        let failed = await manager.purchase(monthly)
        XCTAssertFalse(failed)
        XCTAssertNil(manager.currentSubscription)
        XCTAssertNotNil(manager.lastError)
    }

    func testStoreKitPendingApprovalRenewalAndCancellation() async throws {
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.askToBuyEnabled = true
        session.clearTransactions()
        defer { session.resetToDefaultState(); session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let monthly = try XCTUnwrap(manager.product(for: .monthly))
        let pending = await manager.purchase(monthly)
        XCTAssertFalse(pending)
        XCTAssertNil(manager.currentSubscription, "Ask to Buy cannot unlock before approval")
        XCTAssertNotNil(manager.lastError)
        let deferred = try XCTUnwrap(session.allTransactions().last(where: { $0.pendingAskToBuyConfirmation }))
        try session.approveAskToBuyTransaction(identifier: deferred.identifier)

        // Exercise Transaction.updates, without explicitly refreshing entitlements.
        for _ in 0..<100 where manager.currentSubscription == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(manager.currentSubscription?.tier, .monthly)
        let originalExpiry = try XCTUnwrap(manager.currentSubscription?.renewsAt)
        try session.forceRenewalOfSubscription(productIdentifier: SubscriptionManager.monthlyProductID)
        let renewed = try await waitForEntitlement(manager) { ($0?.renewsAt ?? .distantPast) > originalExpiry }
        XCTAssertTrue(renewed)
        XCTAssertGreaterThan(try XCTUnwrap(manager.currentSubscription?.renewsAt), originalExpiry)

        let active = try XCTUnwrap(session.allTransactions().last(where: { $0.productIdentifier == SubscriptionManager.monthlyProductID }))
        try session.disableAutoRenewForTransaction(identifier: active.identifier)
        await manager.refreshEntitlements()
        XCTAssertEqual(manager.currentSubscription?.tier, .monthly, "Cancelling renewal must preserve access until expiry")
        try session.expireSubscription(productIdentifier: SubscriptionManager.monthlyProductID)
        let expired = try await waitForEntitlement(manager) { $0 == nil }
        XCTAssertTrue(expired)
        XCTAssertNil(manager.currentSubscription)
    }

    func testDebugReferralBaseTargetsStagingNotProduction() {
        #if DEBUG
        PartnerReferral.resetSandboxTransport()
        let env = ProcessInfo.processInfo.environment
        if env["MASO_REFERRAL_LIVE_PROBE"] == "1" {
            XCTAssertEqual(PartnerReferral.base.host, PartnerReferral.productionBase.host)
        } else if env["MASO_PARTNER_API_BASE"] == nil {
            XCTAssertEqual(PartnerReferral.base.host, "masso-partners-staging.wuyumo.workers.dev")
            XCTAssertTrue(PartnerReferral.base.path.hasPrefix("/api/app"))
        }
        if env["MASO_REFERRAL_LIVE_PROBE"] != "1" {
            XCTAssertFalse(PartnerReferral.isProductionPartnerHost(PartnerReferral.base.host ?? ""))
        }
        XCTAssertFalse(PartnerReferral.acceptsStagingBase(PartnerReferral.productionBase))
        XCTAssertFalse(PartnerReferral.acceptsStagingBase(URL(string: "https://masso-partners.wuyumo.workers.dev/api/app/")!))
        XCTAssertTrue(PartnerReferral.debugReferralEntry)
        #else
        XCTAssertEqual(PartnerReferral.base, PartnerReferral.productionBase)
        XCTAssertFalse(PartnerReferral.debugReferralEntry)
        #endif
        XCTAssertEqual(PartnerReferral.reportingEnvironment(.sandbox), "Sandbox")
        XCTAssertEqual(PartnerReferral.reportingEnvironment(.xcode), "Sandbox")
        XCTAssertEqual(PartnerReferral.reportingEnvironment(.production), "Production")
        XCTAssertEqual(SubscriptionManager.yearlyProductID, "com.yumowu.maso.pro.yearly")
    }

    func testRedemptionSheetStaysClosedUntilRedeemAndIgnoresCancellation() {
        let offer = PartnerReferral.Offer(code: "DEMO", offer: "Yearly offer code", redemptionURL: URL(string: "https://apps.apple.com/redeem?ctx=offercodes&id=6776689750&code=DEMO")!)
        let checked = ReferralCheck.checked(.success(offer))
        XCTAssertEqual(checked.offer?.code, "DEMO")
        XCTAssertEqual(checked.offer?.redemptionURL.path, "/redeem")
        XCTAssertFalse(checked.presentRedemptionSheet)
        XCTAssertFalse(checked.codeEntryChangedPrice)
        XCTAssertFalse(checked.failed)
        let redeeming = ReferralCheck.redeemTapped(checked)
        XCTAssertTrue(redeeming.presentRedemptionSheet)
        XCTAssertFalse(redeeming.codeEntryChangedPrice)
        let cancelled = ReferralCheck.redemptionFinished(redeeming, error: StoreKitError.userCancelled)
        XCTAssertFalse(cancelled.redemptionFailed)
        XCTAssertFalse(cancelled.presentRedemptionSheet)
        let failedSheet = ReferralCheck.redemptionFinished(redeeming, error: URLError(.notConnectedToInternet))
        XCTAssertTrue(failedSheet.redemptionFailed)
        let rejected = ReferralCheck.checked(.failure(PartnerReferral.Failure.unavailable))
        XCTAssertNil(rejected.offer)
        XCTAssertTrue(rejected.failed)
        XCTAssertFalse(rejected.presentRedemptionSheet)
        XCTAssertFalse(rejected.codeEntryChangedPrice)
    }

    func testClaimReturnsAppleRedeemURLAndDoesNotChangeListedPrice() async throws {
        #if DEBUG
        let box = ReferralRequestBox()
        try installReferralStub(box) { request, body in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/register") {
                let id = UUID().uuidString
                return (200, Data(#"{"credential":"\#(id).test-secret"}"#.utf8))
            }
            if path.hasSuffix("/claim") {
                return (200, Data(#"{"code":"DEMO","offer":"Sandbox yearly offer code","redemptionURL":"https://apps.apple.com/redeem?ctx=offercodes&id=6776689750&code=DEMO"}"#.utf8))
            }
            return (404, Data(#"{"error":"not_found"}"#.utf8))
        }
        defer { PartnerReferral.resetSandboxTransport(); ReferralURLProtocol.handler = nil }
        let offer = try await PartnerReferral.claim("demo")
        XCTAssertEqual(offer.code, "DEMO")
        XCTAssertEqual(offer.redemptionURL.scheme, "https")
        XCTAssertEqual(offer.redemptionURL.host, "apps.apple.com")
        XCTAssertEqual(offer.redemptionURL.path, "/redeem")
        let checked = ReferralCheck.checked(.success(offer))
        XCTAssertFalse(checked.presentRedemptionSheet)
        XCTAssertFalse(checked.codeEntryChangedPrice)
        XCTAssertEqual(Set(box.hosts), ["masso-partners-staging.example"])
        XCTAssertTrue(box.bodies.contains { $0.contains("DEMO") })
        for host in box.hosts {
            XCTAssertNotEqual(host, "ai.replai.sh")
            XCTAssertNotEqual(host, "masso-partners.wuyumo.workers.dev")
        }
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let yearly = try XCTUnwrap(manager.product(for: .yearly))
        XCTAssertEqual(yearly.id, SubscriptionManager.yearlyProductID)
        XCTAssertEqual(yearly.price, Decimal(string: "29.99"))
        XCTAssertNil(manager.currentSubscription)
        #else
        throw XCTSkip("Referral sandbox transport is compiled into Debug builds")
        #endif
    }

    func testClaimRejectsARedemptionURLThatIsNotApplesRedeemSheet() async throws {
        #if DEBUG
        let box = ReferralRequestBox()
        try installReferralStub(box) { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/register") {
                let id = UUID().uuidString
                return (200, Data(#"{"credential":"\#(id).test-secret"}"#.utf8))
            }
            return (200, Data(#"{"code":"DEMO","offer":"nope","redemptionURL":"https://example.com/redeem"}"#.utf8))
        }
        defer { PartnerReferral.resetSandboxTransport(); ReferralURLProtocol.handler = nil }
        do {
            _ = try await PartnerReferral.claim("DEMO")
            XCTFail("A non-Apple redemption URL must not bind the referral")
        } catch let error as PartnerReferral.Failure {
            guard case .unavailable = error else {
                XCTFail(PartnerReferral.diagnostic(for: error))
                return
            }
        }
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "maso.referral.bound"))
        XCTAssertNil(PartnerReferral.appAccountToken)
        #else
        throw XCTSkip("Referral sandbox transport is compiled into Debug builds")
        #endif
    }

    func testReferralFailureDoesNotBlockStoreKitPurchase() async throws {
        #if DEBUG
        let box = ReferralRequestBox()
        try installReferralStub(box) { _, _ in
            (503, Data(#"{"error":"service_unavailable"}"#.utf8))
        }
        defer { PartnerReferral.resetSandboxTransport(); ReferralURLProtocol.handler = nil }
        do {
            _ = try await PartnerReferral.claim("DEMO")
            XCTFail("The staging referral call should fail closed")
        } catch {
            XCTAssertFalse(PartnerReferral.diagnostic(for: error).contains("DEMO"))
        }
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "maso.referral.bound"))
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let yearly = try XCTUnwrap(manager.product(for: .yearly))
        XCTAssertEqual(yearly.price, Decimal(string: "29.99"))
        let purchased = await manager.purchase(yearly)
        XCTAssertTrue(purchased)
        XCTAssertEqual(manager.currentSubscription?.tier, .yearly)
        XCTAssertFalse(box.paths.contains { $0.hasSuffix("/transaction") })
        #else
        throw XCTSkip("Referral sandbox transport is compiled into Debug builds")
        #endif
    }

    func testTransactionReportUsesSandboxAndTheStagingHost() async throws {
        #if DEBUG
        let box = ReferralRequestBox()
        try installReferralStub(box) { request, body in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/register") {
                let id = UUID().uuidString
                return (200, Data(#"{"credential":"\#(id).test-secret"}"#.utf8))
            }
            if path.hasSuffix("/claim") {
                return (200, Data(#"{"code":"DEMO","offer":"Sandbox yearly offer code","redemptionURL":"https://apps.apple.com/redeem"}"#.utf8))
            }
            if path.hasSuffix("/transaction") {
                return (200, Data(#"{"attributed":true}"#.utf8))
            }
            return (404, Data(#"{"error":"not_found"}"#.utf8))
        }
        defer { PartnerReferral.resetSandboxTransport(); ReferralURLProtocol.handler = nil }
        _ = try await PartnerReferral.claim("DEMO")
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Maso", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let manager = SubscriptionManager()
        await manager.loadProducts()
        let yearly = try XCTUnwrap(manager.product(for: .yearly))
        XCTAssertEqual(yearly.price, Decimal(string: "29.99"))
        let purchased = await manager.purchase(yearly)
        XCTAssertTrue(purchased)
        var reported = false
        for _ in 0..<40 {
            if box.paths.contains(where: { $0.hasSuffix("/transaction") }) { reported = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(reported, "A bound yearly purchase must report the signed transaction")
        let report = box.bodies.first { $0.contains("signedTransaction") } ?? ""
        XCTAssertTrue(report.contains("Sandbox"))
        XCTAssertFalse(report.contains("\"environment\":\"Production\""))
        XCTAssertEqual(Set(box.hosts), ["masso-partners-staging.example"])
        #else
        throw XCTSkip("Referral sandbox transport is compiled into Debug builds")
        #endif
    }

    #if DEBUG
    private func installReferralStub(_ box: ReferralRequestBox, handler: @escaping (URLRequest, Data) -> (Int, Data)) throws {
        PartnerReferral.resetSandboxTransport()
        PartnerReferral.baseOverride = URL(string: "https://masso-partners-staging.example/api/app/")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReferralURLProtocol.self]
        PartnerReferral.session = URLSession(configuration: configuration)
        ReferralURLProtocol.handler = { request, body in
            box.add(request, body: body)
            return handler(request, body)
        }
    }
    #endif

    /// StoreKit's test service publishes mutations asynchronously, after the
    /// SKTestSession command returns. Wait for observable verified entitlements.
    private func waitForEntitlement(_ manager: SubscriptionManager,
                                    matching predicate: (ProSubscription?) -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            await manager.refreshEntitlements()
            if predicate(manager.currentSubscription) { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}

final class ReferralRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(host: String, path: String, body: String)] = []

    func add(_ request: URLRequest, body: Data) {
        lock.lock()
        defer { lock.unlock() }
        items.append((request.url?.host ?? "", request.url?.path ?? "", String(data: body, encoding: .utf8) ?? ""))
    }

    var hosts: [String] {
        lock.lock(); defer { lock.unlock() }
        return items.map(\.host)
    }
    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return items.map(\.path)
    }
    var bodies: [String] {
        lock.lock(); defer { lock.unlock() }
        return items.map(\.body)
    }
}

final class ReferralURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest, Data) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.extractBody(request)
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let (status, data) = handler(request, body)
        guard let answered = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: answered, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func extractBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody, !body.isEmpty { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 2048)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 2048)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
