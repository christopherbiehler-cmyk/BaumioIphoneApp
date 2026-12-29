import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Gemeinsame Bausteine

private func euroText(_ wert: Double?) -> String? {
    wert.map { Decimal($0).euroString }
}

/// Rahmen für alle KI-Sheets: Einwilligung zuerst, danach der Inhalt.
private struct KISheet<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    private let consent = KIPruefungConsentService.shared

    var body: some View {
        NavigationStack {
            Group {
                if consent.isGranted {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) { content() }
                            .padding(20)
                    }
                } else {
                    consentView
                }
            }
            .baumioBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
        }
    }

    private var consentView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "sparkles").font(.system(size: 56)).foregroundStyle(BaumioTheme.accent)
                    .accessibilityHidden(true)
                Text(KIPruefungConsentText.titel).font(.title2.bold())
                Text(KIPruefungConsentText.text)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(BaumioTheme.secondaryText)
                PrimaryButton(title: KIPruefungConsentText.button, systemImage: "checkmark") { consent.grant() }
                Text("Du kannst die Zustimmung jederzeit in den Einstellungen widerrufen.")
                    .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .padding(28)
        }
    }
}

private struct KIFehler: View {
    let text: String?
    var body: some View {
        if let text {
            Text(text).font(.footnote).foregroundStyle(BaumioTheme.danger)
        }
    }
}

private struct KIHinweis: View {
    var text = "KI-Ergebnisse bitte prüfen."
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
    }
}

private struct KILaden: View {
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(BaumioTheme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

// MARK: - 3a Angebotsvergleich

struct AngebotsvergleichSheet: View {
    @Bindable var model: BaumioAppViewModel
    @State private var auswahl: Set<UUID> = []
    @State private var ergebnis: VergleichErgebnis?
    @State private var laedt = false
    @State private var fehler: String?

    private static let minimum = 2
    private static let maximum = 5

    var body: some View {
        KISheet(title: "Angebotsvergleich") {
            if let ergebnis {
                VergleichErgebnisView(ergebnis: ergebnis)
                SecondaryButton(title: "Andere Auswahl", systemImage: "arrow.counterclockwise") { self.ergebnis = nil }
            } else if laedt {
                KILaden(text: "KI vergleicht die Angebote …")
                PrimaryButton(title: "Vergleichen", systemImage: "sparkles", isLoading: true) {}
            } else {
                Text("Wähle \(Self.minimum) bis \(Self.maximum) Angebote aus.").font(.subheadline)
                ForEach(model.offers) { offer in
                    let gewaehlt = auswahl.contains(offer.id)
                    Button { umschalten(offer.id) } label: {
                        BaumioCard {
                            HStack {
                                Image(systemName: gewaehlt ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(gewaehlt ? BaumioTheme.accent : BaumioTheme.secondaryText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(offer.provider).font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
                                    Text(offer.title.isEmpty ? offer.amount.euroString : "\(offer.title) · \(offer.amount.euroString)")
                                        .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                                }
                                Spacer()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(gewaehlt ? .isSelected : [])
                }
                KIFehler(text: fehler)
                PrimaryButton(title: "Vergleichen", systemImage: "sparkles") { Task { await vergleichen() } }
                    .disabled(!(Self.minimum...Self.maximum).contains(auswahl.count))
                    .opacity((Self.minimum...Self.maximum).contains(auswahl.count) ? 1 : 0.4)
                KIHinweis()
            }
        }
    }

    private func umschalten(_ id: UUID) {
        if auswahl.contains(id) { auswahl.remove(id) } else if auswahl.count < Self.maximum { auswahl.insert(id) }
    }

    private func vergleichen() async {
        laedt = true; fehler = nil
        defer { laedt = false }
        // Reihenfolge wie in der Liste, damit die Nummern der KI nachvollziehbar bleiben.
        let ids = model.offers.map(\.id).filter(auswahl.contains)
        do { ergebnis = try await model.kiAngebotsvergleich(quoteIDs: ids) }
        catch { fehler = error.localizedDescription }
    }
}

private struct VergleichErgebnisView: View {
    let ergebnis: VergleichErgebnis

    var body: some View {
        if !ergebnis.warnungen.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Warnungen", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(BaumioTheme.warning)
                    ForEach(ergebnis.warnungen, id: \.self) { Text("• \($0)").font(.subheadline) }
                }
            }
        }
        if !ergebnis.anbieter.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Anbieter").font(.headline)
                    ForEach(ergebnis.anbieter, id: \.nr) { a in
                        HStack {
                            Text("\(a.nr). \(a.name)")
                            Spacer()
                            if let summe = euroText(a.summe) { Text(summe).bold() }
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        ForEach(Array(ergebnis.zeilen.enumerated()), id: \.offset) { _, zeile in
            BaumioCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text(zeile.leistung).font(.subheadline.bold())
                    ForEach(zeile.angebote, id: \.nr) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(e.enthalten.symbol) \(ergebnis.name(fuer: e.nr))").font(.subheadline)
                                Spacer()
                                if let betrag = euroText(e.betrag) { Text(betrag).font(.subheadline) }
                            }
                            if let hinweis = e.hinweis {
                                Text(hinweis).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                    }
                }
            }
        }
        if !ergebnis.fragen.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Rückfragen an die Anbieter", systemImage: "questionmark.bubble")
                        .font(.headline)
                    ForEach(ergebnis.fragen, id: \.self) { Text("• \($0)").font(.subheadline) }
                }
            }
        }
        KIHinweis()
    }
}

// MARK: - 3b Rechnung mit Angebot abgleichen

struct RechnungAbgleichSheet: View {
    let cost: CostItem
    @Bindable var model: BaumioAppViewModel
    @State private var angebotID: UUID?
    @State private var ergebnis: AbgleichErgebnis?
    @State private var laedt = false
    @State private var fehler: String?

    /// Vorauswahl: bereits verknüpftes Angebot, sonst eines von der Firma der Rechnung.
    private var vorschlag: UUID? {
        if let id = cost.quoteID, model.offers.contains(where: { $0.id == id }) { return id }
        let name = cost.title.lowercased()
        return model.offers.first { !name.isEmpty && ($0.provider.lowercased() == name || $0.title.lowercased() == name) }?.id
            ?? model.offers.first?.id
    }

    var body: some View {
        KISheet(title: "Mit Angebot abgleichen") {
            Text("Rechnung: \(cost.title)").font(.subheadline.bold())
            if let ergebnis {
                AbgleichErgebnisView(ergebnis: ergebnis)
            } else if laedt {
                KILaden(text: "KI gleicht Rechnung und Angebot ab …")
                PrimaryButton(title: "Abgleichen", systemImage: "sparkles", isLoading: true) {}
            } else if model.offers.isEmpty {
                Text("Es gibt noch keine Angebote. Lege zuerst das passende Angebot an oder scanne es.")
                    .font(.subheadline).foregroundStyle(BaumioTheme.secondaryText)
            } else {
                Picker("Angebot", selection: Binding(get: { angebotID ?? vorschlag }, set: { angebotID = $0 })) {
                    ForEach(model.offers) { offer in
                        Text(offer.title.isEmpty ? offer.provider : "\(offer.provider) – \(offer.title)").tag(Optional(offer.id))
                    }
                }
                .pickerStyle(.menu)
                Text("Das Angebot sollte als Scan mit Positionen vorliegen.")
                    .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                KIFehler(text: fehler)
                PrimaryButton(title: "Abgleichen", systemImage: "sparkles") { Task { await abgleichen() } }
                KIHinweis()
            }
        }
    }

    private func abgleichen() async {
        guard let id = angebotID ?? vorschlag, let angebot = model.offers.first(where: { $0.id == id }) else { return }
        laedt = true; fehler = nil
        defer { laedt = false }
        do { ergebnis = try await model.kiRechnungAbgleichen(cost: cost, quote: angebot) }
        catch { fehler = error.localizedDescription }
    }
}

private struct AbgleichErgebnisView: View {
    let ergebnis: AbgleichErgebnis

    var body: some View {
        if !ergebnis.fazit.isEmpty {
            BaumioCard { Text(ergebnis.fazit).font(.subheadline) }
        }
        if ergebnis.summeAngebot != nil || ergebnis.summeRechnung != nil {
            BaumioCard {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Angebot").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                        Text(euroText(ergebnis.summeAngebot) ?? "–").font(.headline)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("Rechnung").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                        Text(euroText(ergebnis.summeRechnung) ?? "–").font(.headline)
                    }
                }
            }
        }
        if !ergebnis.neuePositionen.isEmpty {
            abschnitt("Nie angeboten", farbe: BaumioTheme.danger, symbol: "xmark.octagon.fill") {
                ForEach(Array(ergebnis.neuePositionen.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .firstTextBaseline) {
                        Text(p.text).font(.subheadline)
                        Spacer()
                        if let betrag = euroText(p.betrag) { Text(betrag).font(.subheadline.bold()) }
                    }
                }
            }
        }
        if !ergebnis.abweichungen.isEmpty {
            abschnitt("Abweichungen", farbe: BaumioTheme.warning, symbol: "exclamationmark.triangle.fill") {
                ForEach(Array(ergebnis.abweichungen.enumerated()), id: \.offset) { _, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.text).font(.subheadline.bold())
                        if a.angebot != nil || a.rechnung != nil {
                            Text("Angebot: \(a.angebot ?? "–") · Rechnung: \(a.rechnung ?? "–")").font(.caption)
                        }
                        if let hinweis = a.hinweis {
                            Text(hinweis).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
            }
        }
        if !ergebnis.nichtBerechnet.isEmpty {
            abschnitt("Angeboten, aber nicht berechnet", farbe: BaumioTheme.info, symbol: "info.circle.fill") {
                ForEach(ergebnis.nichtBerechnet, id: \.self) { Text($0).font(.subheadline) }
            }
        }
        if ergebnis.neuePositionen.isEmpty && ergebnis.abweichungen.isEmpty && ergebnis.nichtBerechnet.isEmpty {
            Text("Es wurden keine Auffälligkeiten gefunden.").font(.subheadline)
        }
        Label("Die Rechnung ist jetzt mit dem Angebot verknüpft.", systemImage: "link")
            .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
        KIHinweis()
    }

    private func abschnitt<Inhalt: View>(_ titel: String, farbe: Color, symbol: String, @ViewBuilder inhalt: () -> Inhalt) -> some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(titel, systemImage: symbol).font(.headline).foregroundStyle(farbe)
                inhalt()
            }
        }
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(farbe).frame(width: 3).padding(.vertical, 6)
        }
    }
}

// MARK: - 3c KfW-458-Check

struct KfWCheckSheet: View {
    @Bindable var model: BaumioAppViewModel
    @State private var ergebnis: KfWErgebnis?
    @State private var laedt = false
    @State private var fehler: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var zeigeKamera = false
    @State private var zeigeDateien = false

    var body: some View {
        KISheet(title: "KfW-458-Check") {
            Text(KfWErgebnis.hinweis).font(.subheadline.bold()).foregroundStyle(BaumioTheme.warning)
            if let ergebnis {
                if ergebnis.punkte.isEmpty {
                    Text("Es konnten keine Punkte geprüft werden. Bitte ein klareres Foto oder ein anderes Dokument wählen.")
                        .font(.subheadline)
                }
                ForEach(Array(ergebnis.punkte.enumerated()), id: \.offset) { _, p in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(p.gefunden.symbol) \(p.titel)").font(.subheadline.bold())
                            if let stelle = p.fundstelle {
                                Text("Fundstelle: \(stelle)").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            if let tipp = p.tipp {
                                Text("Tipp: \(tipp)").font(.caption)
                            }
                        }
                    }
                }
                SecondaryButton(title: "Anderes Dokument prüfen", systemImage: "arrow.counterclockwise") { self.ergebnis = nil }
                KIHinweis()
            } else if laedt {
                KILaden(text: "KI sieht das Dokument durch …")
                SecondaryButton(title: "Wird geprüft …", systemImage: "sparkles", isLoading: true) {}
            } else {
                Text("Fotografiere den Antrag oder Nachweis, oder wähle ein PDF (bis ca. 3 MB). Die KI prüft, ob typische Angaben für die Förderung 458 darin vorkommen.")
                    .font(.subheadline).foregroundStyle(BaumioTheme.secondaryText)
                if CameraCapturePicker.isAvailable {
                    SecondaryButton(title: "Kamera", systemImage: "camera") { zeigeKamera = true }
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Foto aus Bibliothek", systemImage: "photo.badge.plus")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                        .background(BaumioTheme.elevatedSurface)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius))
                }
                SecondaryButton(title: "PDF aus Dateien", systemImage: "doc.fill") { zeigeDateien = true }
                KIFehler(text: fehler)
                KIHinweis()
            }
        }
        .sheet(isPresented: $zeigeKamera) {
            CameraCapturePicker { data in Task { await pruefen(data, mimeType: "image/jpeg") } }
        }
        .fileImporter(isPresented: $zeigeDateien, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? await Task.detached(priority: .userInitiated, operation: { try Data(contentsOf: url) }).value else {
                    fehler = KIPruefungError.unreadableFile.localizedDescription
                    return
                }
                await pruefen(data, mimeType: "application/pdf")
            }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await pruefen(data, mimeType: "image/jpeg")
                } else {
                    fehler = KIPruefungError.unreadableFile.localizedDescription
                }
                pickerItem = nil
            }
        }
    }

    private func pruefen(_ data: Data, mimeType: String) async {
        laedt = true; fehler = nil
        defer { laedt = false }
        do { ergebnis = try await model.kiKfWCheck(data: data, mimeType: mimeType) }
        catch { fehler = error.localizedDescription }
    }
}

// MARK: - 3d Mangel per Foto und Sprache

struct MangelFotoSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var fotoData: Data?
    @State private var pickerItem: PhotosPickerItem?
    @State private var zeigeKamera = false
    @State private var text = ""
    @State private var laedt = false
    @State private var speichert = false
    @State private var fehler: String?
    @State private var hatEntwurf = false

    // Entwurf
    @State private var titel = ""
    @State private var beschreibung = ""
    @State private var ort = ""
    @State private var gewerk = ""
    @State private var schweregrad = "mäßig"
    @State private var wichtigkeit = "wichtig"
    @State private var kategorie: String?
    @State private var frist = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()

    var body: some View {
        KISheet(title: "Mangel per Foto") {
            if hatEntwurf {
                entwurfFormular
            } else if laedt {
                KILaden(text: "KI erstellt den Mangel …")
                PrimaryButton(title: "Auswerten", systemImage: "sparkles", isLoading: true) {}
            } else {
                eingabe
            }
        }
        .sheet(isPresented: $zeigeKamera) {
            CameraCapturePicker { data in fotoData = data }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                fotoData = try? await item.loadTransferable(type: Data.self)
                pickerItem = nil
            }
        }
    }

    private var eingabe: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let fotoData, let bild = UIImage(data: fotoData) {
                Image(uiImage: bild).resizable().scaledToFit().frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Foto des Mangels")
            }
            HStack(spacing: 12) {
                if CameraCapturePicker.isAvailable {
                    SecondaryButton(title: "Kamera", systemImage: "camera") { zeigeKamera = true }
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Bibliothek", systemImage: "photo")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                        .background(BaumioTheme.elevatedSurface)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius))
                }
            }
            TextField("Was ist das Problem? Wo? Welche Firma?", text: $text, axis: .vertical)
                .lineLimit(3...6)
                .padding(12)
                .background(BaumioTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("Tipp: Mit dem Mikrofon auf der Tastatur kannst du den Text diktieren.")
                .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
            KIFehler(text: fehler)
            PrimaryButton(title: "Auswerten", systemImage: "sparkles") { Task { await auswerten() } }
                .disabled(fotoData == nil)
                .opacity(fotoData == nil ? 0.4 : 1)
            KIHinweis()
        }
    }

    private var entwurfFormular: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Entwurf – bitte prüfen und anpassen").font(.headline)
            feld("Titel", text: $titel)
            feld("Beschreibung", text: $beschreibung, mehrzeilig: true)
            feld("Ort", text: $ort)
            Picker("Gewerk", selection: $gewerk) {
                Text("Keines").tag("")
                ForEach(model.kiGewerkNamen, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Schadensgrad", selection: $schweregrad) {
                ForEach(MangelFormat.schweregrade, id: \.self) { Text($0.capitalized).tag($0) }
            }
            Picker("Wichtigkeit", selection: $wichtigkeit) {
                ForEach(MangelFormat.wichtigkeiten, id: \.self) { Text($0.capitalized).tag($0) }
            }
            DatePicker("Frist", selection: $frist, displayedComponents: .date)
            KIFehler(text: fehler)
            PrimaryButton(title: speichert ? "Speichert …" : "Mangel speichern", systemImage: "checkmark", isLoading: speichert) { Task { await speichern() } }
                .disabled(speichert || titel.trimmingCharacters(in: .whitespaces).isEmpty)
            SecondaryButton(title: "Verwerfen", systemImage: "trash") { hatEntwurf = false }
            KIHinweis()
        }
    }

    private func feld(_ titel: String, text: Binding<String>, mehrzeilig: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(titel).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
            TextField(titel, text: text, axis: mehrzeilig ? .vertical : .horizontal)
                .lineLimit(mehrzeilig ? 2...8 : 1...2)
                .padding(10)
                .background(BaumioTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func auswerten() async {
        guard let fotoData else { return }
        laedt = true; fehler = nil
        defer { laedt = false }
        do {
            let e = try await model.kiMangelErfassen(text: text, imageData: fotoData)
            titel = e.titel
            beschreibung = e.beschreibung
            ort = e.ort ?? ""
            gewerk = e.gewerk.flatMap { model.trade(named: $0) }.map { $0.company.isEmpty ? $0.name : $0.company } ?? ""
            schweregrad = e.severity
            wichtigkeit = e.importance
            kategorie = e.category
            frist = Calendar.current.date(byAdding: .day, value: Maengelruege.fristTage, to: Date()) ?? Date()
            hatEntwurf = true
        } catch {
            fehler = error.localizedDescription
        }
    }

    private func speichern() async {
        speichert = true; fehler = nil
        defer { speichert = false }
        do {
            let defekt = try await model.createDefect(
                description: MangelFormat.beschreibung(titel: titel, beschreibung: beschreibung, ort: ort),
                trade: gewerk,
                deadline: frist,
                severity: schweregrad,
                importance: wichtigkeit,
                status: "offen",
                category: kategorie,
                tradeID: model.trade(named: gewerk)?.id
            )
            if let fotoData {
                let jpeg = ImageCompression.compressedJPEG(from: fotoData) ?? fotoData
                do { try await model.addDefectPhoto(defekt, imageData: jpeg) }
                catch { model.actionError = "Der Mangel wurde gespeichert, das Foto konnte aber nicht angehängt werden: \(error.localizedDescription)" }
            }
            dismiss()
        } catch {
            fehler = error.localizedDescription
        }
    }
}

// MARK: - 4 Mängelrüge als PDF

struct MaengelrugeSheet: View {
    let defect: DefectItem
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var vob = false
    @State private var abgenommen = false
    @State private var erstellt = false
    @State private var teilen: ShareableURL?
    @State private var fehler: String?

    private var frist: Date { Maengelruege.frist(mangelFrist: defect.deadline) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Grundlage") {
                    Toggle("VOB/B ist vereinbart (sonst BGB)", isOn: $vob)
                    Toggle("Leistung ist bereits abgenommen", isOn: $abgenommen)
                    Text("Rechtsgrundlage: \(Maengelruege.rechtsgrundlage(vob: vob, abgenommen: abgenommen))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Frist") {
                    Text("Beseitigung bis \(frist.formatted(date: .long, time: .omitted))")
                    Text("Liegt die Frist des Mangels in der Zukunft, wird sie übernommen, sonst gelten 14 Tage ab heute.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    if let fehler { Text(fehler).foregroundStyle(BaumioTheme.danger) }
                    Button(erstellt ? "Wird erstellt …" : "PDF erstellen und teilen") { Task { await erstellen() } }
                        .disabled(erstellt)
                }
                Section {
                    Text(Maengelruege.fussHinweis).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Mängelrüge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .sheet(item: $teilen) { ShareSheet(items: [$0.url]) }
        }
    }

    private func erstellen() async {
        erstellt = true; fehler = nil
        defer { erstellt = false }
        var fotos: [UIImage] = []
        for ref in (model.defectPhotos[defect.id] ?? []).prefix(4) {
            guard let url = try? await model.photoURL(bucket: "defect-photos", path: ref.storagePath),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let bild = UIImage(data: data) else { continue }
            fotos.append(bild)
        }
        let firma = model.trade(named: defect.trade)
        let seite = MaengelrugePDFPage(
            absender: model.displayName,
            empfaenger: defect.trade.isEmpty ? "Ausführendes Unternehmen" : defect.trade,
            empfaengerAdresse: firma?.address ?? "",
            projekt: model.selectedProject?.name ?? "",
            projektAdresse: model.selectedProject?.address ?? "",
            datum: Date(),
            mangelTitel: defect.title,
            mangelText: MaengelrugePDFPage.beschreibungOhneTitel(defect.description),
            frist: frist,
            vob: vob,
            abgenommen: abgenommen,
            fotos: fotos
        )
        if let url = PDFExporter.export(seite, fileName: "Maengelruege.pdf") {
            teilen = ShareableURL(url: url)
        } else {
            fehler = "Das PDF konnte nicht erstellt werden."
        }
    }
}

struct MaengelrugePDFPage: View {
    let absender: String
    let empfaenger: String
    let empfaengerAdresse: String
    let projekt: String
    let projektAdresse: String
    let datum: Date
    let mangelTitel: String
    let mangelText: String
    let frist: Date
    let vob: Bool
    let abgenommen: Bool
    let fotos: [UIImage]

    /// Die erste Zeile der Beschreibung ist der Titel und steht im PDF schon extra.
    static func beschreibungOhneTitel(_ beschreibung: String) -> String {
        beschreibung.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var grundlage: String { Maengelruege.rechtsgrundlage(vob: vob, abgenommen: abgenommen) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !absender.isEmpty {
                Text(absender).font(.system(size: 11)).foregroundStyle(Color(hex: "555555"))
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(empfaenger).font(.system(size: 13, weight: .semibold))
                    if !empfaengerAdresse.isEmpty { Text(empfaengerAdresse).font(.system(size: 12)) }
                }
                Spacer()
                Text(datum.formatted(date: .long, time: .omitted)).font(.system(size: 12))
            }
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 2) {
                Text("Bauvorhaben: \(projekt)").font(.system(size: 12, weight: .semibold))
                if !projektAdresse.isEmpty { Text(projektAdresse).font(.system(size: 12)) }
            }
            .padding(.top, 10)

            Text(Maengelruege.betreff).font(.system(size: 16, weight: .bold)).padding(.top, 6)

            Text("Sehr geehrte Damen und Herren,").font(.system(size: 12))
            Text("bei dem oben genannten Bauvorhaben haben wir an Ihrer Leistung folgenden Mangel festgestellt:")
                .font(.system(size: 12))

            VStack(alignment: .leading, spacing: 4) {
                Text(mangelTitel).font(.system(size: 13, weight: .bold))
                if !mangelText.isEmpty { Text(mangelText).font(.system(size: 12)) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: "F5F7FA"))

            if !fotos.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(fotos.indices, id: \.self) { i in
                        Image(uiImage: fotos[i]).resizable().scaledToFill()
                            .frame(height: 170).frame(maxWidth: .infinity).clipped()
                    }
                }
            }

            Text("Wir rügen diesen Mangel und fordern Sie gemäß \(grundlage) auf, ihn bis spätestens \(frist.formatted(date: .long, time: .omitted)) zu beseitigen.")
                .font(.system(size: 12))
            Text(Maengelruege.folgesatz(vob: vob, abgenommen: abgenommen)).font(.system(size: 12))
            Text("Mit freundlichen Grüßen").font(.system(size: 12)).padding(.top, 4)

            VStack(alignment: .leading, spacing: 3) {
                Spacer().frame(height: 46)
                Rectangle().fill(Color(hex: "222222")).frame(width: 260, height: 1)
                Text("Ort, Datum, Unterschrift").font(.system(size: 9)).foregroundStyle(Color(hex: "777777"))
            }

            Text(Maengelruege.fussHinweis).font(.system(size: 9)).foregroundStyle(Color(hex: "777777")).padding(.top, 8)
        }
        .foregroundStyle(Color.black)
        .padding(44).frame(width: 794, alignment: .leading).background(Color.white)
    }
}
