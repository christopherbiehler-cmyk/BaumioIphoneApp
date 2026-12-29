import Foundation

// Material ↔ Bauzeitplan: Wann muss was da sein, wann spätestens bestellen?
// Alle Daten werden berechnet (nie gespeichert), damit sie bei Terminverschiebungen mitwandern.
// Gleiche Regeln wie Web (lib/material-termin.ts) und Android (domain/calc/MaterialTermin.kt).
// Arbeitstage = Mo–Fr, Feiertage werden nicht berücksichtigt. Daten sind „yyyy-MM-dd“-Texte und werden
// in UTC gerechnet, damit keine Zeitzone ein Datum verschiebt.

/// Arbeitsschritt (Termin im Bauzeitplan) in der Form, die die Berechnung braucht.
nonisolated struct TerminSchritt: Equatable, Sendable {
    var id: UUID
    var title: String
    /// Startdatum „yyyy-MM-dd“; nil = kein Datum.
    var date: String?
    var abgesagt: Bool = false
    var abgeschlossen: Bool = false
    /// Dauer in Arbeitstagen wie im Bauzeitplan (mindestens 1).
    var dauerTage: Int = 1
    var tradeID: UUID? = nil
    var phaseID: UUID? = nil
}

/// Materialposten in der Form, die die Berechnung braucht.
nonisolated struct TerminMaterial: Equatable, Sendable {
    var id: UUID
    var name: String
    /// Server-Wert: geplant, bestellt, geliefert, verbaut, retour.
    var status: String
    var appointmentID: UUID? = nil
    var phaseID: UUID? = nil
    var tradeID: UUID? = nil
    var deliveryDate: String? = nil
    var leadTimeDays: Int? = nil
    var neededDate: String? = nil
    var bufferDays: Int? = nil
    var orderer: String? = nil
    var orderAfterAppointmentID: UUID? = nil
}

nonisolated enum MaterialLage: String, Sendable {
    case da, ohneTermin, konflikt, bestellenUeberfaellig, bald, spaeter
    case bestellt, lieferungSpaet, lieferungUeberfaellig
}

nonisolated enum MaterialBedarfQuelle: String, Sendable {
    case fest, schritt, phase
}

nonisolated enum AmpelFarbe: Sendable {
    case rot, gelb, gruen, grau
}

nonisolated struct MaterialTermin: Equatable, Sendable {
    var lage: MaterialLage
    /// Datum, an dem das Material da sein muss.
    var bedarf: String?
    var quelle: MaterialBedarfQuelle?
    /// Schritt, für den das Material gebraucht wird (zugeordnet oder frühester der Bauphase).
    var schritt: TerminSchritt?
    var lieferzeit: Int
    var lieferzeitIstRichtwert: Bool
    var bestellenBis: String?
    var bestellbarAb: String?

    var istDringend: Bool { MaterialTerminRechner.dringend.contains(lage) }
}

nonisolated struct MaterialVorschlag: Equatable, Sendable {
    var materialID: UUID
    var schrittID: UUID
}

/// Eine geplante Erinnerung (ohne Uhrzeit): `tag` ist das Auslösedatum „yyyy-MM-dd“.
nonisolated struct MaterialErinnerung: Equatable, Sendable {
    var id: String
    var titel: String
    var text: String
    var tag: String
}

nonisolated enum MaterialTerminRechner {
    static let pufferStandard = 2
    static let vorschauTage = 14
    static let lieferzeitSonst = 5

    static let dringend: Set<MaterialLage> = [.konflikt, .bestellenUeberfaellig, .lieferungUeberfaellig, .lieferungSpaet]

    // MARK: Richtwerte

    /// Richtwerte in Arbeitstagen; die erste passende Zeile gewinnt.
    private static let lieferzeiten: [(NSRegularExpression, Int)] = [
        (regex("dusch(abtrennung|wand|kabine)|glaswand"), 20),
        (regex("fenster(?!bank)|haust(ü|ue)r|au(ß|ss)ent(ü|ue)r"), 40),
        (regex("k(ü|ue)che"), 40),
        (regex("treppe"), 30),
        (regex("w(ä|ae)rmepumpe"), 30),
        (regex("t(ü|ue)r|zarge"), 25),
        (regex("heizk(ö|oe)rper|speicher|kessel"), 10),
        (regex("vorwand|sp(ü|ue)lkasten|installationselement"), 5),
        (regex("\\bwc\\b|waschtisch|waschbecken|wanne|duschtasse|armatur|mischer"), 10),
        (regex("fliese|naturstein|parkett|laminat|vinyl|bodenbelag"), 10)
    ]

    /// Zuordnungsvorschläge: Material-Stichwort → passender Arbeitsschritt.
    private static let paare: [(NSRegularExpression, NSRegularExpression)] = [
        (regex("vorwand|sp(ü|ue)lkasten|installationselement|rohr|leitung|fitting"), regex("rohinstallation|rohbau.*(sanit|heiz)|verrohr")),
        (regex("abdicht|dichtband|manschette"), regex("abdicht")),
        (regex("estrich"), regex("estrich")),
        (regex("fliese|fliesenkleber|fugenm"), regex("fliesen (legen|verlegen)|fliesenarbeit|verlegen")),
        (regex("farbe|tapete|grundierung|spachtel"), regex("maler|streichen")),
        (regex("\\bwc\\b|waschtisch|waschbecken|armatur|mischer|brause"), regex("fertigmontage|endmontage|montage.*(objekt|armatur)")),
        (regex("dusch(abtrennung|wand|kabine)"), regex("duschabtrennung|silikon|endmontage")),
        (regex("kabel|dose|schalter|sicherung"), regex("elektro")),
        (regex("w(ä|ae)rmepumpe|au(ß|ss)eneinheit|speicher"), regex("montage.*(au(ß|ss)eneinheit|speicher|w(ä|ae)rmepumpe)")),
        (regex("gipskarton|rigips|st(ä|ae)nderwerk"), regex("trockenbau|vorwand"))
    ]

    private static func regex(_ muster: String) -> NSRegularExpression {
        // Die Muster sind fest im Code; ein Fehler wäre ein Programmierfehler.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: muster, options: [.caseInsensitive])
    }

    private static func passt(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func lieferzeitRichtwert(_ name: String) -> Int {
        lieferzeiten.first { passt($0.0, name) }?.1 ?? lieferzeitSonst
    }

    // MARK: Datumsrechnung (UTC, ohne Zeitzonen-Verschiebung)

    private static let kalender: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return c
    }()

    private static func zuDatum(_ iso: String) -> Date? {
        let teile = iso.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard teile.count == 3 else { return nil }
        return kalender.date(from: DateComponents(year: teile[0], month: teile[1], day: teile[2], hour: 12))
    }

    private static func zuIso(_ d: Date) -> String {
        let c = kalender.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// n Arbeitstage verschieben (negativ = zurück). n = 0 lässt das Datum unverändert.
    static func werktageVerschieben(_ iso: String, _ n: Int) -> String {
        guard var d = zuDatum(iso) else { return iso }
        let richtung = n < 0 ? -1 : 1
        var rest = abs(n)
        while rest > 0 {
            d = kalender.date(byAdding: .day, value: richtung, to: d) ?? d
            if !kalender.isDateInWeekend(d) { rest -= 1 }
        }
        return zuIso(d)
    }

    /// n Kalendertage verschieben.
    static func plusTage(_ iso: String, _ n: Int) -> String {
        guard let d = zuDatum(iso) else { return iso }
        return zuIso(kalender.date(byAdding: .day, value: n, to: d) ?? d)
    }

    /// „2027-02-11“ → „11.02.“
    static func kurzDatum(_ iso: String) -> String {
        let t = iso.prefix(10).split(separator: "-")
        guard t.count == 3 else { return iso }
        return "\(t[2]).\(t[1])."
    }

    // MARK: Schritte

    /// Nutzbar: hat ein Datum und ist nicht abgesagt.
    private static func nutzbar(_ s: TerminSchritt?) -> TerminSchritt? {
        guard let s, let d = s.date, !d.isEmpty, !s.abgesagt else { return nil }
        return s
    }

    /// Letzter Arbeitstag des Schritts: Start + (Dauer − 1) Arbeitstage.
    static func schrittEnde(_ s: TerminSchritt) -> String {
        werktageVerschieben(String((s.date ?? "").prefix(10)), max(1, s.dauerTage) - 1)
    }

    // MARK: Termin eines Materials

    static func termin(_ m: TerminMaterial, schritte: [TerminSchritt], heute: String) -> MaterialTermin {
        let eigener = schritte.first { $0.id == m.appointmentID }
        var schritt = nutzbar(eigener)
        var bedarf: String?
        var quelle: MaterialBedarfQuelle?
        let puffer = m.bufferDays ?? pufferStandard

        if let fest = m.neededDate, !fest.isEmpty {
            bedarf = String(fest.prefix(10))
            quelle = .fest
        } else if let s = schritt, let d = s.date {
            bedarf = werktageVerschieben(String(d.prefix(10)), -puffer)
            quelle = .schritt
        } else if let phase = m.phaseID {
            let erster = schritte
                .filter { $0.phaseID == phase && nutzbar($0) != nil }
                .sorted { ($0.date ?? "") < ($1.date ?? "") }
                .first
            if let erster, let d = erster.date {
                schritt = erster
                bedarf = werktageVerschieben(String(d.prefix(10)), -puffer)
                quelle = .phase
            }
        }

        let lieferzeit = m.leadTimeDays ?? lieferzeitRichtwert(m.name)
        let bestellenBis = bedarf.map { werktageVerschieben($0, -lieferzeit) }
        let vorher = nutzbar(schritte.first { $0.id == m.orderAfterAppointmentID })
        let bestellbarAb = vorher.map { werktageVerschieben(schrittEnde($0), 1) }

        let lage: MaterialLage
        if m.status == "geliefert" || m.status == "verbaut" {
            lage = .da
        } else if m.status == "bestellt" {
            let liefer = m.deliveryDate.flatMap { $0.isEmpty ? nil : String($0.prefix(10)) }
            if let liefer, liefer < heute {
                lage = .lieferungUeberfaellig
            } else if let liefer, let bedarf, liefer > bedarf {
                lage = .lieferungSpaet
            } else if liefer == nil, let bedarf, bedarf < heute {
                lage = .lieferungUeberfaellig
            } else {
                lage = .bestellt
            }
        } else if let bis = bestellenBis {
            if let ab = bestellbarAb, ab > bis {
                lage = .konflikt
            } else if bis < heute {
                lage = .bestellenUeberfaellig
            } else if bis <= plusTage(heute, vorschauTage) {
                lage = .bald
            } else {
                lage = .spaeter
            }
        } else {
            lage = .ohneTermin
        }

        return MaterialTermin(lage: lage, bedarf: bedarf, quelle: quelle, schritt: schritt, lieferzeit: lieferzeit,
                              lieferzeitIstRichtwert: m.leadTimeDays == nil, bestellenBis: bestellenBis, bestellbarAb: bestellbarAb)
    }

    // MARK: Texte

    private static func tun(_ orderer: String?) -> String {
        orderer == "handwerker" ? "Beim Handwerker nachfragen" : "Bestellen"
    }

    /// Genauer Text und Farbe der Ampel (Pro).
    static func ampel(_ t: MaterialTermin, orderer: String?) -> (text: String, farbe: AmpelFarbe) {
        let tun = tun(orderer)
        switch t.lage {
        case .da: return ("Material da", .gruen)
        case .ohneTermin: return ("Ohne Termin", .grau)
        case .konflikt: return ("Lieferzeit passt nicht zum Einbau", .rot)
        case .bestellenUeberfaellig: return ("\(tun): überfällig seit \(kurzDatum(t.bestellenBis ?? ""))", .rot)
        case .bald: return ("\(tun) bis \(kurzDatum(t.bestellenBis ?? ""))", .gelb)
        case .spaeter: return ("Gebraucht am \(kurzDatum(t.bedarf ?? ""))", .grau)
        case .bestellt: return (t.bedarf.map { "Bestellt · gebraucht am \(kurzDatum($0))" } ?? "Bestellt", .gruen)
        case .lieferungSpaet: return ("Kommt zu spät · gebraucht am \(kurzDatum(t.bedarf ?? ""))", .rot)
        case .lieferungUeberfaellig: return ("Lieferung überfällig", .rot)
        }
    }

    /// Grobe Ampel ohne Daten (kostenlos).
    static func grobeAmpel(_ t: MaterialTermin) -> (text: String, farbe: AmpelFarbe) {
        switch t.lage {
        case .da: return ("Material da", .gruen)
        case .ohneTermin: return ("Ohne Termin", .grau)
        case .konflikt, .bestellenUeberfaellig, .lieferungSpaet, .lieferungUeberfaellig: return ("Termin kritisch", .rot)
        case .bald: return ("Bald fällig", .gelb)
        case .bestellt, .spaeter: return ("Im Plan", .gruen)
        }
    }

    // MARK: Vorschläge

    /// Schlägt für Material ohne Zuordnung einen Arbeitsschritt vor. Der Nutzer bestätigt immer selbst.
    static func vorschlaege(_ materialien: [TerminMaterial], schritte: [TerminSchritt]) -> [MaterialVorschlag] {
        let offen = schritte
            .filter { nutzbar($0) != nil && !$0.abgeschlossen }
            .sorted { ($0.date ?? "") < ($1.date ?? "") }
        var ergebnis: [MaterialVorschlag] = []
        for m in materialien {
            if m.appointmentID != nil || !(m.neededDate ?? "").isEmpty || m.status == "verbaut" || m.status == "geliefert" { continue }
            var beste: (id: UUID, punkte: Int)?
            for s in offen {
                let stichwort = paare.contains { passt($0.0, m.name) && passt($0.1, s.title) }
                let gewerk = m.tradeID != nil && s.tradeID == m.tradeID
                let einziger = gewerk && offen.filter { $0.tradeID == m.tradeID }.count == 1
                let phase = m.phaseID != nil && s.phaseID == m.phaseID
                let punkte = (stichwort ? 3 : 0) + (gewerk ? 2 : 0) + (einziger ? 1 : 0) + (phase ? 1 : 0)
                // Bei Gleichstand gewinnt der frühere Schritt (Liste ist nach Datum sortiert).
                if punkte >= 3, beste == nil || punkte > beste!.punkte { beste = (s.id, punkte) }
            }
            if let beste { ergebnis.append(MaterialVorschlag(materialID: m.id, schrittID: beste.id)) }
        }
        return ergebnis
    }

    // MARK: Erinnerungen

    /// Erinnerungen für geplantes Material: am Vortag und am Tag des Bestelltermins.
    static func erinnerungen(_ m: TerminMaterial, termin t: MaterialTermin) -> [MaterialErinnerung] {
        guard m.status == "geplant", let bis = t.bestellenBis, let bedarf = t.bedarf else { return [] }
        let tun = tun(m.orderer)
        let text = "\(m.name) – gebraucht am \(kurzDatum(bedarf))"
        return [
            MaterialErinnerung(id: "material-\(m.id)-vortag", titel: "Morgen: \(tun)", text: text, tag: plusTage(bis, -1)),
            MaterialErinnerung(id: "material-\(m.id)-tag", titel: "Heute: \(tun)", text: text, tag: bis)
        ]
    }
}

// MARK: - Anbindung an die App-Modelle

/// Angaben zur Terminplanung eines Materials, wie sie im Bearbeiten-Formular erfasst werden.
nonisolated struct MaterialTerminAngaben: Equatable, Sendable {
    var leadTimeDays: Int? = nil
    var neededDate: String? = nil
    var bufferDays: Int? = nil
    var orderer: String? = nil
    var orderAfterAppointmentID: UUID? = nil
    var deliveryDate: String? = nil

    /// Wertebereiche der Spalten: Lieferzeit 0…365, Puffer 0…60.
    var begrenzt: MaterialTerminAngaben {
        var k = self
        k.leadTimeDays = leadTimeDays.map { min(max($0, 0), 365) }
        k.bufferDays = bufferDays.map { min(max($0, 0), 60) }
        if let o = orderer, o != "selbst", o != "handwerker" { k.orderer = nil }
        return k
    }
}

extension MaterialItem {
    /// Server-Wert des Status („Bestellt“ → „bestellt“).
    var statusWert: String { deliveryStatus.lowercased() }

    var terminMaterial: TerminMaterial {
        TerminMaterial(id: id, name: name, status: statusWert, appointmentID: appointmentID, phaseID: phaseID, tradeID: tradeID,
                       deliveryDate: deliveryDate, leadTimeDays: leadTimeDays, neededDate: neededDate, bufferDays: bufferDays,
                       orderer: orderer, orderAfterAppointmentID: orderAfterAppointmentID)
    }
}

extension ScheduleItem {
    var terminSchritt: TerminSchritt {
        TerminSchritt(id: id, title: title, date: BaumioDateFormatter.string(from: date), abgesagt: status == .blocked,
                      abgeschlossen: status == .done, dauerTage: max(1, durationDays), tradeID: tradeID, phaseID: phaseID)
    }
}

/// Alle Termine eines Projekts auf einmal berechnet – für Materialliste, Bauzeitplan und Erinnerungen.
struct MaterialPlan {
    let heute: String
    let schritte: [TerminSchritt]
    let materialien: [MaterialItem]
    private let termine: [UUID: MaterialTermin]

    init(materialien: [MaterialItem], schedule: [ScheduleItem], heute: Date = Date()) {
        let tag = BaumioDateFormatter.string(from: heute)
        let schritte = schedule.map(\.terminSchritt)
        self.heute = tag
        self.schritte = schritte
        self.materialien = materialien
        var t: [UUID: MaterialTermin] = [:]
        for m in materialien { t[m.id] = MaterialTerminRechner.termin(m.terminMaterial, schritte: schritte, heute: tag) }
        termine = t
    }

    func termin(_ m: MaterialItem) -> MaterialTermin? { termine[m.id] }

    /// „Jetzt bestellen“: Lage bald oder dringend (ohne Retour), nach Bestelltermin sortiert.
    var jetztBestellen: [(material: MaterialItem, termin: MaterialTermin)] {
        materialien.compactMap { m -> (MaterialItem, MaterialTermin)? in
            guard m.statusWert == "geplant", let t = termine[m.id], t.lage == .bald || t.istDringend else { return nil }
            return (m, t)
        }
        .sorted { ($0.1.bestellenBis ?? "9999") < ($1.1.bestellenBis ?? "9999") }
        .map { (material: $0.0, termin: $0.1) }
    }

    /// Dringendes Material je Arbeitsschritt (für die Warnung am Gantt-Balken).
    func dringendeMaterialien(fuer schrittID: UUID) -> [MaterialItem] {
        materialien.filter { m in
            guard let t = termine[m.id], t.istDringend, t.schritt?.id == schrittID else { return false }
            return true
        }
    }

    /// „x von y Material da“ für einen Termin; nil, wenn dem Termin kein Material zugeordnet ist.
    func materialDa(fuer schrittID: UUID) -> (da: Int, gesamt: Int)? {
        let zugeordnet = materialien.filter { $0.appointmentID == schrittID }
        guard !zugeordnet.isEmpty else { return nil }
        return (zugeordnet.filter { termine[$0.id]?.lage == .da }.count, zugeordnet.count)
    }

    var vorschlaege: [MaterialVorschlag] {
        MaterialTerminRechner.vorschlaege(materialien.map(\.terminMaterial), schritte: schritte)
    }

    /// Erinnerungen für geplantes Material (Vortag und Tag des Bestelltermins).
    var erinnerungen: [MaterialErinnerung] {
        materialien.flatMap { m -> [MaterialErinnerung] in
            guard let t = termine[m.id] else { return [] }
            return MaterialTerminRechner.erinnerungen(m.terminMaterial, termin: t)
        }
    }
}
