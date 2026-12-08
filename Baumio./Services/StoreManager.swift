import Foundation
import StoreKit

/// Signierte Pro-Transaktion mit den IDs, die die Drosselung der Server-Meldung braucht.
nonisolated struct StoreTransactionSnapshot: Sendable, Equatable {
    let jws: String
    let transactionID: UInt64
    let originalTransactionID: UInt64

    var throttleKey: String { ReportThrottle.transactionKey(originalTransactionID: originalTransactionID) }
}

/// Verwaltet das Pro-Abo über StoreKit 2 (In-App-Käufe).
/// Apple verlangt, dass digitale Abos in der App ausschließlich über In-App-Käufe laufen.
@MainActor
@Observable
final class StoreManager {
    /// Produkt-ID des Monats-Abos. Muss exakt mit App Store Connect / der .storekit-Datei übereinstimmen.
    static let proProductID = "de.baumio.pro.monthly.3"

    private(set) var products: [Product] = []
    private(set) var isSubscribed = false
    private(set) var isPurchasing = false
    private(set) var isLoadingProducts = false
    var purchaseError: String?
    /// Neutrale Rückmeldung (z. B. „Abo wiederhergestellt“, „Kauf wartet auf Genehmigung“).
    var infoMessage: String?

    /// Supabase-User-ID des angemeldeten Kontos. Ein Abo zählt nur für das Konto, mit dem es gekauft wurde
    /// (`appAccountToken`). Ältere Käufe ohne Token bleiben für alle Konten gültig.
    var accountToken: UUID?

    /// Wird aufgerufen, nachdem sich die Berechtigung geändert hat (Kauf, Wiederherstellen, Verlängerung).
    /// Die App meldet die signierte Transaktion dann still an den Server, der das Abo prüft und `profiles.plan` setzt.
    /// `snapshot` ist die auslösende Transaktion; bei `nil` (z. B. Wiederherstellen) gilt die aktuelle Berechtigung.
    var onEntitlementChanged: ((StoreTransactionSnapshot?) async -> Void)?

    private let throttle = ReportThrottle()

    private var updatesTask: Task<Void, Never>?

    init() {
        updatesTask = observeTransactionUpdates()
        Task {
            await loadProducts()
            await refreshSubscriptionStatus()
        }
    }

    var proProduct: Product? {
        products.first { $0.id == Self.proProductID }
    }

    /// Anzeigepreis des Abos, z. B. "8,99 €". Fällt auf den Platzhalter zurück, wenn das Produkt noch nicht geladen ist.
    var proDisplayPrice: String {
        proProduct?.displayPrice ?? "8,99 €"
    }

    /// Länge des kostenlosen Testzeitraums in Tagen – direkt aus dem StoreKit-Produkt.
    var trialDays: Int? {
        guard let offer = proProduct?.subscription?.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        let period = offer.period
        switch period.unit {
        case .day: return period.value
        case .week: return period.value * 7
        case .month: return period.value * 30
        case .year: return period.value * 365
        @unknown default: return nil
        }
    }

    /// z. B. „14 Tage kostenlos testen“ (Fallback, solange das Produkt nicht geladen ist).
    var trialTitle: String {
        if let days = trialDays { return "\(days) Tage kostenlos testen" }
        return "Kostenlos testen"
    }

    var trialBadge: String {
        if let days = trialDays { return "\(days) Tage gratis" }
        return "Gratis testen"
    }

    func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            products = try await Product.products(for: [Self.proProductID])
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    /// Startet den Kauf des Pro-Abos. `appAccountToken` (Supabase-User-ID) wird mit der
    /// Transaktion verknüpft, damit die Server-Benachrichtigung den Kauf dem Nutzer zuordnen kann.
    @discardableResult
    func purchasePro(appAccountToken: UUID? = nil) async -> Bool {
        purchaseError = nil
        infoMessage = nil
        if proProduct == nil {
            await loadProducts()
        }
        guard let product = proProduct else {
            purchaseError = "Das Abo ist aktuell nicht verfügbar. Bitte versuche es später erneut."
            return false
        }

        isPurchasing = true
        defer { isPurchasing = false }

        do {
            var options: Set<Product.PurchaseOption> = []
            if let appAccountToken {
                options.insert(.appAccountToken(appAccountToken))
            }
            let result = try await product.purchase(options: options)
            switch result {
            case .success(let verification):
                switch verification {
                case .unverified(let tx, _):
                    await tx.finish()
                    purchaseError = StoreError.failedVerification.localizedDescription
                    return false
                case .verified(let tx):
                    await tx.finish()
                    await refreshSubscriptionStatus()
                    // Neue Transaktions-ID → die Drosselung greift nicht, der Kauf wird sofort gemeldet.
                    await onEntitlementChanged?(snapshot(of: verification))
                    return isSubscribed
                }
            case .pending:
                infoMessage = "Der Kauf wartet noch auf Genehmigung (z. B. Familienfreigabe). Pro wird nach der Freigabe automatisch aktiviert."
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            purchaseError = error.localizedDescription
            return false
        }
    }

    /// Stellt frühere Käufe wieder her (z. B. nach Neuinstallation oder Gerätewechsel).
    func restore() async {
        purchaseError = nil
        infoMessage = nil
        do {
            try await AppStore.sync()
        } catch {
            purchaseError = error.localizedDescription
            return
        }
        await refreshSubscriptionStatus()
        await onEntitlementChanged?(nil)
        infoMessage = isSubscribed ? "Dein Abo wurde wiederhergestellt." : "Es wurden keine aktiven Käufe für dieses Konto gefunden."
    }

    /// Gibt den JWS-String der aktuellen Pro-Transaktion zurück (für Trial-Erkennung in der Edge Function).
    func currentTransactionJWS() async -> String? {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.proProductID,
               transaction.revocationDate == nil,
               belongsToCurrentAccount(transaction) {
                return result.jwsRepresentation
            }
        }
        return nil
    }

    /// Aktuelle Pro-Transaktion samt IDs (für die Server-Meldung).
    func currentProTransaction() async -> StoreTransactionSnapshot? {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.proProductID,
               transaction.revocationDate == nil,
               belongsToCurrentAccount(transaction) {
                return snapshot(of: result)
            }
        }
        return nil
    }

    /// Ob die Transaktion jetzt an den Server gemeldet werden soll: höchstens alle 12 Stunden je
    /// `originalTransactionID`, eine neue Transaktions-ID (Kauf, Verlängerung, Ende der Testphase) sofort.
    func shouldReport(_ snapshot: StoreTransactionSnapshot, now: Date = Date()) -> Bool {
        throttle.shouldSend(key: snapshot.throttleKey, id: snapshot.transactionID, interval: ReportThrottle.transactionInterval, now: now)
    }

    func markReported(_ snapshot: StoreTransactionSnapshot, now: Date = Date()) {
        throttle.markSent(key: snapshot.throttleKey, id: snapshot.transactionID, now: now)
    }

    /// Prüft die aktuell gültigen Berechtigungen und setzt `isSubscribed`.
    func refreshSubscriptionStatus() async {
        var active = false
        for await result in Transaction.currentEntitlements {
            guard let transaction = try? checkVerified(result) else { continue }
            guard transaction.productID == Self.proProductID, transaction.revocationDate == nil else { continue }
            guard belongsToCurrentAccount(transaction) else { continue }
            if let expiration = transaction.expirationDate {
                if expiration > Date() { active = true }
            } else {
                active = true
            }
        }
        isSubscribed = active
    }

    func reset() {
        isSubscribed = false
        accountToken = nil
        infoMessage = nil
        purchaseError = nil
    }

    /// Ohne angemeldetes Konto (Demo-Modus) zählt jede Transaktion; sonst nur Käufe dieses Kontos oder ältere ohne Token.
    private func belongsToCurrentAccount(_ transaction: Transaction) -> Bool {
        guard let accountToken else { return true }
        guard let owner = transaction.appAccountToken else { return true }
        return owner == accountToken
    }

    private func snapshot(of result: VerificationResult<Transaction>) -> StoreTransactionSnapshot? {
        guard case .verified(let transaction) = result, transaction.productID == Self.proProductID else { return nil }
        return StoreTransactionSnapshot(
            jws: result.jwsRepresentation,
            transactionID: transaction.id,
            originalTransactionID: transaction.originalID
        )
    }

    private func observeTransactionUpdates() -> Task<Void, Never> {
        Task { [weak self] in
            for await result in Transaction.updates {
                // Nur verifizierte Updates dieses Produkts werden gemeldet und abgeschlossen.
                let snapshot = await self?.snapshot(of: result)
                if snapshot != nil, case .verified(let transaction) = result {
                    await transaction.finish()
                }
                await self?.refreshSubscriptionStatus()
                await self?.onEntitlementChanged?(snapshot)
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreError.failedVerification
        case .verified(let safe):
            return safe
        }
    }

    enum StoreError: LocalizedError {
        case failedVerification

        var errorDescription: String? {
            switch self {
            case .failedVerification: "Der Kauf konnte nicht verifiziert werden."
            }
        }
    }
}
