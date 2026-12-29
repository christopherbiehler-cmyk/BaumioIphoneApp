import Foundation

nonisolated struct SupabaseConfig {
    let projectURL: URL
    let anonKey: String

    var isConfigured: Bool {
        !anonKey.isEmpty && !anonKey.contains("DEIN_SUPABASE_ANON_KEY")
    }

    static func load() -> SupabaseConfig? {
        guard
            let urlString = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String,
            let url = URL(string: urlString),
            let anonKey = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String
        else { return nil }

        return SupabaseConfig(projectURL: url, anonKey: anonKey)
    }
}

struct SupabaseSession: Codable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let user: SupabaseUser?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case user
    }
}

struct SupabaseUser: Codable, Sendable {
    let id: UUID
    let email: String?
}

struct ProjectDetails: Sendable {
    let trades: [Trade]
    let schedule: [ScheduleItem]
    let tasks: [TaskItem]
    let materials: [MaterialItem]
    let phases: [ConstructionPhase]
    let areas: [ProjectArea]
    let costs: [CostItem]
    let offers: [OfferItem]
    let defects: [DefectItem]
    let diary: [DiaryEntry]
    let documents: [DocumentItem]
    let timeLogs: [TimeLogItem]
    let handoverItems: [HandoverItem]
    let funding: [FundingItem]
    let reviews: [ReviewItem]
    let floorPlans: [FloorPlan]
    let abnahmen: [AbnahmeRecord]
}

enum AppError: LocalizedError {
    case validation(String)

    var errorDescription: String? {
        switch self { case .validation(let msg): msg }
    }
}

enum SupabaseError: LocalizedError {
    case notConfigured
    case invalidResponse
    case emailConfirmationRequired
    case missingSession
    case missingProject
    case requestFailed(String)
    case unauthorized
    /// Gratis-Grenze des Servers (`plan_limit:<tabelle>`), `text` ist der deutsche Hinweis.
    case planLimit(table: String, text: String)
    /// Login mit unbestätigter E-Mail-Adresse (die App bietet dann „Mail erneut senden“ an).
    case emailNotConfirmed

    var errorDescription: String? {
        switch self {
        case .planLimit(_, let text): text
        case .emailNotConfirmed: AuthErrorTranslator.emailNotConfirmedText
        case .notConfigured: "Supabase ist noch nicht konfiguriert."
        case .invalidResponse: "Die Antwort von Supabase konnte nicht verarbeitet werden."
        case .emailConfirmationRequired: "Bitte bestätige deine E-Mail-Adresse und melde dich dann an."
        case .missingSession: "Du bist nicht angemeldet. Bitte logge dich erneut ein."
        case .missingProject: "Bitte lege zuerst ein Projekt an oder wähle ein Projekt aus."
        case .requestFailed(let message): message
        case .unauthorized: "Deine Sitzung ist abgelaufen. Bitte logge dich erneut ein."
        }
    }
}

enum DocumentScanError: LocalizedError {
    case proRequired
    case trialLimitReached
    case dailyLimitReached
    case noTestScansLeft
    case wrongDocumentType
    case fileTooLarge
    case networkError(Int)

    var errorDescription: String? {
        switch self {
        case .proRequired: "Rechnungsscan ist eine Pro-Funktion. Starte deinen kostenlosen Testzeitraum."
        case .trialLimitReached: "Du hast deinen Gratis-Scan im Testzeitraum verwendet. Upgrade auf Baumio Pro für unbegrenzte Scans."
        case .dailyLimitReached: "Tageslimit erreicht, morgen geht es weiter."
        case .noTestScansLeft: "Deine Testscans sind aufgebraucht. Mit Baumio Pro scannst du unbegrenzt."
        case .wrongDocumentType: "Das Bild konnte nicht als Rechnung oder Angebot erkannt werden. Bitte ein klares Foto verwenden."
        case .fileTooLarge: "Das Bild ist zu groß. Bitte ein kleineres Foto verwenden (max. 4 MB)."
        case .networkError(let code): "Verbindungsfehler (HTTP \(code)). Bitte erneut versuchen."
        }
    }
}

struct RechnungScanResult {
    var betrag: Decimal
    var datum: Date?
    var faelligAm: Date?
    var firma: String
    var rechnungsnummer: String
    var gewerk: String
    var arbeitskosten: Decimal
    var materialkosten: Decimal
    var fahrkosten: Decimal
    var details: BelegDetails? = nil
    var skontoProzent: Double? = nil
    var skontoTage: Int? = nil
    var skontoBis: Date? = nil
}

struct AngebotScanResult {
    var betrag: Decimal
    var gueltigBis: Date?
    var firma: String
    var angebotsnummer: String
    var leistung: String
    var gewerk: String
    var details: BelegDetails? = nil
}

struct VisitenkarteScanResult {
    var name: String
    var company: String
    var tradeType: String
    var address: String
    var phone: String
    var email: String
}

// Kodiert/dekodiert Kontaktdaten (Adresse, Telefon, E-Mail) im notes-Feld einer Firma.
// Format: "#CONTACT:addr=<url-encoded>,phone=<url-encoded>,email=<url-encoded>"
enum TradeContactCoder {
    static func encode(address: String, phone: String, email: String, userNotes: String) -> String? {
        guard !address.isEmpty || !phone.isEmpty || !email.isEmpty else {
            let t = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        var parts: [String] = []
        if !address.isEmpty { parts.append("addr=\(urlEncode(address))") }
        if !phone.isEmpty   { parts.append("phone=\(urlEncode(phone))") }
        if !email.isEmpty   { parts.append("email=\(urlEncode(email))") }
        let header = "#CONTACT:" + parts.joined(separator: ",")
        let trimmed = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? header : header + "\n" + trimmed
    }

    static func decode(_ raw: String?) -> (address: String, phone: String, email: String, userNotes: String) {
        guard let raw, !raw.isEmpty else { return ("", "", "", "") }
        let lines = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first, first.hasPrefix("#CONTACT:") else { return ("", "", "", raw) }
        let userNotes = lines.count > 1 ? lines[1] : ""
        var address = "", phone = "", email = ""
        for pair in first.dropFirst(9).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let v = kv[1].removingPercentEncoding ?? kv[1]
            switch kv[0] {
            case "addr":  address = v
            case "phone": phone   = v
            case "email": email   = v
            default: break
            }
        }
        return (address, phone, email, userNotes)
    }

    private static func urlEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }
}

struct SupabaseProject: Codable, Identifiable, Sendable {
    let id: UUID
    let userID: UUID
    let name: String
    let status: String
    let budget: Decimal?
    let startDate: String?
    let endDate: String?
    let description: String?
    let address: String?
    let progressByCosts: Int?
    let eigenkapital: Decimal?
    let kredit: Decimal?
    let preisfaktor: Double?
    let floorPlanPath: String?
    let handoverSignedAt: String?
    let handoverSig1Path: String?
    let handoverSig2Path: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case name
        case status
        case budget
        case startDate = "start_date"
        case endDate = "end_date"
        case description
        case address
        case progressByCosts = "progress_by_costs"
        case eigenkapital
        case kredit
        case preisfaktor
        case floorPlanPath = "floor_plan_path"
        case handoverSignedAt = "handover_signed_at"
        case handoverSig1Path = "handover_sig1_path"
        case handoverSig2Path = "handover_sig2_path"
    }

    var appProject: Project {
        Project(
            id: id,
            name: name,
            address: address ?? "",
            startDate: startDate.flatMap(Self.dateFormatter.date(from:)) ?? Date(),
            plannedEndDate: endDate.flatMap(Self.dateFormatter.date(from:)) ?? Date(),
            budget: budget ?? 0,
            description: description ?? "",
            status: ProjectStatus(supabaseValue: status),
            progress: 0,
            progressByCosts: progressByCosts ?? 0,
            eigenkapital: eigenkapital ?? 0,
            kredit: kredit ?? 0,
            preisfaktor: Self.begrenzterPreisfaktor(preisfaktor),
            ownerUserID: userID,
            floorPlanPath: floorPlanPath,
            handoverSignedAt: handoverSignedAt.flatMap { ISO8601DateFormatter().date(from: $0) },
            handoverSig1Path: handoverSig1Path,
            handoverSig2Path: handoverSig2Path
        )
    }

    /// Fallback 1,0; auf 0,5…2,0 begrenzt.
    static func begrenzterPreisfaktor(_ wert: Double?) -> Double {
        guard let wert, wert.isFinite, wert > 0 else { return 1.0 }
        return min(2.0, max(0.5, wert))
    }

    private static let dateFormatter = BaumioDateFormatter.shared
}

struct NewSupabaseProject: Encodable, Sendable {
    let userID: UUID
    let name: String
    let status: String
    let budget: Decimal
    let startDate: String?
    let endDate: String?
    let description: String?
    /// Nur gesetzt, wenn eine Adresse eingetragen ist (nil wird nicht gesendet).
    var address: String? = nil

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case name
        case status
        case budget
        case startDate = "start_date"
        case endDate = "end_date"
        case description
        case address
    }
}

struct UpdateSupabaseProject: Encodable, Sendable {
    let name: String
    let status: String
    let budget: Decimal
    let startDate: String?
    let endDate: String?
    let description: String?
    let eigenkapital: Decimal
    let kredit: Decimal
    /// nil = Spalte nicht anfassen; "" = Adresse löschen.
    var address: String? = nil
    /// nil = Spalte nicht anfassen.
    var preisfaktor: Double? = nil

    enum CodingKeys: String, CodingKey {
        case name, status, budget
        case startDate = "start_date"
        case endDate = "end_date"
        case description
        case address
        case eigenkapital
        case kredit
        case preisfaktor
    }
}

struct NewSupabaseTrade: Encodable, Sendable {
    let projectID: UUID
    let name: String
    let company: String?
    let tradeType: String?
    let status: String
    let budget: Decimal?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case name
        case company
        case tradeType = "trade_type"
        case status
        case budget
        case notes
    }
}

struct NewSupabaseAppointment: Encodable, Sendable {
    let projectID: UUID
    let title: String
    let date: String
    let notes: String?
    let status: String
    /// Nur gesetzt, wenn der Nutzer einen Ort einträgt (nil wird nicht gesendet).
    var location: String? = nil

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case title
        case date
        case notes
        case status
        case location
    }
}

struct NewSupabaseTodo: Encodable, Sendable {
    let projectID: UUID
    let userID: UUID
    let title: String
    let priority: String
    let dueDate: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case userID = "user_id"
        case title
        case priority
        case dueDate = "due_date"
    }
}

struct NewSupabaseCost: Encodable, Sendable {
    let projectID: UUID
    let description: String
    let category: String
    let costType: String
    let amount: Decimal
    let status: String
    let invoiceNumber: String?
    let notes: String?
    let invoiceDate: String?
    let dueDate: String?
    let laborAmount: Decimal?
    let machineAmount: Decimal?
    let travelAmount: Decimal?
    let warrantyEnd: String?
    let paymentDate: String?
    let supplier: String?
    var details: BelegDetails? = nil
    var skontoProzent: Decimal? = nil
    var skontoBis: String? = nil

    enum CodingKeys: String, CodingKey {
        case details
        case skontoProzent = "skonto_prozent"
        case skontoBis = "skonto_bis"
        case projectID = "project_id"
        case description
        case category
        case costType = "cost_type"
        case amount
        case status
        case invoiceNumber = "invoice_number"
        case notes
        case invoiceDate = "invoice_date"
        case dueDate = "due_date"
        case laborAmount = "labor_amount"
        case machineAmount = "machine_amount"
        case travelAmount = "travel_amount"
        case warrantyEnd = "warranty_end"
        case paymentDate = "payment_date"
        case supplier
    }
}

/// Antwort der Edge Function `link-preview` (alle Felder außer `link` können fehlen).
nonisolated struct LinkVorschau: Equatable, Sendable {
    var bildURL: String?
    var name: String?
    var preis: Double?
    var artikelnummer: String?
    var lieferant: String?
    /// Bereinigter Link ohne Tracking-Parameter.
    var link: String
}

nonisolated struct NewSupabaseMaterial: Encodable, Sendable {
    let projectID: UUID
    let name: String
    let quantity: Decimal
    let unit: String
    let supplier: String?
    let articleNumber: String?
    let priceEstimated: Decimal?
    /// Nur gesetzt, wenn ausgefüllt (nil wird nicht gesendet).
    var priceActual: Decimal? = nil
    let status: String
    let orderDate: String?
    let deliveryDate: String?
    let notes: String?
    let link: String?
    /// Ältere Android-Versionen lesen „url“ – daher immer gleich zu `link` setzen.
    var url: String? = nil
    /// Produktbild-URL; nil wird nicht gesendet.
    var imageURL: String? = nil
    /// Nur gesetzt, wenn ausgefüllt (nil wird nicht gesendet).
    var bereich: String? = nil
    var sortOrder: Int? = nil
    /// Zuordnung; nil wird nicht gesendet.
    var tradeID: UUID? = nil
    var phaseID: UUID? = nil
    var areaID: UUID? = nil
    var appointmentID: UUID? = nil
    /// Terminplanung; nil wird nicht gesendet (Spalte bleibt leer).
    var leadTimeDays: Int? = nil
    var neededDate: String? = nil
    var bufferDays: Int? = nil
    var orderer: String? = nil
    var orderAfterAppointmentID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case tradeID = "trade_id"
        case phaseID = "phase_id"
        case areaID = "area_id"
        case appointmentID = "appointment_id"
        case leadTimeDays = "lead_time_days"
        case neededDate = "needed_date"
        case bufferDays = "buffer_days"
        case orderer
        case orderAfterAppointmentID = "order_after_appointment_id"
        case name
        case quantity
        case unit
        case supplier
        case articleNumber = "article_number"
        case priceEstimated = "price_estimated"
        case priceActual = "price_actual"
        case status
        case orderDate = "order_date"
        case deliveryDate = "delivery_date"
        case notes
        case link
        case url
        case imageURL = "image_url"
        case bereich
        case sortOrder = "sort_order"
    }
}

struct NewSupabaseQuote: Encodable, Sendable {
    let projectID: UUID
    let title: String
    let company: String?
    let amount: Decimal?
    let validUntil: String?
    let notes: String?
    let scope: String?
    var details: BelegDetails? = nil

    enum CodingKeys: String, CodingKey {
        case details
        case projectID = "project_id"
        case title
        case company
        case amount
        case validUntil = "valid_until"
        case notes
        case scope
    }
}

struct NewSupabaseDefect: Encodable, Sendable {
    let projectID: UUID
    let description: String
    let severity: String?
    let importance: String?
    let status: String
    let floorPlanID: UUID?
    var category: String? = nil
    var tradeID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case category
        case tradeID = "trade_id"
        case projectID = "project_id"
        case description
        case severity
        case importance
        case status
        case floorPlanID = "floor_plan_id"
    }
}

struct NewSupabaseDiaryEntry: Encodable, Sendable {
    let projectID: UUID
    let date: String
    let weather: String?
    let temperature: Int?
    let notes: String
    let presentTrades: [String]

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case date
        case weather
        case temperature
        case notes
        case presentTrades = "present_trades"
    }
}

struct UpdateSupabaseStatus: Encodable, Sendable {
    let status: String
}

struct UpdateSupabaseTodoDone: Encodable, Sendable {
    let done: Bool
}

struct UpdateSupabaseQuoteSelection: Encodable, Sendable {
    let isSelected: Bool
    let quoteStatus: String

    enum CodingKeys: String, CodingKey {
        case isSelected = "is_selected"
        case quoteStatus = "quote_status"
    }
}

struct UpdateSupabaseTrade: Encodable, Sendable {
    let name: String
    let company: String?
    let tradeType: String?
    let budget: Decimal?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case name
        case company
        case tradeType = "trade_type"
        case budget
        case notes
    }
}

struct UpdateSupabaseAppointment: Encodable, Sendable {
    let title: String
    let date: String
    let notes: String?
    let status: String
    /// nil = Spalte nicht anfassen; "" = Ort löschen.
    var location: String? = nil
}

struct UpdateSupabaseTodo: Encodable, Sendable {
    let title: String
    let priority: String
    let dueDate: String?

    enum CodingKeys: String, CodingKey {
        case title
        case priority
        case dueDate = "due_date"
    }
}

nonisolated struct UpdateSupabaseMaterial: Encodable, Sendable {
    let name: String
    let quantity: Decimal
    let unit: String
    let supplier: String?
    let articleNumber: String?
    let priceEstimated: Decimal?
    let priceActual: Decimal?
    let status: String
    let notes: String?
    let link: String?
    /// Nur gesetzt, wenn das Datum beim Statuswechsel noch leer war (nil wird nicht gesendet).
    var orderDate: String? = nil
    var deliveryDateActual: String? = nil
    /// Wird immer gesendet (leer = `null`), damit sich ein Bereich auch wieder entfernen lässt.
    var bereich: String? = nil
    /// Produktbild; wird immer gesendet (nil = `null`), damit es sich mit dem Link zusammen entfernen lässt.
    var imageURL: String? = nil
    /// Zuordnung; wird immer gesendet (nil = `null`), damit sie sich wieder entfernen lässt.
    var tradeID: UUID? = nil
    var phaseID: UUID? = nil
    var areaID: UUID? = nil
    var appointmentID: UUID? = nil
    /// Terminplanung; wird immer gesendet (nil = `null`), damit sich Angaben wieder entfernen lassen.
    var deliveryDate: String? = nil
    var leadTimeDays: Int? = nil
    var neededDate: String? = nil
    var bufferDays: Int? = nil
    var orderer: String? = nil
    var orderAfterAppointmentID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case name
        case quantity
        case unit
        case supplier
        case articleNumber = "article_number"
        case priceEstimated = "price_estimated"
        case priceActual = "price_actual"
        case status
        case notes
        case link
        case url
        case imageURL = "image_url"
        case orderDate = "order_date"
        case deliveryDateActual = "delivery_date_actual"
        case bereich
        case tradeID = "trade_id"
        case phaseID = "phase_id"
        case areaID = "area_id"
        case appointmentID = "appointment_id"
        case deliveryDate = "delivery_date"
        case leadTimeDays = "lead_time_days"
        case neededDate = "needed_date"
        case bufferDays = "buffer_days"
        case orderer
        case orderAfterAppointmentID = "order_after_appointment_id"
    }

    /// Beide Preisfelder werden immer gesendet – leer = `null`, damit sich ein Preis auch wieder löschen lässt.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(quantity, forKey: .quantity)
        try c.encode(unit, forKey: .unit)
        try c.encode(supplier, forKey: .supplier)
        try c.encode(articleNumber, forKey: .articleNumber)
        try c.encode(priceEstimated, forKey: .priceEstimated)
        try c.encode(priceActual, forKey: .priceActual)
        try c.encode(status, forKey: .status)
        try c.encode(notes, forKey: .notes)
        try c.encode(link, forKey: .link)
        // Ältere Android-Versionen lesen „url“: beide Spalten gleich halten.
        try c.encode(link, forKey: .url)
        try c.encode(imageURL, forKey: .imageURL)
        try c.encodeIfPresent(orderDate, forKey: .orderDate)
        try c.encodeIfPresent(deliveryDateActual, forKey: .deliveryDateActual)
        try c.encode(bereich, forKey: .bereich)
        try c.encode(tradeID, forKey: .tradeID)
        try c.encode(phaseID, forKey: .phaseID)
        try c.encode(areaID, forKey: .areaID)
        try c.encode(appointmentID, forKey: .appointmentID)
        try c.encode(deliveryDate, forKey: .deliveryDate)
        try c.encode(leadTimeDays, forKey: .leadTimeDays)
        try c.encode(neededDate, forKey: .neededDate)
        try c.encode(bufferDays, forKey: .bufferDays)
        try c.encode(orderer, forKey: .orderer)
        try c.encode(orderAfterAppointmentID, forKey: .orderAfterAppointmentID)
    }
}

/// Zuordnung eines Materials zu einem Arbeitsschritt; `appointment_id` wird immer gesendet (nil = `null` löst die Zuordnung).
nonisolated struct UpdateSupabaseMaterialZuordnung: Encodable, Sendable {
    let appointmentID: UUID?
    /// Nur gesetzt, wenn das Material noch kein Gewerk/keine Bauphase hatte.
    var tradeID: UUID? = nil
    var phaseID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case appointmentID = "appointment_id"
        case tradeID = "trade_id"
        case phaseID = "phase_id"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appointmentID, forKey: .appointmentID)
        try c.encodeIfPresent(tradeID, forKey: .tradeID)
        try c.encodeIfPresent(phaseID, forKey: .phaseID)
    }
}

/// Manuelle Reihenfolge eines Materialpostens (Drag & Drop in der Materialliste).
nonisolated struct UpdateSupabaseMaterialSortOrder: Encodable, Sendable {
    let sortOrder: Int

    enum CodingKeys: String, CodingKey {
        case sortOrder = "sort_order"
    }
}

/// Statuswechsel eines Materialpostens; Bestell-/Lieferdatum nur, wenn sie noch leer waren.
nonisolated struct UpdateSupabaseMaterialStatus: Encodable, Sendable {
    let status: String
    var orderDate: String? = nil
    var deliveryDateActual: String? = nil

    enum CodingKeys: String, CodingKey {
        case status
        case orderDate = "order_date"
        case deliveryDateActual = "delivery_date_actual"
    }
}

struct UpdateSupabaseCost: Encodable, Sendable {
    let description: String
    let category: String
    let amount: Decimal
    let status: String
    let invoiceNumber: String?
    let notes: String?
    let invoiceDate: String?
    let dueDate: String?
    let laborAmount: Decimal?
    let machineAmount: Decimal?
    let travelAmount: Decimal?
    let warrantyEnd: String?
    let paymentDate: String?
    let supplier: String?

    enum CodingKeys: String, CodingKey {
        case description, category, amount, status, notes, supplier
        case invoiceNumber = "invoice_number"
        case invoiceDate = "invoice_date"
        case dueDate = "due_date"
        case laborAmount = "labor_amount"
        case machineAmount = "machine_amount"
        case travelAmount = "travel_amount"
        case warrantyEnd = "warranty_end"
        case paymentDate = "payment_date"
    }
}

struct UpdateSupabaseQuote: Encodable, Sendable {
    let title: String
    let company: String?
    let amount: Decimal?
    let validUntil: String?
    let notes: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case title, company, amount, notes, scope
        case validUntil = "valid_until"
    }
}

struct UpdateSupabaseDefect: Encodable, Sendable {
    let description: String
    let severity: String?
    let importance: String?
    let status: String
}

/// Mangel komplett aktualisieren – `floor_plan_id` wird auch als `null` gesendet (Zuordnung entfernen).
struct UpdateSupabaseDefectFull: Encodable, Sendable {
    let description: String
    let severity: String?
    let importance: String?
    let status: String
    let floorPlanID: UUID?

    enum CodingKeys: String, CodingKey {
        case description, severity, importance, status
        case floorPlanID = "floor_plan_id"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(description, forKey: .description)
        try c.encode(severity, forKey: .severity)
        try c.encode(importance, forKey: .importance)
        try c.encode(status, forKey: .status)
        try c.encode(floorPlanID, forKey: .floorPlanID)
    }
}

struct UpdateSupabaseDefectDescription: Encodable, Sendable {
    let description: String
}

struct UpdateSupabaseProjectFloorPlan: Encodable, Sendable {
    let floorPlanPath: String?
    enum CodingKeys: String, CodingKey {
        case floorPlanPath = "floor_plan_path"
    }
}

struct UpdateSupabaseHandoverSignature: Encodable, Sendable {
    let handoverSignedAt: String?
    let handoverSig1Path: String?
    let handoverSig2Path: String?
    enum CodingKeys: String, CodingKey {
        case handoverSignedAt = "handover_signed_at"
        case handoverSig1Path = "handover_sig1_path"
        case handoverSig2Path = "handover_sig2_path"
    }
}

struct UpdateSupabaseDiary: Encodable, Sendable {
    let date: String
    let weather: String?
    let temperature: Int?
    let notes: String
    let presentTrades: [String]

    enum CodingKeys: String, CodingKey {
        case date
        case weather
        case temperature
        case notes
        case presentTrades = "present_trades"
    }
}

struct SupabaseTradeRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let company: String?
    let tradeType: String?
    let status: String?
    let notes: String?
    let budget: Decimal?
    let progress: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, company, status, notes, budget, progress
        case tradeType = "trade_type"
    }

    var appTrade: Trade {
        let (address, phone, email, cleanNotes) = TradeContactCoder.decode(notes)
        return Trade(id: id, name: name, company: company ?? "", tradeType: tradeType ?? "", address: address, phone: phone, email: email, status: WorkStatus(tradeValue: status), costs: 0, budget: budget ?? 0, notes: cleanNotes, rating: 0, progress: progress ?? 0)
    }
}

struct SupabaseAppointmentRow: Decodable, Sendable {
    let id: UUID
    let title: String
    let date: String
    let status: String?
    let notes: String?
    let durationDays: Int?
    let blockedBy: UUID?
    let timeStart: String?
    let timeEnd: String?
    let tradeID: UUID?
    let location: String?
    let phaseID: UUID?

    enum CodingKeys: String, CodingKey {
        case id, title, date, status, notes
        case phaseID = "phase_id"
        case durationDays = "duration_days"
        case blockedBy = "blocked_by"
        case timeStart = "time_start"
        case timeEnd = "time_end"
        case tradeID = "trade_id"
        case location
    }

    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func parseHm(_ raw: String?) -> Date? {
        guard let raw, raw.count >= 5 else { return nil }
        return hmFormatter.date(from: String(raw.prefix(5)))
    }

    var appScheduleItem: ScheduleItem {
        // #TIME-Kopf der Apps gewinnt; ohne Kopf gelten die Spalten (Web/Import).
        let raw = notes ?? ""
        let first = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? raw
        let hasHeader = first.hasPrefix("#TIME:")
        let decoded = AppointmentTimeCoder.decode(notes)
        let duration: Int
        let depends: UUID?
        let start: Date?
        let end: Date?
        if hasHeader {
            duration = decoded.durationDays
            depends = decoded.dependsOn
            start = decoded.startTime
            end = decoded.endTime
        } else {
            duration = max(durationDays ?? 1, 1)
            depends = blockedBy
            start = Self.parseHm(timeStart)
            end = Self.parseHm(timeEnd)
        }
        return ScheduleItem(id: id, title: title, date: BaumioDateFormatter.shared.date(from: date) ?? Date(), durationDays: duration, status: WorkStatus(appointmentValue: status), trade: "", notes: decoded.userNotes, dependsOn: depends, startTime: start, endTime: end, location: location ?? "", tradeID: tradeID, phaseID: phaseID)
    }
}

struct SupabaseTodoRow: Decodable, Sendable {
    let id: UUID
    let title: String
    let priority: String?
    let dueDate: String?
    let done: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case priority
        case dueDate = "due_date"
        case done
    }

    var appTask: TaskItem {
        TaskItem(id: id, title: title, priority: Priority(todoValue: priority), dueDate: dueDate.flatMap(BaumioDateFormatter.shared.date(from:)) ?? Date(), trade: "", isDone: done ?? false)
    }
}

nonisolated struct SupabasePhaseRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let color: String?
    let sortOrder: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, color
        case sortOrder = "sort_order"
    }

    var appPhase: ConstructionPhase { ConstructionPhase(id: id, name: name, color: color ?? "", sortOrder: sortOrder ?? 0) }
}

nonisolated struct SupabaseAreaRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let floor: String?

    var appArea: ProjectArea { ProjectArea(id: id, name: name, floor: floor ?? "") }
}

/// Neuer Raum/Bereich (areas); RLS erlaubt dem Projektbesitzer INSERT.
nonisolated struct NewSupabaseArea: Encodable, Sendable {
    let projectID: UUID
    let name: String

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case name
    }
}

nonisolated struct SupabaseMaterialRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let quantity: Decimal?
    let unit: String?
    let supplier: String?
    let articleNumber: String?
    let priceEstimated: Decimal?
    let priceActual: Decimal?
    let status: String?
    let notes: String?
    let link: String?
    /// Ältere Android-Versionen schrieben den Produktlink in „url“.
    let url: String?
    let imageURL: String?
    let orderDate: String?
    let deliveryDateActual: String?
    let bereich: String?
    let sortOrder: Int?
    let tradeID: UUID?
    let phaseID: UUID?
    let areaID: UUID?
    let appointmentID: UUID?
    let deliveryDate: String?
    let leadTimeDays: Int?
    let neededDate: String?
    let bufferDays: Int?
    let orderer: String?
    let orderAfterAppointmentID: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case quantity
        case unit
        case supplier
        case articleNumber = "article_number"
        case priceEstimated = "price_estimated"
        case priceActual = "price_actual"
        case status
        case notes
        case link
        case url
        case imageURL = "image_url"
        case orderDate = "order_date"
        case deliveryDateActual = "delivery_date_actual"
        case bereich
        case sortOrder = "sort_order"
        case tradeID = "trade_id"
        case phaseID = "phase_id"
        case areaID = "area_id"
        case appointmentID = "appointment_id"
        case deliveryDate = "delivery_date"
        case leadTimeDays = "lead_time_days"
        case neededDate = "needed_date"
        case bufferDays = "buffer_days"
        case orderer
        case orderAfterAppointmentID = "order_after_appointment_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        quantity = try c.decodeIfPresent(Decimal.self, forKey: .quantity)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        supplier = try c.decodeIfPresent(String.self, forKey: .supplier)
        articleNumber = try c.decodeIfPresent(String.self, forKey: .articleNumber)
        priceEstimated = try c.decodeIfPresent(Decimal.self, forKey: .priceEstimated)
        priceActual = try c.decodeIfPresent(Decimal.self, forKey: .priceActual)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        orderDate = try c.decodeIfPresent(String.self, forKey: .orderDate)
        deliveryDateActual = try c.decodeIfPresent(String.self, forKey: .deliveryDateActual)
        bereich = try c.decodeIfPresent(String.self, forKey: .bereich)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        tradeID = try c.decodeIfPresent(UUID.self, forKey: .tradeID)
        phaseID = try c.decodeIfPresent(UUID.self, forKey: .phaseID)
        areaID = try c.decodeIfPresent(UUID.self, forKey: .areaID)
        appointmentID = try c.decodeIfPresent(UUID.self, forKey: .appointmentID)
        deliveryDate = try c.decodeIfPresent(String.self, forKey: .deliveryDate)
        leadTimeDays = try c.decodeIfPresent(Int.self, forKey: .leadTimeDays)
        neededDate = try c.decodeIfPresent(String.self, forKey: .neededDate)
        bufferDays = try c.decodeIfPresent(Int.self, forKey: .bufferDays)
        orderer = try c.decodeIfPresent(String.self, forKey: .orderer)
        orderAfterAppointmentID = try c.decodeIfPresent(UUID.self, forKey: .orderAfterAppointmentID)
    }

    @MainActor var appMaterial: MaterialItem {
        let (fundingID, cleanNotes) = FundingLinkCoder.decode(notes)
        // Beide Preise bleiben getrennt; `MaterialItem.price` nimmt wie die Website den tatsächlichen vor dem geschätzten.
        return MaterialItem(id: id, name: name, quantity: quantity ?? 0, unit: unit ?? "Stück", supplier: supplier ?? "", articleNumber: articleNumber ?? "", priceEstimated: priceEstimated, priceActual: priceActual, deliveryStatus: status?.displayStatus ?? "Geplant", trade: "", notes: cleanNotes, fundingItemID: fundingID, url: Self.nichtLeer(link) ?? Self.nichtLeer(url) ?? "", orderDate: orderDate.map { String($0.prefix(10)) }, deliveryDateActual: deliveryDateActual.map { String($0.prefix(10)) }, bereich: MaterialSortierung.normalisiert(bereich ?? ""), sortOrder: sortOrder ?? 0, imageURL: Self.nichtLeer(imageURL) ?? "", tradeID: tradeID, phaseID: phaseID, areaID: areaID, appointmentID: appointmentID, deliveryDate: deliveryDate.flatMap { Self.nichtLeer($0) }.map { String($0.prefix(10)) }, leadTimeDays: leadTimeDays, neededDate: neededDate.flatMap { Self.nichtLeer($0) }.map { String($0.prefix(10)) }, bufferDays: bufferDays, orderer: Self.nichtLeer(orderer), orderAfterAppointmentID: orderAfterAppointmentID)
    }

    private static func nichtLeer(_ s: String?) -> String? {
        let t = s?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }
}

struct SupabaseCostRow: Decodable, Sendable {
    let id: UUID
    let description: String
    let category: String?
    let amount: Decimal
    let plannedAmount: Decimal?
    let status: String?
    let invoiceNumber: String?
    let notes: String?
    let invoiceDate: String?
    let dueDate: String?
    let laborAmount: Decimal?
    let machineAmount: Decimal?
    let travelAmount: Decimal?
    let warrantyEnd: String?
    let paymentDate: String?
    let supplier: String?
    let details: LenientBelegDetails?
    let skontoProzent: Decimal?
    let skontoBis: String?
    let quoteID: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case details
        case skontoProzent = "skonto_prozent"
        case skontoBis = "skonto_bis"
        case quoteID = "quote_id"
        case description
        case category
        case amount
        case plannedAmount = "planned_amount"
        case status
        case invoiceNumber = "invoice_number"
        case notes
        case invoiceDate = "invoice_date"
        case dueDate = "due_date"
        case laborAmount = "labor_amount"
        case machineAmount = "machine_amount"
        case travelAmount = "travel_amount"
        case warrantyEnd = "warranty_end"
        case paymentDate = "payment_date"
        case supplier
    }

    var appCost: CostItem {
        let normalizedStatus = status ?? CostStatusValue.open
        let ordered = CostStatusValue.isOrdered(normalizedStatus) ? amount : 0
        let paid = CostStatusValue.isPaid(normalizedStatus) ? amount : 0
        let (fundingID, tradeID, cleanNotes) = FundingLinkCoder.decodeFull(notes)
        // Geplant = planned_amount falls gesetzt, sonst der Betrag (wie die Website).
        return CostItem(
            id: id,
            title: description,
            planned: plannedAmount ?? amount,
            ordered: ordered,
            paid: paid,
            category: category?.displayStatus ?? "Sonstiges",
            status: normalizedStatus.displayStatus,
            trade: "",
            invoiceReference: invoiceNumber ?? "",
            notes: cleanNotes,
            fundingItemID: fundingID,
            tradeID: tradeID,
            invoiceDate: invoiceDate.flatMap { BaumioDateFormatter.shared.date(from: $0) },
            dueDate: dueDate.flatMap { BaumioDateFormatter.shared.date(from: $0) },
            laborAmount: laborAmount ?? 0,
            machineAmount: machineAmount ?? 0,
            travelAmount: travelAmount ?? 0,
            warrantyEnd: warrantyEnd.flatMap { BaumioDateFormatter.shared.date(from: $0) },
            paymentDate: paymentDate.flatMap { BaumioDateFormatter.shared.date(from: $0) },
            supplier: supplier ?? "",
            details: details?.value,
            skontoProzent: skontoProzent,
            skontoBis: skontoBis.flatMap { BaumioDateFormatter.shared.date(from: $0) },
            quoteID: quoteID
        )
    }
}

struct SupabaseQuoteRow: Decodable, Sendable {
    let id: UUID
    let title: String
    let company: String?
    let amount: Decimal?
    let validUntil: String?
    let notes: String?
    let isSelected: Bool?
    let scope: String?
    let quoteStatus: String?
    let details: LenientBelegDetails?

    enum CodingKeys: String, CodingKey {
        case id, title, company, amount, notes, scope, details
        case validUntil = "valid_until"
        case isSelected = "is_selected"
        case quoteStatus = "quote_status"
    }

    var appOffer: OfferItem {
        let (fundingID, cleanNotes) = FundingLinkCoder.decode(notes)
        return OfferItem(
            id: id,
            provider: company ?? title,
            amount: amount ?? 0,
            trade: "",
            status: quoteStatus ?? (isSelected == true ? "Angenommen" : "Erhalten"),
            title: title,
            validUntil: validUntil.flatMap(BaumioDateFormatter.shared.date(from:)),
            notes: cleanNotes,
            fundingItemID: fundingID,
            scope: scope ?? "",
            details: details?.value
        )
    }
}

struct SupabaseFloorPlanRow: Decodable, Sendable {
    let id: UUID
    let projectID: UUID
    let label: String
    let storagePath: String
    let sortOrder: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
        case label
        case storagePath = "storage_path"
        case sortOrder = "sort_order"
    }

    var appFloorPlan: FloorPlan {
        FloorPlan(id: id, projectID: projectID, label: label, storagePath: storagePath, sortOrder: sortOrder ?? 0)
    }
}

struct NewSupabaseFloorPlan: Encodable, Sendable {
    let projectID: UUID
    let label: String
    let storagePath: String
    let sortOrder: Int

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case label
        case storagePath = "storage_path"
        case sortOrder = "sort_order"
    }
}

struct SupabaseDefectRow: Decodable, Sendable {
    let id: UUID
    let description: String
    let status: String?
    let severity: String?
    let importance: String?
    let floorPlanID: UUID?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, description, status, severity, importance
        case floorPlanID = "floor_plan_id"
        case createdAt = "created_at"
    }

    var appDefect: DefectItem {
        let (trade, responsible, deadline, pinX, pinY, cleanDescription) = DefectMetaCoder.decode(description)
        let rawTitle = cleanDescription.split(separator: "\n", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let defectTitle = rawTitle.isEmpty ? "Mangel" : (rawTitle.count > 60 ? String(rawTitle.prefix(60)) + "…" : rawTitle)
        return DefectItem(
            id: id,
            title: defectTitle,
            description: cleanDescription,
            trade: trade,
            responsible: responsible,
            deadline: deadline ?? Date(),
            status: status?.displayStatus ?? "Offen",
            priority: Priority(defectSeverity: severity),
            severity: severity ?? "mäßig",
            importance: importance ?? "wichtig",
            pinX: pinX,
            pinY: pinY,
            floorPlanID: floorPlanID,
            createdAt: createdAt.flatMap { Self.parseDate($0) }
        )
    }

    private static func parseDate(_ raw: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

struct SupabaseTimeLogRow: Decodable, Sendable {
    let id: UUID
    let title: String
    let category: String?
    let logDate: String?
    let durationMinutes: Int?
    let description: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case category
        case logDate = "log_date"
        case durationMinutes = "duration_minutes"
        case description
    }

    var appTimeLog: TimeLogItem {
        TimeLogItem(
            id: id,
            title: title,
            category: TimeLogCategory(supabaseValue: category),
            date: logDate.flatMap(BaumioDateFormatter.shared.date(from:)) ?? Date(),
            durationMinutes: durationMinutes ?? 0,
            notes: description ?? ""
        )
    }
}

struct SupabaseHandoverRow: Decodable, Sendable {
    let id: UUID
    let item: String
    let room: String?
    let tradeType: String?
    let status: String?
    let isDone: Bool?
    let notes: String?
    let signatureURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case item
        case room
        case tradeType = "trade_type"
        case status
        case isDone = "is_done"
        case notes
        case signatureURL = "signature_url"
    }

    var appHandoverItem: HandoverItem {
        HandoverItem(
            id: id,
            item: item,
            room: room ?? "",
            tradeType: tradeType ?? "",
            status: HandoverStatus(supabaseValue: status),
            isDone: isDone ?? false,
            notes: notes ?? "",
            signatureURL: signatureURL
        )
    }}

struct NewSupabaseHandover: Encodable, Sendable {
    let projectID: UUID
    let item: String
    let room: String?
    let tradeType: String?
    let status: String
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case item
        case room
        case tradeType = "trade_type"
        case status
        case notes
    }
}

struct UpdateSupabaseHandover: Encodable, Sendable {
    let status: String
    let isDone: Bool

    enum CodingKeys: String, CodingKey {
        case status
        case isDone = "is_done"
    }
}

struct UpdateSupabaseHandoverItem: Encodable, Sendable {
    let item: String
    let room: String?
    let tradeType: String?
    let notes: String?
    let signatureURL: String?

    enum CodingKeys: String, CodingKey {
        case item, room, notes
        case tradeType = "trade_type"
        case signatureURL = "signature_url"
    }
}

// MARK: - Abnahmen

struct SupabaseAbnahmeRow: Decodable, Sendable {
    let id: UUID
    let projectID: UUID
    let userID: UUID
    let trade: String
    let signedAt: String?
    let sig1Path: String?
    let sig2Path: String?
    let notes: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, trade, notes
        case projectID = "project_id"
        case userID = "user_id"
        case signedAt = "signed_at"
        case sig1Path = "sig1_path"
        case sig2Path = "sig2_path"
        case createdAt = "created_at"
    }

    var appAbnahme: AbnahmeRecord {
        AbnahmeRecord(
            id: id,
            projectID: projectID,
            trade: trade,
            signedAt: signedAt.flatMap { ISO8601DateFormatter().date(from: $0) },
            sig1Path: sig1Path,
            sig2Path: sig2Path,
            notes: notes ?? "",
            createdAt: createdAt.flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        )
    }
}

struct NewSupabaseAbnahme: Encodable, Sendable {
    let projectID: UUID
    let userID: UUID
    let trade: String

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case userID = "user_id"
        case trade
    }
}

struct UpdateSupabaseAbnahme: Encodable, Sendable {
    let signedAt: String?
    let sig1Path: String?
    let sig2Path: String?

    enum CodingKeys: String, CodingKey {
        case signedAt = "signed_at"
        case sig1Path = "sig1_path"
        case sig2Path = "sig2_path"
    }
}

struct SupabaseDefectCommentRow: Decodable, Sendable {
    let id: UUID
    let defectID: UUID
    let text: String
    let author: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case defectID = "defect_id"
        case text
        case author
        case createdAt = "created_at"
    }

    private static let isoFormatter = ISO8601DateFormatter()

    var appComment: DefectComment {
        DefectComment(
            id: id,
            defectID: defectID,
            text: text,
            author: author ?? "",
            createdAt: createdAt.flatMap(Self.isoFormatter.date(from:)) ?? Date()
        )
    }
}

struct NewSupabaseDefectComment: Encodable, Sendable {
    let defectID: UUID
    let text: String
    let author: String?

    enum CodingKeys: String, CodingKey {
        case defectID = "defect_id"
        case text
        case author
    }
}

struct UpdateSupabaseTimeLog: Encodable, Sendable {
    let title: String
    let category: String
    let logDate: String
    let durationMinutes: Int
    let description: String?

    enum CodingKeys: String, CodingKey {
        case title, category, description
        case logDate = "log_date"
        case durationMinutes = "duration_minutes"
    }
}

struct UpdateSupabaseTradeRating: Encodable, Sendable {
    let quality: Int
    let punctuality: Int
    let communication: Int
    let pricePerformance: Int
    let wouldRecommend: Bool
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case quality, punctuality, communication
        case pricePerformance = "price_performance"
        case wouldRecommend = "would_recommend"
        case notes
    }
}

struct NewSupabaseTimeLog: Encodable, Sendable {
    let projectID: UUID
    let title: String
    let category: String
    let logDate: String
    let durationMinutes: Int
    let description: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case title
        case category
        case logDate = "log_date"
        case durationMinutes = "duration_minutes"
        case description
    }
}

struct SupabaseDiaryRow: Decodable, Sendable {
    let id: UUID
    let date: String
    let weather: String?
    let notes: String
    let presentTrades: [String]?

    enum CodingKeys: String, CodingKey {
        case id
        case date
        case weather
        case notes
        case presentTrades = "present_trades"
    }

    var appDiaryEntry: DiaryEntry {
        DiaryEntry(id: id, date: BaumioDateFormatter.shared.date(from: date) ?? Date(), weather: weather?.displayStatus ?? "", companies: presentTrades ?? [], completedWork: notes, issues: "", photosCount: 0, notes: "")
    }
}

// Kodiert/dekodiert KfW-Metadaten als erste Zeile des notes-Feldes.
// Format: "#KFW:prog=beg_em,max=50000.00,rate=70,dd=2025-12-31,g=1,k=0,e=1,f=0"
enum FundingKfWCoder {
    static func encode(programType: FundingProgramType = .sonstige, maxAmount: Decimal, rate: Int? = nil, documentDeadline: Date?, g: Bool, k: Bool, e: Bool, f: Bool, userNotes: String) -> String {
        guard maxAmount > 0 || g || k || e || f || programType != .sonstige || rate != nil else { return userNotes }
        var header = "#KFW:"
        if programType != .sonstige { header += "prog=\(programType.rawValue)," }
        header += "max=\(maxAmount)"
        if let r = rate { header += ",rate=\(r)" }
        if let dd = documentDeadline { header += ",dd=\(BaumioDateFormatter.string(from: dd))" }
        header += ",g=\(g ? 1 : 0),k=\(k ? 1 : 0),e=\(e ? 1 : 0),f=\(f ? 1 : 0)"
        return userNotes.isEmpty ? header : header + "\n" + userNotes
    }

    static func decode(_ raw: String) -> (programType: FundingProgramType, maxAmount: Decimal, rate: Int?, docDeadline: Date?, g: Bool, k: Bool, e: Bool, f: Bool, userNotes: String) {
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, first.hasPrefix("#KFW:") else {
            return (.sonstige, 0, nil, nil, false, false, false, false, raw)
        }
        let userNotes = parts.count > 1 ? parts[1] : ""
        var programType = FundingProgramType.sonstige
        var maxAmount: Decimal = 0; var rate: Int? = nil; var docDeadline: Date? = nil
        var g = false, k = false, e = false, f = false
        for pair in first.dropFirst(5).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "prog": programType = FundingProgramType(stored: kv[1])
            case "max":  maxAmount = Decimal(string: kv[1]) ?? 0
            case "rate": rate = Int(kv[1])
            case "dd":   docDeadline = BaumioDateFormatter.shared.date(from: kv[1])
            case "g":    g = kv[1] == "1"
            case "k":    k = kv[1] == "1"
            case "e":    e = kv[1] == "1"
            case "f":    f = kv[1] == "1"
            default: break
            }
        }
        return (programType, maxAmount, rate, docDeadline, g, k, e, f, userNotes)
    }
}

// Kodiert/dekodiert die Verknüpfung zu einer Förderung als erste Zeile des notes-Felds.
// Format: "#FUND:id=<UUID>"
// Kodiert/dekodiert Terminzeiten (Start/Ende) im notes-Feld.
// Format: "#TIME:start=09:00,end=10:30\nNutzernotizen"
enum AppointmentTimeCoder {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Format: `#TIME:start=09:00,end=10:30,dep=<UUID>,days=3` (alle Felder optional).
    static func encode(startTime: Date?, endTime: Date?, dependsOn: UUID? = nil, durationDays: Int = 1, userNotes: String) -> String? {
        let hasDuration = durationDays > 1
        guard startTime != nil || endTime != nil || dependsOn != nil || hasDuration else {
            let trimmed = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var parts: [String] = []
        if let s = startTime { parts.append("start=\(timeFormatter.string(from: s))") }
        if let e = endTime { parts.append("end=\(timeFormatter.string(from: e))") }
        if let dependsOn { parts.append("dep=\(dependsOn.uuidString)") }
        if hasDuration { parts.append("days=\(durationDays)") }
        let header = "#TIME:" + parts.joined(separator: ",")
        let trimmed = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? header : header + "\n" + trimmed
    }

    static func decode(_ raw: String?) -> (startTime: Date?, endTime: Date?, dependsOn: UUID?, durationDays: Int, userNotes: String) {
        guard let raw, !raw.isEmpty else { return (nil, nil, nil, 1, "") }
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, first.hasPrefix("#TIME:") else { return (nil, nil, nil, 1, raw) }
        let userNotes = parts.count > 1 ? parts[1] : ""
        var startTime: Date? = nil
        var endTime: Date? = nil
        var dependsOn: UUID? = nil
        var durationDays = 1
        for pair in first.dropFirst(6).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "start": startTime = timeFormatter.date(from: kv[1])
            case "end":   endTime   = timeFormatter.date(from: kv[1])
            case "dep":   dependsOn = UUID(uuidString: kv[1])
            case "days":  durationDays = max(Int(kv[1]) ?? 1, 1)
            default: break
            }
        }
        return (startTime, endTime, dependsOn, durationDays, userNotes)
    }
}

/// Format: `#FUND:id=<UUID>,trade=<UUID>` (beide Felder optional; `trade` ordnet Kosten einer Firma zu).
enum FundingLinkCoder {
    static func encode(fundingID: UUID?, tradeID: UUID? = nil, userNotes: String) -> String? {
        let trimmed = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if let fundingID { parts.append("id=\(fundingID.uuidString)") }
        if let tradeID { parts.append("trade=\(tradeID.uuidString)") }
        guard !parts.isEmpty else { return trimmed.isEmpty ? nil : trimmed }
        let header = "#FUND:" + parts.joined(separator: ",")
        return trimmed.isEmpty ? header : header + "\n" + trimmed
    }

    static func decodeFull(_ raw: String?) -> (fundingID: UUID?, tradeID: UUID?, userNotes: String) {
        guard let raw, !raw.isEmpty else { return (nil, nil, "") }
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, first.hasPrefix("#FUND:") else { return (nil, nil, raw) }
        let userNotes = parts.count > 1 ? parts[1] : ""
        var fundingID: UUID? = nil
        var tradeID: UUID? = nil
        for pair in first.dropFirst(6).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "id": fundingID = UUID(uuidString: kv[1])
            case "trade": tradeID = UUID(uuidString: kv[1])
            default: break
            }
        }
        return (fundingID, tradeID, userNotes)
    }

    static func decode(_ raw: String?) -> (fundingID: UUID?, userNotes: String) {
        let full = decodeFull(raw)
        return (full.fundingID, full.userNotes)
    }
}

// Kodiert/dekodiert Mangel-Metadaten im description-Feld.
// Format: "#DEF:trade=Elektriker,resp=Müller,dead=2025-12-31,px=0.45,py=0.62\nBeschreibung"
enum DefectMetaCoder {
    static func encode(trade: String, responsible: String, deadline: Date?, userNotes: String, pinX: Double? = nil, pinY: Double? = nil) -> String {
        guard !trade.isEmpty || !responsible.isEmpty || deadline != nil || pinX != nil else { return userNotes }
        var parts: [String] = []
        if !trade.isEmpty { parts.append("trade=\(trade.replacingOccurrences(of: ",", with: ";"))") }
        if !responsible.isEmpty { parts.append("resp=\(responsible.replacingOccurrences(of: ",", with: ";"))") }
        if let deadline { parts.append("dead=\(BaumioDateFormatter.string(from: deadline))") }
        if let px = pinX { parts.append("px=\(String(format: "%.4f", px))") }
        if let py = pinY { parts.append("py=\(String(format: "%.4f", py))") }
        let header = "#DEF:" + parts.joined(separator: ",")
        return userNotes.isEmpty ? header : header + "\n" + userNotes
    }

    static func decode(_ raw: String) -> (trade: String, responsible: String, deadline: Date?, pinX: Double?, pinY: Double?, description: String) {
        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, first.hasPrefix("#DEF:") else {
            return ("", "", nil, nil, nil, raw)
        }
        let description = parts.count > 1 ? parts[1] : ""
        var trade = "", responsible = ""
        var deadline: Date? = nil
        var pinX: Double? = nil
        var pinY: Double? = nil
        for pair in first.dropFirst(5).split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "trade": trade = kv[1].replacingOccurrences(of: ";", with: ",")
            case "resp":  responsible = kv[1].replacingOccurrences(of: ";", with: ",")
            case "dead":  deadline = BaumioDateFormatter.shared.date(from: kv[1])
            case "px":    pinX = Double(kv[1])
            case "py":    pinY = Double(kv[1])
            default: break
            }
        }
        return (trade, responsible, deadline, pinX, pinY, description)
    }
}

struct SupabaseSubsidyRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let provider: String?
    let amount: Decimal?
    let status: String?
    let deadline: String?
    let referenceNumber: String?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case id, name, provider, amount, status, deadline
        case referenceNumber = "reference_number"
        case notes
    }

    var appFunding: FundingItem {
        let (prog, maxAmt, rate, docDead, g, k, e, f, cleanNotes) = FundingKfWCoder.decode(notes ?? "")
        return FundingItem(
            id: id,
            name: name,
            provider: provider ?? "",
            amount: amount ?? 0,
            status: (status ?? "geplant").displayStatus,
            deadline: deadline.flatMap(BaumioDateFormatter.shared.date(from:)),
            referenceNumber: referenceNumber ?? "",
            notes: cleanNotes,
            maxAmount: maxAmt,
            documentDeadline: docDead,
            kfwGrundfoerderung: g,
            kfwKlimabonus: k,
            kfwEinkommensbonus: e,
            kfwEffizienzbonus: f,
            programType: prog,
            manualGrantRate: rate
        )
    }
}

struct NewSupabaseSubsidy: Encodable, Sendable {
    let projectID: UUID
    let name: String
    let provider: String?
    let amount: Decimal?
    let status: String
    let deadline: String?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case name, provider, amount, status, deadline, notes
    }
}

struct UpdateSupabaseSubsidy: Encodable, Sendable {
    let name: String
    let provider: String?
    let amount: Decimal?
    let status: String
    let deadline: String?
    let notes: String?
}

struct SupabaseTradeRatingRow: Decodable, Sendable {
    let id: UUID
    let tradeID: UUID?
    let quality: Int?
    let punctuality: Int?
    let communication: Int?
    let pricePerformance: Int?
    let wouldRecommend: Bool?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case id
        case tradeID = "trade_id"
        case quality, punctuality, communication
        case pricePerformance = "price_performance"
        case wouldRecommend = "would_recommend"
        case notes
    }

    func appReview(trade: SupabaseTradeRow?) -> ReviewItem {
        let values = [quality, punctuality, communication, pricePerformance].compactMap { $0 }
        let stars = values.isEmpty ? 0 : Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        return ReviewItem(
            id: id,
            company: (trade?.company.flatMap { $0.isEmpty ? nil : $0 }) ?? trade?.name ?? "Gewerk",
            trade: trade?.name ?? "",
            stars: stars,
            notes: notes ?? "",
            recommended: wouldRecommend ?? true,
            quality: quality ?? 3,
            punctuality: punctuality ?? 3,
            communication: communication ?? 3,
            pricePerformance: pricePerformance ?? 3,
            tradeID: tradeID
        )
    }
}

struct NewSupabaseTradeRating: Encodable, Sendable {
    let projectID: UUID
    let tradeID: UUID
    let quality: Int
    let punctuality: Int
    let communication: Int
    let pricePerformance: Int
    let wouldRecommend: Bool
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case tradeID = "trade_id"
        case quality, punctuality, communication
        case pricePerformance = "price_performance"
        case wouldRecommend = "would_recommend"
        case notes
    }
}

struct SupabaseDocumentRow: Decodable, Sendable {
    let id: UUID
    let name: String
    let docType: String?
    let storagePath: String?
    let fileSize: Int?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case docType = "doc_type"
        case storagePath = "storage_path"
        case fileSize = "file_size"
        case createdAt = "created_at"
    }

    private static let isoFormatter = ISO8601DateFormatter()

    var appDocument: DocumentItem {
        DocumentItem(
            id: id,
            title: name,
            category: DocumentCategory(supabaseValue: docType),
            uploadDate: createdAt.flatMap { Self.isoFormatter.date(from: $0) } ?? Date(),
            fileType: docType?.uppercased() ?? "DATEI",
            storagePath: storagePath ?? "",
            fileSize: fileSize ?? 0
        )
    }
}

struct NewSupabaseDocument: Encodable, Sendable {
    let projectID: UUID
    let name: String
    let docType: String
    let storagePath: String
    let fileSize: Int

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case name
        case docType = "doc_type"
        case storagePath = "storage_path"
        case fileSize = "file_size"
    }
}

struct SupabaseStorageUsageRow: Decodable, Sendable {
    let totalBytes: Int?

    enum CodingKeys: String, CodingKey {
        case totalBytes = "total_bytes"
    }
}

struct SupabasePhotoRow: Decodable, Sendable {
    let id: UUID
    let storagePath: String
    let parent: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case storagePath = "storage_path"
        case parent
    }
}

struct NewSupabaseDefectPhoto: Encodable, Sendable {
    let defectID: UUID
    let storagePath: String
    let fileSize: Int

    enum CodingKeys: String, CodingKey {
        case defectID = "defect_id"
        case storagePath = "storage_path"
        case fileSize = "file_size"
    }
}

struct NewSupabaseDiaryPhoto: Encodable, Sendable {
    let diaryEntryID: UUID
    let storagePath: String
    let fileSize: Int

    enum CodingKeys: String, CodingKey {
        case diaryEntryID = "diary_entry_id"
        case storagePath = "storage_path"
        case fileSize = "file_size"
    }
}

struct NewSupabaseCostPhoto: Encodable, Sendable {
    let costID: UUID
    let storagePath: String
    let fileSize: Int

    enum CodingKeys: String, CodingKey {
        case costID = "cost_id"
        case storagePath = "storage_path"
        case fileSize = "file_size"
    }
}

struct NewSupabaseTaskPhoto: Encodable, Sendable {
    let taskID: UUID
    let storagePath: String
    let fileSize: Int

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id"
        case storagePath = "storage_path"
        case fileSize = "file_size"
    }
}

struct SupabaseService: Sendable {
    private let config: SupabaseConfig?
    private let session: URLSession

    init(config: SupabaseConfig? = SupabaseConfig.load(), session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    var isConfigured: Bool { config?.isConfigured == true }

    func signIn(email: String, password: String) async throws -> SupabaseSession {
        let endpoint = try endpoint(path: "auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "password")])
        return try await sendAuth(endpoint: endpoint, body: AuthRequest(email: email, password: password))
    }

    func signUp(email: String, password: String) async throws -> SupabaseSession? {
        let endpoint = try endpoint(path: "auth/v1/signup", query: [URLQueryItem(name: "redirect_to", value: Self.emailRedirectURL)])
        do {
            return try await sendAuth(endpoint: endpoint, body: SignUpRequest(email: email, password: password, data: ["signup_source": "ios"]))
        } catch SupabaseError.emailConfirmationRequired {
            return nil
        }
    }

    /// Ziel des Bestätigungslinks in der Registrierungs-Mail (`emailRedirectTo`).
    static let emailRedirectURL = "https://www.baumio.eu/bestaetigt"

    /// Sendet die Bestätigungs-Mail erneut.
    func resendConfirmation(email: String) async throws {
        struct Body: Encodable { let type: String; let email: String }
        let endpoint = try endpoint(path: "auth/v1/resend", query: [URLQueryItem(name: "redirect_to", value: Self.emailRedirectURL)])
        let _: EmptySupabaseResponse = try await sendAuth(endpoint: endpoint, body: Body(type: "signup", email: email))
    }

    func resetPassword(email: String) async throws {
        let endpoint = try endpoint(path: "auth/v1/recover")
        let _: EmptySupabaseResponse = try await sendAuth(endpoint: endpoint, body: EmailRequest(email: email))
    }

    /// Erneuert die Sitzung anhand des Refresh-Tokens (für „angemeldet bleiben").
    func refreshSession(refreshToken: String) async throws -> SupabaseSession {
        let endpoint = try endpoint(path: "auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "refresh_token")])
        return try await sendAuth(endpoint: endpoint, body: RefreshRequest(refreshToken: refreshToken))
    }

    /// Sendet ein Bild an die `process-document` Edge Function und gibt das geparste Ergebnis zurück.
    /// Das Bild wird NICHT in Supabase gespeichert – nur der Extrakt kommt zurück.
    func scanRechnung(imageData: Data, mimeType: String, accessToken: String, transactionJWS: String?) async throws -> RechnungScanResult {
        let raw = try await invokeProcessDocument(imageData: imageData, mimeType: mimeType, documentType: "rechnung", accessToken: accessToken, transactionJWS: transactionJWS)
        return RechnungScanResult(
            betrag: (raw["betrag"] as? Double).map { Decimal($0) } ?? 0,
            datum: (raw["datum"] as? String).flatMap(BaumioDateFormatter.shared.date(from:)),
            faelligAm: (raw["faellig_am"] as? String).flatMap(BaumioDateFormatter.shared.date(from:)),
            firma: raw["firma"] as? String ?? "",
            rechnungsnummer: raw["rechnungsnummer"] as? String ?? "",
            gewerk: raw["gewerk"] as? String ?? "",
            arbeitskosten: (raw["arbeitskosten"] as? Double).map { Decimal($0) } ?? 0,
            materialkosten: (raw["materialkosten"] as? Double).map { Decimal($0) } ?? 0,
            fahrkosten: (raw["fahrkosten"] as? Double).map { Decimal($0) } ?? 0,
            details: BelegDetails.ausScan(raw),
            skontoProzent: KIZahl.zahl(raw["skonto_prozent"]),
            skontoTage: KIZahl.zahl(raw["skonto_tage"]).map { Int($0) },
            skontoBis: (raw["skonto_bis"] as? String).flatMap(BaumioDateFormatter.shared.date(from:))
        )
    }

    func scanVisitenkarte(imageData: Data, mimeType: String, accessToken: String) async throws -> VisitenkarteScanResult {
        let raw = try await invokeProcessDocument(imageData: imageData, mimeType: mimeType, documentType: "visitenkarte", accessToken: accessToken, transactionJWS: nil)
        return VisitenkarteScanResult(
            name:      raw["name"]      as? String ?? "",
            company:   raw["company"]   as? String ?? "",
            tradeType: raw["trade_type"] as? String ?? "",
            address:   raw["address"]   as? String ?? "",
            phone:     raw["phone"]     as? String ?? "",
            email:     raw["email"]     as? String ?? ""
        )
    }

    func scanAngebot(imageData: Data, mimeType: String, accessToken: String, transactionJWS: String?) async throws -> AngebotScanResult {
        let raw = try await invokeProcessDocument(imageData: imageData, mimeType: mimeType, documentType: "angebot", accessToken: accessToken, transactionJWS: transactionJWS)
        return AngebotScanResult(
            betrag: (raw["betrag"] as? Double).map { Decimal($0) } ?? 0,
            gueltigBis: (raw["gueltig_bis"] as? String).flatMap(BaumioDateFormatter.shared.date(from:)),
            firma: raw["firma"] as? String ?? "",
            angebotsnummer: raw["angebotsnummer"] as? String ?? "",
            leistung: raw["leistung"] as? String ?? "",
            gewerk: raw["gewerk"] as? String ?? "",
            details: BelegDetails.ausScan(raw)
        )
    }

    private func invokeProcessDocument(imageData: Data, mimeType: String, documentType: String, accessToken: String, transactionJWS: String?) async throws -> [String: Any] {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        let endpoint = try endpoint(path: "functions/v1/process-document")

        var bodyDict: [String: Any] = [
            "imageBase64": imageData.base64EncodedString(),
            "mimeType": mimeType,
            "documentType": documentType,
        ]
        if let jws = transactionJWS { bodyDict["transactionJWS"] = jws }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        switch status {
        case 200:
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let result = json?["result"] as? [String: Any] else { throw SupabaseError.invalidResponse }
            return result
        case 403: throw DocumentScanError.proRequired
        case 413: throw DocumentScanError.fileTooLarge
        case 422: throw DocumentScanError.wrongDocumentType
        case 429: throw DocumentScanError.dailyLimitReached
        default:  throw DocumentScanError.networkError(status)
        }
    }

    // MARK: - Projektmitglieder

    func fetchProjectMembers(projectID: UUID, accessToken: String) async throws -> [ProjectMember] {
        let endpoint = try endpoint(path: "rest/v1/project_members", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "project_id", value: "eq.\(projectID.uuidString)")
        ])
        let rows: [SupabaseProjectMember] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.map(\.appMember)
    }

    func fetchPendingInvites(email: String, accessToken: String) async throws -> [ProjectMember] {
        // URLComponents kodiert query-Werte automatisch — kein manuelles Encoding nötig
        let normalizedEmail = email.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = try endpoint(path: "rest/v1/project_members", query: [
            URLQueryItem(name: "select", value: "*,projects(name)"),
            URLQueryItem(name: "invited_email", value: "eq.\(normalizedEmail)"),
            URLQueryItem(name: "status", value: "eq.pending")
        ])
        let rows: [SupabaseProjectMember] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.map(\.appMember)
    }

    func acceptInvite(id: UUID, accessToken: String) async throws {
        struct Patch: Encodable { let status: String }
        let endpoint = try endpoint(path: "rest/v1/project_members", query: [
            URLQueryItem(name: "id", value: "eq.\(id.uuidString)")
        ])
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "PATCH", accessToken: accessToken, body: Patch(status: "accepted"), prefer: "return=minimal")
    }

    /// Ruft die RPC `mein_testscan_status` auf und liefert die Zahl der verbleibenden Testscans (nil = unbekanntes Format).
    func fetchTestScansRemaining(accessToken: String) async throws -> Int? {
        let endpoint = try endpoint(path: "rest/v1/rpc/mein_testscan_status")
        var request = try restRequest(endpoint: endpoint, method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else { throw SupabaseError.invalidResponse }
        return Self.remainingScans(in: try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    /// Die RPC kann eine Zahl, ein Objekt oder eine Zeile liefern; gesucht wird die Restanzahl.
    nonisolated static func remainingScans(in json: Any?) -> Int? {
        switch json {
        case let number as Int: return number
        case let array as [Any]: return array.first.flatMap { remainingScans(in: $0) }
        case let object as [String: Any]:
            for key in ["verbleibend", "verbleibende", "remaining", "uebrig", "uebrige", "left", "scans_left", "testscans_remaining", "remaining_scans"] {
                if let value = object[key] as? Int { return value }
            }
            if let limit = object["limit"] as? Int, let used = (object["used"] ?? object["genutzt"] ?? object["verwendet"]) as? Int {
                return max(0, limit - used)
            }
            return nil
        default: return nil
        }
    }

    /// Meldet die Installation über die RPC `register_device` an.
    func registerDevice(deviceID: String, label: String, accessToken: String) async throws -> DeviceRegistrationResult {
        struct Params: Encodable {
            let pDeviceID: String, pPlatform: String, pLabel: String
            enum CodingKeys: String, CodingKey { case pDeviceID = "p_device_id", pPlatform = "p_platform", pLabel = "p_label" }
        }
        let endpoint = try endpoint(path: "rest/v1/rpc/register_device")
        var request = try restRequest(endpoint: endpoint, method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Params(pDeviceID: deviceID, pPlatform: "ios", pLabel: label))
        return try await decode(request: request, logLevel: .warn)
    }

    /// Speichert Erteilung oder Widerruf der KI-Scan-Einwilligung über die RPC `set_ai_scan_consent`.
    func setAIScanConsent(granted: Bool, consentVersion: Int, textVersion: String, accessToken: String) async throws {
        struct Params: Encodable {
            let pGranted: Bool, pConsentVersion: Int, pTextVersion: String, pSource: String
            enum CodingKeys: String, CodingKey {
                case pGranted = "p_granted", pConsentVersion = "p_consent_version"
                case pTextVersion = "p_text_version", pSource = "p_source"
            }
        }
        let endpoint = try endpoint(path: "rest/v1/rpc/set_ai_scan_consent")
        var request = try restRequest(endpoint: endpoint, method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Params(pGranted: granted, pConsentVersion: consentVersion, pTextVersion: textVersion, pSource: "ios"))
        let _: EmptySupabaseResponse = try await decode(request: request, logLevel: .warn)
    }

    /// Liest den Einwilligungsstand des angemeldeten Nutzers aus der View `my_ai_scan_consent` (nil = keine Entscheidung).
    func fetchAIScanConsent(accessToken: String) async throws -> AIScanConsentRow? {
        let endpoint = try endpoint(path: "rest/v1/my_ai_scan_consent", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "limit", value: "1")
        ])
        let rows: [AIScanConsentRow] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.first
    }

    func signInWithApple(idToken: String, nonce: String) async throws -> SupabaseSession {
        let endpoint = try endpoint(path: "auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "id_token")])
        return try await sendAuth(endpoint: endpoint, body: AppleTokenRequest(idToken: idToken, nonce: nonce))
    }

    /// Meldet die Nutzung der iOS-App über die RPC `touch_platform` (setzt `last_seen_ios_at`). Sendet nur das Kennzeichen.
    func touchPlatform(accessToken: String) async throws {
        struct Params: Encodable { let p: String }
        let endpoint = try endpoint(path: "rest/v1/rpc/touch_platform")
        var request = try restRequest(endpoint: endpoint, method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Params(p: "ios"))
        let _: EmptySupabaseResponse = try await decode(request: request, logLevel: .warn)
    }

    /// Setzt `profiles.signup_source` auf „ios“, falls noch leer (Registrierung über „Mit Apple anmelden“).
    /// Bestehende Werte bleiben unberührt (`signup_source=is.null`).
    func setSignupSourceIfEmpty(userID: UUID, accessToken: String) async throws {
        struct Patch: Encodable { let signupSource: String; enum CodingKeys: String, CodingKey { case signupSource = "signup_source" } }
        let endpoint = try endpoint(path: "rest/v1/profiles", query: [
            URLQueryItem(name: "id", value: "eq.\(userID.uuidString)"),
            URLQueryItem(name: "signup_source", value: "is.null")
        ])
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "PATCH", accessToken: accessToken, body: Patch(signupSource: "ios"), prefer: "return=minimal")
    }

    /// Liest den Plan aus `profiles.plan` und gibt ihn als String zurück ("free", "pro", "business").
    func fetchPlan(userID: UUID, accessToken: String) async throws -> String {
        let endpoint = try endpoint(path: "rest/v1/profiles", query: [
            URLQueryItem(name: "select", value: "plan"),
            URLQueryItem(name: "id", value: "eq.\(userID.uuidString)")
        ])
        let rows: [SupabaseProfileRow] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.first?.plan ?? "free"
    }

    /// Meldet die signierte StoreKit-2-Transaktion (JWS) an die Edge Function `verify-apple-transaction`.
    /// Der Server prüft die Signatur gegen Apples Zertifikatskette und die Bindung an dieses Konto
    /// (`appAccountToken`) und setzt erst dann `profiles.plan`. Fehler wirft die Methode, der Aufrufer loggt sie.
    func verifyAppleTransaction(jws: String, accessToken: String) async throws {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: try endpoint(path: "functions/v1/verify-apple-transaction"))
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["signedTransaction": jws])
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "verify-apple-transaction", code: status, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status) \(text.prefix(200))"])
        }
    }

    /// Lädt alle Projektmitglieder, die dieser Nutzer eingeladen hat (projektübergreifend, für Business-Team-Übersicht).
    func fetchAllMembersInvitedBy(userID: UUID, accessToken: String) async throws -> [ProjectMember] {
        let endpoint = try endpoint(path: "rest/v1/project_members", query: [
            URLQueryItem(name: "select", value: "*,projects(name)"),
            URLQueryItem(name: "invited_by", value: "eq.\(userID.uuidString)"),
            URLQueryItem(name: "order", value: "created_at.desc")
        ])
        let rows: [SupabaseProjectMember] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.map(\.appMember)
    }

    func fetchProjects(accessToken: String) async throws -> [Project] {
        let fullSelect = "id,user_id,name,status,budget,start_date,end_date,description,progress_by_costs,eigenkapital,kredit,preisfaktor,floor_plan_path,handover_signed_at,handover_sig1_path,handover_sig2_path"
        let baseSelect = "id,user_id,name,status,budget,start_date,end_date,description,progress_by_costs,eigenkapital,kredit"
        do {
            let ep = try endpoint(path: "rest/v1/projects", query: [
                URLQueryItem(name: "select", value: fullSelect),
                URLQueryItem(name: "order", value: "created_at.desc")
            ])
            let rows: [SupabaseProject] = try await sendRest(endpoint: ep, method: "GET", accessToken: accessToken)
            return rows.map(\.appProject)
        } catch SupabaseError.requestFailed {
            // Fallback nur bei Server-Fehlern (z. B. SQL-Migration noch nicht ausgeführt → neue Spalten weglassen).
            // Netzwerk- und Auth-Fehler werden bewusst weitergereicht.
            let ep = try endpoint(path: "rest/v1/projects", query: [
                URLQueryItem(name: "select", value: baseSelect),
                URLQueryItem(name: "order", value: "created_at.desc")
            ])
            let rows: [SupabaseProject] = try await sendRest(endpoint: ep, method: "GET", accessToken: accessToken)
            return rows.map(\.appProject)
        }
    }

    func createProject(_ project: NewSupabaseProject, accessToken: String) async throws -> Project {
        let endpoint = try endpoint(path: "rest/v1/projects")
        let rows: [SupabaseProject] = try await sendRest(endpoint: endpoint, method: "POST", accessToken: accessToken, body: project, prefer: "return=representation")
        guard let createdProject = rows.first else { throw SupabaseError.invalidResponse }
        return createdProject.appProject
    }

    func fetchProjectDetails(projectID: UUID, accessToken: String) async throws -> ProjectDetails {
        async let trades: [SupabaseTradeRow] = fetchRows("trades", projectID: projectID, accessToken: accessToken, select: "id,name,company,trade_type,status,notes,budget,progress")
        async let appointments: [SupabaseAppointmentRow] = fetchRows("appointments", projectID: projectID, accessToken: accessToken, select: "id,title,date,status,notes,duration_days,blocked_by,time_start,time_end,trade_id,location,phase_id")
        async let todos: [SupabaseTodoRow] = fetchRows("project_todos", projectID: projectID, accessToken: accessToken, select: "id,title,priority,due_date,done")
        async let materials: [SupabaseMaterialRow] = fetchRows("materials", projectID: projectID, accessToken: accessToken, select: "id,name,quantity,unit,supplier,article_number,price_estimated,price_actual,status,notes,link,url,image_url,order_date,delivery_date_actual,sort_order,bereich,trade_id,phase_id,area_id,appointment_id,delivery_date,lead_time_days,needed_date,buffer_days,orderer,order_after_appointment_id")
        async let phaseRows: [SupabasePhaseRow] = fetchRows("construction_phases", projectID: projectID, accessToken: accessToken, select: "id,name,color,sort_order")
        async let areaRows: [SupabaseAreaRow] = fetchRows("areas", projectID: projectID, accessToken: accessToken, select: "id,name,floor")
        async let costs: [SupabaseCostRow] = fetchRows("costs", projectID: projectID, accessToken: accessToken, select: "id,description,category,amount,planned_amount,status,invoice_number,notes,invoice_date,due_date,labor_amount,machine_amount,travel_amount,warranty_end,payment_date,supplier,details,skonto_prozent,skonto_bis,quote_id")
        async let quotes: [SupabaseQuoteRow] = fetchRows("quotes", projectID: projectID, accessToken: accessToken, select: "id,title,company,amount,valid_until,notes,is_selected,scope,quote_status,details")
        async let defects: [SupabaseDefectRow] = fetchRows("defects", projectID: projectID, accessToken: accessToken, select: "id,description,status,severity,importance,floor_plan_id,created_at")
        async let floorPlans: [SupabaseFloorPlanRow] = fetchRows("floor_plans", projectID: projectID, accessToken: accessToken, select: "id,project_id,label,storage_path,sort_order")
        async let diary: [SupabaseDiaryRow] = fetchRows("diary_entries", projectID: projectID, accessToken: accessToken, select: "id,date,weather,notes,present_trades")
        async let documents: [SupabaseDocumentRow] = fetchRows("documents", projectID: projectID, accessToken: accessToken, select: "id,name,doc_type,storage_path,file_size,created_at")
        async let timeLogs: [SupabaseTimeLogRow] = fetchRows("time_logs", projectID: projectID, accessToken: accessToken, select: "id,title,category,log_date,duration_minutes,description")
        async let handover: [SupabaseHandoverRow] = fetchRows("handover_items", projectID: projectID, accessToken: accessToken, select: "id,item,room,trade_type,status,is_done,notes,signature_url")
        async let subsidies: [SupabaseSubsidyRow] = fetchRows("subsidies", projectID: projectID, accessToken: accessToken, select: "id,name,provider,amount,status,deadline,reference_number,notes")
        async let ratings: [SupabaseTradeRatingRow] = fetchRows("trade_ratings", projectID: projectID, accessToken: accessToken, select: "id,trade_id,quality,punctuality,communication,price_performance,would_recommend,notes")
        async let abnahmenRows: [SupabaseAbnahmeRow] = fetchRows("abnahmen", projectID: projectID, accessToken: accessToken, select: "id,project_id,user_id,trade,signed_at,sig1_path,sig2_path,notes,created_at")

        let tradeRows = try await trades
        let tradeLookup = Dictionary(tradeRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Zusatz-Tabellen tolerant behandeln: fehlt eine, bleibt der Bereich leer,
        // statt den ganzen Login/Datenladevorgang scheitern zu lassen.
        let subsidyRows = (try? await subsidies) ?? []
        let ratingRows = (try? await ratings) ?? []
        let floorPlanRows = (try? await floorPlans) ?? []
        let abnahmenData = (try? await abnahmenRows) ?? []
        let phaseData = (try? await phaseRows) ?? []
        let areaData = (try? await areaRows) ?? []

        return try await ProjectDetails(
            trades: tradeRows.map(\.appTrade).sorted { ($0.company.isEmpty ? $0.name : $0.company).localizedCaseInsensitiveCompare($1.company.isEmpty ? $1.name : $1.company) == .orderedAscending },
            schedule: appointments.map(\.appScheduleItem).sorted { $0.date < $1.date },
            tasks: todos.map(\.appTask),
            materials: materials.map(\.appMaterial).sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
            phases: phaseData.map(\.appPhase).sorted { $0.sortOrder < $1.sortOrder },
            areas: areaData.map(\.appArea).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
            costs: costs.map(\.appCost),
            offers: quotes.map(\.appOffer).sorted { $0.provider.localizedCaseInsensitiveCompare($1.provider) == .orderedAscending },
            defects: defects.map(\.appDefect),
            diary: diary.map(\.appDiaryEntry).sorted { $0.date > $1.date },
            documents: documents.map(\.appDocument),
            timeLogs: timeLogs.map(\.appTimeLog).sorted { $0.date > $1.date },
            handoverItems: handover.map(\.appHandoverItem),
            funding: subsidyRows.map(\.appFunding),
            reviews: ratingRows.map { $0.appReview(trade: $0.tradeID.flatMap { tradeLookup[$0] }) },
            floorPlans: floorPlanRows.map(\.appFloorPlan),
            abnahmen: abnahmenData.map(\.appAbnahme)
        )
    }

    /// Sichtbare Bauplan-Richtwerte (nur aktive und geprüfte Regeln) für Kunden.
    func fetchBauplanRegeln(accessToken: String) async throws -> [Richtwert] {
        let endpoint = try endpoint(path: "rest/v1/bau_richtwerte", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "aktiv", value: "eq.true"),
            URLQueryItem(name: "geprueft", value: "eq.true"),
            URLQueryItem(name: "order", value: "id")
        ])
        let rows: [Richtwert] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.filter { $0.aktiv && $0.geprueft }
    }

    private func fetchRows<ResponseBody: Decodable>(_ table: String, projectID: UUID, accessToken: String, select: String) async throws -> ResponseBody {
        let endpoint = try endpoint(path: "rest/v1/\(table)", query: [
            URLQueryItem(name: "select", value: select),
            URLQueryItem(name: "project_id", value: "eq.\(projectID.uuidString)")
        ])
        return try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
    }

    func insert<TableRow: Encodable>(_ row: TableRow, into table: String, accessToken: String) async throws {
        let endpoint = try endpoint(path: "rest/v1/\(table)")
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "POST", accessToken: accessToken, body: row, prefer: "return=minimal")
    }

    /// Fügt einen Datensatz ein und gibt die erzeugte Zeile zurück (für lokales Einfügen ohne Voll-Reload).
    func insertReturning<TableRow: Encodable, ResponseRow: Decodable>(_ row: TableRow, into table: String, accessToken: String) async throws -> [ResponseRow] {
        let endpoint = try endpoint(path: "rest/v1/\(table)")
        return try await sendRest(endpoint: endpoint, method: "POST", accessToken: accessToken, body: row, prefer: "return=representation")
    }

    func update<TableRow: Encodable>(_ row: TableRow, in table: String, id: UUID, accessToken: String) async throws {
        let endpoint = try endpoint(path: "rest/v1/\(table)", query: [
            URLQueryItem(name: "id", value: "eq.\(id.uuidString)")
        ])
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "PATCH", accessToken: accessToken, body: row, prefer: "return=minimal")
    }

    func delete(from table: String, id: UUID, accessToken: String) async throws {
        let endpoint = try endpoint(path: "rest/v1/\(table)", query: [
            URLQueryItem(name: "id", value: "eq.\(id.uuidString)")
        ])
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "DELETE", accessToken: accessToken)
    }

    // MARK: - Storage

    /// Lädt eine Datei in den privaten Bucket. `path` beginnt mit der User-ID (Storage-RLS).
    func uploadToStorage(bucket: String, path: String, data: Data, contentType: String, accessToken: String) async throws {
        guard let config else { throw SupabaseError.notConfigured }
        let endpoint = try endpoint(path: "storage/v1/object/\(bucket)/\(path)")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("false", forHTTPHeaderField: "x-upsert")
        request.httpBody = data
        let _: EmptySupabaseResponse = try await decode(request: request)
    }

    /// Erstellt eine zeitlich begrenzte, signierte URL zum Öffnen einer privaten Datei.
    func createSignedURL(bucket: String, path: String, expiresIn: Int = 3600, accessToken: String) async throws -> URL {
        guard let config else { throw SupabaseError.notConfigured }
        let endpoint = try endpoint(path: "storage/v1/object/sign/\(bucket)/\(path)")
        var request = try restRequest(endpoint: endpoint, method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(SignedURLRequest(expiresIn: expiresIn))
        let response: SignedURLResponse = try await decode(request: request)
        // Antwort ist relativ ("/object/sign/..."), an die Storage-Basis-URL anhängen.
        let relative = response.signedURL.hasPrefix("/") ? String(response.signedURL.dropFirst()) : response.signedURL
        guard let url = URL(string: "storage/v1/\(relative)", relativeTo: config.projectURL) else {
            throw SupabaseError.invalidResponse
        }
        return url.absoluteURL
    }

    func deleteFromStorage(bucket: String, path: String, accessToken: String) async throws {
        let endpoint = try endpoint(path: "storage/v1/object/\(bucket)/\(path)")
        let _: EmptySupabaseResponse = try await sendRest(endpoint: endpoint, method: "DELETE", accessToken: accessToken)
    }

    /// Lädt Foto-Verweise (id, Pfad, Eltern-ID) einer Foto-Tabelle für mehrere Eltern-Einträge.
    func fetchPhotos(table: String, parentColumn: String, parentIDs: [UUID], accessToken: String) async throws -> [SupabasePhotoRow] {
        guard !parentIDs.isEmpty else { return [] }
        var result: [SupabasePhotoRow] = []
        // In Blöcken abfragen, damit die URL bei vielen Einträgen nicht zu lang wird.
        for chunk in Self.chunks(parentIDs, size: 40) {
            let list = chunk.map(\.uuidString).joined(separator: ",")
            let endpoint = try endpoint(path: "rest/v1/\(table)", query: [
                URLQueryItem(name: "select", value: "id,storage_path,parent:\(parentColumn)"),
                URLQueryItem(name: parentColumn, value: "in.(\(list))")
            ])
            let rows: [SupabasePhotoRow] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
            result.append(contentsOf: rows)
        }
        return result
    }

    func fetchDefectComments(defectIDs: [UUID], accessToken: String) async throws -> [SupabaseDefectCommentRow] {
        guard !defectIDs.isEmpty else { return [] }
        var result: [SupabaseDefectCommentRow] = []
        for chunk in Self.chunks(defectIDs, size: 40) {
            let list = chunk.map(\.uuidString).joined(separator: ",")
            let endpoint = try endpoint(path: "rest/v1/defect_comments", query: [
                URLQueryItem(name: "select", value: "id,defect_id,text,author,created_at"),
                URLQueryItem(name: "defect_id", value: "in.(\(list))"),
                URLQueryItem(name: "order", value: "created_at.asc")
            ])
            let rows: [SupabaseDefectCommentRow] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
            result.append(contentsOf: rows)
        }
        return result
    }

    private static func chunks<T>(_ array: [T], size: Int) -> [[T]] {
        stride(from: 0, to: array.count, by: size).map { Array(array[$0..<min($0 + size, array.count)]) }
    }

    /// Liest den aktuellen Speicherverbrauch des Nutzers (Bytes) aus der View.
    func fetchStorageUsage(userID: UUID, accessToken: String) async throws -> Int {
        let endpoint = try endpoint(path: "rest/v1/storage_usage_per_user", query: [
            URLQueryItem(name: "select", value: "total_bytes"),
            URLQueryItem(name: "user_id", value: "eq.\(userID.uuidString)")
        ])
        let rows: [SupabaseStorageUsageRow] = try await sendRest(endpoint: endpoint, method: "GET", accessToken: accessToken)
        return rows.first?.totalBytes ?? 0
    }

    private func endpoint(path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        var components = URLComponents(url: config.projectURL.appending(path: path), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw SupabaseError.invalidResponse }
        return url
    }

    private func sendAuth<RequestBody: Encodable, ResponseBody: Decodable>(endpoint: URL, body: RequestBody) async throws -> ResponseBody {
        guard let config else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(config.anonKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await decode(request: request)
    }

    private func sendRest<ResponseBody: Decodable>(endpoint: URL, method: String, accessToken: String) async throws -> ResponseBody {
        var request = try restRequest(endpoint: endpoint, method: method, accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await decode(request: request)
    }

    private func sendRest<RequestBody: Encodable, ResponseBody: Decodable>(endpoint: URL, method: String, accessToken: String, body: RequestBody, prefer: String? = nil) async throws -> ResponseBody {
        var request = try restRequest(endpoint: endpoint, method: method, accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        request.httpBody = try JSONEncoder().encode(body)
        return try await decode(request: request)
    }

    private func restRequest(endpoint: URL, method: String, accessToken: String) throws -> URLRequest {
        guard let config else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decode<ResponseBody: Decodable>(request: URLRequest, logLevel: ErrorLogger.Level = .error) async throws -> ResponseBody {
        let context = Self.logContext(for: request)
        let logURL = ErrorLogger.safeURL(request.url)
        let isAuthEndpoint = request.url?.path.hasPrefix("/auth/") == true

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            ErrorLogger.report(error, context: context, level: .warn, url: logURL)
            throw error
        }
        guard let httpResponse = response as? HTTPURLResponse else { throw SupabaseError.invalidResponse }
        guard 200..<300 ~= httpResponse.statusCode else {
            if httpResponse.statusCode == 401 && !isAuthEndpoint { throw SupabaseError.unauthorized }
            let errResponse = try? JSONDecoder().decode(SupabaseErrorResponse.self, from: data)
            // Gratis-Grenze des Servers: kein App-Fehler, sondern ein Premium-Hinweis.
            if let limit = PlanLimit.parse(message: errResponse?.message, hint: errResponse?.hint) {
                Task { @MainActor in PlanLimitPresenter.present(text: limit.text) }
                throw SupabaseError.planLimit(table: limit.table, text: limit.text)
            }
            let message = errResponse?.bestMessage ?? "Supabase-Fehler: HTTP \(httpResponse.statusCode)"
            // Falsche Eingaben bei Login/Registrierung sind keine App-Fehler.
            if !(isAuthEndpoint && [400, 422, 429].contains(httpResponse.statusCode)) {
                ErrorLogger.report(logLevel, context: context, message: "HTTP \(httpResponse.statusCode): \(message)", url: logURL)
            }
            if isAuthEndpoint {
                let friendly = AuthErrorTranslator.message(errorCode: errResponse?.errorCode, message: errResponse?.bestMessage, status: httpResponse.statusCode)
                if friendly == AuthErrorTranslator.emailNotConfirmedText { throw SupabaseError.emailNotConfirmed }
                throw SupabaseError.requestFailed(friendly)
            }
            throw SupabaseError.requestFailed(message)
        }
        // Safe: type equality verified before cast — EmptySupabaseResponse matches caller's ResponseBody
        if ResponseBody.self == EmptySupabaseResponse.self, data.isEmpty {
            guard let typed = EmptySupabaseResponse() as? ResponseBody else { throw SupabaseError.invalidResponse }
            return typed
        }
        do { return try JSONDecoder().decode(ResponseBody.self, from: data) } catch {
            if ResponseBody.self == EmptySupabaseResponse.self {
                guard let typed = EmptySupabaseResponse() as? ResponseBody else { throw SupabaseError.invalidResponse }
                return typed
            }
            // Supabase returns HTTP 200 with a user object (no access_token) when email confirmation is required
            if httpResponse.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["access_token"] == nil {
                // Nutzerobjekt liegt je nach Konfiguration unter "user" oder direkt auf oberster Ebene
                let userObject = (json["user"] as? [String: Any]) ?? (json["id"] != nil ? json : nil)
                if let userObject {
                    // Supabase verschleiert bestehende Konten: Nutzer ohne Identitäten = E-Mail bereits registriert
                    if let identities = userObject["identities"] as? [Any], identities.isEmpty {
                        throw SupabaseError.requestFailed("Diese E-Mail-Adresse ist bereits registriert. Bitte melde dich an.")
                    }
                    throw SupabaseError.emailConfirmationRequired
                }
            }
            ErrorLogger.report(error, context: context + ".decode", level: logLevel, url: logURL)
            throw SupabaseError.invalidResponse
        }
    }

    /// Leitet aus der Anfrage einen sprechenden Log-Kontext ab, z. B. `rest.projects.get` oder `storage.upload.floor-plans`.
    private static func logContext(for request: URLRequest) -> String {
        let parts = request.url?.pathComponents.filter { $0 != "/" } ?? []
        let method = (request.httpMethod ?? "GET").lowercased()
        guard parts.count >= 3 else { return "supabase.\(method)" }
        switch parts[0] {
        case "rest":
            if parts[2] == "rpc", parts.count > 3 { return "rpc.\(parts[3])" }
            return "rest.\(parts[2]).\(method)"
        case "storage":
            let bucketIndex = parts.count > 3 && parts[3] == "sign" ? 4 : 3
            let bucket = parts.count > bucketIndex ? parts[bucketIndex] : "?"
            let operation = method == "post" && bucketIndex == 3 ? "upload" : (method == "delete" ? "delete" : "read")
            return "storage.\(operation).\(bucket)"
        default:
            return "\(parts[0]).\(parts[2])"
        }
    }
}

struct SupabaseProjectMember: Decodable, Sendable {
    let id: UUID
    let projectID: UUID
    let invitedEmail: String
    let role: String
    let status: String
    let invitedBy: UUID?
    let projects: EmbeddedProject?

    struct EmbeddedProject: Decodable, Sendable { let name: String }

    enum CodingKeys: String, CodingKey {
        case id
        case projectID = "project_id"
        case invitedEmail = "invited_email"
        case role, status
        case invitedBy = "invited_by"
        case projects
    }

    var appMember: ProjectMember {
        ProjectMember(
            id: id,
            projectID: projectID,
            invitedEmail: invitedEmail,
            role: MemberRole(rawValue: role) ?? .viewer,
            status: MemberStatus(rawValue: status) ?? .pending,
            invitedBy: invitedBy,
            projectName: projects?.name ?? ""
        )
    }
}

struct NewSupabaseProjectMember: Encodable, Sendable {
    let projectID: UUID
    let invitedEmail: String
    let role: String
    let invitedBy: UUID

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case invitedEmail = "invited_email"
        case role
        case invitedBy = "invited_by"
    }
}

private struct AuthRequest: Encodable { let email: String; let password: String }
private struct SignUpRequest: Encodable { let email: String; let password: String; let data: [String: String] }
private struct EmailRequest: Encodable { let email: String }
private struct RefreshRequest: Encodable {
    let refreshToken: String
    enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }
}
private struct SignedURLRequest: Encodable { let expiresIn: Int }
private struct SignedURLResponse: Decodable { let signedURL: String }

private struct AppleTokenRequest: Encodable {
    let provider = "apple"
    let idToken: String
    let nonce: String

    enum CodingKeys: String, CodingKey {
        case provider
        case idToken = "id_token"
        case nonce
    }
}

struct SupabaseProfileRow: Decodable, Sendable {
    let plan: String?
}

private struct SupabaseErrorResponse: Decodable {
    let message: String?
    let errorDescription: String?   // Auth-Endpunkte nutzen "error_description"
    let error: String?              // Fallback: "error"-Feld
    let msg: String?                // GoTrue (Supabase Auth) liefert Fehler als "msg"
    let errorCode: String?          // z. B. "weak_password", "user_already_exists"
    let hint: String?               // PostgREST: deutscher Text bei `plan_limit:<tabelle>`
    enum CodingKeys: String, CodingKey {
        case message
        case errorDescription = "error_description"
        case error
        case msg
        case errorCode = "error_code"
        case hint
    }
    var bestMessage: String? {
        let text = [errorCode, message, msg, errorDescription, error].compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}
private struct EmptySupabaseResponse: Decodable {}

// MARK: - KI-Plan-Import (Edge Function plan-import, RPC importiere_plan)

/// Fehler des KI-Imports mit deutschem Text. `importLimit` = Gratis-Grenze erreicht (Upgrade-Link anbieten).
struct PlanImportFehler: LocalizedError {
    let text: String
    var importLimit = false
    var errorDescription: String? { text }
}

/// Ergebnis der RPC `import_rueckgaengig`.
struct ImportRueckgaengigErgebnis: Equatable {
    var projektID: String
    var entfernt = 0
    var behalten = 0
    var wiederhergestellt = 0
    var zurueckgesetzt = 0

    /// Meldung nach erfolgreichem Zurücknehmen.
    var meldung: String {
        var text = "✅ Import rückgängig gemacht: \(entfernt) entfernt, \(zurueckgesetzt + wiederhergestellt) zurückgeholt"
        if behalten > 0 { text += " · \(behalten) behalten (inzwischen erledigt oder geändert)" }
        return text
    }
}

struct PlanImportErgebnis: Equatable {
    var projektID: String
    var modus: String
    var termine = 0
    var kosten = 0
    var material = 0
    var aufgaben = 0
    var geaendert = 0
    var entfernt = 0
    var uebersprungen = 0

    var aktualisiert: Bool { modus == "aktualisieren" }
}

extension SupabaseService {
    /// Edge Function `link-preview`: liest Name, Preis, Artikelnummer, Lieferant und Bild einer Produktseite.
    /// Schreibt nichts in die Datenbank. Antwortzeit bis ca. 20 s.
    func linkVorschau(url: String, accessToken: String) async throws -> LinkVorschau {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: try endpoint(path: "functions/v1/link-preview"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["url": url])

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw SupabaseError.unauthorized }
        guard status == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SupabaseError.requestFailed("Produktdaten konnten nicht gelesen werden.")
        }
        func text(_ key: String) -> String? {
            let t = (json[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty ?? true) ? nil : t
        }
        return LinkVorschau(
            bildURL: text("bild_url"),
            name: text("name"),
            preis: (json["preis"] as? NSNumber)?.doubleValue,
            artikelnummer: text("artikelnummer"),
            lieferant: text("lieferant"),
            link: text("link") ?? url
        )
    }

    /// Edge Function `plan-import` (KI wertet den Text aus). Schreibt nichts in die Datenbank.
    /// Der Plantext wird weder geloggt noch gespeichert.
    func planAuswerten(text: String, bestehendeGewerke: [String], bestand: PlanBestand, accessToken: String) async throws -> ImportPlan {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        var body: [String: Any] = [
            "text": text.trimmingCharacters(in: .whitespacesAndNewlines),
            "bestehende_gewerke": bestehendeGewerke,
        ]
        // Damit die KI bei einem überarbeiteten Plan die bisherigen Bezeichnungen beibehält.
        if bestand.vorhanden {
            body["bestehende_eintraege"] = [
                "termine": Array(bestand.termine.map(\.titel).prefix(150)),
                "kosten": Array(bestand.kosten.map(\.beschreibung).prefix(200)),
                "material": Array(bestand.material.map(\.name).prefix(300)),
                "aufgaben": Array(bestand.aufgaben.map(\.titel).prefix(100)),
            ]
        }
        var request = URLRequest(url: try endpoint(path: "functions/v1/plan-import"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw PlanImportFehler(text: "Die Auswertung hat zu lange gedauert. Bitte versuche es mit einem kürzeren Text erneut.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        guard status == 200 else {
            if status == 401 { throw SupabaseError.unauthorized }
            let code = json?["error"] as? String
            let serverText = (json?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let text: String
            switch code {
            case "text_zu_kurz": text = serverText ?? "Der eingefügte Text ist zu kurz für einen Plan."
            case "text_zu_lang": text = serverText ?? "Der Text ist zu lang (max. 60.000 Zeichen)."
            case "import_limit", "ai_limit": text = serverText ?? "Du hast das Limit für KI-Importe erreicht. Bitte versuche es später wieder."
            case "kein_projektplan": text = serverText ?? "In diesem Text habe ich keinen Bauplan gefunden."
            default: text = serverText ?? "Der Plan konnte nicht ausgewertet werden. Bitte versuche es erneut."
            }
            throw PlanImportFehler(text: text, importLimit: code == "import_limit" || (status == 429 && code != "ai_limit"))
        }
        guard let plan = json?["plan"] else {
            throw PlanImportFehler(text: "Der Plan konnte nicht ausgewertet werden. Bitte versuche es erneut.")
        }
        return normalisierePlan(plan)
    }

    /// RPC `importiere_plan` – atomar, RLS und Gratis-Grenzen greifen serverseitig.
    func importierePlan(daten: [String: Any], accessToken: String) async throws -> PlanImportErgebnis {
        let fehlgeschlagen = "Der Import ist fehlgeschlagen. Es wurde nichts gespeichert – bitte versuche es erneut."
        var request = try restRequest(endpoint: try endpoint(path: "rest/v1/rpc/importiere_plan"), method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_daten": daten])

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        guard 200..<300 ~= status else {
            if status == 401 { throw SupabaseError.unauthorized }
            let message = json?["message"] as? String
            let hint = (json?["hint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            // Gratis-Grenze des Servers: Premium-Hinweis wie überall in der App.
            if let limit = PlanLimit.parse(message: message, hint: hint) {
                Task { @MainActor in PlanLimitPresenter.present(text: limit.text) }
                throw SupabaseError.planLimit(table: limit.table, text: limit.text)
            }
            throw PlanImportFehler(text: (hint?.isEmpty == false ? hint : nil) ?? fehlgeschlagen)
        }
        guard let obj = json, let projektID = obj["projekt_id"] as? String else {
            throw PlanImportFehler(text: fehlgeschlagen)
        }
        func zahl(_ k: String) -> Int { (obj[k] as? NSNumber)?.intValue ?? 0 }
        return PlanImportErgebnis(
            projektID: projektID, modus: obj["modus"] as? String ?? "neu",
            termine: zahl("termine"), kosten: zahl("kosten"), material: zahl("material"), aufgaben: zahl("aufgaben"),
            geaendert: zahl("geaendert"), entfernt: zahl("entfernt"), uebersprungen: zahl("uebersprungen")
        )
    }

    /// RPC `import_rueckgaengig` – nimmt den letzten Import eines Projekts zurück.
    /// Fehler des Servers liefern einen deutschen `hint`, der direkt angezeigt wird.
    func importRueckgaengig(importID: String, accessToken: String) async throws -> ImportRueckgaengigErgebnis {
        let fehlgeschlagen = "Rückgängig machen hat nicht geklappt. Bitte versuche es erneut."
        var request = try restRequest(endpoint: try endpoint(path: "rest/v1/rpc/import_rueckgaengig"), method: "POST", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        request.httpBody = try JSONSerialization.data(withJSONObject: ["p_import": importID])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost].contains(error.code) {
            throw PlanImportFehler(text: "Keine Verbindung. Bitte versuche es erneut.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        guard 200..<300 ~= status else {
            if status == 401 { throw SupabaseError.unauthorized }
            let hint = (json?["hint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlanImportFehler(text: (hint?.isEmpty == false ? hint : nil) ?? fehlgeschlagen)
        }
        guard let obj = json, let projektID = obj["projekt_id"] as? String else {
            throw PlanImportFehler(text: fehlgeschlagen)
        }
        func zahl(_ k: String) -> Int { (obj[k] as? NSNumber)?.intValue ?? 0 }
        return ImportRueckgaengigErgebnis(
            projektID: projektID, entfernt: zahl("entfernt"), behalten: zahl("behalten"),
            wiederhergestellt: zahl("wiederhergestellt"), zurueckgesetzt: zahl("zurueckgesetzt")
        )
    }

    /// Liest Zeilen als lose JSON-Objekte (für den Import-Bestand).
    private func planZeilen(_ table: String, select: String, filter: [URLQueryItem], accessToken: String) async throws -> [[String: Any]] {
        let url = try endpoint(path: "rest/v1/\(table)", query: [URLQueryItem(name: "select", value: select)] + filter)
        var request = try restRequest(endpoint: url, method: "GET", accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            if (response as? HTTPURLResponse)?.statusCode == 401 { throw SupabaseError.unauthorized }
            throw SupabaseError.invalidResponse
        }
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }

    /// Einträge früherer KI-Importe im Projekt (import_id gesetzt) – Grundlage für „Plan aktualisieren“.
    /// Fehler (z. B. Server noch ohne Import-Kennung) → leerer Bestand, dann wird wie bisher nur ergänzt.
    func ladePlanBestand(projectID: UUID, accessToken: String) async throws -> PlanBestand {
        let filter = [
            URLQueryItem(name: "project_id", value: "eq.\(projectID.uuidString)"),
            URLQueryItem(name: "import_id", value: "not.is.null"),
        ]
        func txt(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
        func num(_ o: [String: Any], _ k: String) -> Double? {
            if let n = o[k] as? NSNumber { return n.doubleValue }
            return (o[k] as? String).flatMap(Double.init)
        }
        func stand(_ o: [String: Any]) -> ImportStand? { o["import_stand"] as? [String: Any] }

        do {
            let termine = try await planZeilen("appointments", select: "id,title,date,duration_days,status,import_stand", filter: filter, accessToken: accessToken)
            let kosten = try await planZeilen("costs", select: "id,description,amount,status,import_stand", filter: filter, accessToken: accessToken)
            let material = try await planZeilen("materials", select: "id,name,quantity,unit,price_estimated,status,import_stand", filter: filter, accessToken: accessToken)
            let aufgaben = try await planZeilen("project_todos", select: "id,title,done,import_stand", filter: filter, accessToken: accessToken)

            let letzter = try? await planZeilen(
                "plan_importe", select: "id,created_at",
                filter: [
                    URLQueryItem(name: "project_id", value: "eq.\(projectID.uuidString)"),
                    URLQueryItem(name: "rueckgaengig_am", value: "is.null"),
                    URLQueryItem(name: "order", value: "created_at.desc"),
                    URLQueryItem(name: "limit", value: "1"),
                ],
                accessToken: accessToken
            )

            return PlanBestand(
                letzterImport: letzter?.first.flatMap { txt($0, "created_at") },
                letzterImportID: letzter?.first.flatMap { txt($0, "id") },
                termine: termine.compactMap { o in
                    guard let id = txt(o, "id") else { return nil }
                    return AltTermin(id: id, titel: txt(o, "title") ?? "", datum: txt(o, "date") ?? "",
                                     dauerTage: Int(num(o, "duration_days") ?? 1), status: txt(o, "status"), importStand: stand(o))
                },
                kosten: kosten.compactMap { o in
                    guard let id = txt(o, "id") else { return nil }
                    return AltKosten(id: id, beschreibung: txt(o, "description") ?? "", betrag: num(o, "amount") ?? 0,
                                     status: txt(o, "status"), importStand: stand(o))
                },
                material: material.compactMap { o in
                    guard let id = txt(o, "id") else { return nil }
                    return AltMaterial(id: id, name: txt(o, "name") ?? "", menge: num(o, "quantity") ?? 0, einheit: txt(o, "unit"),
                                       preis: num(o, "price_estimated"), status: txt(o, "status"), importStand: stand(o))
                },
                aufgaben: aufgaben.compactMap { o in
                    guard let id = txt(o, "id") else { return nil }
                    return AltAufgabe(id: id, titel: txt(o, "title") ?? "", done: (o["done"] as? NSNumber)?.boolValue ?? false, importStand: stand(o))
                }
            )
        } catch SupabaseError.unauthorized {
            throw SupabaseError.unauthorized
        } catch {
            return PlanBestand()
        }
    }

    /// Gewerknamen eines Projekts wie im Web: trade_type, sonst name.
    func ladeGewerkNamen(projectID: UUID, accessToken: String) async -> [String] {
        let rows = (try? await planZeilen(
            "trades", select: "name,trade_type",
            filter: [URLQueryItem(name: "project_id", value: "eq.\(projectID.uuidString)"), URLQueryItem(name: "order", value: "name")],
            accessToken: accessToken
        )) ?? []
        return rows.compactMap { o in
            let type = (o["trade_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = (o["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let wert = type.isEmpty ? name : type
            return wert.isEmpty ? nil : wert
        }
    }
}

// MARK: - KI-Prüfungen (Edge Function `ki-pruefung`)

extension SupabaseService {
    /// Antwort der Funktion für `aufgabe`; wirft bei HTTP-Fehlern die Servermeldung (`message`).
    /// 403 = Pro nötig, 422 = Positionen fehlen oder falsches Dokument, 429 = Tageslimit.
    func kiPruefung<Result: Decodable & Sendable>(_ body: [String: Any], as type: Result.Type, accessToken: String) async throws -> Result {
        guard let config, config.isConfigured else { throw SupabaseError.notConfigured }
        let endpoint = try endpoint(path: "functions/v1/ki-pruefung")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw KIPruefungError.message("Die KI hat zu lange gebraucht. Bitte erneut versuchen.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]

        guard status == 200 else {
            let serverText = (json?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let serverText, !serverText.isEmpty { throw KIPruefungError.message(serverText) }
            switch status {
            case 401: throw SupabaseError.unauthorized
            case 403: throw KIPruefungError.proRequired
            case 422: throw KIPruefungError.message("Für diese Prüfung fehlen Positionen, oder das Dokument passt nicht.")
            case 429: throw KIPruefungError.message("Tageslimit erreicht, morgen geht es weiter.")
            default:  throw KIPruefungError.message("Verbindungsfehler (HTTP \(status)). Bitte erneut versuchen.")
            }
        }
        guard let result = json?["result"], JSONSerialization.isValidJSONObject(result),
              let resultData = try? JSONSerialization.data(withJSONObject: result) else {
            throw KIPruefungError.invalidResponse
        }
        do { return try JSONDecoder().decode(Result.self, from: resultData) } catch { throw KIPruefungError.invalidResponse }
    }
}

enum BaumioDateFormatter {
    static let shared: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func string(from date: Date) -> String { shared.string(from: date) }
}

extension ProjectStatus {
    init(supabaseValue: String) {
        switch supabaseValue {
        case "aktiv": self = .active
        case "abgeschlossen": self = .completed
        case "pausiert": self = .paused
        default: self = .planned
        }
    }

    var supabaseValue: String {
        switch self {
        case .planned: "planung"
        case .active: "aktiv"
        case .completed: "abgeschlossen"
        case .paused: "pausiert"
        }
    }
}

/// Typsichere Konstanten für Kostenpositions-Status (Supabase-Rohwerte).
enum CostStatusValue {
    static let open         = "offen"
    static let commissioned = "beauftragt"
    static let paid         = "bezahlt"
    static let rejected     = "abgelehnt"

    /// true wenn Betrag als beauftragt gilt (beauftragt oder bezahlt)
    static func isOrdered(_ raw: String) -> Bool { raw == commissioned || raw == paid }
    static func isPaid(_ raw: String) -> Bool    { raw == paid }
}

extension WorkStatus {
    init(tradeValue: String?) {
        switch tradeValue {
        case "beauftragt": self = .active
        case "abgeschlossen": self = .done
        case "angefragt": self = .planned
        default: self = .planned
        }
    }

    init(appointmentValue: String?) {
        switch appointmentValue {
        case "bestaetigt": self = .active
        case "abgeschlossen": self = .done
        case "abgesagt": self = .blocked
        default: self = .planned
        }
    }

    var appointmentStatusValue: String {
        switch self {
        case .planned: "geplant"
        case .active: "bestaetigt"
        case .done: "abgeschlossen"
        case .blocked: "abgesagt"
        }
    }
}

extension Priority {
    init(todoValue: String?) {
        switch todoValue {
        case "high": self = .high
        case "low": self = .low
        default: self = .medium
        }
    }

    init(defectSeverity: String?) {
        switch defectSeverity {
        case "sehr stark", "deutlich": self = .high
        case "geringfügig": self = .low
        default: self = .medium
        }
    }
}

extension DocumentCategory {
    init(supabaseValue: String?) {
        switch supabaseValue {
        case "angebot": self = .offers
        case "rechnung": self = .invoices
        case "plan": self = .plans
        case "vertrag": self = .contracts
        case "genehmigung", "protokoll": self = .proofs
        default: self = .proofs
        }
    }
}

extension String {
    var displayStatus: String {
        switch self {
        case "in_bearbeitung": "In Bearbeitung"
        case "offen": "Offen"
        case "gemeldet": "Gemeldet"
        case "behoben": "Behoben"
        case "geplant": "Geplant"
        case "bestellt": "Bestellt"
        case "geliefert": "Geliefert"
        case "verbaut": "Verbaut"
        case "retour": "Retour"
        case "lohn": "Lohn"
        case "material": "Material"
        case "nebenkosten": "Nebenkosten"
        case "planung": "Planung"
        case "foerderung": "Förderung"
        case "sonstiges": "Sonstiges"
        case "bewölkt": "Bewölkt"
        case "sonnig": "Sonnig"
        case "regnerisch": "Regnerisch"
        case "schnee": "Schnee"
        case "sturm": "Sturm"
        case "beantragt": "Beantragt"
        case "bewilligt": "Bewilligt"
        case "ausgezahlt": "Ausgezahlt"
        case "abgelehnt": "Abgelehnt"
        case "beauftragt": "Beauftragt"
        case "bezahlt": "Bezahlt"
        case "storniert": "Storniert"
        case "angefragt": "Angefragt"
        case "leicht bewölkt": "Leicht bewölkt"
        case "nebelig": "Nebelig"
        default: self
        }
    }
}
