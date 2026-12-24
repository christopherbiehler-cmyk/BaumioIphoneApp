import XCTest
@testable import Baumio_

/// Port der Web-Tests tests/bauplan-check.test.ts (gleiche Fälle, gleiche Erwartungen).
final class BauplanCheckTests: XCTestCase {
    private func regel(
        _ id: String, _ art: String, titel: String? = nil,
        vor: [String] = [], nach: [String] = [], fehlt: [String] = [], ausschluss: [String] = [],
        mengeAus: [String] = [], wertMin: Double? = nil, wertMax: Double? = nil,
        eigenleistungFaktor: Double = 1, schwere: String = "warnung", vorschlag: String? = nil, geprueft: Bool = true
    ) -> Richtwert {
        Richtwert(
            id: id, art: art, titel: titel ?? id, vor: vor, nach: nach, fehlt: fehlt, ausschluss: ausschluss,
            mengeAus: mengeAus, wertMin: wertMin, wertMax: wertMax, eigenleistungFaktor: eigenleistungFaktor,
            schwere: schwere, vorschlag: vorschlag, geprueft: geprueft
        )
    }

    private let regeln: [Richtwert] = [
        Richtwert(id: "estrich-zement", art: "wartezeit", titel: "Zementestrich bis zur Belegreife",
                  vor: ["estrich"], nach: ["fliese", "parkett", "abdicht"],
                  ausschluss: ["fliessestrich", "anhydrit", "cm-messung"],
                  wertMin: 28, wertMax: 42, vorschlag: "Trocknung Zementestrich"),
        Richtwert(id: "estrich-cs", art: "wartezeit", titel: "estrich-cs",
                  vor: ["fliessestrich", "anhydrit"], nach: ["fliese", "parkett"], wertMin: 14),
        Richtwert(id: "fliesen-verfugen", art: "wartezeit", titel: "fliesen-verfugen",
                  vor: ["fliese"], nach: ["verfug"], ausschluss: ["silikon", "abschlag"], wertMin: 1, schwere: "hinweis"),
        Richtwert(id: "roh-vor-zu", art: "reihenfolge", titel: "roh-vor-zu",
                  vor: ["rohinstallation", "installation"], nach: ["beplank", "putz", "fliese"],
                  ausschluss: ["end", "fein", "montage"]),
        Richtwert(id: "fehlt-cm", art: "fehlt", titel: "CM-Messung vor Bodenbelag",
                  vor: ["estrich"], nach: ["fliese", "parkett"],
                  fehlt: ["cm-messung", "cm messung"], vorschlag: "CM-Messung Estrich"),
        Richtwert(id: "fehlt-druckprobe", art: "fehlt", titel: "Druckprobe vor dem Verschließen",
                  vor: ["wasserleitung", "rohinstallation"], nach: ["beplank", "fliese"],
                  fehlt: ["druckprobe"], vorschlag: "Druckprobe Wasserleitung"),
        Richtwert(id: "leistung-fliesen", art: "leistung", titel: "Fliesen verlegen",
                  vor: ["fliese"], ausschluss: ["verfug", "silikon", "abschlag"], mengeAus: ["fliese"],
                  wertMin: 10, wertMax: 20, eigenleistungFaktor: 3, schwere: "hinweis"),
        Richtwert(id: "kosten-fliesen", art: "kosten", titel: "Fliesen verlegen (Lohn)",
                  vor: ["fliese"], ausschluss: ["material"], mengeAus: ["fliese"], wertMin: 35, wertMax: 80, schwere: "hinweis"),
    ]

    private func t(_ ref: String, _ titel: String, _ start: String, _ ende: String, eigenleistung: Bool = false) -> CheckTermin {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        let a = f.date(from: start)!
        let b = f.date(from: ende)!
        let tage = Int((b.timeIntervalSince(a) / 86_400.0).rounded()) + 1
        return CheckTermin(ref: ref, titel: titel, start: start, ende: ende, dauerTage: tage, eigenleistung: eigenleistung)
    }

    func testFehlendeEstrichTrocknungMitVorschlag() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("e", "Zementestrich einbringen", "2027-02-01", "2027-02-02"),
            t("f", "Bodenfliesen verlegen", "2027-02-08", "2027-02-09"),
        ], material: [], kosten: [], pro: false)
        let w = b.first { $0.regelID == "estrich-zement" }!
        XCTAssertTrue(w.text.contains("nur 6 Tage"))
        XCTAssertEqual(w.vorschlag, Vorschlag(art: "wartezeit", titel: "Trocknung Zementestrich", tage: 28, vorRef: "e", nachRef: "f"))
    }

    func testUnterscheidetFliessestrichUndZementestrich() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("e", "Fließestrich (Anhydrit)", "2027-02-01", "2027-02-01"),
            t("f", "Fliesen Boden", "2027-02-20", "2027-02-22"),
        ], material: [], kosten: [], pro: false)
        XCTAssertFalse(b.contains { $0.regelID == "estrich-zement" })
        XCTAssertFalse(b.contains { $0.regelID == "estrich-cs" })
    }

    func testVerwechseltFliesenVerfugenNichtMitFliesenVerlegen() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("a", "Wandfliesen verlegen", "2027-03-01", "2027-03-02"),
            t("b", "Fliesen verfugen", "2027-03-03", "2027-03-03"),
        ], material: [], kosten: [], pro: false)
        XCTAssertFalse(b.contains { $0.regelID == "fliesen-verfugen" })
    }

    func testMeldetVerfugenAmSelbenTag() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("a", "Wandfliesen verlegen", "2027-03-01", "2027-03-02"),
            t("b", "Fliesen verfugen", "2027-03-02", "2027-03-02"),
        ], material: [], kosten: [], pro: false)
        XCTAssertEqual(b.first { $0.regelID == "fliesen-verfugen" }?.schwere, "hinweis")
    }

    func testRueckbauFliesenIstKeineNeueArbeitPraxisfallBad() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("a", "Rückbau Fliesen, Wanne, WC + Entsorgung", "2028-02-02", "2028-02-02"),
            t("r", "Rohinstallation Sanitär", "2028-02-03", "2028-02-04"),
            t("v", "Vorwand beplanken", "2028-02-07", "2028-02-08"),
        ], material: [], kosten: [], pro: false)
        XCTAssertFalse(b.contains { $0.regelID == "roh-vor-zu" })
    }

    func testErkenntVerschliessenVorEndeDerRohinstallation() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("r", "Elektro Rohinstallation", "2027-02-01", "2027-02-05"),
            t("v", "Vorwand beplanken", "2027-02-04", "2027-02-05"),
            t("m", "Elektro Endmontage", "2027-03-01", "2027-03-01"),
        ], material: [], kosten: [], pro: false)
        let r = b.filter { $0.regelID == "roh-vor-zu" }
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.terminRefs, ["r", "v"])
    }

    func testSchlaegtCmMessungVorAberNichtWennGeplant() {
        let ohne = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("e", "Estrich", "2027-01-04", "2027-01-04"),
            t("f", "Fliesen", "2027-03-01", "2027-03-03"),
        ], material: [], kosten: [], pro: false)
        XCTAssertEqual(ohne.first { $0.regelID == "fehlt-cm" }?.vorschlag, Vorschlag(art: "aufgabe", titel: "CM-Messung Estrich"))
        let mit = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("e", "Estrich", "2027-01-04", "2027-01-04"),
            t("c", "CM-Messung", "2027-02-15", "2027-02-15"),
            t("f", "Fliesen", "2027-03-01", "2027-03-03"),
        ], material: [], kosten: [], pro: false)
        XCTAssertFalse(mit.contains { $0.regelID == "fehlt-cm" })
    }

    func testMeldetFehlendeDruckprobeVorDemVerschliessen() {
        let b = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("w", "Wasserleitung verlegen", "2027-02-01", "2027-02-02"),
            t("v", "Vorwand beplanken", "2027-02-03", "2027-02-04"),
        ], material: [], kosten: [], pro: false)
        let befund = b.first { $0.regelID == "fehlt-druckprobe" }!
        XCTAssertEqual(befund.text, "Im Plan fehlt: Druckprobe vor dem Verschließen.")
        XCTAssertEqual(befund.vorschlag, Vorschlag(art: "aufgabe", titel: "Druckprobe Wasserleitung"))
    }

    func testMeldetZuKnappeDauerBeimProfiUndAkzeptiertEigenleistungMitFaktor() {
        let profi = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("f", "Fliesen verlegen", "2027-03-01", "2027-03-01"),
        ], material: [CheckMaterial(name: "Bodenfliesen", menge: 40, einheit: "m2")], kosten: [], pro: true)
        XCTAssertTrue(profi.first { $0.regelID == "leistung-fliesen" }!.text.contains("zu knapp"))
        let eigen = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [
            t("f", "Fliesen verlegen", "2027-03-01", "2027-03-04", eigenleistung: true),
        ], material: [CheckMaterial(name: "Wandfliesen 30x60", menge: 18, einheit: "m²")], kosten: [], pro: true)
        XCTAssertFalse(eigen.contains { $0.regelID == "leistung-fliesen" })
    }

    func testMeldetAuffaelligeKostenNurMitPro() {
        let material = [CheckMaterial(name: "Wandfliesen 30x60", menge: 18, einheit: "m²")]
        let kosten = [CheckKosten(id: "k1", beschreibung: "Fliesenleger Lohn", betrag: 300, kategorie: "lohn", gewerk: nil)]
        let pro = BauplanCheck.pruefeBauplan(regeln: regeln, termine: [], material: material, kosten: kosten, pro: true)
        XCTAssertTrue(pro.first { $0.regelID == "kosten-fliesen" }!.text.contains("günstig"))
        XCTAssertTrue(BauplanCheck.pruefeBauplan(regeln: regeln, termine: [], material: material, kosten: kosten, pro: false).isEmpty)
    }

    func testPreisfaktorSkaliertKostenRichtwerte() {
        let material = [CheckMaterial(name: "Wandfliesen 30x60", menge: 10, einheit: "m²")]
        func pruefe(_ betrag: Double, _ faktor: Double?) -> [Befund] {
            let kosten = [CheckKosten(id: "k1", beschreibung: "Fliesenleger Lohn", betrag: betrag, kategorie: "lohn", gewerk: nil)]
            if let faktor {
                return BauplanCheck.pruefeBauplan(regeln: regeln, termine: [], material: material, kosten: kosten, pro: true, preisfaktor: faktor)
            }
            return BauplanCheck.pruefeBauplan(regeln: regeln, termine: [], material: material, kosten: kosten, pro: true)
        }
        // 130 €/m² > 80 · 1,5 = 120 → ohne Faktor ein Befund, mit 1,3 (104 · 1,5 = 156) keiner.
        XCTAssertEqual(pruefe(1300, nil).filter { $0.regelID == "kosten-fliesen" }.count, 1)
        XCTAssertTrue(pruefe(1300, 1.3).filter { $0.regelID == "kosten-fliesen" }.isEmpty)
        // 200 €/m² bleibt auch mit 1,15 auffällig und nennt den regionalen Aufschlag.
        let teuer = pruefe(2000, 1.15).first { $0.regelID == "kosten-fliesen" }
        XCTAssertTrue(teuer?.text.contains("regional +15 %") == true)
        XCTAssertFalse(pruefe(2000, nil).first { $0.regelID == "kosten-fliesen" }!.text.contains("regional"))
    }

    func testEntwuerfeNurFuerAdmins() {
        let r = [regeln[0], Richtwert(id: "estrich-cs", art: "wartezeit", titel: "estrich-cs", geprueft: false)]
        XCTAssertEqual(BauplanCheck.sichtbareRegeln(r, admin: false).count, 1)
        XCTAssertEqual(BauplanCheck.sichtbareRegeln(r, admin: true).count, 2)
    }

    func testRechnetKalendertageInArbeitstageUm() {
        XCTAssertEqual(BauplanCheck.kalenderZuArbeitstage(28), 20)
        XCTAssertEqual(BauplanCheck.kalenderZuArbeitstage(1), 1)
    }
}
