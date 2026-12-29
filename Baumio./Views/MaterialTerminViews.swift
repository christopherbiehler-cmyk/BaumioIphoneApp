import SwiftUI

// Oberfläche für „Material ↔ Bauzeitplan“: Ampeltext, „Jetzt bestellen“, Vorschläge und die Materialauswahl je Termin.

extension AmpelFarbe {
    var farbe: Color {
        switch self {
        case .rot: BaumioTheme.danger
        case .gelb: BaumioTheme.warning
        case .gruen: BaumioTheme.success
        case .grau: BaumioTheme.secondaryText
        }
    }
}

extension BaumioAppViewModel {
    /// Ampeltext eines Materials: Pro genau mit Datum, kostenlos nur grob. Retour-Material hat keine Ampel.
    func materialAmpel(_ material: MaterialItem, plan: MaterialPlan) -> (text: String, farbe: AmpelFarbe)? {
        guard material.statusWert != "retour", let termin = plan.termin(material) else { return nil }
        return isPro
            ? MaterialTerminRechner.ampel(termin, orderer: material.orderer)
            : MaterialTerminRechner.grobeAmpel(termin)
    }
}

/// „⏱ Bestellen bis 28.01.“ unter einer Materialposition.
struct MaterialAmpelZeile: View {
    let text: String
    let farbe: AmpelFarbe

    var body: some View {
        Text("⏱ \(text)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(farbe.farbe)
            .accessibilityLabel("Termin: \(text)")
    }
}

/// Karte „Jetzt bestellen (n)“. Kostenlos nur die Anzahl, mit Hinweis auf Baumio Pro.
struct MaterialJetztBestellenCard: View {
    @Bindable var model: BaumioAppViewModel
    let plan: MaterialPlan

    var body: some View {
        let eintraege = plan.jetztBestellen
        if !eintraege.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Jetzt bestellen (\(eintraege.count))")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    if model.isPro {
                        ForEach(eintraege, id: \.material.id) { eintrag in
                            zeile(eintrag.material, eintrag.termin)
                        }
                    } else {
                        Text("Welches Material wann bestellt werden muss, zeigt dir Baumio Pro.")
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.secondaryText)
                        Button { model.selectedSection = .pricing } label: {
                            Label("Baumio Pro ansehen", systemImage: "crown.fill")
                                .font(.footnote.bold())
                                .foregroundStyle(BaumioTheme.accent)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func zeile(_ material: MaterialItem, _ termin: MaterialTermin) -> some View {
        let ampel = MaterialTerminRechner.ampel(termin, orderer: material.orderer)
        var teile: [String] = []
        if let schritt = termin.schritt { teile.append("für \(schritt.title)") }
        if let bedarf = termin.bedarf { teile.append("gebraucht am \(MaterialTerminRechner.kurzDatum(bedarf))") }
        teile.append("Lieferzeit \(termin.lieferzeit) Arbeitstage" + (termin.lieferzeitIstRichtwert ? " (Richtwert)" : ""))
        return VStack(alignment: .leading, spacing: 4) {
            Text(material.name).font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
            Text(ampel.text).font(.caption.weight(.semibold)).foregroundStyle(ampel.farbe.farbe)
            Text(teile.joined(separator: " · ")).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
            if model.canEditSelectedProject {
                Button("Ist bestellt") {
                    model.handle { try await model.markiereMaterialBestellt(material) }
                }
                .font(.footnote.bold())
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Karte „Vorschläge zum Bauzeitplan“. Der Nutzer bestätigt jede Zuordnung selbst.
struct MaterialVorschlaegeCard: View {
    @Bindable var model: BaumioAppViewModel
    let plan: MaterialPlan

    var body: some View {
        let vorschlaege = plan.vorschlaege.compactMap { v -> (MaterialItem, ScheduleItem)? in
            guard let m = model.materials.first(where: { $0.id == v.materialID }),
                  let s = model.schedule.first(where: { $0.id == v.schrittID }) else { return nil }
            return (m, s)
        }
        if !vorschlaege.isEmpty {
            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Vorschläge zum Bauzeitplan")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    ForEach(vorschlaege, id: \.0.id) { material, schritt in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(material.name).font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
                                Text("→ \(schritt.title) · \(schritt.date.formatted(.dateTime.day().month(.twoDigits)))")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer(minLength: 0)
                            if model.canEditSelectedProject {
                                Button("Zuordnen") {
                                    model.handle { try await model.ordneMaterialZu(material, schritt: schritt) }
                                }
                                .font(.footnote.bold())
                                .buttonStyle(.bordered)
                                .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Liste zum Anhaken mehrerer Materialien für einen Termin; Abhaken löst die Zuordnung.
struct MaterialZuordnungSheet: View {
    @Bindable var model: BaumioAppViewModel
    let schritt: ScheduleItem
    @Environment(\.dismiss) private var dismiss
    @State private var ausgewaehlt: Set<UUID> = []
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            List {
                if model.materials.isEmpty {
                    Text("Noch kein Material angelegt. Lege Material in der Materialliste an.")
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                ForEach(model.materials) { material in
                    Button {
                        if ausgewaehlt.contains(material.id) { ausgewaehlt.remove(material.id) } else { ausgewaehlt.insert(material.id) }
                    } label: {
                        HStack {
                            Image(systemName: ausgewaehlt.contains(material.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(ausgewaehlt.contains(material.id) ? BaumioTheme.accent : BaumioTheme.secondaryText)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(material.name).foregroundStyle(BaumioTheme.primaryText)
                                Text(material.deliveryStatus).font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(ausgewaehlt.contains(material.id) ? .isSelected : [])
                }
            }
            .navigationTitle("Material für \(schritt.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Speichert" : "Fertig") {
                        isSaving = true
                        let auswahl = ausgewaehlt
                        model.handle {
                            defer { isSaving = false }
                            try await model.setzeMaterialien(fuer: schritt, ausgewaehlt: auswahl)
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                }
            }
        }
        .onAppear {
            ausgewaehlt = Set(model.materials.filter { $0.appointmentID == schritt.id }.map(\.id))
        }
    }
}
