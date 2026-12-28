import Observation
import PrivateIPCore
import StoreKit

/// Subscriptions through Apple. Prices always come from the App Store, never from the code.
@MainActor @Observable
final class PlanStore: PlanSource {
    enum Purchase { case active, waitingForApproval, cancelled }
    static let monthlyID = "privateip.monthly", yearlyID = "privateip.yearly"

    private(set) var monthly: Product?
    private(set) var yearly: Product?
    /// Apple gives one free trial per Apple ID, so "7 days free" is only shown to people who can get it.
    private(set) var trialDays: Int?
    private(set) var entitlement: Entitlement?
    private(set) var loadFailed = false
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var firstCheck: Task<Void, Never>?
    /// Proof for our server, signed by Apple.
    @ObservationIgnored private(set) var signedPurchase: SignedPurchase?
    /// Called when Apple reports a renewal, refund or approval.
    @ObservationIgnored var onUpdate: (@MainActor () async -> Void)?

    /// Apple only lists plans that are running, including the extra days after a failed card.
    var isActive: Bool { entitlement != nil }
    var product: Product? { entitlement?.productID == Self.monthlyID ? monthly : yearly }

    func start() async {
        if updates == nil {
            updates = Task { [weak self] in
                for await update in Transaction.updates {
                    if case .verified(let transaction) = update { await transaction.finish() }
                    await self?.refreshEntitlement()
                    await self?.onUpdate?()
                }
            }
        }
        await ready()
        await loadProducts()
    }

    func ready() async {
        if firstCheck == nil { firstCheck = Task { await refreshEntitlement() } }
        await firstCheck?.value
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

    func buy(_ product: Product) async throws -> Purchase {
        switch try await product.purchase() {
        case .success(let result):
            guard case .verified(let transaction) = result else { throw StoreKitError.unknown }
            await transaction.finish()
            await refreshEntitlement()
            await refreshTrial()
            return .active
        case .pending: return .waitingForApproval
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    func restore() async throws -> Bool {
        try await AppStore.sync()
        await refreshEntitlement()
        return isActive
    }

    func refreshEntitlement() async {
        var found: Entitlement?
        var proof: SignedPurchase?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil, let expires = t.expirationDate,
                  [Self.monthlyID, Self.yearlyID].contains(t.productID) else { continue }
            if let found, found.expires > expires { continue }
            found = Entitlement(productID: t.productID, expires: expires, isTrial: t.offer?.type == .introductory,
                                renews: await willRenew(t))
            proof = SignedPurchase(jws: result.jwsRepresentation, originalID: String(t.originalID), transactionID: String(t.id))
        }
        signedPurchase = proof
        if entitlement != found { entitlement = found }
    }

    private func willRenew(_ transaction: Transaction) async -> Bool {
        guard let status = await transaction.subscriptionStatus, case .verified(let info) = status.renewalInfo else { return false }
        return info.willAutoRenew
    }
}
