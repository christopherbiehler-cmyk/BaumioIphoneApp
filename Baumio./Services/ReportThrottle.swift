import Foundation

/// Drosselt stille Meldungen an den Server (Nutzung, App-Store-Transaktionen).
/// Der Zeitstempel wird erst nach erfolgreichem Senden gesetzt – ein Fehler führt beim nächsten Anlass zu einem neuen Versuch.
nonisolated struct ReportThrottle {
    static let platformInterval: TimeInterval = 6 * 3600
    static let transactionInterval: TimeInterval = 12 * 3600

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `id` ist die zuletzt gesendete Kennung (z. B. Transaktions-ID). Eine andere Kennung umgeht die Drosselung.
    func shouldSend(key: String, id: UInt64? = nil, interval: TimeInterval, now: Date = Date()) -> Bool {
        if let id, defaults.string(forKey: idKey(key)) != String(id) { return true }
        guard let last = defaults.object(forKey: timeKey(key)) as? Double else { return true }
        let elapsed = now.timeIntervalSince1970 - last
        // Negativ = Uhr wurde zurückgestellt → lieber senden als dauerhaft blockieren.
        return elapsed >= interval || elapsed < 0
    }

    func markSent(key: String, id: UInt64? = nil, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: timeKey(key))
        if let id { defaults.set(String(id), forKey: idKey(key)) }
    }

    // MARK: - Schlüssel

    /// Nutzungsmeldung je Konto, damit ein Kontowechsel auf demselben Gerät nicht blockiert wird.
    static func platformKey(userID: UUID) -> String { "touchPlatform.\(userID.uuidString.lowercased())" }

    static func transactionKey(originalTransactionID: UInt64) -> String { "appleTx.\(originalTransactionID)" }

    private func timeKey(_ key: String) -> String { "baumio.report.\(key).at" }
    private func idKey(_ key: String) -> String { "baumio.report.\(key).id" }
}
