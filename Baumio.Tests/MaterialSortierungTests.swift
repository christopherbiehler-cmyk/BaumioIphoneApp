import Testing
import Foundation
@testable import Baumio_

@MainActor
struct MaterialSortierungTests {
    private func material(_ name: String, bereich: String = "", order: Int = 0) -> MaterialItem {
        MaterialItem(name: name, quantity: 1, unit: "Stück", supplier: "", articleNumber: "", priceEstimated: nil, priceActual: nil, deliveryStatus: "Geplant", trade: "", notes: "", bereich: bereich, sortOrder: order)
    }

    @Test func gruppiertNachBereichUndSortiertNachKleinstemSortOrder() {
        let items = [
            material("Fliese", bereich: "Bad", order: 5),
            material("Ziegel", bereich: "Dach", order: 1),
            material("Dichtband", bereich: "Bad", order: 2),
            material("Schrauben", order: 9)
        ]
        let gruppen = MaterialSortierung.gruppieren(items)
        #expect(gruppen.map(\.titel) == ["Dach", "Bad", "Ohne Bereich"])
        #expect(gruppen[1].items.map(\.name) == ["Dichtband", "Fliese"])
    }

    @Test func leererBereichUndLeerraumLandenInOhneBereich() {
        let gruppen = MaterialSortierung.gruppieren([material("A", bereich: "  "), material("B", bereich: "")])
        #expect(gruppen.count == 1)
        #expect(gruppen[0].titel == "Ohne Bereich")
    }

    @Test func verschiebenInnerhalbBereichVergibtFortlaufendeWerte() {
        let items = [
            material("A", bereich: "Bad", order: 0),
            material("B", bereich: "Bad", order: 1),
            material("C", bereich: "Bad", order: 2)
        ]
        // C vor A
        let neu = MaterialSortierung.neueSortierung(materialien: items, bereich: "Bad", sichtbar: items, von: IndexSet(integer: 2), nach: 0)
        #expect(neu[items[2].id] == 0)
        #expect(neu[items[0].id] == 1)
        #expect(neu[items[1].id] == 2)
    }

    @Test func gleicheStartwerteWerdenAufgeloest() {
        // Alle 0 (z. B. von der Website angelegt): Verschieben muss trotzdem eine eindeutige Reihenfolge ergeben.
        let items = [material("A", bereich: "Bad"), material("B", bereich: "Bad"), material("C", bereich: "Bad")]
        let neu = MaterialSortierung.neueSortierung(materialien: items, bereich: "Bad", sichtbar: items, von: IndexSet(integer: 0), nach: 3)
        var angewandt = items
        for index in angewandt.indices { angewandt[index].sortOrder = neu[angewandt[index].id] ?? angewandt[index].sortOrder }
        #expect(MaterialSortierung.gruppieren(angewandt)[0].items.map(\.name) == ["B", "C", "A"])
    }

    @Test func andereBereicheBleibenUnberuehrt() {
        let items = [
            material("Ziegel", bereich: "Dach", order: 0),
            material("A", bereich: "Bad", order: 1),
            material("B", bereich: "Bad", order: 2)
        ]
        let neu = MaterialSortierung.neueSortierung(materialien: items, bereich: "Bad", sichtbar: Array(items[1...]), von: IndexSet(integer: 1), nach: 0)
        #expect(neu[items[0].id] == nil)
        #expect(neu[items[1].id] == 2)
        #expect(neu[items[2].id] == 1)
    }

    @Test func verschiebenMitFilterLaesstAusgeblendeteAnIhremPlatz() {
        let a = material("A", bereich: "Bad", order: 0)
        let verstecktB = material("B", bereich: "Bad", order: 1)
        let c = material("C", bereich: "Bad", order: 2)
        // Sichtbar sind nur A und C; C wird vor A gezogen. B bleibt auf Platz 2 in der Gruppe.
        let ergebnis = MaterialSortierung.verschieben(alle: [a, verstecktB, c], sichtbar: [a, c], von: IndexSet(integer: 1), nach: 0)
        #expect(ergebnis.map(\.name) == ["C", "B", "A"])
    }

    @Test func unveraenderteReihenfolgeErzeugtKeineUpdates() {
        let items = [material("A", bereich: "Bad", order: 0), material("B", bereich: "Bad", order: 1)]
        let neu = MaterialSortierung.neueSortierung(materialien: items, bereich: "Bad", sichtbar: items, von: IndexSet(integer: 0), nach: 0)
        #expect(neu.isEmpty)
    }
}
