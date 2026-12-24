import Foundation

// ============================================================
// BAUMIO – KI-Import: Plan aktualisieren (Abgleich)
// Identisch zum Web (lib/plan-abgleich.ts) und zu Android.
// ============================================================
// Vergleicht einen neu ausgewerteten Plan mit den Einträgen, die ein
// früherer KI-Import im selben Projekt angelegt hat (import_id gesetzt).
//   neu        – nur im neuen Plan            → vorausgewählt
//   geaendert  – Werte weichen ab              → vorausgewählt, außer selbst geändert
//   gleich     – nichts zu tun                 → ausgeblendet
//   entfaellt  – nicht mehr im neuen Plan      → NICHT vorausgewählt
// Geschützt (wird nie geändert/entfernt): erledigt, bezahlt/beauftragt,
// bestellt/geliefert, begonnene oder vergangene Termine.
// Die Datenbank (importiere_plan) prüft dieselben Schutzregeln noch einmal.
// ============================================================

// MARK: - Bestand aus der Datenbank

typealias ImportStand = [String: Any]

nonisolated struct AltTermin {
    let id: String
    let titel: String
    let datum: String
    let dauerTage: Int
    let status: String?
    let importStand: ImportStand?
}

nonisolated struct AltKosten {
    let id: String
    let beschreibung: String
    let betrag: Double
    let status: String?
    let importStand: ImportStand?
}

nonisolated struct AltMaterial {
    let id: String
    let name: String
    let menge: Double
    let einheit: String?
    let preis: Double?
    let status: String?
    let importStand: ImportStand?
}

nonisolated struct AltAufgabe {
    let id: String
    let titel: String
    let done: Bool
    let importStand: ImportStand?
}

nonisolated struct PlanBestand {
    /// ISO-Zeitpunkt des letzten Imports.
    var letzterImport: String?
    /// Id des letzten, nicht zurückgenommenen Imports (für „Letzten Import rückgängig machen“).
    var letzterImportID: String?
    var termine: [AltTermin] = []
    var kosten: [AltKosten] = []
    var material: [AltMaterial] = []
    var aufgaben: [AltAufgabe] = []

    var vorhanden: Bool { termine.count + kosten.count + material.count + aufgaben.count > 0 }
}

// MARK: - Ergebnis

nonisolated enum PlanListe: CaseIterable {
    case termine, kosten, material, aufgaben

    var icon: String {
        switch self {
        case .termine: "📅"
        case .kosten: "💶"
        case .material: "📦"
        case .aufgaben: "✅"
        }
    }

    /// Schlüssel im Payload (`aendern` / `entfernen`).
    var jsonKey: String {
        switch self {
        case .termine: "termine"
        case .kosten: "kosten"
        case .material: "material"
        case .aufgaben: "aufgaben"
        }
    }
}

nonisolated enum AbgleichArt { case neu, geaendert, gleich, entfaellt }

nonisolated struct Feldaenderung: Equatable {
    let feld: String
    let label: String
    let alt: String
    let neu: String
}

nonisolated struct AbgleichEintrag: Identifiable, Equatable {
    /// Eindeutig in der Liste (für Auswahl-State).
    let schluessel: String
    let liste: PlanListe
    let art: AbgleichArt
    /// ref/id im neuen Plan.
    let neuID: String?
    /// id in der Datenbank.
    let altID: String?
    let titel: String
    /// Titel des zugeordneten Bestandseintrags.
    let altTitel: String?
    let felder: [Feldaenderung]
    /// Grund, warum nicht geändert/entfernt wird.
    let geschuetzt: String?
    /// Seit dem Import vom Nutzer verändert.
    let selbstGeaendert: Bool
    /// Zuordnung nur über Ähnlichkeit.
    let unsicher: Bool
    var aktiv: Bool

    var id: String { schluessel }
}

nonisolated struct AbgleichZahlen: Equatable {
    let neu: Int
    let geaendert: Int
    let gleich: Int
    let entfaellt: Int
    let gewaehlt: Int
}

// MARK: - Text-Ähnlichkeit

func importKey(_ s: String?) -> String {
    (s ?? "").lowercased()
        .replacingOccurrences(of: "ä", with: "ae")
        .replacingOccurrences(of: "ö", with: "oe")
        .replacingOccurrences(of: "ü", with: "ue")
        .replacingOccurrences(of: "ß", with: "ss")
        .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

private let fuellwoerter: Set<String> = [
    "und", "inkl", "mit", "der", "die", "das", "den", "dem", "des", "fuer", "von", "im", "in", "am", "an", "auf", "zu", "zum", "zur",
    "ein", "eine", "ggf", "bzw", "oder", "neu", "neue", "neuen",
    // allgemeine Tätigkeitswörter: tragen kaum Bedeutung für die Zuordnung
    "verlegen", "montieren", "einbauen", "setzen", "anbringen", "herstellen", "erstellen", "durchfuehren", "ausfuehren", "machen", "erledigen", "arbeiten",
]

private func woerter(_ s: String) -> [String] {
    importKey(s).split(separator: " ").map(String.init)
        .filter { $0.count > 2 && !fuellwoerter.contains($0) }
        .map { $0.count > 5 ? String($0.prefix(5)) : $0 } // grober Wortstamm: "fliesen"/"fliese" → "flies"
}

/// Ähnlichkeit 0…1 (Dice über Wortstämme).
func aehnlichkeit(_ a: String, _ b: String) -> Double {
    if importKey(a) == importKey(b) { return 1 }
    let wa = Set(woerter(a))
    let wb = Set(woerter(b))
    if wa.isEmpty || wb.isEmpty { return 0 }
    let gemeinsam = wa.filter { wb.contains($0) }.count
    return (2.0 * Double(gemeinsam)) / Double(wa.count + wb.count)
}

private let schwelle = 0.5 // darunter keine Zuordnung
private let sicher = 0.85  // darunter als „unsicher“ markieren

private nonisolated struct Zuordnung {
    let altIdx: Int
    let score: Double
}

private nonisolated struct Paar {
    let n: Int
    let a: Int
    let s: Double
}

/// Ordnet neue Einträge bestehenden zu (beste Paare zuerst, jedes nur einmal).
private func ordneZu<N, A>(_ neu: [N], _ alt: [A], _ tn: (N) -> String, _ ta: (A) -> String) -> [Int: Zuordnung] {
    var paare: [Paar] = []
    for (i, n) in neu.enumerated() {
        for (j, a) in alt.enumerated() {
            let s = aehnlichkeit(tn(n), ta(a))
            if s >= schwelle { paare.append(Paar(n: i, a: j, s: s)) }
        }
    }
    // Höchste Ähnlichkeit zuerst, bei Gleichstand Listenreihenfolge.
    paare.sort { l, r in
        if l.s != r.s { return l.s > r.s }
        if l.n != r.n { return l.n < r.n }
        return l.a < r.a
    }
    var ergebnis: [Int: Zuordnung] = [:]
    var belegt = Set<Int>()
    for p in paare where ergebnis[p.n] == nil && !belegt.contains(p.a) {
        ergebnis[p.n] = Zuordnung(altIdx: p.a, score: p.s)
        belegt.insert(p.a)
    }
    return ergebnis
}

// MARK: - Formatierung

private let deLocale = Locale(identifier: "de_DE")

private func fmtZahl(_ n: Double?) -> String {
    guard let n else { return "–" }
    let f = NumberFormatter()
    f.locale = deLocale
    f.numberStyle = .decimal
    f.maximumFractionDigits = 2
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
}

private func fmtEuro(_ n: Double?) -> String { n == nil ? "–" : "\(fmtZahl(n)) €" }

private func gleichZahl(_ a: Double?, _ b: Double?, toleranz: Double = 0.005) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case (let x?, let y?): return abs(x - y) <= toleranz
    default: return false
    }
}

private let textfelder: Set<String> = ["titel", "name", "beschreibung"]

private func standText(_ v: Any?) -> String? {
    if let s = v as? String { return s }
    if v is NSNull { return nil }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}

private func standZahl(_ v: Any?) -> Double? {
    if v is NSNull { return nil }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

/// Wurde ein Feld seit dem Import vom Nutzer verändert? (Stand fehlt → nein)
private func abweichendVomStand(_ stand: ImportStand?, _ werte: [(String, Any?)]) -> Bool {
    guard let stand else { return false }
    return werte.contains { k, v in
        guard let s = stand[k] else { return false }
        if textfelder.contains(k) {
            return importKey(standText(s)) != importKey(v as? String)
        }
        let vIstZahl = v is Int || v is Double
        let sIstZahl = s is NSNumber
        if vIstZahl || sIstZahl {
            let vz: Double? = (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap { Double($0) }
            return !gleichZahl(standZahl(s), vz)
        }
        return String((standText(s) ?? "").prefix(10)) != String(((v as? String) ?? "").prefix(10))
    }
}

// MARK: - Hauptfunktion

func gleicheAb(_ plan: ImportPlan, _ planung: TerminPlanung, _ bestand: PlanBestand, heute: String) -> [AbgleichEintrag] {
    var out: [AbgleichEintrag] = []

    func neuEintrag(_ schluessel: String, _ liste: PlanListe, _ id: String, _ titel: String) -> AbgleichEintrag {
        AbgleichEintrag(schluessel: schluessel, liste: liste, art: .neu, neuID: id, altID: nil, titel: titel, altTitel: nil,
                        felder: [], geschuetzt: nil, selbstGeaendert: false, unsicher: false, aktiv: true)
    }
    func entfaelltEintrag(_ schluessel: String, _ liste: PlanListe, _ altID: String, _ titel: String, _ geschuetzt: String?) -> AbgleichEintrag {
        AbgleichEintrag(schluessel: schluessel, liste: liste, art: .entfaellt, neuID: nil, altID: altID, titel: titel, altTitel: nil,
                        felder: [], geschuetzt: geschuetzt, selbstGeaendert: false, unsicher: false, aktiv: false)
    }

    // Termine
    let neuT = plan.termine.filter { $0.aktiv && planung.termine[$0.ref] != nil }
    let zuT = ordneZu(neuT, bestand.termine, { $0.titel }, { $0.titel })
    var belegtT = Set<String>()
    for (i, t) in neuT.enumerated() {
        guard let gt = planung.termine[t.ref] else { continue }
        guard let z = zuT[i] else {
            out.append(neuEintrag("t:\(t.ref)", .termine, t.ref, t.titel))
            continue
        }
        let a = bestand.termine[z.altIdx]
        belegtT.insert(a.id)
        let geschuetzt: String?
        if a.status == "abgeschlossen" { geschuetzt = "erledigt" }
        else if a.status == "abgesagt" { geschuetzt = "abgesagt" }
        else if String(a.datum.prefix(10)) <= heute { geschuetzt = "bereits begonnen" }
        else { geschuetzt = nil }
        var felder: [Feldaenderung] = []
        if t.dauerTage != a.dauerTage {
            felder.append(Feldaenderung(feld: "dauer_tage", label: "Dauer", alt: "\(a.dauerTage) Tg.", neu: "\(t.dauerTage) Tg."))
        }
        if gt.start != String(a.datum.prefix(10)) {
            felder.append(Feldaenderung(feld: "datum", label: "Start", alt: formatDatum(String(a.datum.prefix(10))), neu: formatDatum(gt.start)))
        }
        let selbst = abweichendVomStand(a.importStand, [("titel", a.titel), ("datum", a.datum), ("dauer_tage", a.dauerTage)])
        out.append(AbgleichEintrag(
            schluessel: "t:\(t.ref)", liste: .termine, art: felder.isEmpty ? .gleich : .geaendert, neuID: t.ref, altID: a.id,
            titel: t.titel, altTitel: a.titel, felder: felder, geschuetzt: geschuetzt, selbstGeaendert: selbst,
            unsicher: z.score < sicher, aktiv: !felder.isEmpty && geschuetzt == nil && !selbst
        ))
    }
    for a in bestand.termine where !belegtT.contains(a.id) {
        let geschuetzt: String?
        if a.status == "abgeschlossen" { geschuetzt = "erledigt" }
        else if String(a.datum.prefix(10)) <= heute { geschuetzt = "bereits begonnen" }
        else { geschuetzt = nil }
        out.append(entfaelltEintrag("t:alt:\(a.id)", .termine, a.id, a.titel, geschuetzt))
    }

    // Kosten
    let neuK = plan.kosten.filter(\.aktiv)
    let zuK = ordneZu(neuK, bestand.kosten, { $0.beschreibung }, { $0.beschreibung })
    var belegtK = Set<String>()
    func kostenSchutz(_ a: AltKosten) -> String? { a.status != nil && a.status != "offen" ? a.status : nil }
    for (i, k) in neuK.enumerated() {
        guard let z = zuK[i] else {
            out.append(neuEintrag("k:\(k.id)", .kosten, k.id, k.beschreibung))
            continue
        }
        let a = bestand.kosten[z.altIdx]
        belegtK.insert(a.id)
        let geschuetzt = kostenSchutz(a)
        let felder = gleichZahl(k.betrag, a.betrag, toleranz: 0.5)
            ? [] : [Feldaenderung(feld: "betrag", label: "Betrag", alt: fmtEuro(a.betrag), neu: fmtEuro(k.betrag))]
        let selbst = abweichendVomStand(a.importStand, [("beschreibung", a.beschreibung), ("betrag", a.betrag)])
        out.append(AbgleichEintrag(
            schluessel: "k:\(k.id)", liste: .kosten, art: felder.isEmpty ? .gleich : .geaendert, neuID: k.id, altID: a.id,
            titel: k.beschreibung, altTitel: a.beschreibung, felder: felder, geschuetzt: geschuetzt, selbstGeaendert: selbst,
            unsicher: z.score < sicher, aktiv: !felder.isEmpty && geschuetzt == nil && !selbst
        ))
    }
    for a in bestand.kosten where !belegtK.contains(a.id) {
        out.append(entfaelltEintrag("k:alt:\(a.id)", .kosten, a.id, a.beschreibung, kostenSchutz(a)))
    }

    // Material
    let neuM = plan.material.filter(\.aktiv)
    let zuM = ordneZu(neuM, bestand.material, { $0.name }, { $0.name })
    var belegtM = Set<String>()
    func materialSchutz(_ a: AltMaterial) -> String? { a.status != nil && a.status != "geplant" ? a.status : nil }
    for (i, m) in neuM.enumerated() {
        guard let z = zuM[i] else {
            out.append(neuEintrag("m:\(m.id)", .material, m.id, m.name))
            continue
        }
        let a = bestand.material[z.altIdx]
        belegtM.insert(a.id)
        let geschuetzt = materialSchutz(a)
        var felder: [Feldaenderung] = []
        if !gleichZahl(m.menge, a.menge) {
            felder.append(Feldaenderung(
                feld: "menge", label: "Menge",
                alt: "\(fmtZahl(a.menge)) \(a.einheit ?? "")".trimmingCharacters(in: .whitespaces),
                neu: "\(fmtZahl(m.menge)) \(m.einheit)".trimmingCharacters(in: .whitespaces)
            ))
        }
        if let preis = m.preisGeschaetzt, !gleichZahl(preis, a.preis, toleranz: 0.05) {
            felder.append(Feldaenderung(feld: "preis_geschaetzt", label: "Einzelpreis", alt: fmtEuro(a.preis), neu: fmtEuro(preis)))
        }
        let selbst = abweichendVomStand(a.importStand, [("name", a.name), ("menge", a.menge), ("preis", a.preis ?? 0.0)])
        out.append(AbgleichEintrag(
            schluessel: "m:\(m.id)", liste: .material, art: felder.isEmpty ? .gleich : .geaendert, neuID: m.id, altID: a.id,
            titel: m.name, altTitel: a.name, felder: felder, geschuetzt: geschuetzt, selbstGeaendert: selbst,
            unsicher: z.score < sicher, aktiv: !felder.isEmpty && geschuetzt == nil && !selbst
        ))
    }
    for a in bestand.material where !belegtM.contains(a.id) {
        out.append(entfaelltEintrag("m:alt:\(a.id)", .material, a.id, a.name, materialSchutz(a)))
    }

    // Aufgaben (nur neu / entfällt – Formulierungen ändern wir nicht)
    let neuA = plan.aufgaben.filter(\.aktiv)
    let zuA = ordneZu(neuA, bestand.aufgaben, { $0.titel }, { $0.titel })
    var belegtA = Set<String>()
    for (i, n) in neuA.enumerated() {
        if let z = zuA[i] {
            let a = bestand.aufgaben[z.altIdx]
            belegtA.insert(a.id)
            out.append(AbgleichEintrag(
                schluessel: "a:\(n.id)", liste: .aufgaben, art: .gleich, neuID: n.id, altID: a.id, titel: n.titel, altTitel: a.titel,
                felder: [], geschuetzt: a.done ? "erledigt" : nil, selbstGeaendert: false, unsicher: z.score < sicher, aktiv: false
            ))
        } else {
            out.append(neuEintrag("a:\(n.id)", .aufgaben, n.id, n.titel))
        }
    }
    for a in bestand.aufgaben where !belegtA.contains(a.id) {
        out.append(entfaelltEintrag("a:alt:\(a.id)", .aufgaben, a.id, a.titel, a.done ? "erledigt" : nil))
    }

    return out
}

func zaehle(_ eintraege: [AbgleichEintrag]) -> AbgleichZahlen {
    var neu = 0, geaendert = 0, gleich = 0, entfaellt = 0, gewaehlt = 0
    for e in eintraege {
        switch e.art {
        case .neu: neu += 1
        case .geaendert: geaendert += 1
        case .gleich: gleich += 1
        case .entfaellt: entfaellt += 1
        }
        if e.aktiv && e.geschuetzt == nil && e.art != .gleich { gewaehlt += 1 }
    }
    return AbgleichZahlen(neu: neu, geaendert: geaendert, gleich: gleich, entfaellt: entfaellt, gewaehlt: gewaehlt)
}

/// Übernimmt die Haken des Nutzers (geschützte Einträge bleiben unverändert).
func mitAuswahl(_ eintraege: [AbgleichEintrag], _ auswahl: [String: Bool]) -> [AbgleichEintrag] {
    eintraege.map { e in
        guard e.geschuetzt == nil, let an = auswahl[e.schluessel] else { return e }
        var kopie = e
        kopie.aktiv = an
        return kopie
    }
}

// MARK: - Payload für importiere_plan (Modus aktualisieren)

func baueUpdateDaten(
    _ plan: ImportPlan,
    _ planung: TerminPlanung,
    _ eintraege: [AbgleichEintrag],
    projektID: String,
    quelle: String = "ios"
) -> [String: Any] {
    func gewaehlt(_ e: AbgleichEintrag) -> Bool { e.aktiv && e.geschuetzt == nil }
    let gewerkeAktiv = Set(plan.gewerke.filter(\.aktiv).map(\.ref))
    let phasenAktiv = Set(plan.phasen.filter(\.aktiv).map(\.ref))
    func g(_ ref: String?) -> String? { ref.flatMap { gewerkeAktiv.contains($0) ? $0 : nil } }
    func p(_ ref: String?) -> String? { ref.flatMap { phasenAktiv.contains($0) ? $0 : nil } }

    // Neuer Plan-Ref → bestehende Termin-ID (für Abhängigkeiten auf Bestehendes)
    var refZuAlt: [String: String] = [:]
    for e in eintraege where e.liste == .termine {
        if let n = e.neuID, let a = e.altID { refZuAlt[n] = a }
    }
    let neuTerminRefs = Set(eintraege.filter { $0.liste == .termine && $0.art == .neu && gewaehlt($0) }.compactMap(\.neuID))
    func depRef(_ ref: String?) -> String? {
        guard let ref else { return nil }
        if neuTerminRefs.contains(ref) { return ref }
        return refZuAlt[ref].map { "id:\($0)" }
    }
    func nach(_ liste: PlanListe, _ art: AbgleichArt) -> [AbgleichEintrag] {
        eintraege.filter { $0.liste == liste && $0.art == art && gewaehlt($0) }
    }

    let termineNeu: [[String: Any]] = nach(.termine, .neu).compactMap { e in
        guard let t = plan.termine.first(where: { $0.ref == e.neuID }), let gt = planung.termine[t.ref] else { return nil }
        return [
            "ref": t.ref, "key": importKey(t.titel), "titel": t.titel, "datum": gt.start, "dauer_tage": t.dauerTage,
            "gewerk_ref": planNullable(g(t.gewerkRef)), "phase_ref": planNullable(p(t.phaseRef)),
            "blockiert_durch_ref": planNullable(depRef(gt.blockiertDurch)), "notiz": planNullable(t.notiz),
        ]
    }
    let kostenNeu: [[String: Any]] = nach(.kosten, .neu).compactMap { e in
        guard let k = plan.kosten.first(where: { $0.id == e.neuID }) else { return nil }
        return [
            "key": importKey(k.beschreibung), "beschreibung": k.beschreibung, "betrag": k.betrag, "kategorie": k.kategorie,
            "gewerk_ref": planNullable(g(k.gewerkRef)), "phase_ref": planNullable(p(k.phaseRef)), "notiz": planNullable(k.notiz),
        ]
    }
    let materialNeu: [[String: Any]] = nach(.material, .neu).compactMap { e in
        guard let m = plan.material.first(where: { $0.id == e.neuID }) else { return nil }
        return [
            "key": importKey(m.name), "name": m.name, "menge": m.menge, "einheit": m.einheit,
            "preis_geschaetzt": planNullable(m.preisGeschaetzt), "lieferant": planNullable(m.lieferant),
            "gewerk_ref": planNullable(g(m.gewerkRef)), "phase_ref": planNullable(p(m.phaseRef)), "notiz": planNullable(m.notiz),
        ]
    }
    let aufgabenNeu: [[String: Any]] = nach(.aufgaben, .neu).compactMap { e in
        guard let a = plan.aufgaben.first(where: { $0.id == e.neuID }) else { return nil }
        return ["key": importKey(a.titel), "titel": a.titel, "prioritaet": a.prioritaet, "faellig_am": planNullable(a.faelligAm)]
    }

    // Nur geänderte Felder mitsenden.
    let termineAendern: [[String: Any]] = nach(.termine, .geaendert).compactMap { e in
        guard let t = plan.termine.first(where: { $0.ref == e.neuID }), let gt = planung.termine[t.ref], let id = e.altID else { return nil }
        var d: [String: Any] = ["id": id]
        if e.felder.contains(where: { $0.feld == "dauer_tage" }) { d["dauer_tage"] = t.dauerTage }
        if e.felder.contains(where: { $0.feld == "datum" }) { d["datum"] = gt.start }
        return d
    }
    let kostenAendern: [[String: Any]] = nach(.kosten, .geaendert).compactMap { e in
        guard let k = plan.kosten.first(where: { $0.id == e.neuID }), let id = e.altID else { return nil }
        return ["id": id, "betrag": k.betrag]
    }
    let materialAendern: [[String: Any]] = nach(.material, .geaendert).compactMap { e in
        guard let m = plan.material.first(where: { $0.id == e.neuID }), let id = e.altID else { return nil }
        var d: [String: Any] = ["id": id]
        if e.felder.contains(where: { $0.feld == "menge" }) { d["menge"] = m.menge; d["einheit"] = m.einheit }
        if e.felder.contains(where: { $0.feld == "preis_geschaetzt" }) { d["preis_geschaetzt"] = planNullable(m.preisGeschaetzt) }
        return d
    }

    var entfernen: [String: Any] = [:]
    for l in PlanListe.allCases { entfernen[l.jsonKey] = nach(l, .entfaellt).compactMap(\.altID) }

    return [
        "ziel": ["projekt_id": projektID],
        "quelle": quelle,
        "gewerke": plan.gewerke.filter(\.aktiv).map { ["ref": $0.ref, "name": $0.name, "eigenleistung": $0.eigenleistung] as [String: Any] },
        "phasen": plan.phasen.filter(\.aktiv).map { ["ref": $0.ref, "name": $0.name] },
        "termine": termineNeu,
        "kosten": kostenNeu,
        "material": materialNeu,
        "aufgaben": aufgabenNeu,
        "aendern": [
            "termine": termineAendern, "kosten": kostenAendern, "material": materialAendern, "aufgaben": [Any](),
        ] as [String: Any],
        "entfernen": entfernen,
    ]
}
