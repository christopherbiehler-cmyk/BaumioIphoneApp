import SwiftUI

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = BaumioAppViewModel()
    @AppStorage("hasSeenAppTour") private var hasSeenAppTour = false
    @AppStorage("projectWizardShown") private var projectWizardShown = false
    @State private var showingTour = false
    @State private var showingWizard = false

    var body: some View {
        Group {
            if model.isRestoringSession {
                // Gespeicherte Sitzung wird wiederhergestellt – kein Onboarding-Flackern beim App-Start.
                ZStack {
                    BaumioTheme.background.ignoresSafeArea()
                    VStack(spacing: 16) {
                        BrandHeader(compact: true)
                        ProgressView()
                            .tint(BaumioTheme.accent)
                    }
                }
            } else if !model.hasCompletedOnboarding {
                OnboardingView(model: model)
            } else if !model.isAuthenticated {
                AuthView(model: model)
            } else if horizontalSizeClass == .regular {
                iPadRootView(model: model)
            } else {
                iPhoneRootView(model: model)
            }
        }
        // Tour und Assistent hängen am gemeinsamen Container, damit sie beim Wechsel der
        // Größenklasse (z. B. Auf-/Zuklappen am iPhone Duo) nicht geschlossen werden.
        .fullScreenCover(isPresented: $showingTour, onDismiss: triggerWizardIfNeeded) {
            AppTourView(isPresented: $showingTour)
        }
        .sheet(isPresented: $showingWizard) {
            ProjectSetupWizardView(model: model, isPresented: $showingWizard)
        }
        .sheet(item: $model.kiImportAnfrage) { anfrage in
            KIImportView(model: model, anfrage: anfrage)
        }
        .tint(BaumioTheme.accent)
        .appAppearance()
        .errorToast($model.actionError)
        // baumio://ki-import öffnet den KI-Plan-Import (z. B. aus einer Teilen-Erweiterung oder Kurzbefehlen).
        .onOpenURL { url in
            guard url.scheme == "baumio", url.host == "ki-import", model.isAuthenticated else { return }
            model.kiImportAnfrage = KIImportAnfrage()
        }
        .task {
            PlanLimitPresenter.onShowPro = { model.selectedSection = .pricing }
            await model.restoreSession()
        }
        .onChange(of: model.isAuthenticated) { _, isAuth in
            guard isAuth else { return }
            model.syncAIScanConsent()
            model.touchPlatformIfNeeded()
            Task { await model.syncEntitlementToServer() }
            if !hasSeenAppTour {
                showingTour = true
            } else if model.projects.isEmpty && !projectWizardShown {
                projectWizardShown = true
                showingWizard = true
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Bei Rückkehr in den Vordergrund Pro-Status neu laden,
            // damit z. B. im Backend manuell vergebenes Pro schnell erscheint.
            guard newPhase == .active, model.isAuthenticated else { return }
            Task {
                await model.refreshProStatus()
                await model.scheduleNotificationsIfEnabled()
            }
            model.registerDeviceIfNeeded()
            model.syncAIScanConsent()
            model.touchPlatformIfNeeded()
        }
    }

    private func triggerWizardIfNeeded() {
        guard model.projects.isEmpty && !projectWizardShown else { return }
        projectWizardShown = true
        showingWizard = true
    }
}

/// Aufbau der iPhone-Tab-Leiste: Start | Platz 1 | ⊕ | Platz 2 | Mehr.
/// „Start“ (Dashboard) ist fest, die zwei Plätze sind frei wählbar.
enum TabBarLayout {
    static let slotCount = 2
    static let defaultSlots: [BaumioSection] = [.projects, .schedule, .tasks, .documents]

    /// Wählbare Bereiche (ohne Start und Mehr).
    static func isPinnable(_ section: BaumioSection) -> Bool {
        section != .dashboard && section != .pricing && section != .settings
    }

    /// Gespeicherte Auswahl (höchstens zwei Plätze). Ältere Speicherstände mit
    /// vier Bereichen werden übernommen, Start wird dabei übersprungen.
    static func storedSlots(from string: String) -> [BaumioSection] {
        var result: [BaumioSection] = []
        for part in string.split(separator: ",") {
            guard let section = BaumioSection(rawValue: String(part)),
                  isPinnable(section), !result.contains(section) else { continue }
            result.append(section)
        }
        return Array(result.prefix(slotCount))
    }

    /// Gespeicherte Auswahl, mit Standard-Bereichen auf zwei Plätze aufgefüllt.
    static func slots(from string: String) -> [BaumioSection] {
        var result = storedSlots(from: string)
        for section in defaultSlots where result.count < slotCount && !result.contains(section) {
            result.append(section)
        }
        return result
    }
}

/// Ziel eines Tipps im „Neu erfassen“-Blatt.
private enum CreateDestination: Identifiable {
    case form(QuickAddKind)
    case pricing

    var id: String {
        switch self {
        case .form(let kind): "form-\(kind.rawValue)"
        case .pricing: "pricing"
        }
    }
}

/// Die sechs Kacheln im „Neu erfassen“-Blatt.
private enum CreateTile: CaseIterable, Identifiable {
    case defect, cost, diary, appointment, material, task

    var id: Self { self }

    var title: String {
        switch self {
        case .defect: "Mangel mit Foto"
        case .cost: "Kosten"
        case .diary: "Bautagebuch"
        case .appointment: "Termin"
        case .material: "Material"
        case .task: "Aufgabe"
        }
    }

    var systemImage: String {
        switch self {
        case .defect: "exclamationmark.triangle.fill"
        case .cost: "eurosign.circle.fill"
        case .diary: "pencil.and.list.clipboard"
        case .appointment: "calendar.badge.plus"
        case .material: "shippingbox.fill"
        case .task: "checklist"
        }
    }

    var kind: QuickAddKind {
        switch self {
        case .defect: .defect
        case .cost: .cost
        case .diary: .diary
        case .appointment: .appointment
        case .material: .material
        case .task: .task
        }
    }
}

private struct iPhoneRootView: View {
    @Bindable var model: BaumioAppViewModel
    @AppStorage("customTabSections") private var tabString = "Projekte,Termine"
    @State private var showingCreateSheet = false
    @State private var pendingDestination: CreateDestination?
    @State private var pendingKIImport = false
    @State private var activeDestination: CreateDestination?
    @State private var hapticTrigger = 0

    private var slots: [BaumioSection] { TabBarLayout.slots(from: tabString) }

    /// Alle Bereiche in der Leiste – diese erscheinen nicht noch einmal unter „Mehr“.
    private var barSections: [BaumioSection] { [.dashboard] + slots }

    var body: some View {
        TabView(selection: $model.selectedSection) {
            ForEach(barSections) { section in
                NavigationStack {
                    sectionView(section, model: model)
                }
                .tag(section)
            }

            NavigationStack {
                MoreView(model: model, pinnedSections: barSections)
            }
            .tag(BaumioSection.settings)
        }
        // Die System-Leiste kann keinen mittigen Button aufnehmen – darum eigene Leiste.
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            tabBar
                .ignoresSafeArea(.keyboard)
        }
        .baumioBackground()
        .sheet(isPresented: $showingCreateSheet, onDismiss: presentPendingDestination) {
            CreateSheetView(model: model, onSelect: { tile in
                // Formular erst nach dem Schließen des Blatts öffnen (zwei Sheets gleichzeitig gehen nicht).
                pendingDestination = destination(for: tile)
                showingCreateSheet = false
            }, onImport: {
                pendingKIImport = true
                showingCreateSheet = false
            })
        }
        .sheet(item: $activeDestination) { destination in
            switch destination {
            case .form(let kind):
                QuickAddView(kind: kind, model: model)
            case .pricing:
                NavigationStack {
                    PricingView(model: model)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Schließen") { activeDestination = nil }
                            }
                        }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: hapticTrigger)
    }

    /// Das Kostenlimit im Free-Tarif bleibt wie in der Kostenansicht bestehen.
    private func destination(for tile: CreateTile) -> CreateDestination {
        if tile == .cost && !model.canCreateCost { return .pricing }
        if tile == .defect && !model.canCreateDefect { return .pricing }
        return .form(tile.kind)
    }

    private func presentPendingDestination() {
        if pendingKIImport {
            pendingKIImport = false
            model.kiImportAnfrage = KIImportAnfrage()
            return
        }
        guard let pending = pendingDestination else { return }
        pendingDestination = nil
        activeDestination = pending
    }

    private var tabBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            tabButton(title: "Start", systemImage: BaumioSection.dashboard.systemImage, section: .dashboard)
            tabButton(title: slots[0].rawValue, systemImage: slots[0].systemImage, section: slots[0])
            createButton
            tabButton(title: slots[1].rawValue, systemImage: slots[1].systemImage, section: slots[1])
            tabButton(title: "Mehr", systemImage: "ellipsis.circle", section: .settings)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func tabButton(title: String, systemImage: String, section: BaumioSection) -> some View {
        let isSelected = model.selectedSection == section
        return Button {
            model.selectedSection = section
        } label: {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 22))
                    .frame(height: 26)
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isSelected ? BaumioTheme.accent : BaumioTheme.secondaryText)
            .frame(maxWidth: .infinity, minHeight: 49)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var createButton: some View {
        Button {
            hapticTrigger += 1
            showingCreateSheet = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Circle().fill(BaumioTheme.accent))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        // Leicht angehoben gegenüber den übrigen Tabs.
        .padding(.bottom, 10)
        .padding(.top, 2)
        .accessibilityLabel("Neu erfassen")
        .accessibilityIdentifier("createButton")
    }
}

/// Blatt mit den sechs Schnell-Erfassen-Kacheln (2 Spalten).
private struct CreateSheetView: View {
    @Bindable var model: BaumioAppViewModel
    let onSelect: (CreateTile) -> Void
    let onImport: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(CreateTile.allCases) { tile in
                        Button { onSelect(tile) } label: {
                            VStack(spacing: 10) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: tile.systemImage)
                                        .font(.title)
                                        .foregroundStyle(BaumioTheme.accent)
                                        .frame(width: 52, height: 52)
                                        .background(Circle().fill(BaumioTheme.accent.opacity(0.14)))
                                    if (tile == .cost && !model.canCreateCost) || (tile == .defect && !model.canCreateDefect) {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                    }
                                }
                                Text(tile.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(BaumioTheme.primaryText)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 110)
                            .padding(.vertical, 8)
                            .background(BaumioTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tile.title)
                    }
                }
                .padding(16)

                Button(action: onImport) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.title3)
                            .foregroundStyle(BaumioTheme.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("KI-Plan importieren").font(.subheadline.weight(.semibold)).foregroundStyle(BaumioTheme.primaryText)
                            Text("Plan aus deinem KI-Chat übernehmen oder aktualisieren").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(BaumioTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .accessibilityLabel("KI-Plan importieren")
            }
            .background(BaumioTheme.background)
            .navigationTitle("Neu erfassen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct iPadRootView: View {
    @Bindable var model: BaumioAppViewModel

    var body: some View {
        NavigationSplitView {
            List {
                Section {
                    sidebarRow(.dashboard)
                    sidebarRow(.projects)
                } header: {
                    BrandHeader(compact: true)
                        .padding(.vertical, 12)
                }

                Section("Planung") {
                    sidebarRow(.schedule)
                    sidebarRow(.diary)
                    sidebarRow(.tasks)
                    sidebarRow(.materials)
                    sidebarRow(.timeTracking)
                    sidebarRow(.handover)
                    sidebarRow(.documents)
                }

                Section("Kosten & Verträge") {
                    sidebarRow(.costs)
                    sidebarRow(.offers)
                    sidebarRow(.funding)
                    sidebarRow(.taxes)
                }

                Section("Firmen & Qualität") {
                    sidebarRow(.trades)
                    sidebarRow(.defects)
                    sidebarRow(.reviews)
                }

                Section("App") {
                    sidebarRow(.pricing)
                    sidebarRow(.settings)
                }
            }
            .navigationTitle("Baumio")
            .scrollContentBackground(.hidden)
            .background(BaumioTheme.surface)
        } detail: {
            NavigationStack {
                sectionView(model.selectedSection, model: model)
            }
        }
        .baumioBackground()
    }

    @ViewBuilder
    private func sidebarRow(_ section: BaumioSection) -> some View {
        Button {
            model.selectedSection = section
        } label: {
            HStack {
                Label(section.rawValue, systemImage: section.systemImage)
                    .foregroundStyle(section == model.selectedSection ? BaumioTheme.accent : BaumioTheme.primaryText)
                Spacer()
                if section.requiresPro && !model.isPro {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                        .accessibilityLabel("Pro erforderlich")
                }
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(section == model.selectedSection ? .isSelected : [])
    }
}

private struct MoreView: View {
    @Bindable var model: BaumioAppViewModel
    var pinnedSections: [BaumioSection] = []

    private static let allSectionsOrdered: [BaumioSection] = [
        .dashboard, .projects, .trades, .schedule, .diary, .tasks,
        .materials, .timeTracking, .handover, .documents, .costs,
        .offers, .defects, .funding, .taxes, .reviews, .pricing, .settings
    ]

    private var sections: [BaumioSection] {
        Self.allSectionsOrdered
            .filter { !pinnedSections.contains($0) }
            .sorted { $0.rawValue.localizedCompare($1.rawValue) == .orderedAscending }
    }

    var body: some View {
        List {
            ForEach(sections) { section in
                NavigationLink {
                    sectionView(section, model: model)
                } label: {
                    HStack {
                        Label(section.rawValue, systemImage: section.systemImage)
                        Spacer()
                        if section.requiresPro && !model.isPro {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                                .accessibilityLabel("Pro erforderlich")
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .navigationTitle("Mehr")
        .scrollContentBackground(.hidden)
        .background(BaumioTheme.background)
    }
}

@ViewBuilder
private func sectionView(_ section: BaumioSection, model: BaumioAppViewModel) -> some View {
    if section.requiresPro && !model.isPro {
        PaywallView(model: model, lockedSection: section)
    } else {
        unlockedSectionView(section, model: model)
    }
}

@ViewBuilder
private func unlockedSectionView(_ section: BaumioSection, model: BaumioAppViewModel) -> some View {
    switch section {
    case .dashboard:
        DashboardView(model: model)
    case .projects:
        ProjectsView(model: model)
    case .trades:
        TradesView(model: model)
    case .schedule:
        ScheduleView(model: model)
    case .diary:
        DiaryView(model: model)
    case .tasks:
        TasksView(model: model)
    case .materials:
        MaterialsView(model: model)
    case .timeTracking:
        TimeLogsView(model: model)
    case .handover:
        HandoverView(model: model)
    case .documents:
        DocumentsView(model: model)
    case .costs:
        CostsView(model: model)
    case .offers:
        OffersView(model: model)
    case .defects:
        DefectsView(model: model)
    case .funding:
        FundingView(model: model)
    case .taxes:
        TaxesView(model: model)
    case .reviews:
        ReviewsView(model: model)
    case .pricing:
        PricingView(model: model)
    case .settings:
        SettingsView(model: model)
    }
}

#Preview("iPhone") {
    ContentView()
}
