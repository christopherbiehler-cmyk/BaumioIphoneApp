import Testing
import Foundation
@testable import Baumio_

@MainActor
struct MaterialCSVTests {
    private func material(_ name: String, bereich: String = "", order: Int = 0, price: Decimal? = nil, link: String = "") -> MaterialItem {
        MaterialItem(name: name, quantity: 2.5, unit: "m²", supplier: "Bauhaus", articleNumber: "A-1", priceEstimated: price, priceActual: nil, deliveryStatus: "Bestellt", trade: "", notes: "", url: link, bereich: bereich, sortOrder: order)
    }

    @Test func kopfzeileUndSpaltenreihenfolge() {
        let zeilen = MaterialCSV.rows(for: [material("Fliese", bereich: "Bad", order: 3, price: 12.5, link: "https://x.de")])
        #expect(zeilen[0] == ["Bereich", "Reihenfolge", "Name", "Menge", "Einheit", "Preis (€)", "Lieferant", "Artikelnummer", "Status", "Link"])
        #expect(zeilen[1] == ["Bad", "3", "Fliese", "2,5", "m²", "12,50", "Bauhaus", "A-1", "Bestellt", "https://x.de"])
    }

    @Test func sortiertNachSortOrder() {
        let zeilen = MaterialCSV.rows(for: [material("B", order: 2), material("A", order: 1), material("C", order: 0)])
        #expect(zeilen.dropFirst().map { $0[2] } == ["C", "A", "B"])
    }

    @Test func escapeSemikolonAnfuehrungszeichenUndZeilenumbruch() {
        #expect(MaterialCSV.escape("einfach") == "einfach")
        #expect(MaterialCSV.escape("a;b") == "\"a;b\"")
        #expect(MaterialCSV.escape("3\" Rohr") == "\"3\"\" Rohr\"")
        #expect(MaterialCSV.escape("zeile1\nzeile2") == "\"zeile1\nzeile2\"")
    }

    @Test func umlauteUndZeilenumbruchBleibenErhaltenMitBOM() throws {
        let daten = MaterialCSV.data(for: [material("Gärtner-Öl\nGrößer; \"fein\"")])
        #expect(Array(daten.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = try #require(String(data: daten.dropFirst(3), encoding: .utf8))
        #expect(text.contains("\"Gärtner-Öl\nGrößer; \"\"fein\"\"\""))
    }

    @Test func leerePreiseBleibenLeer() {
        #expect(MaterialCSV.rows(for: [material("A")])[1][5] == "")
    }

    @Test func dateiname() {
        #expect(MaterialCSV.fileName(projectName: nil) == "Baumio-Material.csv")
        #expect(MaterialCSV.fileName(projectName: "  ") == "Baumio-Material.csv")
        #expect(MaterialCSV.fileName(projectName: "Haus/Müller: Umbau") == "Baumio-Material-Haus Müller Umbau.csv")
    }
}
