import SwiftUI

// ============================================================
// BAUMIO – Screen „KI-Plan importieren“ (inkl. „Plan aktualisieren“)
// Funktionsgleich zu Web (ImportClient.tsx) und Android (PlanImportScreen).
// Die Logik steckt in PlanImport.swift / PlanAbgleich.swift – hier nur Oberfläche.
// ============================================================

/// Öffnet den Import-Screen (optional mit Vorauswahl des Projekts und vorausgefülltem Text).
struct KIImportAnfrage: Identifiable {
    let id = UUID()
    var projektID: UUID?
    var text = ""
}

/// Exakt der Text aus Schritt 2 (wie im Web).
let kiVorbereitungsPrompt = """
Fasse unseren Plan bitte für den Import in Baumio zusammen, als gegliederten Text:
1. Projekt: Name, Art (Neubau/Sanierung/Renovierung/Anbau), geplanter Start, Budget
2. Arbeitsschritte in Reihenfolge: je Schritt Gewerk, wer es ausführt (Handwerker oder Eigenleistung), Dauer in Arbeitstagen und welche Schritte vorher fertig sein müssen
3. Kosten in Euro: Handwerker und Dienstleistungen; bei Eigenleistung keinen Lohn, nur echte Ausgaben wie Leihgeräte oder Entsorgung (Material NICHT doppelt aufführen)
4. Materialliste mit Menge, Einheit und Einzelpreis
5. To-dos für mich als Bauherr
6. Offene Fragen und Entscheidungen
"""

private let kiMaxZeichen = 60_000

private enum KIPhase { case eingabe, laedt, vorschau, fertig }

private enum KIEditZiel: Identifiable {
    case termin(String), kosten(String), material(String), aufgabe(String)

    var id: String {
        switch self {
        case .termin(let r): "t:\(r)"
        case .kosten(let r): "k:\(r)"
        case .material(let r): "m:\(r)"
        case .aufgabe(let r): "a:\(r)"
        }
    }
}

struct KIImportView: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss

    /// nil = neues Projekt.
    @State private var zielID: UUID?
    @State private var text: String
    @State private var phase: KIPhase = .eingabe

    @State private var plan = ImportPlan()
    @State private var startDatum = Date()
    @State private var bestand = PlanBestand()
    @State private var bestehendeGewerke: [String] = []
    @State private var bestandGeladen = false

    /// true = „Plan aktualisieren“ (Abgleich), false = alles zusätzlich importieren.
    @State private var abgleichModus = false
    @State private var abgleich: [AbgleichEintrag] = []
    @State private var auswahl: [String: Bool] = [:]
    @State private var planung = TerminPlanung(termine: [:], projektStart: nil, projektEnde: nil, warnungen: [])
    @State private var befunde: [Befund] = []
    @State private var uebernommen: Set<String> = []
    @State private var fragenAlsAufgaben = true

    @State private var fehler: String?
    @State private var fehlerLimit = false
    @State private var speichert = false
    @State private var ergebnis: PlanImportErgebnis?
    @State private var loeschenBestaetigen = false
    @State private var edit: KIEditZiel?
    @State private var kopiert = false
    @State private var rueckgaengigBestaetigen = false
    @State private var rueckgaengigLaeuft = false
    @State private var rueckgaengigMeldung: String?
    @State private var rueckgaengigFehler: String?

    init(model: BaumioAppViewModel, anfrage: KIImportAnfrage) {
        self.model = model
        _text = State(initialValue: anfrage.text)
        let eigene = model.importZielProjekte
        if let id = anfrage.projektID, eigene.contains(where: { $0.id == id }) {
            _zielID = State(initialValue: id)
        } else if let sel = model.selectedProject, eigene.contains(where: { $0.id == sel.id }) {
            _zielID = State(initialValue: sel.id)
        } else {
            _zielID = State(initialValue: nil)
        }
    }

    // MARK: Abgeleitete Werte

    private var zielProjekt: Project? { zielID.flatMap { id in model.projects.first { $0.id == id } } }
    private var zielName: String { zielProjekt?.name ?? plan.projekt.name }
    private var startISO: String { BaumioDateFormatter.string(from: startDatum) }
    private var heute: String { BaumioDateFormatter.string(from: Date()) }
    private var zahlen: AbgleichZahlen { zaehle(abgleich) }

    private var zumLoeschen: Int {
        abgleich.filter { $0.art == .entfaellt && $0.aktiv && $0.geschuetzt == nil }.count
    }

    /// Plan inklusive der offenen Fragen als „Klären: …“-Aufgaben (wenn gewünscht).
    private var wirksamerPlan: ImportPlan {
        var p = plan
        if fragenAlsAufgaben {
            for (i, frage) in p.offeneFragen.enumerated() {
                p.aufgaben.append(PlanAufgabe(id: "q\(i + 1)", titel: String("Klären: \(frage)".prefix(200))))
            }
        }
        return p
    }

    private var letzterImportDatum: String? {
        bestand.letzterImport.map { formatDatum(String($0.prefix(10))) }
    }

    private var hatFruehherenImport: Bool { zielID != nil && bestand.vorhanden }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch phase {
                    case .eingabe: eingabe
                    case .laedt: laedt
                    case .vorschau: vorschau
                    case .fertig: fertig
                    }
                }
                .padding(16)
            }
            .background(BaumioTheme.background)
            .navigationTitle("KI-Plan importieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(phase == .fertig ? "Fertig" : "Abbrechen") { dismiss() }
                        .disabled(speichert)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if phase == .vorschau { aktionsleiste }
            }
            .interactiveDismissDisabled(phase == .laedt || speichert)
            .sheet(item: $edit) { ziel in
                KIEintragEditor(plan: $plan, ziel: ziel)
            }
            .alert("Einträge löschen?", isPresented: $loeschenBestaetigen) {
                Button("Löschen und übernehmen", role: .destructive) { speichern() }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("\(zumLoeschen) Einträge werden aus dem Projekt gelöscht. Du kannst den ganzen Import danach rückgängig machen.")
            }
            .alert("Letzten Import rückgängig machen?", isPresented: $rueckgaengigBestaetigen) {
                Button("Rückgängig machen", role: .destructive) { importRueckgaengig() }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Neu angelegte Einträge aus dem Import vom \(letzterImportDatum ?? "–") werden entfernt, geänderte und gelöschte kommen in den alten Stand zurück. Was du inzwischen erledigt, bezahlt, bestellt oder selbst geändert hast, bleibt erhalten.")
            }
            .task(id: zielID) { await ladeBestand() }
            .onChange(of: plan) { neuBerechnen() }
            .onChange(of: startDatum) { neuBerechnen() }
            .onChange(of: fragenAlsAufgaben) { neuBerechnen() }
            .onChange(of: abgleichModus) { neuBerechnen() }
        }
    }

    // MARK: Schritt 1–3: Eingabe

    private var eingabe: some View {
        VStack(alignment: .leading, spacing: 14) {
            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("So funktioniert's").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    schrittText("1", "Besprich dein Bauvorhaben mit einer KI deiner Wahl (z. B. ChatGPT, Claude oder Gemini) und entwickle den Plan.")
                    schrittText("2", "Lass dir den Plan mit diesem Auftrag zusammenfassen:")
                    Text(kiVorbereitungsPrompt)
                        .font(.footnote)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(BaumioTheme.elevatedSurface)
                        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                        .textSelection(.enabled)
                    SecondaryButton(title: kopiert ? "Kopiert ✓" : "Text kopieren", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = kiVorbereitungsPrompt
                        kopiert = true
                    }
                    schrittText("3", "Füge die Antwort deiner KI unten ein.")
                }
            }

            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ziel").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    Picker("Projekt", selection: $zielID) {
                        ForEach(model.importZielProjekte) { Text($0.name).tag(Optional($0.id)) }
                        if model.canCreateProject { Text("+ Neues Projekt").tag(UUID?.none) }
                    }
                    .pickerStyle(.menu)
                    .tint(BaumioTheme.accent)
                    .accessibilityLabel("Zielprojekt")
                }
            }

            if hatFruehherenImport, let datum = letzterImportDatum {
                VStack(alignment: .leading, spacing: 10) {
                    Text("🔄 Für „\(zielName)“ gibt es schon einen KI-Import vom \(datum). Hast du den Plan mit deiner KI überarbeitet? Füge einfach den kompletten neuen Stand ein. Baumio zeigt dir vorher, was neu ist, was sich geändert hat und was entfällt – geändert wird erst, wenn du bestätigst.")
                        .font(.footnote)
                        .foregroundStyle(BaumioTheme.primaryText)
                    if bestand.letzterImportID != nil {
                        Button { rueckgaengigBestaetigen = true } label: {
                            Text(rueckgaengigLaeuft ? "Wird zurückgenommen …" : "↩︎ Letzten Import rückgängig machen")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(BaumioTheme.accent)
                        .disabled(rueckgaengigLaeuft)
                    }
                    if let fehler = rueckgaengigFehler {
                        Text(fehler).font(.footnote).foregroundStyle(BaumioTheme.danger)
                    }
                }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BaumioTheme.info.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
            }

            if let meldung = rueckgaengigMeldung {
                Text(meldung)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BaumioTheme.success)
            }

            BaumioCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Schritt 3: Antwort deiner KI hier einfügen").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    TextEditor(text: $text)
                        .frame(minHeight: 200)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(BaumioTheme.elevatedSurface)
                        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                        .accessibilityLabel("Plan deiner KI")
                    Text("\(text.count.formatted()) / \(kiMaxZeichen.formatted()) Zeichen")
                        .font(.caption)
                        .foregroundStyle(text.count > kiMaxZeichen ? BaumioTheme.danger : BaumioTheme.secondaryText)
                    Text("Der Text wird nur zur Auswertung an unseren KI-Dienst übermittelt und nicht gespeichert. Bitte keine Passwörter oder Kontodaten einfügen.")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                    if !model.isPro {
                        Text("Im Gratis-Plan: 3 KI-Importe pro Woche.")
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
            }

            if let fehler {
                VStack(alignment: .leading, spacing: 8) {
                    Text(fehler).font(.footnote).foregroundStyle(BaumioTheme.danger)
                    if fehlerLimit {
                        Button("Baumio Pro ansehen") {
                            dismiss()
                            model.selectedSection = .pricing
                        }
                        .font(.footnote.weight(.semibold))
                        .tint(BaumioTheme.accent)
                    }
                }
            }

            let leer = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let zuLang = text.count > kiMaxZeichen
            HStack(alignment: .center, spacing: 12) {
                Button { auswerten() } label: {
                    Text("✨ Plan auswerten")
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(BaumioTheme.accent)
                .foregroundStyle(.black)
                .disabled(leer || zuLang)
                if leer {
                    Text("Zuerst oben den Plan aus deinem KI-Chat einfügen.")
                        .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                } else if zuLang {
                    Text("Der Text ist zu lang (max. \(kiMaxZeichen.formatted()) Zeichen).")
                        .font(.footnote).foregroundStyle(BaumioTheme.danger)
                }
            }
        }
    }

    private func schrittText(_ nr: String, _ s: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(nr)
                .font(.caption.bold())
                .foregroundStyle(.black)
                .frame(width: 22, height: 22)
                .background(Circle().fill(BaumioTheme.accent))
                .accessibilityHidden(true)
            Text(s).font(.subheadline).foregroundStyle(BaumioTheme.primaryText)
        }
    }

    private var laedt: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Die KI liest deinen Plan … (ca. 10–30 Sekunden)")
                .font(.subheadline)
                .foregroundStyle(BaumioTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    // MARK: Vorschau

    @ViewBuilder
    private var vorschau: some View {
        if abgleichModus, let ziel = zielProjekt {
            updateBanner(ziel)
        } else if hatFruehherenImport {
            Button { abgleichModus = true } label: {
                Text("Zurück zum Abgleich")
                    .font(.footnote.weight(.semibold))
            }
            .tint(BaumioTheme.accent)
            Text("Alles zusätzlich zu importieren kann Einträge doppeln, die schon aus dem früheren Import stammen.")
                .font(.caption).foregroundStyle(BaumioTheme.warning)
        }

        projektKarte
        hinweise
        bauplanCheckKarte
        fragenKarte
        gewerkeKarte
        if !plan.phasen.isEmpty { phasenKarte }

        if abgleichModus {
            abgleichBereich(.geaendert, titel: "✏️ Geändert", erklaerung: nil)
            abgleichBereich(.neu, titel: "➕ Neu", erklaerung: nil)
            abgleichBereich(.entfaellt, titel: "➖ Nicht mehr im Plan", erklaerung: "Sie bleiben erhalten – außer du hakst sie zum Löschen an.")
        } else {
            termineKarte
            kostenKarte
            materialKarte
            aufgabenKarte
        }

        if let fehler {
            Text(fehler).font(.footnote).foregroundStyle(BaumioTheme.danger)
            if fehlerLimit {
                Button("Baumio Pro ansehen") {
                    dismiss()
                    model.selectedSection = .pricing
                }
                .font(.footnote.weight(.semibold))
                .tint(BaumioTheme.accent)
            }
        }
    }

    private func updateBanner(_ ziel: Project) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("🔄 Plan wird aktualisiert").font(.headline).foregroundStyle(BaumioTheme.primaryText)
            Text("Für „\(ziel.name)“ gibt es einen KI-Import vom \(letzterImportDatum ?? "–"). Baumio gleicht ab: Neues wird ergänzt, Geändertes aktualisiert, Entfallenes nur auf deinen Wunsch entfernt. Erledigtes, Bezahltes, Bestelltes und deine eigenen Änderungen bleiben unberührt.")
                .font(.footnote).foregroundStyle(BaumioTheme.primaryText)
            Text("➕ \(zahlen.neu) neu · ✏️ \(zahlen.geaendert) geändert · ➖ \(zahlen.entfaellt) nicht mehr im Plan · = \(zahlen.gleich) unverändert")
                .font(.footnote.weight(.semibold)).foregroundStyle(BaumioTheme.primaryText)
            Button { abgleichModus = false } label: {
                Text("Stattdessen alles zusätzlich importieren").font(.footnote.weight(.semibold))
            }
            .tint(BaumioTheme.accent)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BaumioTheme.info.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous))
    }

    private var projektKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                if zielID == nil {
                    Text("Neues Projekt").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    TextField("Projektname", text: $plan.projekt.name)
                        .textFieldStyle(.roundedBorder)
                    Picker("Art", selection: $plan.projekt.typ) {
                        ForEach(planProjektTypen, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .tint(BaumioTheme.accent)
                    HStack {
                        Text("Budget (€)").foregroundStyle(BaumioTheme.secondaryText)
                        TextField("optional", value: $plan.projekt.budget, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                } else {
                    Text("Ziel: \(zielName)").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                }
                DatePicker("Startdatum", selection: $startDatum, displayedComponents: .date)
                    .environment(\.locale, Locale(identifier: "de_DE"))
                if let ende = planung.projektEnde {
                    HStack {
                        Text("Voraussichtlich fertig").foregroundStyle(BaumioTheme.secondaryText)
                        Spacer()
                        Text(formatDatum(ende)).font(.subheadline.weight(.semibold)).foregroundStyle(BaumioTheme.primaryText)
                    }
                }
            }
        }
    }

    // MARK: Hinweise

    private var hinweiseListe: [String] {
        var h: [String] = []
        let p = wirksamerPlan
        let neue = neueGewerke(p, bestehend: bestehendeGewerke)
        let gesamt = bestehendeGewerke.count + neue.count
        if !model.isPro && gesamt > BaumioAppViewModel.freeTradeLimit {
            h.append("Im Gratis-Plan sind \(BaumioAppViewModel.freeTradeLimit) Gewerke pro Projekt möglich. Dieser Import würde \(gesamt) ergeben – wähle Gewerke ab oder nutze Baumio Pro.")
        }
        let doppel = moeglicheDoppelungen(p)
        if !doppel.isEmpty {
            let namen = doppel.compactMap { d in p.material.first { $0.id == d.materialID }?.name }.prefix(3).joined(separator: ", ")
            h.append("Material wird in Baumio schon als Kosten mitgerechnet. „\(namen)“ steht zusätzlich als Kostenposition – bitte eine davon abwählen, sonst zählt es doppelt.")
        }
        let lohn = lohnBeiEigenleistung(p)
        if !lohn.isEmpty {
            h.append("Für Eigenleistung fällt kein Lohn an, trotzdem steht \(lohn.count == 1 ? "eine Lohnposition" : "\(lohn.count) Lohnpositionen") bei einem Gewerk in Eigenleistung. Bitte prüfen.")
        }
        if p.reihenfolgeAusListe {
            h.append("Die KI hat keine Abhängigkeiten angegeben – die Termine laufen in der Reihenfolge der Liste nacheinander.")
        }
        let geschaetzt = p.termine.filter { $0.aktiv && $0.schaetzung }.count
        if geschaetzt > 0 {
            h.append("Bei \(geschaetzt) \(geschaetzt == 1 ? "Termin" : "Terminen") ist die Dauer geschätzt (mit ~ markiert).")
        }
        let budget = zielID == nil ? plan.projekt.budget : zielProjekt.map { NSDecimalNumber(decimal: $0.budget).doubleValue }
        let summe = planSummen(p).gesamt
        if let budget, budget > 0, summe > budget {
            h.append("Kosten und Material zusammen (\(planEuro(summe))) liegen über dem Budget (\(planEuro(budget))).")
        }
        h.append(contentsOf: planung.warnungen)
        return h
    }

    @ViewBuilder
    private var hinweise: some View {
        let liste = hinweiseListe
        if !liste.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Hinweise").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    ForEach(liste, id: \.self) { h in
                        Text("⚠️ \(h)").font(.footnote).foregroundStyle(BaumioTheme.primaryText)
                    }
                }
            }
        }
    }

    // MARK: Bauplan-Check

    private func berechneBefunde(_ p: ImportPlan, _ pl: TerminPlanung) -> [Befund] {
        guard !model.bauplanRegeln.isEmpty, !pl.termine.isEmpty else { return [] }
        var gewerke: [String: PlanGewerk] = [:]
        for g in p.gewerke { gewerke[g.ref] = g }
        let termine: [CheckTermin] = p.termine.filter(\.aktiv).compactMap { t in
            guard let g = pl.termine[t.ref] else { return nil }
            let gw = t.gewerkRef.flatMap { gewerke[$0] }
            return CheckTermin(ref: t.ref, titel: t.titel, gewerk: gw?.name, start: g.start, ende: g.ende,
                               dauerTage: t.dauerTage, eigenleistung: gw?.eigenleistung ?? false)
        }
        let material = p.material.filter(\.aktiv).map { CheckMaterial(name: $0.name, menge: $0.menge, einheit: $0.einheit) }
        let kosten = p.kosten.filter(\.aktiv).map {
            CheckKosten(id: $0.id, beschreibung: $0.beschreibung, betrag: $0.betrag, kategorie: $0.kategorie,
                        gewerk: $0.gewerkRef.flatMap { gewerke[$0]?.name })
        }
        return BauplanCheck.pruefeBauplan(regeln: model.bauplanRegeln, termine: termine, material: material, kosten: kosten, pro: model.isPro, preisfaktor: zielProjekt?.preisfaktor ?? 1)
    }

    /// Übernimmt einen Vorschlag des Bauplan-Checks (Wartezeit als Termin, Aufgabe als To-do) in den Plan.
    private func vorschlagUebernehmen(_ b: Befund) {
        guard let v = b.vorschlag else { return }
        if v.art == "aufgabe" {
            plan.aufgaben.append(PlanAufgabe(id: "a\(plan.aufgaben.count + 1)", titel: String(v.titel.prefix(200))))
        } else if v.art == "wartezeit", let vor = v.vorRef, let idx = plan.termine.firstIndex(where: { $0.ref == vor }) {
            let ref = "w\(plan.termine.count + 1)"
            let neu = PlanTermin(
                ref: ref, titel: String(v.titel.prefix(200)), dauerTage: BauplanCheck.kalenderZuArbeitstage(v.tage ?? 1),
                schaetzung: true, nachRefs: [vor], notiz: "Vorschlag aus dem Bauplan-Check"
            )
            plan.termine.insert(neu, at: idx + 1)
            if let nach = v.nachRef, let ni = plan.termine.firstIndex(where: { $0.ref == nach }) {
                plan.termine[ni].nachRefs.append(ref)
            }
        }
        uebernommen.insert(b.id)
    }

    @ViewBuilder
    private var bauplanCheckKarte: some View {
        if !befunde.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("🔎 Bauplan-Check").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    ForEach(befunde) { b in
                        HStack(alignment: .top, spacing: 8) {
                            Text(b.schwere == "warnung" ? "⚠️" : "ℹ️")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(b.text).font(.caption).foregroundStyle(BaumioTheme.primaryText)
                                if let h = b.hinweis, !h.isEmpty {
                                    Text(h).font(.caption2).foregroundStyle(BaumioTheme.secondaryText)
                                }
                                if let v = b.vorschlag, !uebernommen.contains(b.id) {
                                    Button {
                                        vorschlagUebernehmen(b)
                                    } label: {
                                        Text(v.art == "wartezeit"
                                             ? "Wartezeit „\(v.titel)“ als Termin einfügen"
                                             : "„\(v.titel)“ als Aufgabe übernehmen")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .tint(BaumioTheme.accent)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    Text("Richtwerte zur Orientierung, keine Fachplanung. Herstellerangaben und Messungen vor Ort haben Vorrang.")
                        .font(.caption2).foregroundStyle(BaumioTheme.secondaryText)
                }
            }
        }
    }

    // MARK: Fragen, Gewerke, Phasen

    @ViewBuilder
    private var fragenKarte: some View {
        if !plan.offeneFragen.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Offene Fragen").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    ForEach(plan.offeneFragen, id: \.self) { f in
                        Text("• \(f)").font(.footnote).foregroundStyle(BaumioTheme.primaryText)
                    }
                    Toggle("Als Aufgaben „Klären: …“ übernehmen", isOn: $fragenAlsAufgaben)
                        .font(.subheadline)
                        .tint(BaumioTheme.accent)
                }
            }
        }
    }

    private var gewerkeKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Gewerke").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                if plan.gewerke.isEmpty {
                    Text("Keine Gewerke erkannt.").font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                }
                ForEach($plan.gewerke) { $g in
                    let vorhanden = bestehendeGewerke.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == g.name.trimmingCharacters(in: .whitespaces).lowercased() }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            haken($g.aktiv, label: g.name)
                            Text(g.name).font(.subheadline.weight(.semibold)).foregroundStyle(BaumioTheme.primaryText)
                            StatusBadge(title: vorhanden ? "vorhanden" : "neu", color: vorhanden ? BaumioTheme.secondaryText : BaumioTheme.success)
                            Spacer(minLength: 0)
                        }
                        Picker("Ausführung", selection: $g.eigenleistung) {
                            Text("Handwerker").tag(false)
                            Text("Eigenleistung").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .padding(.leading, 34)
                    }
                    .opacity(g.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private var phasenKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Phasen").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                ForEach($plan.phasen) { $ph in
                    HStack(spacing: 10) {
                        haken($ph.aktiv, label: ph.name)
                        Text(ph.name).font(.subheadline).foregroundStyle(BaumioTheme.primaryText)
                        Spacer(minLength: 0)
                    }
                    .opacity(ph.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private func haken(_ isOn: Binding<Bool>, label: String) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Image(systemName: isOn.wrappedValue ? "checkmark.square.fill" : "square")
                .font(.title3)
                .foregroundStyle(isOn.wrappedValue ? BaumioTheme.accent : BaumioTheme.secondaryText)
                .frame(width: 24, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn.wrappedValue ? "ausgewählt" : "nicht ausgewählt")
    }

    // MARK: Import-Listen (neu / ergänzen)

    private var termineKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("📅 Bauzeitplan (\(plan.termine.filter(\.aktiv).count))").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                if plan.termine.isEmpty { leerHinweis("Keine Termine erkannt.") }
                ForEach($plan.termine) { $t in
                    HStack(alignment: .top, spacing: 10) {
                        haken($t.aktiv, label: t.titel)
                        Button { edit = .termin(t.ref) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.titel).font(.subheadline).foregroundStyle(BaumioTheme.primaryText).multilineTextAlignment(.leading)
                                if let g = planung.termine[t.ref], t.aktiv {
                                    Text("\(formatDatum(g.start)) – \(formatDatum(g.ende)) · \(t.schaetzung ? "~" : "")\(t.dauerTage) Tg.\(g.verschoben ? " · verschoben" : "")")
                                        .font(.caption).foregroundStyle(g.verschoben ? BaumioTheme.warning : BaumioTheme.secondaryText)
                                } else {
                                    Text("\(t.schaetzung ? "~" : "")\(t.dauerTage) Tg.").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .opacity(t.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private var kostenKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("💶 Kosten (\(plan.kosten.filter(\.aktiv).count))").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                if plan.kosten.isEmpty { leerHinweis("Keine Kosten erkannt.") }
                ForEach($plan.kosten) { $k in
                    HStack(alignment: .top, spacing: 10) {
                        haken($k.aktiv, label: k.beschreibung)
                        Button { edit = .kosten(k.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.beschreibung).font(.subheadline).foregroundStyle(BaumioTheme.primaryText).multilineTextAlignment(.leading)
                                Text("\(planEuro(k.betrag)) · \(k.kategorie)").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .opacity(k.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private var materialKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("📦 Material (\(plan.material.filter(\.aktiv).count))").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                if plan.material.isEmpty { leerHinweis("Kein Material erkannt.") }
                ForEach($plan.material) { $m in
                    HStack(alignment: .top, spacing: 10) {
                        haken($m.aktiv, label: m.name)
                        Button { edit = .material(m.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.name).font(.subheadline).foregroundStyle(BaumioTheme.primaryText).multilineTextAlignment(.leading)
                                Text("\(m.menge.formatted()) \(m.einheit)" + (m.preisGeschaetzt.map { " · \(planEuro($0)) je Einheit" } ?? ""))
                                    .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .opacity(m.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private var aufgabenKarte: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("✅ Aufgaben (\(plan.aufgaben.filter(\.aktiv).count))").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                if plan.aufgaben.isEmpty { leerHinweis("Keine Aufgaben erkannt.") }
                ForEach($plan.aufgaben) { $a in
                    HStack(alignment: .top, spacing: 10) {
                        haken($a.aktiv, label: a.titel)
                        Button { edit = .aufgabe(a.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.titel).font(.subheadline).foregroundStyle(BaumioTheme.primaryText).multilineTextAlignment(.leading)
                                if let f = a.faelligAm {
                                    Text("fällig \(formatDatum(f))").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                    .opacity(a.aktiv ? 1 : 0.5)
                }
            }
        }
    }

    private func leerHinweis(_ s: String) -> some View {
        Text(s).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
    }

    // MARK: Abgleich-Bereiche (Plan aktualisieren)

    @ViewBuilder
    private func abgleichBereich(_ art: AbgleichArt, titel: String, erklaerung: String?) -> some View {
        let zeilen = abgleich.filter { $0.art == art }
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(titel) (\(zeilen.count))").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                    Spacer()
                    if zeilen.contains(where: { $0.geschuetzt == nil }) {
                        Button("Alle") { setzeAlle(art, an: true) }.font(.caption.weight(.semibold))
                        Button("Keine") { setzeAlle(art, an: false) }.font(.caption.weight(.semibold))
                    }
                }
                .tint(BaumioTheme.accent)
                if let erklaerung {
                    Text(erklaerung).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                }
                if zeilen.isEmpty { leerHinweis("Nichts in diesem Bereich.") }
                ForEach(zeilen) { e in abgleichZeile(e) }
            }
        }
    }

    private func abgleichZeile(_ e: AbgleichEintrag) -> some View {
        let durchgestrichen = e.art == .entfaellt && e.aktiv && e.geschuetzt == nil
        return HStack(alignment: .top, spacing: 10) {
            if e.geschuetzt != nil {
                Text("🔒").frame(width: 24, height: 28).accessibilityLabel("geschützt")
            } else {
                Button { toggle(e) } label: {
                    Image(systemName: e.aktiv ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(e.aktiv ? (e.art == .entfaellt ? BaumioTheme.danger : BaumioTheme.accent) : BaumioTheme.secondaryText)
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(e.titel)
                .accessibilityValue(e.aktiv ? "ausgewählt" : "nicht ausgewählt")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(e.liste.icon) \(e.titel)")
                    .font(.subheadline)
                    .strikethrough(durchgestrichen)
                    .foregroundStyle(durchgestrichen ? BaumioTheme.danger : BaumioTheme.primaryText)
                if let alt = e.altTitel, e.art == .geaendert, importKey(alt) != importKey(e.titel) {
                    Text("bisher: „\(alt)“").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                }
                ForEach(e.felder, id: \.feld) { f in
                    Text("\(f.label): \(f.alt) → \(f.neu)").font(.caption).foregroundStyle(BaumioTheme.primaryText)
                }
                if let grund = e.geschuetzt {
                    Text("🔒 \(grund) – bleibt wie es ist").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                } else if e.selbstGeaendert {
                    Text("von dir geändert – deine Version bleibt, außer du hakst an").font(.caption).foregroundStyle(BaumioTheme.warning)
                }
                if e.unsicher {
                    Text("Zuordnung unsicher – bitte prüfen").font(.caption).foregroundStyle(BaumioTheme.warning)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func toggle(_ e: AbgleichEintrag) {
        guard let i = abgleich.firstIndex(where: { $0.schluessel == e.schluessel }) else { return }
        abgleich[i].aktiv.toggle()
        auswahl[e.schluessel] = abgleich[i].aktiv
    }

    /// „Alle/Keine“ je Bereich – wirkt nur auf nicht geschützte Einträge.
    private func setzeAlle(_ art: AbgleichArt, an: Bool) {
        for i in abgleich.indices where abgleich[i].art == art && abgleich[i].geschuetzt == nil {
            abgleich[i].aktiv = an
            auswahl[abgleich[i].schluessel] = an
        }
    }

    // MARK: Aktionsleiste

    private var aktionsleiste: some View {
        VStack(spacing: 8) {
            if abgleichModus {
                HStack(spacing: 0) {
                    Text("\(zahlen.gewaehlt) Änderungen für „\(zielName)“")
                        .foregroundStyle(BaumioTheme.primaryText)
                    if zumLoeschen > 0 {
                        Text(" · \(zumLoeschen) zum Löschen").foregroundStyle(BaumioTheme.danger)
                    }
                    Spacer(minLength: 0)
                }
                .font(.footnote.weight(.semibold))
            }
            HStack(spacing: 10) {
                Button { phase = .eingabe } label: {
                    Text("← Text ändern").font(.subheadline.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 12)
                }
                .buttonStyle(.bordered)
                .tint(BaumioTheme.secondaryText)
                .disabled(speichert)

                Button {
                    if abgleichModus && zumLoeschen > 0 { loeschenBestaetigen = true } else { speichern() }
                } label: {
                    Group {
                        if speichert { ProgressView().tint(.black) } else {
                            Text(abgleichModus ? "Änderungen übernehmen" : "In Baumio übernehmen").font(.headline)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(BaumioTheme.accent)
                .foregroundStyle(.black)
                .disabled(speichert || (abgleichModus && zahlen.gewaehlt == 0))
            }
            if abgleichModus && zahlen.gewaehlt == 0 {
                Text("Nichts ausgewählt – hake mindestens einen Eintrag an.").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Fertig

    private var fertig: some View {
        VStack(spacing: 14) {
            if let e = ergebnis {
                if e.aktualisiert {
                    Text("✓ Plan aktualisiert – \(e.termine + e.kosten + e.material + e.aufgaben) neu, \(e.geaendert) geändert, \(e.entfernt) entfernt")
                        .font(.headline).foregroundStyle(BaumioTheme.success).multilineTextAlignment(.center)
                    if e.uebersprungen > 0 {
                        Text("\(e.uebersprungen) übersprungen – inzwischen erledigt, bezahlt oder geändert.")
                            .font(.footnote).foregroundStyle(BaumioTheme.secondaryText).multilineTextAlignment(.center)
                    }
                } else {
                    Text("✓ Importiert – \(e.termine) Termine, \(e.kosten) Kosten, \(e.material) Material, \(e.aufgaben) Aufgaben")
                        .font(.headline).foregroundStyle(BaumioTheme.success).multilineTextAlignment(.center)
                }
            }
            PrimaryButton(title: "Fertig", systemImage: "checkmark") { dismiss() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    // MARK: Aktionen

    private func ladeBestand() async {
        bestandGeladen = false
        guard let id = zielID else {
            bestand = PlanBestand()
            bestehendeGewerke = []
            bestandGeladen = true
            return
        }
        let geladen = await model.ladePlanBestand(projektID: id)
        guard !Task.isCancelled else { return }
        bestand = geladen.bestand
        bestehendeGewerke = geladen.gewerke
        bestandGeladen = true
    }

    private func importRueckgaengig() {
        guard let importID = bestand.letzterImportID, !rueckgaengigLaeuft else { return }
        rueckgaengigLaeuft = true
        rueckgaengigFehler = nil
        rueckgaengigMeldung = nil
        Task {
            do {
                let e = try await model.importRueckgaengig(importID: importID)
                rueckgaengigMeldung = e.meldung
                // Der vorherige Import kann jetzt der letzte sein.
                await ladeBestand()
            } catch {
                if case SupabaseError.planLimit = error {} else {
                    rueckgaengigFehler = error.localizedDescription
                }
            }
            rueckgaengigLaeuft = false
        }
    }

    private func neuBerechnen() {
        guard phase == .vorschau else { return }
        let p = wirksamerPlan
        planung = planeTermine(p, startDatum: startISO)
        abgleich = abgleichModus ? mitAuswahl(gleicheAb(p, planung, bestand, heute: heute), auswahl) : []
        befunde = berechneBefunde(p, planung)
    }

    private func auswerten() {
        fehler = nil
        fehlerLimit = false
        phase = .laedt
        Task {
            if !bestandGeladen { await ladeBestand() }
            do {
                let ergebnisPlan = try await model.planAuswerten(
                    text: text, bestehendeGewerke: bestehendeGewerke, bestand: zielID == nil ? PlanBestand() : bestand
                )
                plan = ergebnisPlan
                startDatum = ergebnisPlan.projekt.startDatum.flatMap { BaumioDateFormatter.shared.date(from: $0) } ?? Date()
                auswahl = [:]
                uebernommen = []
                abgleichModus = hatFruehherenImport
                phase = .vorschau
                neuBerechnen()
            } catch {
                fehler = error.localizedDescription
                fehlerLimit = (error as? PlanImportFehler)?.importLimit == true
                phase = .eingabe
            }
        }
    }

    private func speichern() {
        speichert = true
        fehler = nil
        fehlerLimit = false
        let p = wirksamerPlan
        let daten: [String: Any]
        if abgleichModus, let id = zielID {
            daten = baueUpdateDaten(p, planung, abgleich, projektID: id.uuidString)
        } else {
            daten = baueImportDaten(p, ziel: zielID.map { .bestehend(projektID: $0.uuidString) } ?? .neu, startDatum: startISO)
        }
        Task {
            do {
                ergebnis = try await model.importierePlan(daten: daten)
                phase = .fertig
            } catch {
                // Gratis-Grenzen zeigt bereits der zentrale Premium-Hinweis.
                if case SupabaseError.planLimit = error {} else {
                    fehler = error.localizedDescription
                    fehlerLimit = (error as? PlanImportFehler)?.importLimit == true
                }
            }
            speichert = false
        }
    }
}

// MARK: - Eintrag bearbeiten

private struct KIEintragEditor: View {
    @Binding var plan: ImportPlan
    let ziel: KIEditZiel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                switch ziel {
                case .termin(let ref):
                    if let i = plan.termine.firstIndex(where: { $0.ref == ref }) {
                        TextField("Titel", text: $plan.termine[i].titel)
                        Stepper("Dauer: \(plan.termine[i].dauerTage) Arbeitstage", value: $plan.termine[i].dauerTage, in: 1...365)
                    }
                case .kosten(let id):
                    if let i = plan.kosten.firstIndex(where: { $0.id == id }) {
                        TextField("Beschreibung", text: $plan.kosten[i].beschreibung)
                        HStack {
                            Text("Betrag (€)")
                            TextField("0", value: $plan.kosten[i].betrag, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                case .material(let id):
                    if let i = plan.material.firstIndex(where: { $0.id == id }) {
                        TextField("Name", text: $plan.material[i].name)
                        HStack {
                            Text("Menge")
                            TextField("1", value: $plan.material[i].menge, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                        TextField("Einheit", text: $plan.material[i].einheit)
                        HStack {
                            Text("Einzelpreis (€)")
                            TextField("optional", value: $plan.material[i].preisGeschaetzt, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                case .aufgabe(let id):
                    if let i = plan.aufgaben.firstIndex(where: { $0.id == id }) {
                        TextField("Titel", text: $plan.aufgaben[i].titel)
                    }
                }
            }
            .navigationTitle("Eintrag bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { bereinigen(); dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// Hält die Werte im selben Rahmen wie die Normalisierung (leere Titel, Längen, Zahlen > 0).
    private func bereinigen() {
        func titel(_ s: String, _ fallback: String) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? fallback : String(t.prefix(200))
        }
        switch ziel {
        case .termin(let ref):
            if let i = plan.termine.firstIndex(where: { $0.ref == ref }) {
                plan.termine[i].titel = titel(plan.termine[i].titel, "Termin")
                plan.termine[i].schaetzung = false
            }
        case .kosten(let id):
            if let i = plan.kosten.firstIndex(where: { $0.id == id }) {
                plan.kosten[i].beschreibung = titel(plan.kosten[i].beschreibung, "Kosten")
                if !(plan.kosten[i].betrag > 0) { plan.kosten[i].betrag = 1 }
            }
        case .material(let id):
            if let i = plan.material.firstIndex(where: { $0.id == id }) {
                plan.material[i].name = titel(plan.material[i].name, "Material")
                if !(plan.material[i].menge > 0) { plan.material[i].menge = 1 }
                let einheit = plan.material[i].einheit.trimmingCharacters(in: .whitespaces)
                plan.material[i].einheit = einheit.isEmpty ? "Stück" : String(einheit.prefix(20))
                if let p = plan.material[i].preisGeschaetzt, !(p > 0) { plan.material[i].preisGeschaetzt = nil }
            }
        case .aufgabe(let id):
            if let i = plan.aufgaben.firstIndex(where: { $0.id == id }) {
                plan.aufgaben[i].titel = titel(plan.aufgaben[i].titel, "Aufgabe")
            }
        }
    }
}
