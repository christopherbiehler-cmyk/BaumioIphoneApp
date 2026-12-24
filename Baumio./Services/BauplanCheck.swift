import Foundation

// ============================================================
// BAUMIO – Bauplan-Check (Port von lib/bauplan-check.ts)
// ============================================================
// Prüft einen Bauzeitplan gegen die Richtwert-Tabelle bau_richtwerte:
//   wartezeit   – Trocknungs-/Standzeiten zwischen zwei Schritten
//   reihenfolge – fachliche Reihenfolge
//   fehlt       – vergessene Pflichtschritte (CM-Messung, Druckprobe …)
//   leistung    – Dauer plausibel? (Pro)
//   kosten      – Lohnkosten plausibel? (Pro)
// Reine Logik ohne UI/Netzwerk → testbar und identisch zum Web.
// ============================================================

struct Richtwert: Identifiable, Equatable, Decodable {
    let id: String
    let art: String
    let titel: String
    let vor: [String]
    let nach: [String]
    let fehlt: [String]
    let ausschluss: [String]
    let mengeAus: [String]
    let wertMin: Double?
    let wertMax: Double?
    let einheit: String?
    let eigenleistungFaktor: Double
    let schwere: String
    let hinweis: String?
    let vorschlag: String?
    let quelle: String?
    let geprueft: Bool
    let aktiv: Bool

    enum CodingKeys: String, CodingKey {
        case id, art, titel, vor, nach, fehlt, ausschluss, einheit, schwere, hinweis, vorschlag, quelle, geprueft, aktiv
        case mengeAus = "menge_aus"
        case wertMin = "wert_min"
        case wertMax = "wert_max"
        case eigenleistungFaktor = "eigenleistung_faktor"
    }

    init(
        id: String, art: String, titel: String, vor: [String] = [], nach: [String] = [], fehlt: [String] = [],
        ausschluss: [String] = [], mengeAus: [String] = [], wertMin: Double? = nil, wertMax: Double? = nil,
        einheit: String? = nil, eigenleistungFaktor: Double = 1, schwere: String = "warnung",
        hinweis: String? = nil, vorschlag: String? = nil, quelle: String? = nil,
        geprueft: Bool = true, aktiv: Bool = true
    ) {
        self.id = id; self.art = art; self.titel = titel; self.vor = vor; self.nach = nach; self.fehlt = fehlt
        self.ausschluss = ausschluss; self.mengeAus = mengeAus; self.wertMin = wertMin; self.wertMax = wertMax
        self.einheit = einheit; self.eigenleistungFaktor = eigenleistungFaktor; self.schwere = schwere
        self.hinweis = hinweis; self.vorschlag = vorschlag; self.quelle = quelle; self.geprueft = geprueft; self.aktiv = aktiv
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        art = try c.decode(String.self, forKey: .art)
        titel = try c.decodeIfPresent(String.self, forKey: .titel) ?? id
        vor = try c.decodeIfPresent([String].self, forKey: .vor) ?? []
        nach = try c.decodeIfPresent([String].self, forKey: .nach) ?? []
        fehlt = try c.decodeIfPresent([String].self, forKey: .fehlt) ?? []
        ausschluss = try c.decodeIfPresent([String].self, forKey: .ausschluss) ?? []
        mengeAus = try c.decodeIfPresent([String].self, forKey: .mengeAus) ?? []
        wertMin = try c.decodeIfPresent(Double.self, forKey: .wertMin)
        wertMax = try c.decodeIfPresent(Double.self, forKey: .wertMax)
        einheit = try c.decodeIfPresent(String.self, forKey: .einheit)
        eigenleistungFaktor = try c.decodeIfPresent(Double.self, forKey: .eigenleistungFaktor) ?? 1
        schwere = try c.decodeIfPresent(String.self, forKey: .schwere) ?? "warnung"
        hinweis = try c.decodeIfPresent(String.self, forKey: .hinweis)
        vorschlag = try c.decodeIfPresent(String.self, forKey: .vorschlag)
        quelle = try c.decodeIfPresent(String.self, forKey: .quelle)
        geprueft = try c.decodeIfPresent(Bool.self, forKey: .geprueft) ?? false
        aktiv = try c.decodeIfPresent(Bool.self, forKey: .aktiv) ?? true
    }
}

struct CheckTermin: Equatable {
    let ref: String
    let titel: String
    let gewerk: String?
    let start: String
    let ende: String
    let dauerTage: Int
    let eigenleistung: Bool

    init(ref: String, titel: String, gewerk: String? = nil, start: String, ende: String, dauerTage: Int, eigenleistung: Bool = false) {
        self.ref = ref; self.titel = titel; self.gewerk = gewerk; self.start = start; self.ende = ende
        self.dauerTage = dauerTage; self.eigenleistung = eigenleistung
    }
}

struct CheckMaterial: Equatable {
    let name: String
    let menge: Double
    let einheit: String
}

struct CheckKosten: Equatable {
    let id: String
    let beschreibung: String
    let betrag: Double
    let kategorie: String?
    let gewerk: String?
}

struct Vorschlag: Equatable {
    let art: String // "wartezeit" | "aufgabe"
    let titel: String
    let tage: Int?
    let vorRef: String?
    let nachRef: String?

    init(art: String, titel: String, tage: Int? = nil, vorRef: String? = nil, nachRef: String? = nil) {
        self.art = art; self.titel = titel; self.tage = tage; self.vorRef = vorRef; self.nachRef = nachRef
    }
}

struct Befund: Identifiable, Equatable {
    let id: String
    let regelID: String
    let art: String
    let schwere: String // "warnung" | "hinweis"
    let titel: String
    let text: String
    let hinweis: String?
    let quelle: String?
    let entwurf: Bool
    let terminRefs: [String]
    let kostenID: String?
    let vorschlag: Vorschlag?
}

enum BauplanCheck {
    static let rueckbau = ["rueckbau", "abbruch", "demontage", "demontier", "entsorg", "abschlag", "entfern", "ausbau alt", "alte "]

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let deLocale = Locale(identifier: "de_DE")

    // ─── Text-Abgleich ──────────────────────────────────────────

    static func normalisiere(_ s: String?) -> String {
        let lower = (s ?? "").lowercased()
            .replacingOccurrences(of: "ä", with: "ae")
            .replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue")
            .replacingOccurrences(of: "ß", with: "ss")
        let cleaned = lower.replacingOccurrences(of: "[^a-z0-9 -]+", with: " ", options: .regularExpression)
        return cleaned.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func enthaeltEins(_ text: String, _ stichworte: [String]) -> Bool {
        stichworte.contains { !$0.isEmpty && text.contains(normalisiere($0)) }
    }

    private static func terminText(_ t: CheckTermin) -> String {
        normalisiere("\(t.titel) \(t.gewerk ?? "")")
    }

    /// Passt ein Termin zu einer Stichwortgruppe – und nicht zu den Ausschlüssen oder Rückbau?
    private static func passt(_ text: String, _ gruppe: [String], _ ausschluss: [String]) -> Bool {
        !gruppe.isEmpty && enthaeltEins(text, gruppe) && !enthaeltEins(text, ausschluss) && !enthaeltEins(text, rueckbau)
    }

    // ─── Datum ──────────────────────────────────────────────────

    private static func tageZwischen(_ a: String, _ b: String) -> Int {
        guard let da = isoFormatter.date(from: a), let db = isoFormatter.date(from: b) else { return 0 }
        return Int(((db.timeIntervalSince1970 - da.timeIntervalSince1970) / 86_400.0).rounded())
    }

    /// Kalendertage → Arbeitstage (für eingefügte Wartezeit-Termine).
    static func kalenderZuArbeitstage(_ tage: Int) -> Int {
        max(1, Int(ceil(Double(tage * 5) / 7.0)))
    }

    static func plusWerktage(_ iso: String, _ n: Int) -> String {
        guard var date = isoFormatter.date(from: iso) else { return iso }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        while cal.isDateInWeekend(date) {
            date = cal.date(byAdding: .day, value: 1, to: date)!
        }
        var rest = n
        while rest > 0 {
            date = cal.date(byAdding: .day, value: 1, to: date)!
            if !cal.isDateInWeekend(date) { rest -= 1 }
        }
        return isoFormatter.string(from: date)
    }

    // ─── Zahlenformat wie JS toLocaleString('de-DE') ────────────

    private static func numStr(_ n: Double) -> String {
        if n.isFinite && n == floor(n) { return String(Int(n)) }
        return String(n)
    }

    private static func fmt(_ n: Double) -> String {
        let f = NumberFormatter()
        f.locale = deLocale
        f.numberStyle = .decimal
        f.maximumFractionDigits = n < 10 ? 1 : 0
        f.roundingMode = .halfUp
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    // ─── Hauptfunktion ──────────────────────────────────────────

    static func pruefeBauplan(
        regeln: [Richtwert],
        termine: [CheckTermin],
        material: [CheckMaterial],
        kosten: [CheckKosten],
        pro: Bool,
        preisfaktor: Double = 1
    ) -> [Befund] {
        var befunde: [Befund] = []
        var texte: [String: String] = [:]
        for t in termine { texte[t.ref] = terminText(t) }

        func mengeM2(_ stichworte: [String]) -> Double {
            material.filter { m in
                let e = m.einheit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return (e == "m2" || e == "m²") && enthaeltEins(normalisiere(m.name), stichworte)
            }.reduce(0) { $0 + (($1.menge.isFinite) ? $1.menge : 0) }
        }

        for r in regeln {
            func basis(
                id: String, schwere: String, text: String, refs: [String],
                kostenID: String? = nil, vorschlag: Vorschlag? = nil
            ) -> Befund {
                Befund(
                    id: id, regelID: r.id, art: r.art, schwere: schwere, titel: r.titel, text: text,
                    hinweis: r.hinweis, quelle: r.quelle, entwurf: !r.geprueft,
                    terminRefs: refs, kostenID: kostenID, vorschlag: vorschlag
                )
            }

            if r.art == "wartezeit" || r.art == "reihenfolge" {
                let vorT = termine.filter { t in
                    let txt = texte[t.ref] ?? ""
                    return passt(txt, r.vor, r.ausschluss) && !enthaeltEins(txt, r.nach)
                }
                let vorRefs = Set(vorT.map(\.ref))
                let nachT = termine.filter { t in
                    let txt = texte[t.ref] ?? ""
                    return passt(txt, r.nach, r.ausschluss) && !vorRefs.contains(t.ref)
                }
                let mindest = r.art == "wartezeit" ? (r.wertMin ?? 0) : 0

                for b in nachT {
                    let kandidaten = vorT.filter { $0.start <= b.start }
                    if kandidaten.isEmpty {
                        if let spaeter = vorT.first(where: { $0.start > b.start }), r.art == "reihenfolge" {
                            befunde.append(basis(
                                id: "\(r.id):\(spaeter.ref):\(b.ref)", schwere: r.schwere,
                                text: "„\(b.titel)“ ist vor „\(spaeter.titel)“ geplant – fachlich kommt „\(spaeter.titel)“ zuerst.",
                                refs: [spaeter.ref, b.ref]
                            ))
                        }
                        continue
                    }
                    let a = kandidaten.reduce(kandidaten[0]) { y, x in y.ende > x.ende ? y : x }
                    let abstand = tageZwischen(a.ende, b.start)
                    if r.art == "reihenfolge" && b.start <= a.ende {
                        befunde.append(basis(
                            id: "\(r.id):\(a.ref):\(b.ref)", schwere: r.schwere,
                            text: "„\(b.titel)“ beginnt, bevor „\(a.titel)“ abgeschlossen ist.",
                            refs: [a.ref, b.ref]
                        ))
                    } else if r.art == "wartezeit" && Double(abstand) < mindest {
                        let fehlen = mindest - Double(max(0, abstand))
                        let tagText = abstand <= 0 ? "ist keine Wartezeit" : "sind nur \(abstand) Tag\(abstand == 1 ? "" : "e")"
                        let oftText: String
                        if let wmax = r.wertMax, wmax > mindest {
                            oftText = " (oft bis \(numStr(wmax)))"
                        } else {
                            oftText = ""
                        }
                        befunde.append(basis(
                            id: "\(r.id):\(a.ref):\(b.ref)", schwere: r.schwere,
                            text: "Zwischen „\(a.titel)“ und „\(b.titel)“ \(tagText) eingeplant – Richtwert mindestens \(numStr(mindest)) Tage\(oftText). Es fehlen ca. \(numStr(fehlen)) Tage.",
                            refs: [a.ref, b.ref],
                            vorschlag: r.vorschlag.map { Vorschlag(art: "wartezeit", titel: $0, tage: Int(mindest), vorRef: a.ref, nachRef: b.ref) }
                        ))
                    }
                }
            }

            if r.art == "fehlt" {
                let hatVor = termine.contains { passt(texte[$0.ref] ?? "", r.vor, r.ausschluss) }
                let hatNach = r.nach.isEmpty || termine.contains { passt(texte[$0.ref] ?? "", r.nach, r.ausschluss) }
                let hatFehlt = termine.contains { enthaeltEins(texte[$0.ref] ?? "", r.fehlt) }
                if hatVor && hatNach && !hatFehlt {
                    befunde.append(basis(
                        id: r.id, schwere: r.schwere, text: "Im Plan fehlt: \(r.titel).", refs: [],
                        vorschlag: r.vorschlag.map { Vorschlag(art: "aufgabe", titel: $0) }
                    ))
                }
            }

            if r.art == "leistung", pro, let wmin = r.wertMin, let wmax = r.wertMax, wmin > 0, wmax > 0 {
                let menge = mengeM2(r.mengeAus)
                if menge <= 0 { continue }
                let passende = termine.filter { passt(texte[$0.ref] ?? "", r.vor, r.ausschluss) }
                if passende.isEmpty { continue }
                let eigen = passende.allSatisfy(\.eigenleistung)
                let faktor = eigen ? max(1, r.eigenleistungFaktor) : 1
                let geplant = passende.reduce(0) { $0 + $1.dauerTage }
                let minTage = ceil((menge / wmax) * faktor)
                let maxTage = ceil((menge / wmin) * faktor)
                let bereich = minTage == maxTage ? "\(numStr(minTage))" : "\(numStr(minTage))–\(numStr(maxTage))"
                let wer = eigen ? "in Eigenleistung" : "vom Profi"
                if Double(geplant) < minTage * 0.7 {
                    befunde.append(basis(
                        id: "\(r.id):knapp", schwere: "warnung",
                        text: "\(r.titel): \(fmt(menge)) m² \(wer) – geplant \(geplant) Arbeitstag\(geplant == 1 ? "" : "e"), üblich ca. \(bereich). Wahrscheinlich zu knapp.",
                        refs: passende.map(\.ref)
                    ))
                } else if Double(geplant) > maxTage * 2 && Double(geplant) - maxTage >= 3 {
                    befunde.append(basis(
                        id: "\(r.id):viel", schwere: "hinweis",
                        text: "\(r.titel): \(fmt(menge)) m² \(wer) – geplant \(geplant) Arbeitstage, üblich ca. \(bereich). Großzügiger Puffer.",
                        refs: passende.map(\.ref)
                    ))
                }
            }

            if r.art == "kosten", pro, let wmin = r.wertMin, let wmax = r.wertMax {
                let menge = mengeM2(r.mengeAus)
                if menge <= 0 { continue }
                let posten = kosten.filter { k in
                    let t = normalisiere("\(k.beschreibung) \(k.gewerk ?? "")")
                    let kat = k.kategorie
                    return (kat == "lohn" || kat == nil || kat == "sonstiges") && passt(t, r.vor, r.ausschluss)
                }
                // Regionales Preisniveau: Richtwerte skalieren.
                let f = preisfaktor > 0 ? preisfaktor : 1
                let kmin = wmin * f
                let kmax = wmax * f
                let prozent = Int(((f - 1) * 100).rounded())
                let regional = f != 1 ? " (regional \(prozent > 0 ? "+" : "")\(prozent) %)" : ""
                for k in posten {
                    let proEinheit = k.betrag / menge
                    let spanne = "\(fmt(kmin))–\(fmt(kmax)) €/m²\(regional)"
                    if proEinheit < kmin * 0.6 {
                        befunde.append(basis(
                            id: "\(r.id):\(k.id)", schwere: r.schwere,
                            text: "„\(k.beschreibung)“: \(fmt(k.betrag)) € für \(fmt(menge)) m² ≈ \(fmt(proEinheit)) €/m² – üblich \(spanne). Auffällig günstig, Leistungsumfang prüfen.",
                            refs: [], kostenID: k.id
                        ))
                    } else if proEinheit > kmax * 1.5 {
                        befunde.append(basis(
                            id: "\(r.id):\(k.id)", schwere: r.schwere,
                            text: "„\(k.beschreibung)“: \(fmt(k.betrag)) € für \(fmt(menge)) m² ≈ \(fmt(proEinheit)) €/m² – üblich \(spanne). Auffällig teuer, ggf. Vergleichsangebot einholen.",
                            refs: [], kostenID: k.id
                        ))
                    }
                }
            }
        }

        // Warnungen zuerst, dann Hinweise; innerhalb nach Regel-Reihenfolge (stabil)
        return befunde.enumerated().sorted { a, b in
            let aw = a.element.schwere == "warnung" ? 0 : 1
            let bw = b.element.schwere == "warnung" ? 0 : 1
            return aw != bw ? aw < bw : a.offset < b.offset
        }.map(\.element)
    }

    /// Regeln für die Anzeige filtern: Kunden nur geprüfte, Admin alle.
    static func sichtbareRegeln(_ regeln: [Richtwert], admin: Bool) -> [Richtwert] {
        regeln.filter { $0.geprueft || admin }
    }

    /// ISO-Datum (yyyy-MM-dd) eines App-Datums (lokale Zeitzone, wie die Anzeige).
    static func isoDatum(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
