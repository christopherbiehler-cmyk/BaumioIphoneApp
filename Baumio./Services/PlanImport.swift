import Foundation

// ============================================================
// BAUMIO – KI-Projektimport: reine Logik (Port von lib/plan-import.ts)
// ============================================================
// 1. normalisierePlan: KI-Antwort absichern (Typen, Längen, Refs,
//    Duplikate, Obergrenzen). Der KI wird nichts ungeprüft geglaubt.
// 2. planeTermine: Termine mit Abhängigkeiten auf Arbeitstage legen
//    (Wochenenden übersprungen, feste Daten respektiert, Zyklen erkannt).
// 3. baueImportDaten: Payload für die RPC importiere_plan.
// 4. Prüfhilfen: neue Gewerke (Gratis-Grenze), Summen, Doppelzählung.
// Datumsangaben sind ISO-Strings (YYYY-MM-DD) – Vergleich ist lexikografisch.
// ============================================================

nonisolated enum PlanGrenzen {
    static let gewerke = 40
    static let phasen = 20
    static let termine = 150
    static let kosten = 200
    static let material = 300
    static let aufgaben = 100
    static let fragen = 30
}

let planProjektTypen = ["neubau", "sanierung", "renovierung", "anbau", "sonstiges"]
let planKategorien = ["lohn", "material", "nebenkosten", "planung", "foerderung", "sonstiges"]
let planPrioritaeten = ["low", "normal", "high"]

nonisolated struct PlanProjekt: Equatable {
    var name = "Importiertes Projekt"
    var typ = "sanierung"
    var beschreibung: String?
    var budget: Double?
    var startDatum: String?
    var endDatum: String?
}

nonisolated struct PlanGewerk: Equatable, Identifiable {
    let ref: String
    var name: String
    var eigenleistung: Bool
    var aktiv = true
    var id: String { ref }
}

nonisolated struct PlanPhase: Equatable, Identifiable {
    let ref: String
    var name: String
    var aktiv = true
    var id: String { ref }
}

nonisolated struct PlanTermin: Equatable, Identifiable {
    let ref: String
    var titel: String
    var gewerkRef: String?
    var phaseRef: String?
    var dauerTage = 1
    var schaetzung = false
    var datum: String?
    var nachRefs: [String] = []
    var notiz: String?
    var aktiv = true
    var id: String { ref }
}

nonisolated struct PlanKosten: Equatable, Identifiable {
    let id: String
    var beschreibung: String
    var betrag: Double
    var kategorie = "sonstiges"
    var gewerkRef: String?
    var phaseRef: String?
    var notiz: String?
    var aktiv = true
}

nonisolated struct PlanMaterial: Equatable, Identifiable {
    let id: String
    var name: String
    var menge = 1.0
    var einheit = "Stück"
    var preisGeschaetzt: Double?
    var lieferant: String?
    var gewerkRef: String?
    var phaseRef: String?
    var notiz: String?
    var aktiv = true
}

nonisolated struct PlanAufgabe: Equatable, Identifiable {
    let id: String
    var titel: String
    var prioritaet = "normal"
    var faelligAm: String?
    var aktiv = true
}

nonisolated struct ImportPlan: Equatable {
    var projekt = PlanProjekt()
    var gewerke: [PlanGewerk] = []
    var phasen: [PlanPhase] = []
    var termine: [PlanTermin] = []
    var kosten: [PlanKosten] = []
    var material: [PlanMaterial] = []
    var aufgaben: [PlanAufgabe] = []
    var offeneFragen: [String] = []
    /// true, wenn die KI keine einzige Abhängigkeit geliefert hat → Listenreihenfolge gilt.
    var reihenfolgeAusListe = false
}

// MARK: - kleine Helfer (JSON aus der KI ist nicht vertrauenswürdig)

nonisolated enum PlanJSON {
    static func obj(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }
    static func arr(_ v: Any?) -> [Any] { v as? [Any] ?? [] }

    private static func isBool(_ v: Any) -> Bool {
        guard let n = v as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    /// Einzeiliger Text (Whitespace zusammengefasst), gekürzt; leer → nil.
    static func str(_ v: Any?, _ max: Int) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(t.prefix(max))
        return cut.isEmpty ? nil : cut
    }

    /// Mehrzeiliger Text (nur getrimmt), gekürzt; leer → nil.
    static func text(_ v: Any?, _ max: Int) -> String? {
        guard let s = v as? String else { return nil }
        let cut = String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
        return cut.isEmpty ? nil : cut
    }

    /// Endliche Zahl ≥ 0 (auch als String mit Komma), sonst nil.
    static func zahl(_ v: Any?) -> Double? {
        guard let v else { return nil }
        var n: Double?
        if let s = v as? String {
            n = Double(s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        } else if !isBool(v), let num = v as? NSNumber {
            n = num.doubleValue
        }
        guard let n, n.isFinite, n >= 0 else { return nil }
        return n
    }

    static func boolTrue(_ v: Any?) -> Bool {
        guard let v, isBool(v), let n = v as? NSNumber else { return false }
        return n.boolValue
    }

    static func rund2(_ n: Double) -> Double { (n * 100).rounded(.toNearestOrEven) / 100 }
}

// MARK: - Datum

nonisolated enum PlanDatum {
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func date(_ iso: String) -> Date? { formatter.date(from: iso) }
    static func iso(_ d: Date) -> String { formatter.string(from: d) }

    static func istWochenende(_ d: Date) -> Bool { calendar.isDateInWeekend(d) }

    static func plusTage(_ d: Date, _ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: d) ?? d }
}

/// Gültiges Datum im Format YYYY-MM-DD zwischen 2000 und 2100, sonst nil.
func gueltigesDatum(_ v: Any?) -> String? {
    guard let s = v as? String, s.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil,
          let d = PlanDatum.date(s), PlanDatum.iso(d) == s else { return nil }
    // Gregorianischer Kalender, UTC: Jahr aus dem String reicht (Format ist geprüft).
    guard let jahr = Int(s.prefix(4)), (2000...2100).contains(jahr) else { return nil }
    return s
}

/// Gleicher Tag, falls Werktag – sonst der nächste Montag.
func naechsterWerktag(_ iso: String) -> String {
    guard var d = PlanDatum.date(iso) else { return iso }
    while PlanDatum.istWochenende(d) { d = PlanDatum.plusTage(d, 1) }
    return PlanDatum.iso(d)
}

/// n Arbeitstage nach iso (n = 0 → iso selbst bzw. nächster Werktag).
func plusWerktage(_ iso: String, _ n: Int) -> String {
    guard var d = PlanDatum.date(naechsterWerktag(iso)) else { return iso }
    var rest = n
    while rest > 0 {
        d = PlanDatum.plusTage(d, 1)
        if !PlanDatum.istWochenende(d) { rest -= 1 }
    }
    return PlanDatum.iso(d)
}

func heuteIso() -> String { PlanDatum.iso(Date()) }

/// YYYY-MM-DD → TT.MM.JJJJ
func formatDatum(_ iso: String?) -> String {
    guard let iso, iso.count >= 10 else { return "–" }
    let parts = String(iso.prefix(10)).split(separator: "-").map(String.init)
    guard parts.count == 3 else { return iso }
    return "\(parts[2]).\(parts[1]).\(parts[0])"
}

// MARK: - 1. Normalisieren

/// Macht aus der (nicht vertrauenswürdigen) KI-Antwort einen sauberen Plan.
func normalisierePlan(_ roh: Any?) -> ImportPlan {
    typealias J = PlanJSON
    let r = J.obj(roh)
    let p = J.obj(r["projekt"])

    // Gewerke: Duplikate (gleicher Name) zusammenführen
    var gewerkRefMap: [String: String] = [:]
    var gewerkNachName: [String: String] = [:]
    var gewerke: [PlanGewerk] = []
    for rohEl in J.arr(r["gewerke"]) {
        let g = J.obj(rohEl)
        guard let name = J.str(g["name"], 80) else { continue }
        let alterRef = J.str(g["ref"], 40)
        let key = name.lowercased()
        var ref = gewerkNachName[key]
        if ref == nil {
            if gewerke.count >= PlanGrenzen.gewerke { continue }
            let neu = "g\(gewerke.count + 1)"
            ref = neu
            gewerkNachName[key] = neu
            gewerke.append(PlanGewerk(ref: neu, name: name, eigenleistung: J.boolTrue(g["eigenleistung"])))
        }
        if let alterRef, let ref, gewerkRefMap[alterRef] == nil { gewerkRefMap[alterRef] = ref }
    }

    var phaseRefMap: [String: String] = [:]
    var phaseNachName: [String: String] = [:]
    var phasen: [PlanPhase] = []
    for rohEl in J.arr(r["phasen"]) {
        let ph = J.obj(rohEl)
        guard let name = J.str(ph["name"], 80) else { continue }
        let alterRef = J.str(ph["ref"], 40)
        let key = name.lowercased()
        var ref = phaseNachName[key]
        if ref == nil {
            if phasen.count >= PlanGrenzen.phasen { continue }
            let neu = "p\(phasen.count + 1)"
            ref = neu
            phaseNachName[key] = neu
            phasen.append(PlanPhase(ref: neu, name: name))
        }
        if let alterRef, let ref, phaseRefMap[alterRef] == nil { phaseRefMap[alterRef] = ref }
    }

    func gRef(_ v: Any?) -> String? { J.str(v, 40).flatMap { gewerkRefMap[$0] } }
    func pRef(_ v: Any?) -> String? { J.str(v, 40).flatMap { phaseRefMap[$0] } }

    // Termine: zuerst Refs vergeben, dann Abhängigkeiten auflösen
    let terminRoh = J.arr(r["termine"]).map { J.obj($0) }
        .filter { J.str($0["titel"], 200) != nil }
        .prefix(PlanGrenzen.termine)
    var terminRefMap: [String: String] = [:]
    for (i, t) in terminRoh.enumerated() {
        if let alterRef = J.str(t["ref"], 40), terminRefMap[alterRef] == nil { terminRefMap[alterRef] = "t\(i + 1)" }
    }
    var termine: [PlanTermin] = []
    for (i, t) in terminRoh.enumerated() {
        let ref = "t\(i + 1)"
        let dauerRoh = J.zahl(t["dauer_tage"])
        var nach: [String] = []
        for vEl in J.arr(t["nach_refs"]) {
            guard let s = J.str(vEl, 40), let mapped = terminRefMap[s] else { continue }
            if mapped != ref && !nach.contains(mapped) { nach.append(mapped) }
        }
        let dauer: Int = dauerRoh.map { min(365, max(1, Int($0.rounded(.toNearestOrEven)))) } ?? 1
        termine.append(PlanTermin(
            ref: ref,
            titel: J.str(t["titel"], 200) ?? "",
            gewerkRef: gRef(t["gewerk_ref"]),
            phaseRef: pRef(t["phase_ref"]),
            dauerTage: dauer,
            schaetzung: J.boolTrue(t["schaetzung"]) || dauerRoh == nil,
            datum: gueltigesDatum(t["datum"]),
            nachRefs: nach,
            notiz: J.text(t["notiz"], 1000)
        ))
    }

    var kosten: [PlanKosten] = []
    for rohEl in J.arr(r["kosten"]) {
        if kosten.count >= PlanGrenzen.kosten { break }
        let k = J.obj(rohEl)
        guard let beschreibung = J.str(k["beschreibung"], 200), let betrag = J.zahl(k["betrag"]), betrag > 0 else { continue }
        let katRaw = J.str(k["kategorie"], 40)
        let kat = katRaw.flatMap { planKategorien.contains($0) ? $0 : nil } ?? "sonstiges"
        kosten.append(PlanKosten(
            id: "k\(kosten.count + 1)",
            beschreibung: beschreibung,
            betrag: J.rund2(betrag),
            kategorie: kat,
            gewerkRef: gRef(k["gewerk_ref"]),
            phaseRef: pRef(k["phase_ref"]),
            notiz: J.text(k["notiz"], 800)
        ))
    }

    var material: [PlanMaterial] = []
    for rohEl in J.arr(r["material"]) {
        if material.count >= PlanGrenzen.material { break }
        let m = J.obj(rohEl)
        guard let name = J.str(m["name"], 200) else { continue }
        let menge = J.zahl(m["menge"])
        let preis = J.zahl(m["preis_geschaetzt"])
        material.append(PlanMaterial(
            id: "m\(material.count + 1)",
            name: name,
            menge: (menge ?? 0) > 0 ? J.rund2(menge ?? 1) : 1,
            einheit: J.str(m["einheit"], 20) ?? "Stück",
            preisGeschaetzt: (preis ?? 0) > 0 ? J.rund2(preis ?? 0) : nil,
            lieferant: J.str(m["lieferant"], 120),
            gewerkRef: gRef(m["gewerk_ref"]),
            phaseRef: pRef(m["phase_ref"]),
            notiz: J.text(m["notiz"], 1000)
        ))
    }

    var aufgaben: [PlanAufgabe] = []
    for rohEl in J.arr(r["aufgaben"]) {
        if aufgaben.count >= PlanGrenzen.aufgaben { break }
        let a = J.obj(rohEl)
        guard let titel = J.str(a["titel"], 200) else { continue }
        let prioRaw = J.str(a["prioritaet"], 40)
        aufgaben.append(PlanAufgabe(
            id: "a\(aufgaben.count + 1)",
            titel: titel,
            prioritaet: prioRaw.flatMap { planPrioritaeten.contains($0) ? $0 : nil } ?? "normal",
            faelligAm: gueltigesDatum(a["faellig_am"])
        ))
    }

    let fragen = Array(J.arr(r["offene_fragen"]).compactMap { J.str($0, 300) }.prefix(PlanGrenzen.fragen))
    let budget = J.zahl(p["budget"])
    let typRaw = J.str(p["typ"], 40)

    let projekt = PlanProjekt(
        name: J.str(p["name"], 120) ?? "Importiertes Projekt",
        typ: typRaw.flatMap { planProjektTypen.contains($0) ? $0 : nil } ?? "sanierung",
        beschreibung: J.text(p["beschreibung"], 2000),
        budget: (budget ?? 0) > 0 ? J.rund2(budget ?? 0) : nil,
        startDatum: gueltigesDatum(p["start_datum"]),
        endDatum: gueltigesDatum(p["end_datum"])
    )

    return ImportPlan(
        projekt: projekt, gewerke: gewerke, phasen: phasen, termine: termine, kosten: kosten,
        material: material, aufgaben: aufgaben, offeneFragen: fragen,
        reihenfolgeAusListe: termine.count > 1 && termine.allSatisfy { $0.nachRefs.isEmpty }
    )
}

// MARK: - 2. Terminplanung

nonisolated struct GeplanterTermin: Equatable {
    let start: String
    let ende: String
    /// Vorgänger mit dem spätesten Ende (Baumio speichert eine Abhängigkeit pro Termin).
    let blockiertDurch: String?
    /// Festes Datum aus dem Plan musste wegen Vorgängern nach hinten rücken.
    let verschoben: Bool
}

nonisolated struct TerminPlanung: Equatable {
    var termine: [String: GeplanterTermin]
    var projektStart: String?
    var projektEnde: String?
    var warnungen: [String]
}

/// Legt alle aktiven Termine ab `startDatum` auf Arbeitstage.
/// - Abhängigkeiten über abgewählte Termine werden durchgereicht.
/// - Liefert die KI gar keine Abhängigkeiten, gilt die Listenreihenfolge.
/// - Feste Daten bleiben, außer ein Vorgänger ist noch nicht fertig.
/// - Zirkuläre Abhängigkeiten werden ignoriert und gemeldet.
func planeTermine(_ plan: ImportPlan, startDatum: String) -> TerminPlanung {
    var warnungen: [String] = []
    var alle: [String: PlanTermin] = [:]
    for t in plan.termine { alle[t.ref] = t }
    let aktive = plan.termine.filter(\.aktiv)
    var ergebnis: [String: GeplanterTermin] = [:]
    if aktive.isEmpty { return TerminPlanung(termine: ergebnis, projektStart: nil, projektEnde: nil, warnungen: warnungen) }

    let start0 = naechsterWerktag(gueltigesDatum(startDatum) ?? heuteIso())

    // Effektive Vorgänger: abgewählte Termine überspringen
    func effektiveVorgaenger(_ t: PlanTermin) -> [String] {
        if plan.reihenfolgeAusListe {
            if let idx = aktive.firstIndex(where: { $0.ref == t.ref }), idx > 0 { return [aktive[idx - 1].ref] }
            return []
        }
        var res: [String] = []
        var besucht = Set<String>()
        var stapel = t.nachRefs
        while let ref = stapel.popLast() {
            if !besucht.insert(ref).inserted { continue }
            guard let v = alle[ref] else { continue }
            if v.aktiv { if !res.contains(ref) { res.append(ref) } } else { stapel.append(contentsOf: v.nachRefs) }
        }
        return res.filter { $0 != t.ref }
    }

    var vorgaenger: [String: [String]] = [:]
    for t in aktive { vorgaenger[t.ref] = effektiveVorgaenger(t) }

    // Topologisch sortieren (DFS, Listenreihenfolge als Tiebreak), Zyklen kappen
    var reihenfolge: [String] = []
    var status: [String: String] = [:] // "laeuft" | "fertig"
    func besuche(_ ref: String) {
        status[ref] = "laeuft"
        for v in vorgaenger[ref] ?? [] {
            let s = status[v]
            if s == "laeuft" {
                vorgaenger[ref]?.removeAll { $0 == v }
                warnungen.append("Zirkuläre Abhängigkeit bei „\(alle[ref]?.titel ?? ref)“ ignoriert.")
                continue
            }
            if s == nil { besuche(v) }
        }
        status[ref] = "fertig"
        reihenfolge.append(ref)
    }
    for t in aktive where status[t.ref] == nil { besuche(t.ref) }

    for ref in reihenfolge {
        guard let t = alle[ref] else { continue }
        let vs = vorgaenger[ref] ?? []
        var fruehest = start0
        var blockiert: String?
        var spaetestesEnde = ""
        for v in vs {
            guard let ge = ergebnis[v] else { continue }
            let nach = plusWerktage(ge.ende, 1)
            if nach > fruehest { fruehest = nach }
            if ge.ende > spaetestesEnde {
                spaetestesEnde = ge.ende
                blockiert = v
            }
        }

        var start = fruehest
        var verschoben = false
        if let datum = t.datum {
            let fest = naechsterWerktag(datum)
            if fest >= fruehest {
                start = fest
            } else if !vs.isEmpty {
                verschoben = true
                warnungen.append("„\(t.titel)“ war für \(formatDatum(datum)) geplant, rückt wegen Vorgängern auf \(formatDatum(fruehest)).")
            } else {
                // festes Datum vor dem gewählten Projektstart → festes Datum zählt
                start = fest
            }
        }

        ergebnis[ref] = GeplanterTermin(
            start: start,
            ende: plusWerktage(start, t.dauerTage - 1),
            blockiertDurch: blockiert,
            verschoben: verschoben
        )
    }

    var projektStart: String?
    var projektEnde: String?
    for g in ergebnis.values {
        if projektStart == nil || g.start < projektStart! { projektStart = g.start }
        if projektEnde == nil || g.ende > projektEnde! { projektEnde = g.ende }
    }
    return TerminPlanung(termine: ergebnis, projektStart: projektStart, projektEnde: projektEnde, warnungen: warnungen)
}

// MARK: - 3. Payload für importiere_plan (neu / ergänzen)

nonisolated enum ImportZiel: Equatable {
    case bestehend(projektID: String)
    case neu
}

/// Optionaler Wert → JSON-Wert (`NSNull` statt nil).
func planNullable(_ v: Any?) -> Any { v ?? NSNull() }

/// Payload für die RPC importiere_plan – exakt wie im Web (lib/plan-import.ts).
func baueImportDaten(_ plan: ImportPlan, ziel: ImportZiel, startDatum: String, quelle: String = "ios") -> [String: Any] {
    let planung = planeTermine(plan, startDatum: startDatum)
    let gewerkeAktiv = Set(plan.gewerke.filter(\.aktiv).map(\.ref))
    let phasenAktiv = Set(plan.phasen.filter(\.aktiv).map(\.ref))
    func g(_ ref: String?) -> String? { ref.flatMap { gewerkeAktiv.contains($0) ? $0 : nil } }
    func p(_ ref: String?) -> String? { ref.flatMap { phasenAktiv.contains($0) ? $0 : nil } }

    var zielJSON: [String: Any] = [:]
    switch ziel {
    case .bestehend(let id):
        zielJSON["projekt_id"] = id
    case .neu:
        var ende = planung.projektEnde ?? plan.projekt.endDatum
        if let pe = plan.projekt.endDatum, let ple = planung.projektEnde, pe > ple { ende = pe }
        zielJSON["neu"] = [
            "name": plan.projekt.name,
            "typ": plan.projekt.typ,
            "beschreibung": planNullable(plan.projekt.beschreibung),
            "budget": planNullable(plan.projekt.budget),
            "start_datum": planNullable(planung.projektStart ?? plan.projekt.startDatum ?? gueltigesDatum(startDatum)),
            "end_datum": planNullable(ende),
        ] as [String: Any]
    }

    let termine: [[String: Any]] = plan.termine
        .filter { $0.aktiv && planung.termine[$0.ref] != nil }
        .compactMap { t in
            guard let gt = planung.termine[t.ref] else { return nil }
            return [
                "ref": t.ref, "titel": t.titel, "datum": gt.start, "dauer_tage": t.dauerTage,
                "gewerk_ref": planNullable(g(t.gewerkRef)), "phase_ref": planNullable(p(t.phaseRef)),
                "blockiert_durch_ref": planNullable(gt.blockiertDurch), "notiz": planNullable(t.notiz),
            ]
        }

    return [
        "ziel": zielJSON,
        "quelle": quelle,
        "gewerke": plan.gewerke.filter(\.aktiv).map { ["ref": $0.ref, "name": $0.name, "eigenleistung": $0.eigenleistung] as [String: Any] },
        "phasen": plan.phasen.filter(\.aktiv).map { ["ref": $0.ref, "name": $0.name] },
        "termine": termine,
        "kosten": plan.kosten.filter(\.aktiv).map { k in
            [
                "beschreibung": k.beschreibung, "betrag": k.betrag, "kategorie": k.kategorie,
                "gewerk_ref": planNullable(g(k.gewerkRef)), "phase_ref": planNullable(p(k.phaseRef)), "notiz": planNullable(k.notiz),
            ] as [String: Any]
        },
        "material": plan.material.filter(\.aktiv).map { m in
            [
                "name": m.name, "menge": m.menge, "einheit": m.einheit,
                "preis_geschaetzt": planNullable(m.preisGeschaetzt), "lieferant": planNullable(m.lieferant),
                "gewerk_ref": planNullable(g(m.gewerkRef)), "phase_ref": planNullable(p(m.phaseRef)), "notiz": planNullable(m.notiz),
            ] as [String: Any]
        },
        "aufgaben": plan.aufgaben.filter(\.aktiv).map { a in
            ["titel": a.titel, "prioritaet": a.prioritaet, "faellig_am": planNullable(a.faelligAm)] as [String: Any]
        },
    ]
}

// MARK: - 4. Prüfhilfen für die Vorschau

/// Gewerke, die beim Import neu angelegt würden (nicht schon im Zielprojekt vorhanden).
func neueGewerke(_ plan: ImportPlan, bestehend: [String]) -> [PlanGewerk] {
    let vorhanden = Set(bestehend.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    return plan.gewerke.filter { $0.aktiv && !vorhanden.contains($0.name.trimmingCharacters(in: .whitespaces).lowercased()) }
}

nonisolated struct PlanSummen: Equatable {
    let kosten: Double
    let material: Double
    let gesamt: Double
}

func planSummen(_ plan: ImportPlan) -> PlanSummen {
    let kosten = plan.kosten.filter(\.aktiv).reduce(0) { $0 + $1.betrag }
    let material = plan.material.filter(\.aktiv).reduce(0) { $0 + ($1.preisGeschaetzt ?? 0) * $1.menge }
    return PlanSummen(kosten: PlanJSON.rund2(kosten), material: PlanJSON.rund2(material), gesamt: PlanJSON.rund2(kosten + material))
}

nonisolated struct PlanDoppelung: Equatable {
    let materialID: String
    let kostenID: String
}

/// Materialposten mit Preis, die vermutlich zusätzlich als Kostenposition stehen.
/// Baumio rechnet Materialpreise schon in die Kosten ein → sonst doppelt.
func moeglicheDoppelungen(_ plan: ImportPlan) -> [PlanDoppelung] {
    let kostenAktiv = plan.kosten.filter { $0.aktiv && $0.kategorie == "material" }
    var treffer: [PlanDoppelung] = []
    for m in plan.material {
        guard m.aktiv, let preis = m.preisGeschaetzt, preis > 0 else { continue }
        let name = m.name.lowercased()
        if name.count < 4 { continue }
        let k = kostenAktiv.first {
            let b = $0.beschreibung.lowercased()
            return b.contains(name) || (b.count >= 4 && name.contains(b))
        }
        if let k { treffer.append(PlanDoppelung(materialID: m.id, kostenID: k.id)) }
    }
    return treffer
}

/// Lohnkosten-Positionen, die einem Gewerk in Eigenleistung zugeordnet sind (vermutlich unnötig).
func lohnBeiEigenleistung(_ plan: ImportPlan) -> [String] {
    let eigen = Set(plan.gewerke.filter { $0.aktiv && $0.eigenleistung }.map(\.ref))
    return plan.kosten
        .filter { $0.aktiv && $0.kategorie == "lohn" && $0.gewerkRef.map(eigen.contains) == true }
        .map(\.id)
}

func planEuro(_ n: Double) -> String {
    let f = NumberFormatter()
    f.locale = Locale(identifier: "de_DE")
    f.numberStyle = .currency
    f.currencyCode = "EUR"
    f.roundingMode = .halfUp
    f.maximumFractionDigits = n.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 2
    f.minimumFractionDigits = f.maximumFractionDigits
    return f.string(from: NSNumber(value: n)) ?? "\(n) €"
}
