import Testing
import Foundation
@testable import Baumio_

@MainActor
struct KIPruefungenTests {
    private let cal = Calendar.current

    private func tag(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func json<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    // MARK: Skonto

    @Test func skontoNurBisZwanzigProzent() {
        let bis = tag(2027, 1, 15)
        #expect(Skonto.regel(prozent: 2, bis: bis, tage: nil, rechnungsdatum: nil)?.prozent == 2)
        #expect(Skonto.regel(prozent: 20, bis: bis, tage: nil, rechnungsdatum: nil) != nil)
        #expect(Skonto.regel(prozent: 20.5, bis: bis, tage: nil, rechnungsdatum: nil) == nil)
        #expect(Skonto.regel(prozent: 0, bis: bis, tage: nil, rechnungsdatum: nil) == nil)
        #expect(Skonto.regel(prozent: -3, bis: bis, tage: nil, rechnungsdatum: nil) == nil)
        #expect(Skonto.regel(prozent: nil, bis: bis, tage: nil, rechnungsdatum: nil) == nil)
    }

    @Test func skontoEnddatumAusTagenOderOhneDatumKeinSkonto() {
        let rechnung = tag(2027, 1, 1)
        let ausTagen = Skonto.regel(prozent: 3, bis: nil, tage: 14, rechnungsdatum: rechnung)
        #expect(ausTagen?.bis == cal.date(byAdding: .day, value: 14, to: rechnung))
        // Ein genanntes Enddatum hat Vorrang vor den Tagen.
        let bis = tag(2027, 1, 20)
        #expect(Skonto.regel(prozent: 3, bis: bis, tage: 14, rechnungsdatum: rechnung)?.bis == bis)
        // Ohne Datum kein Skonto.
        #expect(Skonto.regel(prozent: 3, bis: nil, tage: 14, rechnungsdatum: nil) == nil)
        #expect(Skonto.regel(prozent: 3, bis: nil, tage: nil, rechnungsdatum: rechnung) == nil)
    }

    @Test func skontoErsparnisUndTexte() {
        #expect(Skonto.ersparnis(betrag: 1000, prozent: 2) == 20)
        #expect(Skonto.ersparnis(betrag: Decimal(string: "1234.50")!, prozent: Decimal(string: "2.5")!) == Decimal(string: "30.8625")!)
        let regel = Skonto.Regel(prozent: 2, bis: tag(2027, 1, 15))
        #expect(Skonto.formularHinweis(regel) == "2 % Skonto bis 15.01.2027 – wir erinnern dich einen Tag vorher.")
        let halb = Skonto.Regel(prozent: Decimal(string: "2.5")!, bis: tag(2027, 1, 15))
        #expect(Skonto.formularHinweis(halb).hasPrefix("2,5 % Skonto bis"))
        #expect(Skonto.erinnerungTitel == "Skonto läuft morgen ab")
        let text = Skonto.erinnerungText(betrag: 1000, prozent: 2, titel: "Elektro Meier", euro: { "\($0) €" })
        #expect(text == "Wenn du bis morgen bezahlst, sparst du 20 € bei \"Elektro Meier\".")
    }

    @Test func skontoLaeuftNurBeiOffenerRechnungUndBisEinschliesslichHeute() {
        let jetzt = tag(2027, 1, 15)
        #expect(Skonto.istLaufend(bis: tag(2027, 1, 15), status: "Offen", jetzt: jetzt))
        #expect(Skonto.istLaufend(bis: tag(2027, 1, 16), status: "Beauftragt", jetzt: jetzt))
        #expect(!Skonto.istLaufend(bis: tag(2027, 1, 14), status: "Offen", jetzt: jetzt))
        #expect(!Skonto.istLaufend(bis: tag(2027, 1, 20), status: "Bezahlt", jetzt: jetzt))
        #expect(!Skonto.istLaufend(bis: tag(2027, 1, 20), status: "Storniert", jetzt: jetzt))
        #expect(!Skonto.istLaufend(bis: nil, status: "Offen", jetzt: jetzt))
    }

    // MARK: Mängelrüge

    @Test func ruegeFristZukunftWirdUebernommen() {
        let heute = tag(2027, 3, 10)
        #expect(Maengelruege.frist(mangelFrist: tag(2027, 3, 25), heute: heute) == tag(2027, 3, 25))
        #expect(Maengelruege.frist(mangelFrist: tag(2027, 3, 11), heute: heute) == tag(2027, 3, 11))
    }

    @Test func ruegeFristVergangenheitHeuteOderNilGibtVierzehnTage() {
        let heute = tag(2027, 3, 10)
        let erwartet = cal.date(byAdding: .day, value: 14, to: cal.startOfDay(for: heute))
        #expect(Maengelruege.frist(mangelFrist: tag(2027, 3, 1), heute: heute) == erwartet)
        #expect(Maengelruege.frist(mangelFrist: tag(2027, 3, 10), heute: heute) == erwartet)
        #expect(Maengelruege.frist(mangelFrist: nil, heute: heute) == erwartet)
    }

    @Test func ruegeRechtsgrundlageUndFolgesatz() {
        #expect(Maengelruege.rechtsgrundlage(vob: false, abgenommen: true) == "§§ 634, 635 BGB")
        #expect(Maengelruege.rechtsgrundlage(vob: false, abgenommen: false) == "§§ 633 ff. BGB")
        #expect(Maengelruege.rechtsgrundlage(vob: true, abgenommen: true) == "§ 13 Abs. 5 VOB/B")
        #expect(Maengelruege.rechtsgrundlage(vob: true, abgenommen: false) == "§ 4 Abs. 7 VOB/B")

        let standard = "Nach fruchtlosem Ablauf der Frist behalten wir uns vor, den Mangel auf Ihre Kosten beseitigen zu lassen sowie weitere Rechte geltend zu machen."
        #expect(Maengelruege.folgesatz(vob: false, abgenommen: false) == standard)
        #expect(Maengelruege.folgesatz(vob: false, abgenommen: true) == standard)
        #expect(Maengelruege.folgesatz(vob: true, abgenommen: true) == standard)
        #expect(Maengelruege.folgesatz(vob: true, abgenommen: false).contains("Auftrag zu entziehen (§ 4 Abs. 7, § 8 Abs. 3 VOB/B)"))
    }

    @Test func ruegeTexteBehauptenKeineVerjaehrungsunterbrechung() {
        let alle = [Maengelruege.betreff, Maengelruege.fussHinweis,
                    Maengelruege.folgesatz(vob: true, abgenommen: false), Maengelruege.folgesatz(vob: false, abgenommen: true)]
            .joined(separator: " ").lowercased()
        #expect(alle.contains("hemmt die verjährung nicht"))
        #expect(!alle.contains("unterbrech"))
        #expect(!alle.contains("rechtssicher"))
    }

    @Test func mangelBeschreibungZeilenweise() {
        let text = MangelFormat.beschreibung(titel: " Riss in Wand ", beschreibung: "Haarriss über der Tür", ort: "Flur EG")
        #expect(text == "Riss in Wand\nHaarriss über der Tür\nOrt: Flur EG")
        #expect(MangelFormat.beschreibung(titel: "Fleck", beschreibung: "", ort: "") == "Fleck")
        #expect(MangelFormat.schweregrad("Deutlich") == "deutlich")
        #expect(MangelFormat.schweregrad("kritisch") == "mäßig")
        #expect(MangelFormat.wichtigkeit("sehr wichtig") == "sehr wichtig")
        #expect(MangelFormat.wichtigkeit(nil) == "wichtig")
    }

    // MARK: Antworten lesen

    @Test func liestAngebotsvergleich() throws {
        let e = try json(VergleichErgebnis.self, """
        {"zeilen":[{"leistung":"Demontage","angebote":[
            {"nr":1,"enthalten":"ja","betrag":1200.5},
            {"nr":2,"enthalten":"nein","hinweis":"nicht im Angebot"},
            {"nr":3,"enthalten":"vielleicht"}]}],
         "warnungen":["Angebot 2 ohne Entsorgung"],"fragen":["Ist die Anfahrt enthalten?"],
         "anbieter":[{"nr":1,"id":"a1","name":"Meier","summe":"9.800,00"},{"nr":2,"id":"a2","name":"Huber","summe":8500}]}
        """)
        #expect(e.zeilen.count == 1)
        #expect(e.zeilen[0].angebote.map(\.enthalten) == [.ja, .nein, .unklar])
        #expect(e.zeilen[0].angebote[0].betrag == 1200.5)
        #expect(e.zeilen[0].angebote[1].hinweis == "nicht im Angebot")
        #expect(e.warnungen == ["Angebot 2 ohne Entsorgung"])
        #expect(e.fragen == ["Ist die Anfahrt enthalten?"])
        #expect(e.anbieter[0].summe == 9800)
        #expect(e.name(fuer: 2) == "Huber")
        #expect(e.name(fuer: 9) == "Anbieter 9")
    }

    @Test func liestAbgleich() throws {
        let e = try json(AbgleichErgebnis.self, """
        {"neue_positionen":[{"text":"Stundenlohn Zusatz","betrag":310}],
         "abweichungen":[{"text":"Fliesen","angebot":"40 m²","rechnung":48,"hinweis":"Mehrmenge"}],
         "nicht_berechnet":["Entsorgung"],"fazit":"Rechnung liegt 310 € über dem Angebot.",
         "summe_angebot":5000,"summe_rechnung":"5.310,00"}
        """)
        #expect(e.neuePositionen.map(\.text) == ["Stundenlohn Zusatz"])
        #expect(e.neuePositionen.first?.betrag == 310)
        #expect(e.abweichungen[0].rechnung == "48")
        #expect(e.abweichungen[0].angebot == "40 m²")
        #expect(e.nichtBerechnet == ["Entsorgung"])
        #expect(e.summeAngebot == 5000)
        #expect(e.summeRechnung == 5310)
        #expect(e.fazit.hasPrefix("Rechnung liegt"))
    }

    @Test func liestKfWPunkteUndHinweis() throws {
        let e = try json(KfWErgebnis.self, """
        {"punkte":[{"titel":"Vorhaben-ID","gefunden":"ja","fundstelle":"Seite 1","tipp":"Passt"},
                   {"titel":"Rechnungsdatum","gefunden":"nein"},
                   {"titel":"Energieberater","gefunden":"unklar","tipp":"Nachfragen"}]}
        """)
        #expect(e.punkte.map(\.gefunden) == [.ja, .nein, .unklar])
        #expect(e.punkte[0].fundstelle == "Seite 1")
        #expect(e.punkte[1].fundstelle == nil)
        #expect(KfWErgebnis.hinweis == "Erste Durchsicht, keine Förderzusage.")
        let hinweis = KfWErgebnis.hinweis.lowercased()
        #expect(!hinweis.contains("grünes licht") && !hinweis.contains("förderfähig"))
    }

    @Test func liestMangelEntwurfMitFallbacks() throws {
        let e = try json(MangelEntwurf.self, """
        {"titel":"Wasserfleck","beschreibung":"Fleck an der Decke","ort":"Bad OG","gewerk":"Sanitär Müller",
         "severity":"Deutlich","importance":"egal","category":"Feuchtigkeit"}
        """)
        #expect(e.titel == "Wasserfleck")
        #expect(e.ort == "Bad OG")
        #expect(e.gewerk == "Sanitär Müller")
        #expect(e.severity == "deutlich")
        #expect(e.importance == "wichtig")   // unbekannter Wert → Standard
        #expect(e.category == "Feuchtigkeit")

        let minimal = try json(MangelEntwurf.self, #"{"titel":"Riss","beschreibung":"Haarriss"}"#)
        #expect(minimal.ort == nil && minimal.gewerk == nil)
        #expect(minimal.severity == "mäßig")
    }

    @Test func fehlendeListenWerdenLeer() throws {
        let e = try json(VergleichErgebnis.self, "{}")
        #expect(e.zeilen.isEmpty && e.warnungen.isEmpty && e.fragen.isEmpty && e.anbieter.isEmpty)
    }

    // MARK: Belegdetails

    @Test func detailsAusScanUndRundreiseMitDatenbankFormat() throws {
        let roh: [String: Any] = [
            "positionen": [["text": "Fliesen", "menge": 40, "einheit": "m²", "gesamtpreis": 2000.0], ["text": ""]],
            "netto": 2000, "mwst_satz": 19, "mwst_betrag": 380,
            "adresse": "Hauptstr. 1", "telefon": "  ", "email": "a@b.de"
        ]
        let d = try #require(BelegDetails.ausScan(roh))
        #expect(d.positionen.count == 1)
        #expect(d.positionen[0].menge == 40)
        #expect(d.mwstSatz == 19)
        #expect(d.kontakt.telefon == nil)

        let data = try JSONEncoder().encode(d)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["mwst_satz"] as? Double == 19)
        #expect(obj["mwst_betrag"] as? Double == 380)
        #expect((obj["kontakt"] as? [String: Any])?["adresse"] as? String == "Hauptstr. 1")
        #expect((obj["positionen"] as? [[String: Any]])?.first?["gesamtpreis"] as? Double == 2000)
        #expect(try JSONDecoder().decode(BelegDetails.self, from: data) == d)

        #expect(BelegDetails.ausScan(["betrag": 5]) == nil)
    }

    // MARK: Einwilligung

    @Test func einwilligungIstWiderrufbar() throws {
        let suite = try #require(UserDefaults(suiteName: "KIPruefungenTests-\(UUID().uuidString)"))
        let service = KIPruefungConsentService(defaults: suite)
        #expect(!service.isGranted)
        service.grant()
        #expect(service.isGranted)
        #expect(KIPruefungConsentService(defaults: suite).isGranted)
        service.revoke()
        #expect(!service.isGranted)
        #expect(!KIPruefungConsentService(defaults: suite).isGranted)
    }

    @Test func pdfGroessenGrenze() throws {
        try KIPruefungDatei.pruefePDF(Data(count: 3_000_000))
        #expect(throws: KIPruefungError.self) { try KIPruefungDatei.pruefePDF(Data(count: 3_000_001)) }
    }
}
