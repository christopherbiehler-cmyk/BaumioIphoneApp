import XCTest
@testable import Baumio_

/// Ports von tests/plan-import.test.ts und tests/plan-abgleich.test.ts (gleiche Fälle, gleiche Erwartungen).
func planJSON(_ s: String) -> Any {
    // Fragmente erlauben, damit auch ein bloßer String („kein Objekt“) geprüft werden kann.
    (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])) ?? NSNull()
}

private func plan(_ s: String) -> ImportPlan { normalisierePlan(planJSON(s)) }

private func dicts(_ v: Any?) -> [[String: Any]] { (v as? [[String: Any]]) ?? [] }

final class PlanImportTests: XCTestCase {
    private let kuecheJSON = """
    {
      "ist_projektplan": true,
      "projekt": { "name": "Küche EG", "typ": "renovierung", "budget": 18000 },
      "gewerke": [
        { "ref": "e", "name": "Elektro" },
        { "ref": "s", "name": "Sanitär" },
        { "ref": "e2", "name": "elektro" },
        { "ref": "k", "name": "Küchenmontage" }
      ],
      "phasen": [],
      "termine": [
        { "ref": "a", "titel": "Altküche demontieren", "gewerk_ref": "k", "dauer_tage": 2 },
        { "ref": "b", "titel": "Elektro-Rohinstallation", "gewerk_ref": "e2", "dauer_tage": 3, "nach_refs": ["a"] },
        { "ref": "c", "titel": "Wasseranschlüsse", "gewerk_ref": "s", "dauer_tage": 1, "nach_refs": ["a"] },
        { "ref": "d", "titel": "Küche montieren", "gewerk_ref": "k", "dauer_tage": 2, "nach_refs": ["b", "c", "gibtsnicht"] }
      ],
      "kosten": [
        { "beschreibung": "Elektriker Lohn", "betrag": 1200, "kategorie": "lohn", "gewerk_ref": "e" },
        { "beschreibung": "Arbeitsplatte Quarz", "betrag": 2400, "kategorie": "material" },
        { "beschreibung": "Ungültig", "betrag": -5 }
      ],
      "material": [
        { "name": "Arbeitsplatte Quarz", "menge": 1, "einheit": "Stück", "preis_geschaetzt": 2400 },
        { "name": "Steckdosen 2-fach", "menge": 8, "einheit": "Stück", "preis_geschaetzt": 12.5, "gewerk_ref": "e" }
      ],
      "aufgaben": [ { "titel": "Angebote einholen", "prioritaet": "high" }, { "titel": "" } ],
      "offene_fragen": ["Induktion oder Gas?"]
    }
    """

    func testDatumshelferUeberspringenWochenenden() {
        XCTAssertEqual(naechsterWerktag("2027-02-06"), "2027-02-08")
        XCTAssertEqual(plusWerktage("2027-02-05", 1), "2027-02-08")
        XCTAssertEqual(plusWerktage("2027-02-01", 4), "2027-02-05")
    }

    func testDatumsangabenStrengPruefen() {
        XCTAssertNil(gueltigesDatum("2027-02-30"))
        XCTAssertNil(gueltigesDatum("morgen"))
        XCTAssertNil(gueltigesDatum("1999-12-31"))
        XCTAssertNil(gueltigesDatum("2101-01-01"))
        XCTAssertEqual(gueltigesDatum("2027-02-01"), "2027-02-01")
    }

    func testFuehrtDoppelteGewerkeZusammenUndBiegtRefsUm() {
        let p = plan(kuecheJSON)
        XCTAssertEqual(p.gewerke.map(\.name), ["Elektro", "Sanitär", "Küchenmontage"])
        let elektro = p.gewerke[0].ref
        XCTAssertEqual(p.termine[1].gewerkRef, elektro)
        XCTAssertEqual(p.material[1].gewerkRef, elektro)
    }

    func testEntferntUnbekannteAbhaengigkeitenUndUngueltigePosten() {
        let p = plan(kuecheJSON)
        XCTAssertEqual(p.termine[3].nachRefs, ["t2", "t3"])
        XCTAssertEqual(p.kosten.count, 2)
        XCTAssertEqual(p.aufgaben.count, 1)
        XCTAssertFalse(p.reihenfolgeAusListe)
    }

    func testUeberstehtMuellOhneAbsturz() {
        let leer = normalisierePlan(planJSON("\"kein objekt\""))
        XCTAssertEqual(leer.projekt.name, "Importiertes Projekt")
        XCTAssertTrue(leer.termine.isEmpty)
        let kaputt = plan(#"{ "termine": [{ "titel": "X", "dauer_tage": "viel" }], "projekt": { "typ": "villa" } }"#)
        XCTAssertEqual(kaputt.termine[0].dauerTage, 1)
        XCTAssertTrue(kaputt.termine[0].schaetzung)
        XCTAssertEqual(kaputt.projekt.typ, "sanierung")
    }

    func testLegtParalleleUndAbhaengigeTermineKorrekt() {
        let p = planeTermine(plan(kuecheJSON), startDatum: "2027-02-01") // Montag
        XCTAssertEqual(p.termine["t1"]?.start, "2027-02-01")
        XCTAssertEqual(p.termine["t1"]?.ende, "2027-02-02")
        XCTAssertEqual(p.termine["t2"]?.start, "2027-02-03")
        XCTAssertEqual(p.termine["t2"]?.ende, "2027-02-05")
        XCTAssertEqual(p.termine["t3"]?.start, "2027-02-03")
        XCTAssertEqual(p.termine["t3"]?.ende, "2027-02-03")
        // Montage wartet auf das spätere Ende (Elektro, Freitag) → Montag
        XCTAssertEqual(p.termine["t4"]?.start, "2027-02-08")
        XCTAssertEqual(p.termine["t4"]?.ende, "2027-02-09")
        XCTAssertEqual(p.termine["t4"]?.blockiertDurch, "t2")
        XCTAssertEqual(p.projektEnde, "2027-02-09")
    }

    func testReichtAbhaengigkeitenUeberAbgewaehlteTermineDurch() {
        var p = plan(kuecheJSON)
        p.termine[1].aktiv = false // Elektro raus
        let pl = planeTermine(p, startDatum: "2027-02-01")
        XCTAssertNil(pl.termine["t2"])
        XCTAssertEqual(pl.termine["t4"]?.start, "2027-02-04")
        XCTAssertEqual(pl.termine["t4"]?.blockiertDurch, "t3")
    }

    func testNutztListenreihenfolgeWennKeineAbhaengigkeitenGeliefertWurden() {
        let p = plan(#"{ "termine": [{ "titel": "A", "dauer_tage": 1 }, { "titel": "B", "dauer_tage": 1 }] }"#)
        XCTAssertTrue(p.reihenfolgeAusListe)
        let pl = planeTermine(p, startDatum: "2027-02-05") // Freitag
        XCTAssertEqual(pl.termine["t2"]?.start, "2027-02-08")
        XCTAssertEqual(pl.termine["t2"]?.blockiertDurch, "t1")
    }

    func testErkenntZyklenUndRespektiertFesteDaten() {
        let p = plan("""
        { "termine": [
          { "ref": "x", "titel": "X", "dauer_tage": 1, "nach_refs": ["y"] },
          { "ref": "y", "titel": "Y", "dauer_tage": 1, "nach_refs": ["x"] },
          { "ref": "z", "titel": "Z", "dauer_tage": 1, "datum": "2027-03-01", "nach_refs": ["x"] }
        ] }
        """)
        let pl = planeTermine(p, startDatum: "2027-02-01")
        XCTAssertTrue(pl.warnungen.contains { $0.contains("Zirkulär") })
        XCTAssertEqual(pl.termine["t3"]?.start, "2027-03-01")
    }

    func testLaesstAbgewaehlteGewerkeAusUndSetztRefsAufNull() {
        var p = plan(kuecheJSON)
        p.gewerke[1].aktiv = false // Sanitär
        let d = baueImportDaten(p, ziel: .neu, startDatum: "2027-02-01")
        XCTAssertEqual(dicts(d["gewerke"]).map { $0["name"] as? String }, ["Elektro", "Küchenmontage"])
        let termine = dicts(d["termine"])
        let t3 = termine.first { $0["ref"] as? String == "t3" }
        XCTAssertTrue(t3?["gewerk_ref"] is NSNull)
        let neu = (d["ziel"] as? [String: Any])?["neu"] as? [String: Any]
        XCTAssertEqual(neu?["end_datum"] as? String, "2027-02-09")
        XCTAssertEqual(termine.first { $0["ref"] as? String == "t4" }?["blockiert_durch_ref"] as? String, "t2")
        XCTAssertEqual(d["quelle"] as? String, "ios")
    }

    func testZaehltNeueGewerkeGegenBestehende() {
        let p = plan(kuecheJSON)
        XCTAssertEqual(neueGewerke(p, bestehend: ["elektro "]).map(\.name), ["Sanitär", "Küchenmontage"])
    }

    func testErkenntDoppelzaehlungMaterialKostenUndRechnetSummen() {
        let p = plan(kuecheJSON)
        XCTAssertEqual(moeglicheDoppelungen(p), [PlanDoppelung(materialID: "m1", kostenID: "k2")])
        XCTAssertEqual(planSummen(p), PlanSummen(kosten: 3600, material: 2500, gesamt: 6100))
    }

    func testEigenleistungWirdUebernommenUndLohnGemeldet() {
        var p = plan("""
        {
          "gewerke": [{ "ref": "s", "name": "Sanitär", "eigenleistung": true }, { "ref": "e", "name": "Elektro", "eigenleistung": false }],
          "kosten": [
            { "beschreibung": "Lohn Sanitär", "betrag": 800, "kategorie": "lohn", "gewerk_ref": "s" },
            { "beschreibung": "Lohn Elektriker", "betrag": 600, "kategorie": "lohn", "gewerk_ref": "e" },
            { "beschreibung": "Container", "betrag": 350, "kategorie": "nebenkosten", "gewerk_ref": "s" }
          ]
        }
        """)
        XCTAssertEqual(p.gewerke.map(\.eigenleistung), [true, false])
        let d = baueImportDaten(p, ziel: .neu, startDatum: "2027-02-01")
        let g1 = dicts(d["gewerke"])[0]
        XCTAssertEqual(g1["ref"] as? String, "g1")
        XCTAssertEqual(g1["name"] as? String, "Sanitär")
        XCTAssertEqual(g1["eigenleistung"] as? Bool, true)
        XCTAssertEqual(lohnBeiEigenleistung(p), ["k1"])
        p.gewerke[0].eigenleistung = false
        XCTAssertTrue(lohnBeiEigenleistung(p).isEmpty)
    }

    func testBestehendesZielSetztProjektID() {
        let d = baueImportDaten(plan(kuecheJSON), ziel: .bestehend(projektID: "p-123"), startDatum: "2027-02-01")
        XCTAssertEqual((d["ziel"] as? [String: Any])?["projekt_id"] as? String, "p-123")
        XCTAssertNotNil(d["termine"])
    }

    func testPayloadLaesstSichAlsJSONSerialisieren() throws {
        let d = baueImportDaten(plan(kuecheJSON), ziel: .neu, startDatum: "2027-02-01")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(["p_daten": d]))
        _ = try JSONSerialization.data(withJSONObject: ["p_daten": d])
    }
}

final class PlanAbgleichTests: XCTestCase {
    private let heute = "2027-01-10"

    private func stand(_ s: String) -> ImportStand? { planJSON(s) as? [String: Any] }

    private lazy var plan: ImportPlan = normalisierePlan(planJSON("""
    {
      "gewerke": [{ "ref": "f", "name": "Fliesen", "eigenleistung": true }],
      "termine": [
        { "ref": "a", "titel": "Wandfliesen verlegen", "gewerk_ref": "f", "dauer_tage": 4 },
        { "ref": "b", "titel": "Druckprobe Leitungen", "dauer_tage": 1, "nach_refs": ["a"] }
      ],
      "kosten": [{ "beschreibung": "Container Entsorgung", "betrag": 350, "kategorie": "nebenkosten" }],
      "material": [{ "name": "Wandfliesen 30x60", "menge": 20, "einheit": "m²", "preis_geschaetzt": 30 }],
      "aufgaben": [{ "titel": "Fliesen aussuchen" }, { "titel": "Elektriker anfragen" }]
    }
    """))
    private lazy var planung = planeTermine(plan, startDatum: "2027-02-01")

    private lazy var bestand = PlanBestand(
        letzterImport: "2027-01-01T10:00:00Z",
        termine: [
            AltTermin(id: "T1", titel: "Wandfliesen inkl. Akzent Dusche", datum: "2027-02-01", dauerTage: 3, status: "geplant",
                      importStand: stand(#"{"titel":"Wandfliesen inkl. Akzent Dusche","datum":"2027-02-01","dauer_tage":3}"#)),
            AltTermin(id: "T2", titel: "Alte Heizkörper demontieren", datum: "2027-01-05", dauerTage: 1, status: "geplant", importStand: nil),
            AltTermin(id: "T3", titel: "Silikonfugen ziehen", datum: "2027-03-01", dauerTage: 1, status: "geplant", importStand: nil),
        ],
        kosten: [
            AltKosten(id: "K1", beschreibung: "Container/Bigbags + Entsorgung", betrag: 300, status: "bezahlt",
                      importStand: stand(#"{"beschreibung":"Container/Bigbags + Entsorgung","betrag":300}"#)),
        ],
        material: [
            AltMaterial(id: "M1", name: "Wandfliesen 30x60 grau", menge: 18, einheit: "m²", preis: 30, status: "geplant",
                        importStand: stand(#"{"name":"Wandfliesen 30x60 grau","menge":15,"preis":30}"#)),
        ],
        aufgaben: [AltAufgabe(id: "A1", titel: "Fliesen aussuchen", done: true, importStand: nil)]
    )
    private lazy var e = gleicheAb(plan, planung, bestand, heute: heute)
    private func finde(_ s: String) -> AbgleichEintrag { e.first { $0.schluessel == s }! }

    func testAehnlichkeitErkenntUmformulierungen() {
        XCTAssertGreaterThanOrEqual(aehnlichkeit("Wandfliesen inkl. Akzent Dusche", "Wandfliesen verlegen"), 0.5)
        XCTAssertEqual(aehnlichkeit("Fliesen aussuchen", "Elektriker anfragen"), 0)
        XCTAssertGreaterThanOrEqual(aehnlichkeit("Container/Bigbags + Entsorgung", "Container Entsorgung"), 0.5)
        XCTAssertEqual(importKey("Wärmepumpe für Küche!"), "waermepumpe fuer kueche")
    }

    func testUmformulierteTermineZuordnenUndDauerErkennen() {
        let t = finde("t:t1")
        XCTAssertEqual(t.art, .geaendert)
        XCTAssertEqual(t.altID, "T1")
        XCTAssertEqual(t.felder.map(\.feld), ["dauer_tage"])
        XCTAssertEqual(t.felder.first?.alt, "3 Tg.")
        XCTAssertEqual(t.felder.first?.neu, "4 Tg.")
        XCTAssertTrue(t.aktiv)
        XCTAssertEqual(finde("t:t2").art, .neu)
    }

    func testEntfallenesNieVorausgewaehltVergangenesGeschuetzt() {
        let silikon = finde("t:alt:T3")
        XCTAssertEqual(silikon.art, .entfaellt)
        XCTAssertFalse(silikon.aktiv)
        XCTAssertEqual(finde("t:alt:T2").geschuetzt, "bereits begonnen")
    }

    func testBezahlteKostenGeschuetztEigeneAenderungenErkannt() {
        XCTAssertEqual(finde("k:k1").geschuetzt, "bezahlt")
        let m = finde("m:m1")
        XCTAssertEqual(m.art, .geaendert)
        XCTAssertTrue(m.selbstGeaendert)
        XCTAssertFalse(m.aktiv)
    }

    func testAufgabenErledigteBleibenNeueKommenDazu() {
        XCTAssertEqual(finde("a:a1").art, .gleich)
        XCTAssertEqual(finde("a:a1").geschuetzt, "erledigt")
        XCTAssertEqual(finde("a:a2").art, .neu)
    }

    func testUpdatePayloadMitAbhaengigkeitAufBestehendes() {
        let d = baueUpdateDaten(plan, planung, e, projektID: "P1")
        let aendern = d["aendern"] as? [String: Any]
        let aendernTermine = dicts(aendern?["termine"])
        XCTAssertEqual(aendernTermine.count, 1)
        XCTAssertEqual(aendernTermine[0]["id"] as? String, "T1")
        XCTAssertEqual(aendernTermine[0]["dauer_tage"] as? Int, 4)
        XCTAssertNil(aendernTermine[0]["datum"])
        let termine = dicts(d["termine"])
        XCTAssertEqual(termine.count, 1)
        XCTAssertEqual(termine[0]["blockiert_durch_ref"] as? String, "id:T1")
        XCTAssertEqual(termine[0]["key"] as? String, "druckprobe leitungen")
        XCTAssertEqual(dicts(d["kosten"]).count, 0)
        XCTAssertEqual(dicts(d["material"]).count, 0)
        XCTAssertEqual(dicts(aendern?["material"]).count, 0)
        XCTAssertEqual(dicts(aendern?["kosten"]).count, 0)
        let entfernen = d["entfernen"] as? [String: Any]
        XCTAssertEqual((entfernen?["termine"] as? [String])?.count, 0)
        XCTAssertEqual(dicts(d["aufgaben"]).map { $0["titel"] as? String }, ["Elektriker anfragen"])
        XCTAssertEqual(d["quelle"] as? String, "ios")
        XCTAssertEqual(zaehle(e).entfaellt, 2)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(["p_daten": d]))
    }

    func testAuswahlUebernimmtHakenAberNichtBeiGeschuetztem() {
        let mit = mitAuswahl(e, ["t:alt:T3": true, "k:k1": true])
        XCTAssertTrue(mit.first { $0.schluessel == "t:alt:T3" }!.aktiv)
        XCTAssertFalse(mit.first { $0.schluessel == "k:k1" }!.aktiv)
        let d = baueUpdateDaten(plan, planung, mit, projektID: "P1")
        XCTAssertEqual((d["entfernen"] as? [String: Any])?["termine"] as? [String], ["T3"])
    }
}
