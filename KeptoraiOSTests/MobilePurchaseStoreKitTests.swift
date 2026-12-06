import KeptoraCore
import StoreKit
import StoreKitTest
import XCTest
@testable import KeptoraiOS

@MainActor
final class MobilePurchaseStoreKitTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        try await super.setUp()
        let storekitURL = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "Keptora", withExtension: "storekit"),
            "StoreKit configuration must be bundled with KeptoraiOSTests"
        )
        session = try SKTestSession(contentsOf: storekitURL)
        cleanSessionTransactions()
    }

    override func tearDown() async throws {
        cleanSessionTransactions()
        session = nil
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

    /// StoreKit test transactions (purchases, refunds, clean-up from the previous test) reach
    /// `Transaction.currentEntitlements` and `Transaction.updates` asynchronously. Refresh until the
    /// expected state arrives (or a short timeout passes) instead of asserting on the first read.
    private func settle(_ controller: MobilePurchaseController, unlocked expected: Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        await controller.refresh(silentOnFailure: true)
        while controller.isUnlocked != expected, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            await controller.refresh(silentOnFailure: true)
        }
    }

    private func buyLifetimeProduct() async throws {
        let id = AppStoreConfiguration.defaultLifetimeProductID
        // On a cold CI simulator the local StoreKit environment can take a few seconds to serve the
        // product; until then `buyProduct` throws SKInternalErrorDomain 3. Wait for the product, then
        // retry the purchase a few times before failing.
        for _ in 0..<20 {
            if let products = try? await Product.products(for: [id]), !products.isEmpty { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        var lastError: Error?
        for attempt in 0..<5 {
            do {
                _ = try session.buyProduct(productIdentifier: id)
                return
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: UInt64(500_000_000 * (attempt + 1)))
            }
        }
        // SKTestSession records the transaction locally; `AppStore.sync()` is not needed here and
        // can block indefinitely in the iOS Simulator test host waiting for an Apple Account sheet.
        throw lastError ?? CancellationError()
    }

    func testProductLoadingAndInitialState() async {
        let controller = MobilePurchaseController()
        XCTAssertFalse(controller.isUnlocked)
        XCTAssertNil(controller.product)

        await controller.refresh()

        XCTAssertNotNil(controller.product)
        XCTAssertEqual(controller.product?.id, AppStoreConfiguration.defaultLifetimeProductID)
        XCTAssertFalse(controller.isUnlocked)
    }

    func testSuccessfulPurchaseUnlocksAndCachedEntitlementSurvivesRefresh() async throws {
        let controller = MobilePurchaseController()
        await settle(controller, unlocked: false)
        XCTAssertFalse(controller.isUnlocked)

        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)

        XCTAssertTrue(controller.isUnlocked)

        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isUnlocked)
    }

    func testRestoreWhenPurchasedVsEmpty() async throws {
        let controller = MobilePurchaseController()
        await controller.restore()
        XCTAssertFalse(controller.isUnlocked)
        XCTAssertNotNil(controller.statusMessage)

        try await buyLifetimeProduct()
        await controller.restore()
        XCTAssertTrue(controller.isUnlocked)
        XCTAssertNotNil(controller.statusMessage)
    }

    func testRefundedTransactionRevokesUnlock() async throws {
        let controller = MobilePurchaseController()
        await controller.refresh()
        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isUnlocked)

        let transaction = try XCTUnwrap(
            session.allTransactions().first { $0.productIdentifier == AppStoreConfiguration.defaultLifetimeProductID }
        )
        try session.refundTransaction(identifier: transaction.identifier)
        await settle(controller, unlocked: false)

        XCTAssertFalse(controller.isUnlocked)
    }

    func testBulkSuggestionsBlockedFreeAndCompletedAfterProUnlockViaStoreKit() async throws {
        let previousReviewed = UserDefaults.standard.stringArray(forKey: AppStorageKeys.iOSReviewedAssets)
        UserDefaults.standard.removeObject(forKey: AppStorageKeys.iOSReviewedAssets)
        defer {
            if let previousReviewed {
                UserDefaults.standard.set(previousReviewed, forKey: AppStorageKeys.iOSReviewedAssets)
            } else {
                UserDefaults.standard.removeObject(forKey: AppStorageKeys.iOSReviewedAssets)
            }
        }

        let controller = MobilePurchaseController()
        await settle(controller, unlocked: false)
        XCTAssertFalse(controller.isUnlocked)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-pro-test-\(UUID().uuidString)", isDirectory: true)
        var allAssets: [UniversalMediaAsset] = []
        var groups: [UniversalExactGroup] = []
        let candidateCount = AppStoreConfiguration.freeReviewLimit + 5
        for index in 0..<candidateCount {
            let keeper = UniversalMediaAsset(
                id: "pro-k-\(index)",
                sourceID: LibrarySource.photos.id,
                reference: .file(root.appendingPathComponent("k_\(index).jpg")),
                displayName: "k_\(index).jpg",
                mediaKind: .image,
                byteCount: 1024,
                pixelWidth: 100,
                pixelHeight: 100
            )
            let copy = UniversalMediaAsset(
                id: "pro-c-\(index)",
                sourceID: LibrarySource.photos.id,
                reference: .file(root.appendingPathComponent("c_\(index).jpg")),
                displayName: "c_\(index).jpg",
                mediaKind: .image,
                byteCount: 1024,
                pixelWidth: 100,
                pixelHeight: 100
            )
            allAssets.append(keeper)
            allAssets.append(copy)
            groups.append(UniversalExactGroup(digest: "digest-\(index)", assets: [keeper, copy], keeperID: keeper.id))
        }

        let store = MobileKeptoraStore()
        store.replaceAssetsForTesting(allAssets)
        store.exactGroups = groups

        // Free tier hits 100-item limit -> triggers Pro paywall & registers pending action.
        let allowedFree = store.selectAllSuggestions(isUnlocked: controller.isUnlocked)
        XCTAssertFalse(allowedFree)
        XCTAssertTrue(store.selectedLibraryIDs.isEmpty)
        store.requireProUnlock {
            _ = store.selectAllSuggestions(isUnlocked: controller.isUnlocked)
        }
        XCTAssertEqual(store.modalRoute, .paywall)

        // Purchase Pro via StoreKit 2 -> refresh -> complete pending bulk selection automatically.
        try await buyLifetimeProduct()
        await settle(controller, unlocked: true)
        XCTAssertTrue(controller.isUnlocked)

        store.completePendingProUnlockIfNeeded(isUnlocked: controller.isUnlocked)
        store.dismissModal()
        XCTAssertEqual(store.selectedLibraryIDs.count, candidateCount)
        XCTAssertNil(store.modalRoute)

        // Fresh controller retains entitlement across relaunch.
        let relaunched = MobilePurchaseController()
        await settle(relaunched, unlocked: true)
        XCTAssertTrue(relaunched.isUnlocked)

        // Refund revokes Pro and re-enforces free limit on new attempts.
        let transaction = try XCTUnwrap(
            session.allTransactions().first { $0.productIdentifier == AppStoreConfiguration.defaultLifetimeProductID }
        )
        try session.refundTransaction(identifier: transaction.identifier)
        await settle(controller, unlocked: false)
        XCTAssertFalse(controller.isUnlocked)

        store.replaceLibrarySelection([])
        XCTAssertFalse(store.selectAllSuggestions(isUnlocked: controller.isUnlocked))
    }

    func testOfferCodeRedemptionSyncAndFailureStatusAndConcurrentRefreshCoalescing() async throws {
        let controller = MobilePurchaseController()
        async let r1: Void = controller.refresh(silentOnFailure: true)
        async let r2: Void = controller.refresh(silentOnFailure: false)
        _ = await (r1, r2)
        XCTAssertNotNil(controller.product)
        XCTAssertFalse(controller.isWorking)

        await controller.completeOfferCodeRedemption(.failure(NSError(domain: "SKTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid offer code."])))
        XCTAssertEqual(controller.statusMessage, "Invalid offer code.")

        try await buyLifetimeProduct()
        await controller.completeOfferCodeRedemption(.success(()))
        XCTAssertTrue(controller.isUnlocked)
        XCTAssertEqual(controller.statusMessage, L10n.tr("Keptora Pro is unlocked on this Apple Account."))
    }
}
