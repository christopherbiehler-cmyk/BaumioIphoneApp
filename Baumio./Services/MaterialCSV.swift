import Foundation

/// CSV-Export der Materialliste (Baumio Pro). Reine Logik ohne UI, damit testbar.
/// Format wie bei Android/Web: Trennzeichen „;“, UTF-8 mit BOM (deutsches Excel), Dezimalkomma.
nonisolated enum MaterialCSV {
    static let header = ["Bereich", "Reihenfolge", "Name", "Menge", "Einheit", "Preis (€)", "Lieferant", "Artikelnummer", "Status", "Link"]

    /// Escaped ein Feld: Werte mit „;“, Anführungszeichen oder Zeilenumbruch werden in Anführungszeichen gesetzt,
    /// innere Anführungszeichen verdoppelt.
    static func escape(_ value: String) -> String {
        guard value.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Zahl mit Dezimalkomma, ohne Tausendertrennzeichen (Excel-DE liest das als Zahl).
    private static func zahl(_ value: Decimal, nachkommastellen: ClosedRange<Int>) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = nachkommastellen.lowerBound
        formatter.maximumFractionDigits = nachkommastellen.upperBound
        return formatter.string(from: value as NSDecimalNumber) ?? "\(value)"
    }

    /// Nach `sortOrder` (bei Gleichstand nach Name) sortierte Zeilen inkl. Kopfzeile.
    static func rows(for materials: [MaterialItem]) -> [[String]] {
        let sorted = materials.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return [header] + sorted.map { m in
            [
                MaterialSortierung.normalisiert(m.bereich),
                String(m.sortOrder),
                m.name,
                zahl(m.quantity, nachkommastellen: 0...3),
                m.unit,
                // Einzelpreis: tatsächlich, sonst geschätzt; ohne Angabe leer.
                (m.priceActual ?? m.priceEstimated).map { zahl($0, nachkommastellen: 2...2) } ?? "",
                m.supplier,
                m.articleNumber,
                m.deliveryStatus,
                m.url
            ]
        }
    }

    /// Kompletter CSV-Text (Zeilen mit CRLF getrennt, ohne BOM).
    static func text(for materials: [MaterialItem]) -> String {
        rows(for: materials).map { $0.map(escape).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
    }

    /// UTF-8-Daten mit BOM.
    static func data(for materials: [MaterialItem]) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(text(for: materials).utf8)
    }

    /// „Baumio-Material.csv“ bzw. „Baumio-Material-<Projekt>.csv“ (Sonderzeichen entfernt).
    static func fileName(projectName: String?) -> String {
        let verboten = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)
        let sauber = (projectName ?? "")
            .components(separatedBy: verboten).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return sauber.isEmpty ? "Baumio-Material.csv" : "Baumio-Material-\(sauber).csv"
    }

    /// Schreibt die Datei ins temporäre Verzeichnis und gibt die URL fürs ShareSheet zurück.
    static func writeFile(for materials: [MaterialItem], projectName: String?) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName(projectName: projectName))
        do { try data(for: materials).write(to: url, options: .atomic) } catch { return nil }
        return url
    }
}
