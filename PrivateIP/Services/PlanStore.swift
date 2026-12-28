import Observation
import PrivateIPCore
import StoreKit

struct Entitlement: Equatable {
    let productID: String
    let expires: Date
    let isTrial: Bool
    let renews: Bool
}

/// Subscriptions through Apple. Prices always come from the App Store, never from the code.
@MainActor @Observable
final class PlanStore {
    static let monthlyID = "privateip.monthly", yearlyID = "privateip.yearly"

    private(set) var monthly: Product?
    private(set) var yearly: Product?
    /// Apple gives one free trial per Apple ID, so "7 days free" is only shown to people who can get it.
    private(set) var trialDays: Int?
    private(set) var entitlement: Entitlement?
    private(set) var loadFailed = false
    @ObservationIgnored private var updates: Task<Void, Never>?

    var isActive: Bool { entitlement.map { $0.expires > .now } ?? false }
    var product: Product? { entitlement?.productID == Self.monthlyID ? monthly : yearly }

    func start() async {
        if updates == nil {
            updates = Task { [weak self] in
                for await update in Transaction.updates {
                    if case .verified(let transaction) = update { await transaction.finish() }
                    await self?.refreshEntitlement()
                }
            }
        }
        await loadProducts()
        await refreshEntitlement()
    }

    func loadProducts() async {
        let products = (try? await Product.products(for: [Self.monthlyID, Self.yearlyID])) ?? []
        monthly = products.first { $0.id == Self.monthlyID }
        yearly = products.first { $0.id == Self.yearlyID }
        loadFailed = monthly == nil || yearly == nil
        await refreshTrial()
    }

    private func refreshTrial() async {
        trialDays = nil
        guard let subscription = yearly?.subscription, let offer = subscription.introductoryOffer,
              offer.paymentMode == .freeTrial, await subscription.isEligibleForIntroOffer else { return }
        switch offer.period.unit {
        case .day: trialDays = offer.period.value
        case .week: trialDays = offer.period.value * 7
        default: break
        }
    }

    /// True once the plan is active. False if the user backed out or Apple is waiting for approval.
    func buy(_ product: Product) async throws -> Bool {
        guard case .success(let result) = try await product.purchase(), case .verified(let transaction) = result else { return false }
        await transaction.finish()
        await refreshEntitlement()
        await refreshTrial()
        return isActive
    }

    func restore() async throws -> Bool {
        try await AppStore.sync()
        await refreshEntitlement()
        return isActive
    }

    func refreshEntitlement() async {
        var found: Entitlement?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil, let expires = t.expirationDate,
                  [Self.monthlyID, Self.yearlyID].contains(t.productID) else { continue }
            if let found, found.expires > expires { continue }
            found = Entitlement(productID: t.productID, expires: expires, isTrial: t.offer?.type == .introductory,
                                renews: await willRenew(t))
        }
        entitlement = found
    }

    private func willRenew(_ transaction: Transaction) async -> Bool {
        guard let status = await transaction.subscriptionStatus, case .verified(let info) = status.renewalInfo else { return false }
        return info.willAutoRenew
    }
}
