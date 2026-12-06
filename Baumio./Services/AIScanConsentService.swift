import Foundation
import Observation

/// Wortlaut und Versionen der KI-Scan-Einwilligung – einzige Stelle in der App.
/// Muss mit der Web-App identisch sein: `textVersion` ändert sich bei JEDER Textänderung,
/// `consentVersion` nur bei inhaltlich neuer Einwilligung (erzwingt erneutes Einholen).
enum AIScanConsentText {
    static let consentVersion = 1
    static let textVersion = "2026-12-v1"   // TODO: auf den Wert der Web-App abgleichen

    static let title = "KI-Scan"
    static let body = "Das Bild wird zur Texterkennung einmalig an **Google Gemini** (USA) übertragen. Google verarbeitet das Bild und gibt die erkannten Felder zurück. Das Bild wird von Google nach der Verarbeitung nicht gespeichert.\n\nRechtsgrundlage: Vertragserfüllung (Art. 6 Abs. 1 lit. b DSGVO). Drittlandübertragung über EU-Standardvertragsklauseln.\n\nWeitere Infos in unserer Datenschutzerklärung. Du kannst die Einwilligung jederzeit in den Einstellungen widerrufen."
    static let confirmButton = "Verstanden & fortfahren"
}

enum AIScanConsentError: LocalizedError {
    case missing

    var errorDescription: String? {
        "Für den KI-Scan fehlt deine Einwilligung. Bitte erteile sie zuerst."
    }
}

/// Antwortzeile der View `my_ai_scan_consent`.
struct AIScanConsentRow: Decodable, Sendable {
    let granted: Bool
    let consentVersion: Int?
    let textVersion: String?

    enum CodingKeys: String, CodingKey {
        case granted
        case consentVersion = "consent_version"
        case textVersion = "text_version"
    }
}

/// Verwaltet die KI-Scan-Einwilligung: lokal gemerkt, per RPC `set_ai_scan_consent` auf dem Server gespeichert.
/// Der Server ist maßgeblich (`sync` übernimmt seinen Stand); ohne Netz gilt die lokale Entscheidung und
/// wird beim nächsten `sync` nachgesendet.
@MainActor
@Observable
final class AIScanConsentService {
    static let shared = AIScanConsentService()

    private enum Key {
        static let granted = "aiScanConsent.granted"
        static let consentVersion = "aiScanConsent.consentVersion"
        static let textVersion = "aiScanConsent.textVersion"
        static let pending = "aiScanConsent.pendingSync"
    }

    /// Lokal gültige Einwilligung (mindestens lokal erteilt, aktuelle Version) – gibt den Scan frei.
    private(set) var isGranted: Bool

    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        let d = UserDefaults.standard
        isGranted = d.bool(forKey: Key.granted)
            && d.integer(forKey: Key.consentVersion) >= AIScanConsentText.consentVersion
    }

    // MARK: - Lokale Entscheidung

    /// Merkt die Einwilligung sofort lokal und markiert sie zum Senden. Danach `sync` aufrufen.
    func grant() {
        store(granted: true,
              consentVersion: AIScanConsentText.consentVersion,
              textVersion: AIScanConsentText.textVersion)
        defaults.set(true, forKey: Key.pending)
    }

    /// Merkt den Widerruf sofort lokal und markiert ihn zum Senden. Danach `sync` aufrufen.
    func revoke() {
        store(granted: false,
              consentVersion: AIScanConsentText.consentVersion,
              textVersion: AIScanConsentText.textVersion)
        defaults.set(true, forKey: Key.pending)
    }

    /// Bei Logout/Kontolöschung: lokalen Stand verwerfen (gehört zum Konto, nicht zum Gerät).
    func resetLocal() {
        for key in [Key.granted, Key.consentVersion, Key.textVersion, Key.pending] {
            defaults.removeObject(forKey: key)
        }
        isGranted = false
    }

    // MARK: - Server-Abgleich

    /// Sendet eine offene lokale Entscheidung nach und übernimmt danach den Serverstand.
    /// Ohne Netz bleibt alles unverändert und wird beim nächsten Aufruf erneut versucht.
    func sync(accessToken: String) async {
        guard !isSyncing else { return }
        let supabase = SupabaseService()
        guard supabase.isConfigured else { return }
        isSyncing = true
        defer { isSyncing = false }

        if defaults.bool(forKey: Key.pending) {
            let consentVersion = defaults.integer(forKey: Key.consentVersion)
            let textVersion = defaults.string(forKey: Key.textVersion) ?? AIScanConsentText.textVersion
            do {
                try await supabase.setAIScanConsent(
                    granted: defaults.bool(forKey: Key.granted),
                    consentVersion: consentVersion,
                    textVersion: textVersion,
                    accessToken: accessToken
                )
                defaults.set(false, forKey: Key.pending)
            } catch {
                // Offen lassen und später erneut senden; den Serverstand jetzt nicht übernehmen,
                // sonst würde er die neuere lokale Entscheidung überschreiben.
                return
            }
        }

        do {
            if let row = try await supabase.fetchAIScanConsent(accessToken: accessToken) {
                store(granted: row.granted,
                      consentVersion: row.consentVersion ?? AIScanConsentText.consentVersion,
                      textVersion: row.textVersion ?? AIScanConsentText.textVersion)
            }
            // Keine Zeile: Server kennt keine Entscheidung – lokaler Stand bleibt.
        } catch {
            // Offline: lokaler Stand gilt weiter.
        }
    }

    // MARK: - Intern

    private func store(granted: Bool, consentVersion: Int, textVersion: String) {
        defaults.set(granted, forKey: Key.granted)
        defaults.set(consentVersion, forKey: Key.consentVersion)
        defaults.set(textVersion, forKey: Key.textVersion)
        isGranted = granted && consentVersion >= AIScanConsentText.consentVersion
    }
}
