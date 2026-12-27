import SwiftUI

/// Eine Gruppe der Materialliste (ein Bereich wie „Dach“ oder „Bad“).
struct MaterialGruppe: Identifiable, Equatable {
    /// Bereich ohne Leerraum am Rand; leer = „Ohne Bereich“.
    let bereich: String
    var items: [MaterialItem]

    var id: String { bereich }
    var titel: String { bereich.isEmpty ? MaterialSortierung.ohneBereich : bereich }
}

/// Reine Logik für Gruppierung und manuelle Sortierung der Materialliste (ohne UI/Netzwerk, damit testbar).
nonisolated enum MaterialSortierung {
    static let ohneBereich = "Ohne Bereich"

    /// Vorschläge für den Bereichs-Picker; zusätzlich ist Freitext möglich.
    static let vorschlaege = ["Dach", "Bad", "Küche", "Keller", "Wohnzimmer", "Schlafzimmer", "Kinderzimmer", "Flur", "Garage", "Garten", "Fassade", "Außenanlage"]

    static func normalisiert(_ bereich: String) -> String {
        bereich.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nach `sortOrder`, bei Gleichstand alphabetisch nach Name (stabil und deterministisch).
    private static func vorn(_ a: MaterialItem, _ b: MaterialItem) -> Bool {
        if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    /// Gruppiert nach Bereich; Gruppen nach kleinstem `sortOrder`, „Ohne Bereich“ bei Gleichstand zuletzt.
    static func gruppieren(_ items: [MaterialItem]) -> [MaterialGruppe] {
        let nachBereich = Dictionary(grouping: items) { normalisiert($0.bereich) }
        let gruppen = nachBereich.map { bereich, items in
            MaterialGruppe(bereich: bereich, items: items.sorted(by: vorn))
        }
        return gruppen.sorted { a, b in
            let minA = a.items.map(\.sortOrder).min() ?? 0
            let minB = b.items.map(\.sortOrder).min() ?? 0
            if minA != minB { return minA < minB }
            if a.bereich.isEmpty != b.bereich.isEmpty { return !a.bereich.isEmpty }
            return a.bereich.localizedCaseInsensitiveCompare(b.bereich) == .orderedAscending
        }
    }

    /// Verschiebt `von` → `nach` innerhalb der *sichtbaren* (z. B. gefilterten) Einträge eines Bereichs.
    /// Die verschobenen Einträge tauschen nur die Plätze der sichtbaren Einträge; ausgeblendete bleiben, wo sie sind.
    /// Gibt die neue Reihenfolge der kompletten Gruppe zurück.
    static func verschieben(alle: [MaterialItem], sichtbar: [MaterialItem], von: IndexSet, nach: Int) -> [MaterialItem] {
        var neuSichtbar = sichtbar
        neuSichtbar.move(fromOffsets: von, toOffset: nach)
        let sichtbareIDs = Set(sichtbar.map(\.id))
        var iterator = neuSichtbar.makeIterator()
        return alle.map { sichtbareIDs.contains($0.id) ? (iterator.next() ?? $0) : $0 }
    }

    /// Berechnet nach einer Verschiebung innerhalb eines Bereichs die neuen `sortOrder`-Werte.
    /// Die gesamte Liste wird in Anzeigereihenfolge fortlaufend nummeriert (so bleibt auch die Gruppenreihenfolge stabil und
    /// gleiche Startwerte, z. B. alles 0, werden aufgelöst). Geliefert werden nur Einträge, deren Wert sich ändert.
    static func neueSortierung(materialien: [MaterialItem], bereich: String, sichtbar: [MaterialItem], von: IndexSet, nach: Int) -> [UUID: Int] {
        let schluessel = normalisiert(bereich)
        let gruppen = gruppieren(materialien).map { gruppe -> MaterialGruppe in
            guard gruppe.bereich == schluessel else { return gruppe }
            var neu = gruppe
            neu.items = verschieben(alle: gruppe.items, sichtbar: sichtbar, von: von, nach: nach)
            return neu
        }
        var ergebnis: [UUID: Int] = [:]
        for (index, item) in gruppen.flatMap(\.items).enumerated() where item.sortOrder != index {
            ergebnis[item.id] = index
        }
        return ergebnis
    }
}
