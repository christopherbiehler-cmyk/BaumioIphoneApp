import Foundation
import SwiftUI

/// Vorschlag aus der RPC `search_de_streets`.
nonisolated struct AddressSuggestion: Identifiable, Hashable, Sendable {
    let street: String
    let postalCode: String
    let city: String

    var id: String { "\(street)|\(postalCode)|\(city)" }
    var cityLine: String { [postalCode, city].filter { !$0.isEmpty }.joined(separator: " ") }

    /// Gespeichertes Format (wie Web und Android): `Straße Nr, PLZ Ort`.
    func formatted(houseNumber: String) -> String {
        let number = houseNumber.trimmingCharacters(in: .whitespaces)
        let streetPart = number.isEmpty ? street : "\(street) \(number)"
        return [streetPart, cityLine].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Straßensuche per direktem `URLSession`-POST auf die RPC – bewusst nicht über den Supabase-Client,
/// der auf die Auth-Sitzung wartet.
nonisolated enum AddressSearchService {
    static let minimumQueryLength = 3
    static let timeout: TimeInterval = 6

    static func search(_ query: String) async -> [AddressSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = await request(trimmed)
        // Die Datenbank kennt „Landauer Str.“: „Landauerstrasse“ / „Landauer Straße“ findet nichts → ohne Endung erneut suchen.
        if results.isEmpty, let stem = stem(of: trimmed), stem != trimmed {
            return await request(stem)
        }
        return results
    }

    /// Straßenname ohne „straße“, „strasse“ oder „str.“ am Ende (nil, wenn nichts übrig bleibt).
    static func stem(of query: String) -> String? {
        let stripped = query.replacingOccurrences(of: #"(?i)\s*(stra(ß|ss)e|str\.?)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return stripped.count >= minimumQueryLength ? stripped : nil
    }

    private static func request(_ trimmed: String) async -> [AddressSuggestion] {
        guard trimmed.count >= minimumQueryLength,
              let config = SupabaseConfig.load(), config.isConfigured else { return [] }

        var request = URLRequest(url: config.projectURL.appending(path: "rest/v1/rpc/search_de_streets"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["p_query": trimmed])

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else { return [] }
            return parse(data)
        } catch {
            // Die Adresssuche ist Komfort: Fehler (Abbruch, Timeout, offline) stören nicht.
            ErrorLogger.report(error, context: "rpc.search_de_streets", level: .warn)
            return []
        }
    }

    /// Liest die Zeilen tolerant: Feldnamen auf Deutsch oder Englisch.
    static func parse(_ data: Data) -> [AddressSuggestion] {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        func string(_ row: [String: Any], _ keys: [String]) -> String {
            for key in keys {
                if let value = row[key] as? String, !value.isEmpty { return value }
                if let value = row[key] as? Int { return String(value) }
            }
            return ""
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            let suggestion = AddressSuggestion(
                street: string(row, ["strasse", "street", "name", "stra\u{00DF}e"]),
                postalCode: string(row, ["plz", "postcode", "postal_code", "zip"]),
                city: string(row, ["locality", "ort", "city", "stadt", "place"])
            )
            guard !suggestion.street.isEmpty, seen.insert(suggestion.id).inserted else { return nil }
            return suggestion
        }
    }
}

/// Adressfeld mit Vorschlägen. `text` enthält immer das gespeicherte Format `Straße Nr, PLZ Ort`.
struct AddressAutofillField: View {
    let placeholder: String
    @Binding var text: String

    @State private var suggestions: [AddressSuggestion] = []
    @State private var selected: AddressSuggestion?
    @State private var houseNumber = ""
    @State private var searchQuery = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $text)
                .textContentType(.fullStreetAddress)
                .accessibilityLabel("Adresse")
                .onChange(of: text) { _, newValue in
                    if let selected, newValue != selected.formatted(houseNumber: houseNumber) {
                        self.selected = nil
                    }
                    guard selected == nil else { return }
                    searchQuery = Self.streetQuery(from: newValue)
                }
                .task(id: searchQuery) {
                    guard searchQuery.count >= AddressSearchService.minimumQueryLength else {
                        suggestions = []
                        return
                    }
                    // Debounce: 250 ms, bei neuer Eingabe wird die Aufgabe abgebrochen.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    let result = await AddressSearchService.search(searchQuery)
                    guard !Task.isCancelled else { return }
                    suggestions = result
                }

            if let selected {
                HStack(spacing: 8) {
                    Text("Nr.")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                    TextField("z. B. 12a", text: $houseNumber)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(maxWidth: 120)
                        .accessibilityLabel("Hausnummer")
                        .onChange(of: houseNumber) { _, _ in
                            text = selected.formatted(houseNumber: houseNumber)
                        }
                }
            } else if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions.prefix(6)) { suggestion in
                        Button {
                            select(suggestion)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.street).foregroundStyle(BaumioTheme.primaryText)
                                if !suggestion.cityLine.isEmpty {
                                    Text(suggestion.cityLine)
                                        .font(.caption)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(suggestion.street), \(suggestion.cityLine)")
                        Divider()
                    }
                    Text("Straßendaten © OpenStreetMap-Mitwirkende")
                        .font(.caption2)
                        .foregroundStyle(BaumioTheme.secondaryText)
                        .padding(.top, 4)
                }
            }
        }
    }

    private func select(_ suggestion: AddressSuggestion) {
        selected = suggestion
        houseNumber = ""
        suggestions = []
        searchQuery = ""
        text = suggestion.formatted(houseNumber: "")
    }

    /// Suchtext aus der Eingabe: Die Suche versteht Straße, PLZ und Ort in beliebiger Reihenfolge,
    /// deshalb bleibt alles drin – nur Kommas und Hausnummern (z. B. „10“, „7a“) fallen weg.
    static func streetQuery(from text: String) -> String {
        text.replacingOccurrences(of: ",", with: " ")
            .split(separator: " ")
            .map(String.init)
            .filter { token in token.range(of: #"^\d{1,3}[A-Za-z]?$"#, options: .regularExpression) == nil }
            .joined(separator: " ")
    }
}
