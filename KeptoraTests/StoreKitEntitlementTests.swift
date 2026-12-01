import StoreKit
import StoreKitTest
import XCTest
import KeptoraCore
@testable import Keptora

@MainActor
final class StoreKitEntitlementTests: XCTestCase {
    private var session: SKTestSession!
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        // A signed sandboxed host can read its test resources; #filePath points
        // outside the app's container and is not a portable test configuration.
        let storekitURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Keptora", withExtension: "storekit"),
                                       "StoreKit configuration must be bundled with KeptoraTests")

        session = try SKTestSession(contentsOf: storekitURL)
        cleanSessionTransactions()

        defaultsSuiteName = "Keptora.Tests.StoreKit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    override func tearDown() async throws {
        cleanSessionTransactions()
        session = nil
        if let suite = defaultsSuiteName {
            defaults?.removePersistentDomain(forName: suite)
        }
        defaults = nil
        try await super.tearDown()
    }

    private func cleanSessionTransactions() {
        guard let session else { return }
        session.disableDialogs = true
        session.clearTransactions()
        for transaction in session.allTransactions() {
            try? session.deleteTransaction(identifier: transaction.identifier)
        }
    }

    /// The local StoreKit environment can still be starting when the first test buys; load the
    /// product first and retry the purchase once instead of failing on a cold session.
    private func buyLifetimeProduct() async throws {
        let id = AppStoreConfiguration.defaultLifetimeProductID
        _ = try await Product.products(for: [id])
        do {
            _ = try session.buyProduct(productIdentifier: id)
        } catch {
            try await Task.sleep(nanoseconds: 500_000_000)
            _ = try session.buyProduct(productIdentifier: id)
        }
        // SKTestSession records the transaction locally; `AppStore.sync()` right after a test
        // purchase can block indefinitely in the test host, so it is not called here.
    }

    /// StoreKit test transactions reach `Transaction.currentEntitlements` asynchronously.
    /// Refresh until the expected state arrives (or a short timeout passes).
    private func settle(_ controller: StoreEntitlementController, unlocked expected: Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        await controller.refresh()
        while controller.isLifetimeUnlocked != expected, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            await controller.refresh()
        }
    }

    func testProductLoadingAndConfiguration() async {
        let controller = StoreEntitlementController(defaults: defaults)
        XCTAssertFalse(controller.isLifetimeUnlocked)
        XCTAssertNil(controller.lifetimeProduct)

        await controller.refresh()

        XCTAssertNotNil(controller.lifetimeProduct)
        XCTAssertEqual(controller.lifetimeProduct?.id, AppStoreConfiguration.defaultLifetimeProductID)
        XCTAssertFalse(controller.isLifetimeUnlocked)
        XCTAssertFalse(controller.purchaseButtonLabel.isEmpty)
        XCTAssertFalse(controller.trialLabel.isEmpty)
    }

    func testSuccessfulPurchaseUnlocksLifetimeAccess() async throws {
        let controller = StoreEntitlementController(defaults: defaults)
        await controller.refresh()
        XCTAssertNotNil(controller.lifetimeProduct)
        XCTAssertFalse(controller.isLifetimeUnlocked)

        // Simulate successful purchase via StoreKit test session
        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)

        XCTAssertTrue(controller.isLifetimeUnlocked)
        XCTAssertTrue(controller.accessPolicy.isLifetimeUnlocked)
        XCTAssertEqual(controller.entitlementLabel, L10n.tr("Unlocked"))
        XCTAssertEqual(controller.purchaseButtonLabel, L10n.tr("Purchased"))
        XCTAssertEqual(controller.trialLabel, L10n.tr("Unlimited reviews"))
    }

    func testRestorePurchasesWhenTransactionExists() async throws {
        let controller = StoreEntitlementController(defaults: defaults)
        XCTAssertFalse(controller.isLifetimeUnlocked)

        // Buy product directly through StoreKit Test session
        try await buyLifetimeProduct()

        await controller.restorePurchases()

        XCTAssertTrue(controller.isLifetimeUnlocked)
        XCTAssertTrue(controller.accessPolicy.isLifetimeUnlocked)
    }

    func testRestorePurchasesWhenNoTransactionExists() async {
        let controller = StoreEntitlementController(defaults: defaults)
        XCTAssertFalse(controller.isLifetimeUnlocked)

        await controller.restorePurchases()

        XCTAssertFalse(controller.isLifetimeUnlocked)
        XCTAssertNotNil(controller.statusMessage)
    }

    func testCachedEntitlementPersistsAcrossRefreshes() async throws {
        try await buyLifetimeProduct()

        let controller = StoreEntitlementController(defaults: defaults)
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isLifetimeUnlocked)
        XCTAssertTrue(controller.accessPolicy.isLifetimeUnlocked)

        // Refresh again; entitlement must remain unlocked
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isLifetimeUnlocked)
        XCTAssertTrue(controller.accessPolicy.isLifetimeUnlocked)
    }

    func testRetryRefreshClearsPriorStatusMessage() async {
        let controller = StoreEntitlementController(defaults: defaults)
        // Trigger restore with no purchase so statusMessage is populated
        await controller.restorePurchases()
        XCTAssertNotNil(controller.statusMessage)

        // Retry refresh clears the error state
        await controller.refresh()
        XCTAssertNil(controller.statusMessage)
    }

    func testRevokedPurchaseClearsLifetimeAccess() async throws {
        let controller = StoreEntitlementController(defaults: defaults)
        await controller.refresh()
        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isLifetimeUnlocked)

        let transaction = try XCTUnwrap(
            session.allTransactions().first { $0.productIdentifier == AppStoreConfiguration.defaultLifetimeProductID }
        )
        try session.refundTransaction(identifier: transaction.identifier)
        await settle(controller, unlocked: false)

        XCTAssertFalse(controller.isLifetimeUnlocked)
        XCTAssertFalse(controller.accessPolicy.isLifetimeUnlocked)
    }

    func testPendingAuthorizedSelectionCompletesUponLifetimeUnlock() async throws {
        let controller = StoreEntitlementController(defaults: defaults)
        await settle(controller, unlocked: false)
        XCTAssertFalse(controller.isLifetimeUnlocked)

        let model = MacArchiveModel(persistentSession: false)
        model.authorizeSuggestions = { identifiers in
            let ids = identifiers.map { AssetID(rawValue: $0) }
            guard controller.authorizeReviews(ids) else { return false }
            controller.recordReviews(ids)
            return true
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-pro-test-\(UUID().uuidString)", isDirectory: true)
        var allAssets: [UniversalMediaAsset] = []
        var groups: [UniversalExactGroup] = []
        let candidateCount = AccessPolicy.freeReviewLimit + 5
        for index in 0..<candidateCount {
            let keeper = UniversalMediaAsset(
                id: "mac-k-\(index)",
                sourceID: "mac-test",
                reference: .file(root.appendingPathComponent("k_\(index).jpg")),
                displayName: "k_\(index).jpg",
                mediaKind: .image,
                byteCount: 1024,
                pixelWidth: 100,
                pixelHeight: 100
            )
            let copy = UniversalMediaAsset(
                id: "mac-c-\(index)",
                sourceID: "mac-test",
                reference: .file(root.appendingPathComponent("c_\(index).jpg")),
                displayName: "c_\(index).jpg",
                mediaKind: .image,
                byteCount: 1024,
                pixelWidth: 100,
                pixelHeight: 100
            )
            allAssets.append(keeper)
            allAssets.append(copy)
            groups.append(UniversalExactGroup(digest: "mac-digest-\(index)", assets: [keeper, copy], keeperID: keeper.id))
        }
        model.assets = allAssets
        model.exact = groups

        // Exceeding 100 free reviews opens Paywall and defers selection.
        model.selectAllSuggestions()
        XCTAssertTrue(controller.isShowingPaywall)
        XCTAssertTrue(model.selection.isEmpty)

        // StoreKit purchase unlocks Pro, closes Paywall, and completes the deferred bulk selection.
        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isLifetimeUnlocked)
        model.completePendingAuthorizedSelection()

        XCTAssertEqual(model.selection.count, candidateCount)
    }

    func testOfferCodeRedemptionAndConcurrentRefreshCoalescing() async throws {
        let controller = StoreEntitlementController(defaults: defaults)
        async let first: Void = controller.refresh()
        async let second: Void = controller.refresh()
        _ = await (first, second)
        XCTAssertNotNil(controller.lifetimeProduct)
        XCTAssertFalse(controller.isWorking)

        await controller.completeOfferCodeRedemption(.failure(NSError(domain: "SKTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Offer expired."])))
        XCTAssertEqual(controller.statusMessage, "Offer expired.")

        controller.presentPaywall(.settings, host: .settings)
        XCTAssertTrue(controller.isShowingPaywall)
        try await buyLifetimeProduct()
        await controller.completeOfferCodeRedemption(.success(()))
        XCTAssertTrue(controller.isLifetimeUnlocked)
        XCTAssertFalse(controller.isShowingPaywall)
    }
}
