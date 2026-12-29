import Foundation
import Observation

// MARK: - Tolerantes Lesen (KI-Antworten sind nicht immer sauber typisiert)

/// Ein Element, das beim Dekodieren scheitern darf, ohne die ganze Liste zu verwerfen.
nonisolated private struct Failable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

nonisolated enum KIZahl {
    /// „1.234,56“, „1234.5“ und „12 €“ → Double. Nicht lesbar → nil.
    static func parse(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty else { return nil }
        if s.contains(",") { s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(s)
    }

    static func zahl(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return parse(s) }
        return nil
    }

    static func text(_ any: Any?) -> String? {
        guard let s = any as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

nonisolated extension KeyedDecodingContainer {
    func zahl(_ key: Key) -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return KIZahl.parse(s) }
        return nil
    }

    func text(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let d = try? decodeIfPresent(Double.self, forKey: key) {
            return d == d.rounded() ? String(Int(d)) : String(d)
        }
        return nil
    }

    func liste<T: Decodable>(_ key: Key, of type: T.Type) -> [T] {
        ((try? decodeIfPresent([Failable<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
    }

    func textListe(_ key: Key) -> [String] {
        liste(key, of: String.self)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Belegdetails (quotes.details / costs.details)

/// Positionen und Kontaktdaten eines gescannten Angebots oder einer Rechnung.
nonisolated struct BelegDetails: Codable, Hashable, Sendable {
    struct Position: Codable, Hashable, Sendable {
        var text: String
        var menge: Double?
        var einheit: String?
        var gesamtpreis: Double?

        enum CodingKeys: String, CodingKey { case text, menge, einheit, gesamtpreis }

        init(text: String, menge: Double? = nil, einheit: String? = nil, gesamtpreis: Double? = nil) {
            self.text = text; self.menge = menge; self.einheit = einheit; self.gesamtpreis = gesamtpreis
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = c.text(.text) ?? ""
            menge = c.zahl(.menge)
            einheit = c.text(.einheit)
            gesamtpreis = c.zahl(.gesamtpreis)
        }
    }

    struct Kontakt: Codable, Hashable, Sendable {
        var adresse: String?
        var telefon: String?
        var email: String?

        init(adresse: String? = nil, telefon: String? = nil, email: String? = nil) {
            self.adresse = adresse; self.telefon = telefon; self.email = email
        }

        enum CodingKeys: String, CodingKey { case adresse, telefon, email }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            adresse = c.text(.adresse); telefon = c.text(.telefon); email = c.text(.email)
        }
    }

    var positionen: [Position]
    var netto: Double?
    var mwstSatz: Double?
    var mwstBetrag: Double?
    var kontakt: Kontakt

    enum CodingKeys: String, CodingKey {
        case positionen, netto, kontakt
        case mwstSatz = "mwst_satz"
        case mwstBetrag = "mwst_betrag"
    }

    init(positionen: [Position] = [], netto: Double? = nil, mwstSatz: Double? = nil, mwstBetrag: Double? = nil, kontakt: Kontakt = Kontakt()) {
        self.positionen = positionen; self.netto = netto
        self.mwstSatz = mwstSatz; self.mwstBetrag = mwstBetrag; self.kontakt = kontakt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        positionen = c.liste(.positionen, of: Position.self).filter { !$0.text.isEmpty }
        netto = c.zahl(.netto)
        mwstSatz = c.zahl(.mwstSatz)
        mwstBetrag = c.zahl(.mwstBetrag)
        kontakt = (try? c.decodeIfPresent(Kontakt.self, forKey: .kontakt)) ?? Kontakt()
    }

    /// Liest die Zusatzfelder aus der Antwort von `process-document` (flach: `positionen`, `netto`, `adresse` …).
    static func ausScan(_ roh: [String: Any]) -> BelegDetails? {
        var positionen: [Position] = []
        if let liste = roh["positionen"], JSONSerialization.isValidJSONObject(liste),
           let data = try? JSONSerialization.data(withJSONObject: liste),
           let gelesen = try? JSONDecoder().decode([Failable<Position>].self, from: data) {
            positionen = gelesen.compactMap(\.value).filter { !$0.text.isEmpty }
        }
        let details = BelegDetails(
            positionen: positionen,
            netto: KIZahl.zahl(roh["netto"]),
            mwstSatz: KIZahl.zahl(roh["mwst_satz"]),
            mwstBetrag: KIZahl.zahl(roh["mwst_betrag"]),
            kontakt: Kontakt(adresse: KIZahl.text(roh["adresse"]), telefon: KIZahl.text(roh["telefon"]), email: KIZahl.text(roh["email"]))
        )
        let leer = positionen.isEmpty && details.netto == nil && details.mwstSatz == nil && details.mwstBetrag == nil
            && details.kontakt == Kontakt()
        return leer ? nil : details
    }
}

/// Liest `details` aus einer Datenbankzeile, ohne bei kaputtem JSON das ganze Laden scheitern zu lassen.
nonisolated struct LenientBelegDetails: Decodable, Sendable {
    let value: BelegDetails?
    init(from decoder: Decoder) throws { value = try? BelegDetails(from: decoder) }
}

// MARK: - Skonto

nonisolated enum Skonto {
    /// Skonto über 20 % ist unrealistisch und wird als Lesefehler verworfen.
    static let maxProzent = 20.0

    struct Regel: Equatable, Sendable {
        let prozent: Decimal
        let bis: Date
    }

    /// Übernimmt Skonto nur bei 0 < Prozent ≤ 20 und bekanntem Enddatum.
    /// Enddatum = `bis`, sonst Rechnungsdatum + `tage`. Ohne Datum kein Skonto.
    static func regel(prozent: Double?, bis: Date?, tage: Int?, rechnungsdatum: Date?, calendar: Calendar = .current) -> Regel? {
        guard let prozent, prozent > 0, prozent <= maxProzent else { return nil }
        let ende: Date
        if let bis {
            ende = bis
        } else if let tage, tage >= 0, let rechnungsdatum,
                  let berechnet = calendar.date(byAdding: .day, value: tage, to: rechnungsdatum) {
            ende = berechnet
        } else {
            return nil
        }
        return Regel(prozent: Decimal(string: String(prozent)) ?? Decimal(prozent), bis: ende)
    }

    /// Ersparnis = Betrag × Prozent / 100.
    static func ersparnis(betrag: Decimal, prozent: Decimal) -> Decimal {
        betrag * prozent / 100
    }

    static func istOffen(status: String) -> Bool {
        !["bezahlt", "storniert"].contains(status.lowercased())
    }

    /// Skonto läuft noch (heute oder später), und die Rechnung ist weder bezahlt noch storniert.
    static func istLaufend(bis: Date?, status: String, jetzt: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let bis, istOffen(status: status) else { return false }
        return calendar.startOfDay(for: bis) >= calendar.startOfDay(for: jetzt)
    }

    static func datumText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM.yyyy"
        return f.string(from: date)
    }

    static func prozentText(_ prozent: Decimal) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .decimal
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 2
        return f.string(from: NSDecimalNumber(decimal: prozent)) ?? "\(prozent)"
    }

    /// Hinweis im Bestätigungsformular des Scans.
    static func formularHinweis(_ regel: Regel) -> String {
        "\(prozentText(regel.prozent)) % Skonto bis \(datumText(regel.bis)) – wir erinnern dich einen Tag vorher."
    }

    static let erinnerungTitel = "Skonto läuft morgen ab"

    static func erinnerungText(betrag: Decimal, prozent: Decimal, titel: String, euro: (Decimal) -> String) -> String {
        "Wenn du bis morgen bezahlst, sparst du \(euro(ersparnis(betrag: betrag, prozent: prozent))) bei \"\(titel)\"."
    }
}

// MARK: - Mängelrüge

nonisolated enum Maengelruege {
    static let fristTage = 14
    static let betreff = "Mängelrüge und Aufforderung zur Mangelbeseitigung"
    static let fussHinweis = "Bitte unterschrieben und nachweisbar zustellen (z. B. Einwurf-Einschreiben). Eine Rüge allein hemmt die Verjährung nicht; im Zweifel rechtlich beraten lassen."

    /// Frist des Mangels, wenn sie nach heute liegt, sonst heute + 14 Tage.
    static func frist(mangelFrist: Date?, heute: Date = Date(), calendar: Calendar = .current) -> Date {
        let tagHeute = calendar.startOfDay(for: heute)
        if let mangelFrist, calendar.startOfDay(for: mangelFrist) > tagHeute { return mangelFrist }
        return calendar.date(byAdding: .day, value: fristTage, to: tagHeute) ?? tagHeute
    }

    static func rechtsgrundlage(vob: Bool, abgenommen: Bool) -> String {
        switch (vob, abgenommen) {
        case (false, true):  return "§§ 634, 635 BGB"
        case (false, false): return "§§ 633 ff. BGB"
        case (true, true):   return "§ 13 Abs. 5 VOB/B"
        case (true, false):  return "§ 4 Abs. 7 VOB/B"
        }
    }

    static func folgesatz(vob: Bool, abgenommen: Bool) -> String {
        if vob && !abgenommen {
            return "Nach fruchtlosem Ablauf der Frist behalten wir uns vor, Ihnen den Auftrag zu entziehen (§ 4 Abs. 7, § 8 Abs. 3 VOB/B)."
        }
        return "Nach fruchtlosem Ablauf der Frist behalten wir uns vor, den Mangel auf Ihre Kosten beseitigen zu lassen sowie weitere Rechte geltend zu machen."
    }
}

// MARK: - Mangel-Entwurf

nonisolated enum MangelFormat {
    static let schweregrade = ["geringfügig", "mäßig", "deutlich", "sehr stark"]
    static let wichtigkeiten = ["unwichtig", "eher unwichtig", "wichtig", "sehr wichtig"]

    static func schweregrad(_ roh: String?) -> String {
        let s = (roh ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if schweregrade.contains(s) { return s }
        if s == "maessig" { return "mäßig" }
        if s == "geringfuegig" { return "geringfügig" }
        return "mäßig"
    }

    static func wichtigkeit(_ roh: String?) -> String {
        let s = (roh ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        return wichtigkeiten.contains(s) ? s : "wichtig"
    }

    /// Titel, Beschreibung und „Ort: …“ zeilenweise; der Titel steht in der ersten Zeile.
    static func beschreibung(titel: String, beschreibung: String, ort: String) -> String {
        var zeilen = [titel.trimmingCharacters(in: .whitespacesAndNewlines)]
        let b = beschreibung.trimmingCharacters(in: .whitespacesAndNewlines)
        if !b.isEmpty { zeilen.append(b) }
        let o = ort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { zeilen.append("Ort: \(o)") }
        return zeilen.joined(separator: "\n")
    }
}

// MARK: - Antworten von `ki-pruefung`

nonisolated enum KIEinstufung: String, Sendable {
    case ja, nein, unklar
    init(roh: String?) {
        switch (roh ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "ja": self = .ja
        case "nein": self = .nein
        default: self = .unklar
        }
    }
    var symbol: String {
        switch self { case .ja: "✅"; case .nein: "❌"; case .unklar: "❓" }
    }
}

nonisolated struct VergleichErgebnis: Decodable, Sendable, Equatable {
    struct Eintrag: Decodable, Sendable, Equatable {
        let nr: Int
        let enthalten: KIEinstufung
        let betrag: Double?
        let hinweis: String?
        enum CodingKeys: String, CodingKey { case nr, enthalten, betrag, hinweis }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nr = Int(c.zahl(.nr) ?? 0)
            enthalten = KIEinstufung(roh: c.text(.enthalten))
            betrag = c.zahl(.betrag)
            hinweis = c.text(.hinweis)
        }
    }
    struct Zeile: Decodable, Sendable, Equatable {
        let leistung: String
        let angebote: [Eintrag]
        enum CodingKeys: String, CodingKey { case leistung, angebote }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            leistung = c.text(.leistung) ?? ""
            angebote = c.liste(.angebote, of: Eintrag.self)
        }
    }
    struct Anbieter: Decodable, Sendable, Equatable {
        let nr: Int
        let id: String
        let name: String
        let summe: Double?
        enum CodingKeys: String, CodingKey { case nr, id, name, summe }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nr = Int(c.zahl(.nr) ?? 0)
            id = c.text(.id) ?? ""
            name = c.text(.name) ?? "Anbieter \(nr)"
            summe = c.zahl(.summe)
        }
    }

    let zeilen: [Zeile]
    let warnungen: [String]
    let fragen: [String]
    let anbieter: [Anbieter]

    enum CodingKeys: String, CodingKey { case zeilen, warnungen, fragen, anbieter }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        zeilen = c.liste(.zeilen, of: Zeile.self).filter { !$0.leistung.isEmpty }
        warnungen = c.textListe(.warnungen)
        fragen = c.textListe(.fragen)
        anbieter = c.liste(.anbieter, of: Anbieter.self)
    }

    func name(fuer nr: Int) -> String {
        anbieter.first { $0.nr == nr }?.name ?? "Anbieter \(nr)"
    }
}

nonisolated struct AbgleichErgebnis: Decodable, Sendable, Equatable {
    struct NeuePosition: Decodable, Sendable, Equatable {
        let text: String
        let betrag: Double?
        enum CodingKeys: String, CodingKey { case text, betrag }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = c.text(.text) ?? ""
            betrag = c.zahl(.betrag)
        }
    }
    struct Abweichung: Decodable, Sendable, Equatable {
        let text: String
        let angebot: String?
        let rechnung: String?
        let hinweis: String?
        enum CodingKeys: String, CodingKey { case text, angebot, rechnung, hinweis }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = c.text(.text) ?? ""
            angebot = c.text(.angebot)
            rechnung = c.text(.rechnung)
            hinweis = c.text(.hinweis)
        }
    }

    let neuePositionen: [NeuePosition]
    let abweichungen: [Abweichung]
    let nichtBerechnet: [String]
    let fazit: String
    let summeAngebot: Double?
    let summeRechnung: Double?

    enum CodingKeys: String, CodingKey {
        case neuePositionen = "neue_positionen"
        case abweichungen
        case nichtBerechnet = "nicht_berechnet"
        case fazit
        case summeAngebot = "summe_angebot"
        case summeRechnung = "summe_rechnung"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        neuePositionen = c.liste(.neuePositionen, of: NeuePosition.self).filter { !$0.text.isEmpty }
        abweichungen = c.liste(.abweichungen, of: Abweichung.self).filter { !$0.text.isEmpty }
        nichtBerechnet = c.textListe(.nichtBerechnet)
        fazit = c.text(.fazit) ?? ""
        summeAngebot = c.zahl(.summeAngebot)
        summeRechnung = c.zahl(.summeRechnung)
    }
}

nonisolated struct KfWErgebnis: Decodable, Sendable, Equatable {
    struct Punkt: Decodable, Sendable, Equatable {
        let titel: String
        let gefunden: KIEinstufung
        let fundstelle: String?
        let tipp: String?
        enum CodingKeys: String, CodingKey { case titel, gefunden, fundstelle, tipp }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            titel = c.text(.titel) ?? ""
            gefunden = KIEinstufung(roh: c.text(.gefunden))
            fundstelle = c.text(.fundstelle)
            tipp = c.text(.tipp)
        }
    }
    let punkte: [Punkt]
    enum CodingKeys: String, CodingKey { case punkte }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        punkte = c.liste(.punkte, of: Punkt.self).filter { !$0.titel.isEmpty }
    }

    static let hinweis = "Erste Durchsicht, keine Förderzusage."
}

nonisolated struct MangelEntwurf: Decodable, Sendable, Equatable {
    let titel: String
    let beschreibung: String
    let ort: String?
    let gewerk: String?
    let severity: String
    let importance: String
    let category: String?

    enum CodingKeys: String, CodingKey { case titel, beschreibung, ort, gewerk, severity, importance, category }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        titel = c.text(.titel) ?? ""
        beschreibung = c.text(.beschreibung) ?? ""
        ort = c.text(.ort)
        gewerk = c.text(.gewerk)
        severity = MangelFormat.schweregrad(c.text(.severity))
        importance = MangelFormat.wichtigkeit(c.text(.importance))
        category = c.text(.category)
    }
}

// MARK: - Fehler und Dateivorbereitung

nonisolated enum KIPruefungError: LocalizedError {
    case proRequired
    case consentMissing
    case message(String)
    case fileTooLarge
    case unreadableFile
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .proRequired: "Die KI-Prüfungen sind Teil von Baumio Pro."
        case .consentMissing: "Für die KI-Prüfungen fehlt deine Einwilligung. Bitte erteile sie zuerst."
        case .message(let text): text
        case .fileTooLarge: "Die Datei ist zu groß (PDF max. ca. 3 MB). Bitte eine kleinere Datei wählen."
        case .unreadableFile: "Die Datei konnte nicht gelesen werden."
        case .invalidResponse: "Die Antwort der KI konnte nicht gelesen werden. Bitte erneut versuchen."
        }
    }
}

nonisolated enum KIPruefungDatei {
    static let maxPDFBytes = 3_000_000
    static let maxBildKante: CGFloat = 1600

    /// PDFs bleiben unverändert (bis ca. 3 MB); die Prüfung von Bildern übernimmt der Aufrufer über `ImageCompression`.
    static func pruefePDF(_ data: Data) throws {
        guard data.count <= maxPDFBytes else { throw KIPruefungError.fileTooLarge }
    }
}

// MARK: - Einwilligung (Google Gemini)

enum KIPruefungConsentText {
    static let version = 1
    static let titel = "KI-Prüfungen"
    static let text = "Ausgewählte Fotos, Dateien und Angaben dürfen zur Auswertung an Google Gemini gehen. KI-Ergebnisse bitte prüfen."
    static let button = "Zustimmen & fortfahren"
}

/// Einmalige, widerrufbare Einwilligung für Angebotsvergleich, Rechnungsabgleich, KfW-Check und Mangel-Erfassung.
@MainActor
@Observable
final class KIPruefungConsentService {
    static let shared = KIPruefungConsentService()

    private static let key = "kiPruefung.consentVersion"
    private(set) var isGranted: Bool
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isGranted = defaults.integer(forKey: Self.key) >= KIPruefungConsentText.version
    }

    func grant() {
        defaults.set(KIPruefungConsentText.version, forKey: Self.key)
        isGranted = true
    }

    func revoke() {
        defaults.removeObject(forKey: Self.key)
        isGranted = false
    }
}
