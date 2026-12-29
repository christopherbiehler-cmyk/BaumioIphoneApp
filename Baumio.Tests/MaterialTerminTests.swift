import XCTest
@testable import Baumio_

final class MaterialTerminTests: XCTestCase {
    private let schrittID = UUID()
    private let aufmassID = UUID()
    private let gewerkID = UUID()
    private let phaseID = UUID()

    /// Schritt am Montag, 15.02.2027, 3 Tage.
    private func schritt(titel: String = "Rohinstallation Sanitär", datum: String? = "2027-02-15", dauer: Int = 3) -> TerminSchritt {
        TerminSchritt(id: schrittID, title: titel, date: datum, dauerTage: dauer)
    }

    private func vorwand(status: String = "geplant", zugeordnet: Bool = true) -> TerminMaterial {
        TerminMaterial(id: UUID(), name: "Vorwandelement", status: status,
                       appointmentID: zugeordnet ? schrittID : nil, leadTimeDays: 10)
    }

    private func termin(_ m: TerminMaterial, heute: String, schritte: [TerminSchritt]? = nil) -> MaterialTermin {
        MaterialTerminRechner.termin(m, schritte: schritte ?? [schritt()], heute: heute)
    }

    func testBedarfUndBestelltermin() {
        let t = termin(vorwand(), heute: "2027-01-04")
        XCTAssertEqual(t.bedarf, "2027-02-11")
        XCTAssertEqual(t.bestellenBis, "2027-01-28")
        XCTAssertEqual(t.lage, .spaeter)
        XCTAssertEqual(t.quelle, .schritt)
        XCTAssertFalse(t.lieferzeitIstRichtwert)
    }

    func testBaldUndUeberfaellig() {
        XCTAssertEqual(termin(vorwand(), heute: "2027-01-28").lage, .bald)
        XCTAssertEqual(termin(vorwand(), heute: "2027-01-29").lage, .bestellenUeberfaellig)
        // Genau 14 Kalendertage vorher ist noch „bald“, 15 noch „später“.
        XCTAssertEqual(termin(vorwand(), heute: "2027-01-14").lage, .bald)
        XCTAssertEqual(termin(vorwand(), heute: "2027-01-13").lage, .spaeter)
    }

    func testOhneZuordnungOhneTermin() {
        XCTAssertEqual(termin(vorwand(zugeordnet: false), heute: "2027-01-04").lage, .ohneTermin)
    }

    func testBestelltMitSpaeterLieferung() {
        var m = vorwand(status: "bestellt")
        m.deliveryDate = "2027-02-12"
        XCTAssertEqual(termin(m, heute: "2027-01-04").lage, .lieferungSpaet)
        m.deliveryDate = "2027-02-11"
        XCTAssertEqual(termin(m, heute: "2027-01-04").lage, .bestellt)
        m.deliveryDate = "2027-01-03"
        XCTAssertEqual(termin(m, heute: "2027-01-04").lage, .lieferungUeberfaellig)
        // Ohne Liefertermin: überfällig erst, wenn der Bedarf vorbei ist.
        m.deliveryDate = nil
        XCTAssertEqual(termin(m, heute: "2027-02-10").lage, .bestellt)
        XCTAssertEqual(termin(m, heute: "2027-02-12").lage, .lieferungUeberfaellig)
    }

    func testGeliefertUndVerbautSindDa() {
        XCTAssertEqual(termin(vorwand(status: "geliefert"), heute: "2030-01-01").lage, .da)
        XCTAssertEqual(termin(vorwand(status: "verbaut"), heute: "2030-01-01").lage, .da)
    }

    func testFestesDatumOhnePuffer() {
        var m = vorwand(zugeordnet: false)
        m.neededDate = "2027-03-01"
        let t = termin(m, heute: "2027-01-04")
        XCTAssertEqual(t.bedarf, "2027-03-01")
        XCTAssertEqual(t.quelle, .fest)
    }

    func testPufferWirdBeruecksichtigt() {
        var m = vorwand()
        m.bufferDays = 0
        XCTAssertEqual(termin(m, heute: "2027-01-04").bedarf, "2027-02-15")
    }

    func testBauphaseAlsFallbackNimmtFruehestenNutzbarenSchritt() {
        var spaeter = schritt(titel: "Spät", datum: "2027-03-01")
        spaeter.id = UUID()
        spaeter.phaseID = phaseID
        var frueh = schritt(titel: "Früh", datum: "2027-02-22")
        frueh.id = UUID()
        frueh.phaseID = phaseID
        var abgesagt = schritt(titel: "Abgesagt", datum: "2027-02-01")
        abgesagt.id = UUID()
        abgesagt.phaseID = phaseID
        abgesagt.abgesagt = true
        var m = vorwand(zugeordnet: false)
        m.phaseID = phaseID
        let t = termin(m, heute: "2027-01-04", schritte: [spaeter, abgesagt, frueh])
        XCTAssertEqual(t.quelle, .phase)
        XCTAssertEqual(t.schritt?.title, "Früh")
        XCTAssertEqual(t.bedarf, "2027-02-18")
    }

    func testAbgesagterSchrittZaehltNichtAlsZuordnung() {
        var s = schritt()
        s.abgesagt = true
        XCTAssertEqual(termin(vorwand(), heute: "2027-01-04", schritte: [s]).lage, .ohneTermin)
    }

    func testBestellbarErstNachSchrittUndKonflikt() {
        // Aufmaß Mo 18.01., 2 Tage → Ende Di 19.01. → bestellbar ab Mi 20.01.
        let aufmass = TerminSchritt(id: aufmassID, title: "Aufmaß", date: "2027-01-18", dauerTage: 2)
        var m = vorwand()
        m.orderAfterAppointmentID = aufmassID
        var t = termin(m, heute: "2027-01-04", schritte: [schritt(), aufmass])
        XCTAssertEqual(t.bestellbarAb, "2027-01-20")
        XCTAssertEqual(t.lage, .spaeter)

        // Aufmaß nach dem spätesten Bestelltermin (28.01.) → Konflikt.
        let spaetAufmass = TerminSchritt(id: aufmassID, title: "Aufmaß", date: "2027-02-01", dauerTage: 1)
        t = termin(m, heute: "2027-01-04", schritte: [schritt(), spaetAufmass])
        XCTAssertEqual(t.lage, .konflikt)
        XCTAssertTrue(t.istDringend)
    }

    func testSchrittEndeRechnetArbeitstage() {
        // Fr 12.02. + 2 Tage Dauer → Montag 15.02.
        let s = TerminSchritt(id: UUID(), title: "x", date: "2027-02-12", dauerTage: 2)
        XCTAssertEqual(MaterialTerminRechner.schrittEnde(s), "2027-02-15")
        let eintaegig = TerminSchritt(id: UUID(), title: "x", date: "2027-02-12", dauerTage: 0)
        XCTAssertEqual(MaterialTerminRechner.schrittEnde(eintaegig), "2027-02-12")
    }

    func testWerktageUeberJahresgrenze() {
        XCTAssertEqual(MaterialTerminRechner.werktageVerschieben("2027-01-04", -1), "2027-01-01")
        XCTAssertEqual(MaterialTerminRechner.werktageVerschieben("2027-01-04", -2), "2026-12-31")
        XCTAssertEqual(MaterialTerminRechner.werktageVerschieben("2027-01-04", 0), "2027-01-04")
        XCTAssertEqual(MaterialTerminRechner.plusTage("2027-02-28", 1), "2027-03-01")
    }

    // MARK: Richtwerte

    func testLieferzeitRichtwerte() {
        let r = MaterialTerminRechner.lieferzeitRichtwert
        XCTAssertEqual(r("Duschabtrennung Glas"), 20)
        XCTAssertEqual(r("Haustür"), 40)
        XCTAssertEqual(r("Silikon"), 5)
        XCTAssertEqual(r("Fensterbank"), 5)
        XCTAssertEqual(r("FENSTER Kunststoff"), 40)
        XCTAssertEqual(r("Innentuer weiß"), 25)
        XCTAssertEqual(r("Wärmepumpe"), 30)
        XCTAssertEqual(r("Heizkörper"), 10)
        XCTAssertEqual(r("Vorwandelement"), 5)
        XCTAssertEqual(r("WC Keramik"), 10)
        XCTAssertEqual(r("Parkett Eiche"), 10)
    }

    // MARK: Texte

    func testAmpelTexte() {
        let t = termin(vorwand(), heute: "2027-01-28")
        XCTAssertEqual(MaterialTerminRechner.ampel(t, orderer: nil).text, "Bestellen bis 28.01.")
        XCTAssertEqual(MaterialTerminRechner.ampel(t, orderer: "handwerker").text, "Beim Handwerker nachfragen bis 28.01.")
        let spaet = termin(vorwand(), heute: "2027-01-29")
        XCTAssertEqual(MaterialTerminRechner.ampel(spaet, orderer: nil).text, "Bestellen: überfällig seit 28.01.")
        XCTAssertEqual(MaterialTerminRechner.ampel(spaet, orderer: nil).farbe, .rot)
        XCTAssertEqual(MaterialTerminRechner.ampel(termin(vorwand(), heute: "2027-01-04"), orderer: nil).text, "Gebraucht am 11.02.")
        XCTAssertEqual(MaterialTerminRechner.ampel(termin(vorwand(status: "geliefert"), heute: "2027-01-04"), orderer: nil).text, "Material da")
        XCTAssertEqual(MaterialTerminRechner.ampel(termin(vorwand(status: "bestellt"), heute: "2027-01-04"), orderer: nil).text, "Bestellt · gebraucht am 11.02.")
    }

    func testGrobeAmpel() {
        XCTAssertEqual(MaterialTerminRechner.grobeAmpel(termin(vorwand(), heute: "2027-01-29")).text, "Termin kritisch")
        XCTAssertEqual(MaterialTerminRechner.grobeAmpel(termin(vorwand(), heute: "2027-01-28")).text, "Bald fällig")
        XCTAssertEqual(MaterialTerminRechner.grobeAmpel(termin(vorwand(), heute: "2027-01-04")).text, "Im Plan")
    }

    // MARK: Vorschläge

    func testVorschlagVorwandelementZuRohinstallation() {
        let m = vorwand(zugeordnet: false)
        let v = MaterialTerminRechner.vorschlaege([m], schritte: [schritt()])
        XCTAssertEqual(v, [MaterialVorschlag(materialID: m.id, schrittID: schrittID)])
    }

    func testVorschlagNurOhneZuordnungUndNichtGeliefert() {
        XCTAssertTrue(MaterialTerminRechner.vorschlaege([vorwand(zugeordnet: true)], schritte: [schritt()]).isEmpty)
        XCTAssertTrue(MaterialTerminRechner.vorschlaege([vorwand(status: "geliefert", zugeordnet: false)], schritte: [schritt()]).isEmpty)
        var fest = vorwand(zugeordnet: false)
        fest.neededDate = "2027-03-01"
        XCTAssertTrue(MaterialTerminRechner.vorschlaege([fest], schritte: [schritt()]).isEmpty)
        var fertig = schritt()
        fertig.abgeschlossen = true
        XCTAssertTrue(MaterialTerminRechner.vorschlaege([vorwand(zugeordnet: false)], schritte: [fertig]).isEmpty)
    }

    func testVorschlagBrauchtMindestensDreiPunkte() {
        var m = vorwand(zugeordnet: false)
        m.name = "Schrauben"
        m.tradeID = gewerkID
        var s = schritt(titel: "Irgendwas")
        s.tradeID = gewerkID
        // Gewerk (2) + einziger Schritt (1) = 3 → Vorschlag.
        XCTAssertEqual(MaterialTerminRechner.vorschlaege([m], schritte: [s]).count, 1)
        // Zwei Schritte des Gewerks: nur 2 Punkte.
        var zweiter = s
        zweiter.id = UUID()
        XCTAssertTrue(MaterialTerminRechner.vorschlaege([m], schritte: [s, zweiter]).isEmpty)
        // Mit gleicher Phase wieder 3 – bei Gleichstand gewinnt der frühere.
        m.phaseID = phaseID
        var frueh = s
        frueh.id = UUID()
        frueh.date = "2027-02-01"
        frueh.phaseID = phaseID
        zweiter.phaseID = phaseID
        zweiter.date = "2027-03-01"
        XCTAssertEqual(MaterialTerminRechner.vorschlaege([m], schritte: [zweiter, frueh]).first?.schrittID, frueh.id)
    }

    // MARK: Erinnerungen

    func testErinnerungenAmVortagUndAmTag() {
        let m = vorwand()
        let t = termin(m, heute: "2027-01-04")
        let e = MaterialTerminRechner.erinnerungen(m, termin: t)
        XCTAssertEqual(e.map(\.tag), ["2027-01-27", "2027-01-28"])
        XCTAssertEqual(e.map(\.titel), ["Morgen: Bestellen", "Heute: Bestellen"])
        XCTAssertEqual(e.first?.text, "Vorwandelement – gebraucht am 11.02.")
        var handwerker = m
        handwerker.orderer = "handwerker"
        XCTAssertEqual(MaterialTerminRechner.erinnerungen(handwerker, termin: t).last?.titel, "Heute: Beim Handwerker nachfragen")
    }

    func testKeineErinnerungenFuerBestelltOhneTermin() {
        let bestellt = vorwand(status: "bestellt")
        XCTAssertTrue(MaterialTerminRechner.erinnerungen(bestellt, termin: termin(bestellt, heute: "2027-01-04")).isEmpty)
        let ohne = vorwand(zugeordnet: false)
        XCTAssertTrue(MaterialTerminRechner.erinnerungen(ohne, termin: termin(ohne, heute: "2027-01-04")).isEmpty)
    }

    // MARK: Speichern

    func testGeleerteFelderWerdenAlsNullGesendet() throws {
        let update = UpdateSupabaseMaterial(name: "A", quantity: 1, unit: "Stück", supplier: nil, articleNumber: nil, priceEstimated: nil,
                                            priceActual: nil, status: "geplant", notes: nil, link: nil)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        for key in ["lead_time_days", "needed_date", "buffer_days", "orderer", "order_after_appointment_id", "delivery_date", "appointment_id"] {
            XCTAssertTrue(json[key] is NSNull, "\(key) muss als null gesendet werden")
        }
    }

    func testAngabenWerdenBegrenzt() {
        let k = MaterialTerminAngaben(leadTimeDays: 999, bufferDays: -3, orderer: "irgendwer").begrenzt
        XCTAssertEqual(k.leadTimeDays, 365)
        XCTAssertEqual(k.bufferDays, 0)
        XCTAssertNil(k.orderer)
    }
}
