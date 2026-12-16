import Combine
import Foundation
import KeptoraCore
import StoreKit
import SwiftUI

@MainActor
final class StoreEntitlementController: ObservableObject {
    enum PaywallHost { case main, settings }
    static let lifetimeProductID = AppStoreConfiguration.defaultLifetimeProductID

    @Published private(set) var lifetimeProduct: Product?
    /// Starts from the last state StoreKit confirmed, so a paying user doesn't see the paywall flash
    /// while entitlements load. StoreKit verifies it again right after launch.
    @Published private(set) var isLifetimeUnlocked = false {
        didSet { if isLifetimeUnlocked != oldValue { defaults.set(isLifetimeUnlocked, forKey: lastKnownUnlockedKey) } }
    }
    @Published private(set) var isWorking = false
    @Published private(set) var statusMessage: String?
    @Published var isShowingPaywall = false
    @Published private(set) var paywallHost: PaywallHost = .main
    @Published private(set) var paywallReason: PaywallReason = .settings
    @Published private(set) var reviewedAssetIDs: Set<String>
    private var reservedAssetIDs: Set<String> = []

    private let defaults: UserDefaults
    private let reviewedAssetsKey = "Keptora.Trial.ReviewedAssetIDs.v1"
    private let lastKnownUnlockedKey = "Keptora.Store.LastKnownLifetimeUnlocked.v1"
    private var transactionUpdatesTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reviewedAssetIDs = Set(defaults.stringArray(forKey: reviewedAssetsKey) ?? [])
        isLifetimeUnlocked = defaults.bool(forKey: lastKnownUnlockedKey)
        // Purchases made elsewhere (another device, Ask to Buy, an offer code) and refunds or
        // revocations arrive here while the app runs.
        transactionUpdatesTask = Task { [weak self] in
            await self?.refreshEntitlement()
            for await result in Transaction.updates {
                guard let self else { return }
                switch result {
                case .verified(let transaction):
                    if transaction.productID == Self.lifetimeProductID {
                        if transaction.revocationDate != nil {
                            self.isLifetimeUnlocked = false
                        } else {
                            self.isLifetimeUnlocked = true
                            self.isShowingPaywall = false
                            self.statusMessage = nil
                        }
                    }
                    await transaction.finish()
                    await self.refreshEntitlement()
                case .unverified(_, let error):
                    self.statusMessage = L10n.format("Unverified transaction: %@", error.localizedDescription)
                }
            }
        }
    }

    deinit { transactionUpdatesTask?.cancel() }

    var accessPolicy: AccessPolicy {
        AccessPolicy(isLifetimeUnlocked: isLifetimeUnlocked, reviewedAssetIDs: reviewedAssetIDs.union(reservedAssetIDs))
    }

    var requiresProductConfiguration: Bool {
        let trimmedProductID = Self.lifetimeProductID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedProductID.isEmpty || trimmedProductID.contains("yourcompany") || trimmedProductID.contains("example")
    }
    var entitlementLabel: String {
        if isLifetimeUnlocked { return L10n.tr("Unlocked") }
        return lifetimeProduct?.displayPrice ?? L10n.tr("Product configuration required")
    }
    var purchaseButtonLabel: String {
        if isLifetimeUnlocked { return L10n.tr("Purchased") }
        return lifetimeProduct.map { L10n.format("Unlock for %@", $0.displayPrice) } ?? L10n.tr("Lifetime Product Unavailable")
    }
    var trialLabel: String {
        if isLifetimeUnlocked { return L10n.tr("Unlimited reviews") }
        return L10n.format("%1$lld of %2$lld free reviews remaining", Int64(accessPolicy.freeReviewsRemaining), Int64(AccessPolicy.freeReviewLimit))
    }

    func authorizeReviews(_ assetIDs: [AssetID]) -> Bool {
        guard accessPolicy.allowsReviews(assetIDs: assetIDs) else {
            presentPaywall(.reviewLimit)
            return false
        }
        for id in assetIDs {
            reservedAssetIDs.insert(id.rawValue)
        }
        return true
    }

    func recordReviews(_ assetIDs: [AssetID]) {
        for id in assetIDs {
            reservedAssetIDs.remove(id.rawValue)
        }
        guard !isLifetimeUnlocked else { return }
        var changed = false
        for assetID in assetIDs {
            changed = reviewedAssetIDs.insert(assetID.rawValue).inserted || changed
        }
        guard changed else { return }
        defaults.set(Array(reviewedAssetIDs).sorted(), forKey: reviewedAssetsKey)
    }

    func presentPaywall(_ reason: PaywallReason, host: PaywallHost = .main) {
        paywallHost = host
        paywallReason = reason
        isShowingPaywall = true
    }
    func paywallBinding(for host: PaywallHost) -> Binding<Bool> {
        Binding(get: { self.isShowingPaywall && self.paywallHost == host }, set: { value in
            if self.paywallHost == host { self.isShowingPaywall = value }
        })
    }

    func refresh() async {
        if let existing = refreshTask {
            await existing.value
            return
        }
        guard !isWorking else { return }
        let task = Task { @MainActor in
            isWorking = true
            defer {
                isWorking = false
                refreshTask = nil
            }
            statusMessage = nil
            // Entitlements are cached locally by StoreKit, so resolve them first: a paying user
            // must stay unlocked even when the product query fails offline.
            await refreshEntitlement()
            do {
                lifetimeProduct = try await Product.products(for: [Self.lifetimeProductID]).first
                if lifetimeProduct == nil && !isLifetimeUnlocked {
                    statusMessage = L10n.tr("Keptora Pro is unavailable right now. Check your internet connection and try again.")
                }
            } catch {
                if !isLifetimeUnlocked {
                    statusMessage = L10n.format("Purchases could not be refreshed: %@", error.localizedDescription)
                }
            }
        }
        refreshTask = task
        await task.value
    }

    func purchaseLifetime() async {
        guard !isWorking else { return }
        guard let lifetimeProduct, !isLifetimeUnlocked else { return }
        isWorking = true
        defer { isWorking = false }
        statusMessage = nil
        do {
            switch try await lifetimeProduct.purchase() {
            case .success(.unverified(_, _)):
                // Nothing is unlocked for a transaction the App Store didn't sign. It stays unfinished so
                // StoreKit can deliver it again through Transaction.updates once it verifies.
                await refreshEntitlement()
                statusMessage = isLifetimeUnlocked
                    ? L10n.tr("Keptora Pro is unlocked on this Apple Account.")
                    : L10n.tr("The App Store transaction could not be verified.")
            case .success(.verified(let transaction)):
                if transaction.productID == Self.lifetimeProductID && transaction.revocationDate == nil {
                    isLifetimeUnlocked = true
                    isShowingPaywall = false
                }
                await transaction.finish()
                await refreshEntitlement()
                statusMessage = isLifetimeUnlocked
                    ? L10n.tr("Keptora Pro is unlocked on this Apple Account.")
                    : L10n.tr("The App Store transaction could not be verified.")
            case .pending:
                statusMessage = L10n.tr("Purchase is pending approval.")
            case .userCancelled:
                statusMessage = L10n.tr("Purchase cancelled.")
            @unknown default:
                statusMessage = L10n.tr("Purchase returned an unknown state.")
            }
        } catch {
            statusMessage = Self.isUserCancellation(error)
                ? L10n.tr("Purchase cancelled.")
                : L10n.format("Purchase failed: %@", error.localizedDescription)
        }
    }

    func restorePurchases() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        statusMessage = nil

        // Resolve cached local entitlements first to avoid password modal and allow offline restore
        await refreshEntitlement()
        if isLifetimeUnlocked {
            statusMessage = L10n.tr("Purchase restored.")
            isShowingPaywall = false
            return
        }

        do {
            try await AppStore.sync()
            await refreshEntitlement()
            statusMessage = isLifetimeUnlocked
                ? L10n.tr("Purchase restored.")
                : L10n.tr("No lifetime purchase was found for this Apple Account.")
            if isLifetimeUnlocked { isShowingPaywall = false }
        } catch {
            // Closing the App Store sign-in is not a failure.
            statusMessage = Self.isUserCancellation(error) ? nil : L10n.format("Restore failed: %@", error.localizedDescription)
        }
    }

    static func isUserCancellation(_ error: Error) -> Bool {
        if let storeError = error as? StoreKitError, case .userCancelled = storeError { return true }
        if let skError = error as? SKError, skError.code == .paymentCancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    func completeOfferCodeRedemption(_ result: Result<Void, Error>) async {
        switch result {
        case .success:
            statusMessage = nil
            // The redeemed transaction reaches the local entitlements (and Transaction.updates) shortly
            // after the sheet closes. Check again for a few seconds instead of AppStore.sync(),
            // which can ask the person to sign in.
            await refreshEntitlement()
            var attempts = 0
            while !isLifetimeUnlocked && attempts < 10 {
                attempts += 1
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { break }
                await refreshEntitlement()
            }
            if isLifetimeUnlocked {
                statusMessage = L10n.tr("Keptora Pro is unlocked on this Apple Account.")
                isShowingPaywall = false
            }
        case .failure(let error):
            statusMessage = error.localizedDescription
        }
    }

    private func refreshEntitlement() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.productID == Self.lifetimeProductID else { continue }
            if transaction.revocationDate == nil {
                unlocked = true
            }
        }
        isLifetimeUnlocked = unlocked
    }
}
