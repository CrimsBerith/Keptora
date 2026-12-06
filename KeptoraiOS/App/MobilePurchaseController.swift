import KeptoraCore
import StoreKit
import SwiftUI

@MainActor
final class MobilePurchaseController: ObservableObject {
    static let productID = AppStoreConfiguration.defaultLifetimeProductID

    @Published private(set) var product: Product?
    @Published private(set) var isUnlocked = false
    @Published private(set) var isWorking = false
    @Published private(set) var statusMessage: String?

    private var updatesTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshRequiresErrorReport = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        updatesTask = Task { [weak self] in
            await self?.refreshEntitlement()
            for await update in Transaction.updates {
                guard let self else { return }
                switch update {
                case .verified(let transaction):
                    if transaction.productID == Self.productID {
                        if transaction.revocationDate != nil {
                            self.isUnlocked = false
                        } else {
                            self.isUnlocked = true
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

    deinit { updatesTask?.cancel() }

    func refresh(silentOnFailure: Bool = false) async {
        if !silentOnFailure {
            refreshRequiresErrorReport = true
        }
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
                refreshRequiresErrorReport = false
            }
            statusMessage = nil
            // Resolve cached entitlements first so an offline product query cannot lock out a paying user.
            await refreshEntitlement()
            do {
                product = try await Product.products(for: [Self.productID]).first
                if product == nil && !isUnlocked && refreshRequiresErrorReport {
                    statusMessage = L10n.tr("Keptora Pro is unavailable right now. Check your internet connection and try again.")
                }
            } catch {
                if !isUnlocked && refreshRequiresErrorReport {
                    statusMessage = error.localizedDescription
                }
            }
        }
        refreshTask = task
        await task.value
    }

    func clearCancelledStatusIfLocked() {
        guard !isUnlocked, statusMessage == L10n.tr("Purchase cancelled.") else { return }
        statusMessage = nil
    }

    func purchase() async {
        guard !isWorking else { return }
        guard let product, !isUnlocked else { return }
        isWorking = true
        defer { isWorking = false }
        statusMessage = nil
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                if transaction.productID == Self.productID && transaction.revocationDate == nil {
                    isUnlocked = true
                }
                await transaction.finish()
                await refreshEntitlement()
                statusMessage = isUnlocked
                    ? L10n.tr("Keptora Pro is unlocked on this Apple Account.")
                    : L10n.tr("The purchase could not be verified.")
            case .success(.unverified(_, let error)):
                statusMessage = L10n.format("Unverified transaction: %@", error.localizedDescription)
            case .pending:
                statusMessage = L10n.tr("Purchase is pending approval.")
            case .userCancelled:
                statusMessage = L10n.tr("Purchase cancelled.")
            default:
                statusMessage = L10n.tr("The purchase could not be verified.")
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func restore() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        statusMessage = nil

        // Check local cached entitlements first
        await refreshEntitlement()
        if isUnlocked {
            statusMessage = L10n.tr("Purchase restored.")
            return
        }

        do {
            try await AppStore.sync()
            await refreshEntitlement()
            statusMessage = isUnlocked
                ? L10n.tr("Purchase restored.")
                : L10n.tr("No purchase was found for this Apple Account.")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func completeOfferCodeRedemption(_ result: Result<Void, Error>) async {
        switch result {
        case .success:
            statusMessage = nil
            await refreshEntitlement()
            if !isUnlocked {
                try? await AppStore.sync()
                await refreshEntitlement()
            }
            if isUnlocked {
                statusMessage = L10n.tr("Keptora Pro is unlocked on this Apple Account.")
            }
        case .failure(let error):
            statusMessage = error.localizedDescription
        }
    }

    private func refreshEntitlement() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productID == Self.productID else { continue }
            if transaction.revocationDate == nil {
                unlocked = true
            }
        }
        isUnlocked = unlocked
    }
}
