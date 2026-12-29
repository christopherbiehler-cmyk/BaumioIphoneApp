import SwiftUI
import Charts
import AuthenticationServices
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import StoreKit
import EventKit
import CoreLocation
import Contacts
import ContactsUI
import Combine
import PencilKit

// MARK: – CSV-Export-Hilfsfunktion

private func csvURL(_ rows: [[String]], fileName: String) -> URL? {
    let escaped: [[String]] = rows.map { row in
        row.map { cell in
            let clean = cell.replacingOccurrences(of: "\"", with: "\"\"")
            return (clean.contains(";") || clean.contains("\"") || clean.contains("\n")) ? "\"\(clean)\"" : clean
        }
    }
    let body = escaped.map { $0.joined(separator: ";") }.joined(separator: "\n")
    let content = "sep=;\n" + body
    guard let data = content.data(using: .utf8) else { return nil }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    do { try data.write(to: url) } catch { return nil }
    return url
}

// MARK: – Wetter-Hilfsfunktionen (Open-Meteo, kein API-Key nötig)

private final class LocationFetcher: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func fetchLocation() async -> CLLocation? {
        switch manager.authorizationStatus {
        case .denied, .restricted:
            return nil
        default:
            break
        }
        return await withCheckedContinuation { cont in
            self.continuation = cont
            if manager.authorizationStatus == .notDetermined {
                // Standortabfrage startet erst, nachdem der Nutzer die Berechtigung erteilt hat.
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard continuation != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            continuation?.resume(returning: nil)
            continuation = nil
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        continuation?.resume(returning: locations.first)
        continuation = nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}

private func wmoCodeToGerman(_ code: Int) -> String {
    // Rückgabewerte entsprechen exakt den Auswahlmöglichkeiten im Bautagebuch (sonnig, bewölkt, regnerisch, schnee, sturm).
    switch code {
    case 0, 1:         return "sonnig"
    case 2, 3:         return "bewölkt"
    case 45, 48:       return "bewölkt"
    case 51...67:      return "regnerisch"
    case 80...82:      return "regnerisch"
    case 71...77:      return "schnee"
    case 85, 86:       return "schnee"
    case 95...99:      return "sturm"
    default:           return "bewölkt"
    }
}

private func fetchCurrentWeather() async -> (weather: String, temp: String)? {
    let fetcher = LocationFetcher()
    guard let location = await fetcher.fetchLocation() else { return nil }
    let lat = location.coordinate.latitude, lon = location.coordinate.longitude
    guard let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current_weather=true"),
          let (data, _) = try? await URLSession.shared.data(from: url),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cw = json["current_weather"] as? [String: Any],
          let code = cw["weathercode"] as? Int,
          let temp = cw["temperature"] as? Double else { return nil }
    return (wmoCodeToGerman(code), "\(Int(temp.rounded()))")
}

// MARK: – Kontakt-Import

private struct ContactPickerView: UIViewControllerRepresentable {
    let onSelect: (CNContact) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let vc = CNContactPickerViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let parent: ContactPickerView
        init(_ parent: ContactPickerView) { self.parent = parent }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            parent.onSelect(contact)
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {}
    }
}

struct ContactImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    @State private var showingContactPicker = false
    @State private var name = ""
    @State private var company = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var address = ""
    @State private var tradeType = ""
    private let tradeTypes = ["", "Elektriker", "Sanitär", "Maler", "Zimmermann", "Dachdecker",
                              "Fliesenleger", "Heizung", "Statiker", "Architekt", "Sonstiges"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showingContactPicker = true
                    } label: {
                        Label("Kontakt aus Adressbuch wählen", systemImage: "person.crop.circle.badge.plus")
                    }
                    .foregroundStyle(BaumioTheme.accent)
                }
                Section("Firmendetails") {
                    TextField("Ansprechpartner", text: $name)
                    TextField("Firma / Unternehmen", text: $company)
                    Picker("Gewerk", selection: $tradeType) {
                        ForEach(tradeTypes, id: \.self) {
                            Text($0.isEmpty ? "Kein Gewerk" : $0).tag($0)
                        }
                    }
                }
                if !phone.isEmpty || !email.isEmpty || !address.isEmpty {
                    Section("Importierte Kontaktdaten") {
                        if !phone.isEmpty { Label(phone, systemImage: "phone").foregroundStyle(BaumioTheme.secondaryText) }
                        if !email.isEmpty { Label(email, systemImage: "envelope").foregroundStyle(BaumioTheme.secondaryText) }
                        if !address.isEmpty { Label(address, systemImage: "mappin").foregroundStyle(BaumioTheme.secondaryText) }
                    }
                }
            }
            .navigationTitle("Kontakt importieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        model.handle { try await model.createTrade(name: name.isEmpty ? company : name, company: company, tradeType: tradeType, address: address, phone: phone, email: email, notes: "") }
                        dismiss()
                    }
                    .disabled(name.isEmpty && company.isEmpty)
                }
            }
        }
        .sheet(isPresented: $showingContactPicker) {
            ContactPickerView { contact in
                name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                company = contact.organizationName
                phone = contact.phoneNumbers.first?.value.stringValue ?? ""
                email = contact.emailAddresses.first?.value as String? ?? ""
                if let addr = contact.postalAddresses.first?.value {
                    address = [addr.street, addr.postalCode, addr.city].filter { !$0.isEmpty }.joined(separator: " ")
                }
            }
        }
    }
}

// MARK: – App-Tour (nach erstem Login, einmalig)

private struct TourSlide {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String
    let bullets: [String]
}

struct ProjectSetupWizardView: View {
    @Bindable var model: BaumioAppViewModel
    @Binding var isPresented: Bool
    @State private var step = 0
    @State private var projectName = ""
    @State private var address = ""
    @State private var budgetText = ""
    @State private var startDate = Date()
    @State private var endDate = Calendar.current.date(byAdding: .year, value: 2, to: Date()) ?? Date()
    @State private var isCreating = false
    @State private var creationError: String?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(step + 1), total: 3)
                    .progressViewStyle(.linear)
                    .tint(BaumioTheme.accent)
                    .padding(.horizontal)
                    .padding(.top, 8)

                TabView(selection: $step) {
                    step1.tag(0)
                    step2.tag(1)
                    step3.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(.easeInOut, value: step)
                .frame(maxWidth: horizontalSizeClass == .regular ? 640 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Projekt einrichten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Überspringen") { isPresented = false }
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
            .background(BaumioTheme.background)
        }
        .appAppearance()
    }

    private var step1: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "building.2.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(BaumioTheme.accent)
                    Text("Wie heißt dein Bauprojekt?")
                        .font(.title2.bold())
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Gib deinem Projekt einen Namen — z. B. \"Dachgeschossausbau\" oder \"Sanierung EG\".")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                .padding(.top, 24)

                VStack(alignment: .leading, spacing: 12) {
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Projektname", systemImage: "pencil")
                                .font(.caption.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            TextField("z. B. Umbau Erdgeschoss", text: $projectName)
                                .foregroundStyle(BaumioTheme.primaryText)
                        }
                    }
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Adresse (optional)", systemImage: "mappin")
                                .font(.caption.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            AddressAutofillField(placeholder: "Musterstraße 1, 12345 Stadt", text: $address)
                                .foregroundStyle(BaumioTheme.primaryText)
                        }
                    }
                }

                PrimaryButton(title: "Weiter", systemImage: "arrow.right") {
                    withAnimation { step = 1 }
                }
                .disabled(projectName.trimmingCharacters(in: .whitespaces).isEmpty)

                // Hinweis für alle, die ihren Plan schon mit einer KI erarbeitet haben.
                Button {
                    isPresented = false
                    Task {
                        // Erst nach dem Schließen des Assistenten öffnen (zwei Sheets gleichzeitig gehen nicht).
                        try? await Task.sleep(for: .milliseconds(600))
                        model.kiImportAnfrage = KIImportAnfrage()
                    }
                } label: {
                    Text("✨ Plan schon mit KI erstellt? Importieren")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(BaumioTheme.accent)
                .accessibilityLabel("Plan schon mit KI erstellt? Importieren")
            }
            .padding()
        }
    }

    private var step2: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "eurosign.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(BaumioTheme.accent)
                    Text("Budget & Zeitrahmen")
                        .font(.title2.bold())
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Wie viel planst du auszugeben, und wann soll es fertig sein?")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                .padding(.top, 24)

                VStack(alignment: .leading, spacing: 12) {
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Geplantes Budget (€)", systemImage: "eurosign")
                                .font(.caption.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            TextField("z. B. 50000", text: $budgetText)
                                .keyboardType(.decimalPad)
                                .foregroundStyle(BaumioTheme.primaryText)
                        }
                    }
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Startdatum", systemImage: "calendar")
                                .font(.caption.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            DatePicker("", selection: $startDate, displayedComponents: .date)
                                .datePickerStyle(.compact)
                                .labelsHidden()
                        }
                    }
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Geplantes Ende", systemImage: "flag.checkered")
                                .font(.caption.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            DatePicker("", selection: $endDate, in: startDate..., displayedComponents: .date)
                                .datePickerStyle(.compact)
                                .labelsHidden()
                        }
                    }
                }

                HStack(spacing: 12) {
                    SecondaryButton(title: "Zurück", systemImage: "arrow.left") {
                        withAnimation { step = 0 }
                    }
                    PrimaryButton(title: "Weiter", systemImage: "arrow.right") {
                        withAnimation { step = 2 }
                    }
                }
            }
            .padding()
        }
    }

    private var step3: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(BaumioTheme.success)
                    Text("Alles bereit!")
                        .font(.title2.bold())
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Hier eine Übersicht deines neuen Projekts.")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                .padding(.top, 24)

                BaumioCard {
                    VStack(alignment: .leading, spacing: 10) {
                        summaryRow(icon: "building.2", label: "Projekt", value: projectName)
                        if !address.isEmpty {
                            summaryRow(icon: "mappin", label: "Adresse", value: address)
                        }
                        if let budget = Decimal(string: budgetText.replacingOccurrences(of: ",", with: ".")) {
                            summaryRow(icon: "eurosign", label: "Budget", value: budget.formatted(.currency(code: "EUR")))
                        }
                        summaryRow(icon: "calendar", label: "Start", value: startDate.formatted(date: .abbreviated, time: .omitted))
                        summaryRow(icon: "flag.checkered", label: "Geplantes Ende", value: endDate.formatted(date: .abbreviated, time: .omitted))
                    }
                }

                if let creationError {
                    Text(creationError)
                        .font(.footnote)
                        .foregroundStyle(BaumioTheme.warning)
                }

                HStack(spacing: 12) {
                    SecondaryButton(title: "Zurück", systemImage: "arrow.left") {
                        withAnimation { step = 1 }
                    }
                    PrimaryButton(title: isCreating ? "Erstelle …" : "Projekt erstellen", systemImage: "plus.circle.fill", isLoading: isCreating) {
                        Task {
                            isCreating = true
                            creationError = nil
                            let budget = Decimal(string: budgetText.replacingOccurrences(of: ",", with: ".")) ?? 0
                            do {
                                try await model.createProject(
                                    name: projectName.trimmingCharacters(in: .whitespacesAndNewlines),
                                    budget: budget,
                                    status: .active,
                                    description: nil,
                                    startDate: startDate,
                                    endDate: endDate,
                                    address: address
                                )
                                isPresented = false
                            } catch {
                                // Fehler anzeigen statt den Assistenten stillschweigend zu schließen.
                                creationError = error.localizedDescription
                            }
                            isCreating = false
                        }
                    }
                    .disabled(isCreating)
                }
            }
            .padding()
        }
    }

    private func summaryRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(BaumioTheme.accent)
            Text(label)
                .foregroundStyle(BaumioTheme.secondaryText)
                .font(.subheadline)
            Spacer()
            Text(value)
                .foregroundStyle(BaumioTheme.primaryText)
                .font(.subheadline.bold())
                .multilineTextAlignment(.trailing)
        }
    }
}

struct AppTourView: View {
    @AppStorage("hasSeenAppTour") private var hasSeenAppTour = false
    @Binding var isPresented: Bool
    @State private var page = 0

    private let slides: [TourSlide] = [
        TourSlide(
            icon: "building.2.crop.circle.fill",
            iconColor: BaumioTheme.accent,
            title: "Willkommen bei Baumio",
            subtitle: "Dein digitaler Bauhelfer – von der ersten Planung bis zur Abnahme.",
            bullets: [
                "Projekte, Kosten und Termine zentral verwalten",
                "Bautagebuch und Dokumente immer dabei",
                "Auf Deutsch und datenschutzfreundlich – ohne Werbe-Tracking"
            ]
        ),
        TourSlide(
            icon: "checklist.checked",
            iconColor: BaumioTheme.info,
            title: "So startest du",
            subtitle: "In drei Schritten bist du startklar:",
            bullets: [
                "1. Projekt anlegen – unter ‹Projekte› oben rechts",
                "2. Gewerke und Termine eintragen",
                "3. Kosten, Rechnungen und Dokumente erfassen"
            ]
        ),
        TourSlide(
            icon: "star.circle.fill",
            iconColor: .orange,
            title: "Pro-Features",
            subtitle: "Mit Baumio Pro holst du noch mehr raus:",
            bullets: [
                "KfW & BAFA Fördertracker – bis 28.000 €",
                "§35a Export – bis 1.200 € Steuern sparen",
                "Mängelverwaltung & Übergabeprotokoll",
                "Angebotsvergleich & Bauleiter einladen"
            ]
        )
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Überspringen") { finish() }
                    .font(.subheadline)
                    .foregroundStyle(BaumioTheme.secondaryText)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
            }

            TabView(selection: $page) {
                ForEach(slides.indices, id: \.self) { i in
                    tourSlide(slides[i]).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .animation(.easeInOut, value: page)

            VStack(spacing: 12) {
                if page < slides.count - 1 {
                    PrimaryButton(title: "Weiter", systemImage: "arrow.right") {
                        withAnimation { page += 1 }
                    }
                } else {
                    PrimaryButton(title: "Los geht's!", systemImage: "checkmark") {
                        finish()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .baumioBackground()
    }

    private func tourSlide(_ slide: TourSlide) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: slide.icon)
                    .font(.system(size: 72))
                    .foregroundStyle(slide.iconColor)
                    .padding(.top, 32)

                VStack(spacing: 8) {
                    Text(slide.title)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .foregroundStyle(BaumioTheme.primaryText)
                        .multilineTextAlignment(.center)
                    Text(slide.subtitle)
                        .font(.body)
                        .foregroundStyle(BaumioTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }

                BaumioCard {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(slide.bullets, id: \.self) { bullet in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(BaumioTheme.success)
                                    .font(.body)
                                Text(bullet)
                                    .font(.subheadline)
                                    .foregroundStyle(BaumioTheme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }

    private func finish() {
        hasSeenAppTour = true
        isPresented = false
    }
}

struct OnboardingView: View {
    @Bindable var model: BaumioAppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                BrandHeader()

                VStack(alignment: .leading, spacing: 12) {
                    Text("Willkommen bei Baumio")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(BaumioTheme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    Text("Dein digitaler Bauhelfer für Projekte, Kosten, Termine und Dokumente.")
                        .font(.title3)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }

                BaumioCard {
                    VStack(alignment: .leading, spacing: 12) {
                        FeatureRow(title: "Alle Bauprojekte strukturiert verwalten")
                        FeatureRow(title: "Dokumente, Kosten und Mängel an einem Ort")
                        FeatureRow(title: "Deutsch, datenschutzfreundlich und ohne Werbe-Tracking")
                    }
                }

                VStack(spacing: 12) {
                    PrimaryButton(title: "Kostenlos starten", systemImage: "arrow.right", action: model.startFree)
                    SecondaryButton(title: "Einloggen", systemImage: "person.crop.circle", action: model.showLogin)
                    AppleSignInButton(model: model)
                }

                Text("Personenbezogene Daten werden erst verarbeitet, wenn du dich aktiv anmeldest. Details findest du in der Datenschutzerklärung unter baumio.eu/datenschutz.")
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.secondaryText)
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .baumioBackground()
    }
}

/// Wiederverwendbarer „Sign in with Apple"-Button inkl. Nonce-Handling.
struct AppleSignInButton: View {
    @Bindable var model: BaumioAppViewModel
    @State private var nonce = ""

    var body: some View {
        SignInWithAppleButton(.signIn) { request in
            let raw = AppleSignInSupport.randomNonceString()
            nonce = raw
            request.requestedScopes = [.fullName, .email]
            request.nonce = AppleSignInSupport.sha256(raw)
        } onCompletion: { result in
            handle(result)
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 48)
        .accessibilityLabel("Mit Apple anmelden")
    }

    private func handle(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard
                let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                let tokenData = credential.identityToken,
                let token = String(data: tokenData, encoding: .utf8)
            else {
                model.authError = "Apple-Anmeldung fehlgeschlagen: Es wurde kein gültiges Token empfangen."
                return
            }
            // Apple liefert den Namen nur beim ersten Login – direkt als Anzeigenamen übernehmen.
            if model.displayName.isEmpty, let fullName = credential.fullName {
                let name = [fullName.givenName, fullName.familyName].compactMap { $0 }.joined(separator: " ")
                if !name.isEmpty { model.updateDisplayName(name) }
            }
            Task { await model.signInWithApple(idToken: token, nonce: nonce) }
        case .failure(let error):
            let code = (error as? ASAuthorizationError)?.code
            // Abbruch durch den Nutzer nicht als Fehler anzeigen.
            if code == .canceled { return }
            // Error 1000 (unknown): Sign in with Apple nicht für diese App aktiviert,
            // oder kein Apple-Account im Simulator. Auf echten Geräten zeigt das OS selbst einen Hinweis.
            if code == .unknown { return }
            model.authError = "Apple-Anmeldung fehlgeschlagen: \(error.localizedDescription)"
        }
    }
}

struct AuthView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var mode: AuthMode = .login
    @State private var showPassword = false

    enum AuthMode: String, CaseIterable, Identifiable {
        case login = "Einloggen"
        case register = "Registrieren"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    BrandHeader()
                    SectionHeader(
                        title: mode == .login ? "Einloggen" : "Registrierung",
                        subtitle: model.usesSupabase ? "Melde dich an, um deine Projektdaten zu laden." : "Supabase Auth ist vorbereitet. Aktuell nutzt Baumio lokale Demo-Daten."
                    )

                    Picker("Modus", selection: $mode) {
                        ForEach(AuthMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Anmeldeart")
                    .onChange(of: mode) { _, _ in
                        model.authError = nil
                        model.authInfo = nil
                        model.showResendConfirmation = false
                    }

                    BaumioCard {
                        VStack(alignment: .leading, spacing: 14) {
                            TextField("E-Mail", text: $model.email)
                                .textContentType(.emailAddress)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("E-Mail-Adresse")
                            HStack(spacing: 8) {
                                Group {
                                    if showPassword {
                                        TextField("Passwort", text: $model.password)
                                            .textInputAutocapitalization(.never)
                                            .autocorrectionDisabled()
                                    } else {
                                        SecureField("Passwort", text: $model.password)
                                    }
                                }
                                .textContentType(mode == .login ? .password : .newPassword)
                                .accessibilityLabel("Passwort")

                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showPassword ? "Passwort verbergen" : "Passwort anzeigen")
                            }

                            if let authError = model.authError {
                                Text(authError)
                                    .font(.footnote)
                                    .foregroundStyle(BaumioTheme.warning)
                                if model.showResendConfirmation {
                                    Button("Mail erneut senden") {
                                        Task { await model.resendConfirmationEmail() }
                                    }
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.accent)
                                    .frame(minHeight: 44, alignment: .leading)
                                    .accessibilityLabel("Bestätigungs-Mail erneut senden")
                                }
                            }

                            if let authInfo = model.authInfo {
                                Text(authInfo)
                                    .font(.footnote)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }

                            PrimaryButton(title: model.isLoading ? "Bitte warten …" : mode.rawValue, systemImage: "person.fill", isLoading: model.isLoading) {
                                Task {
                                    if mode == .login {
                                        await model.login()
                                    } else {
                                        await model.register()
                                    }
                                }
                            }
                            .disabled(model.isLoading)
                            .opacity(model.isLoading ? 0.6 : 1)

                            Button("Passwort vergessen") {
                                model.resetPassword()
                            }
                            .font(.subheadline.bold())
                            .foregroundStyle(BaumioTheme.accent)
                            .frame(minHeight: 44, alignment: .leading)
                            .accessibilityLabel("Passwort vergessen")
                        }
                    }

                    VStack(spacing: 10) {
                        Text("oder")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                        AppleSignInButton(model: model)
                    }
                }
                .padding(20)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Baumio")
            .baumioBackground()
        }
    }
}

struct DashboardView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var bauberichtExport: ShareableURL?
    @State private var isExportingReport = false

    private var projectSelection: Binding<UUID?> {
        Binding(
            get: { model.selectedProject?.id },
            set: { newValue in
                guard let newValue, let project = model.projects.first(where: { $0.id == newValue }) else { return }
                model.selectProject(project)
            }
        )
    }

    var body: some View {
        ScreenScaffold(title: "Dashboard", subtitle: model.selectedProject?.name, onRefresh: { await model.reload() }) {
            if !model.projects.isEmpty {
                BaumioCard {
                    Picker("Projekt", selection: projectSelection) {
                        ForEach(model.projects) { project in
                            Text(project.name).tag(Optional(project.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("Projekt auswählen")
                }
            }

            if !model.pendingInvites.isEmpty {
                Button {
                    model.selectedSection = .settings
                } label: {
                    BaumioCard {
                        HStack(spacing: 12) {
                            Image(systemName: "person.badge.plus")
                                .font(.title2)
                                .foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(model.pendingInvites.count) offene Projekteinladung\(model.pendingInvites.count == 1 ? "" : "en")")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text("Tippe, um sie unter Projektmitglieder anzunehmen oder abzulehnen")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: BaumioTheme.cardRadius, style: .continuous)
                            .stroke(BaumioTheme.accent, lineWidth: 1.5)
                    }
                }
                .buttonStyle(.plain)
            }

            if model.selectedProject != nil {
                TodayCard(model: model)
            }

            if let project = model.selectedProject {
                BaumioCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Aktuelles Projekt")
                                    .font(.caption.bold())
                                    .foregroundStyle(BaumioTheme.secondaryText)
                                Text(project.name)
                                    .font(.title2.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text(project.address)
                                    .font(.subheadline)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            StatusBadge(title: project.status.rawValue, color: BaumioTheme.success)
                        }
                        ProgressView(value: Double(model.overallProgress) / 100)
                            .tint(BaumioTheme.accent)
                            .accessibilityLabel("Projektfortschritt")
                            .accessibilityValue("\(model.overallProgress) Prozent")
                        Text("\(model.overallProgress) % abgeschlossen")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                }

                ProjectProgressCard(model: model)

                if !model.costs.isEmpty {
                    BudgetChartCard(model: model)
                }

                AdaptiveGrid(minimum: 170) {
                    DashboardMetricCard(title: "Projektfortschritt", value: "\(model.overallProgress) %", subtitle: "Aufgaben, Kosten, Material, Zeitplan", systemImage: "chart.line.uptrend.xyaxis")
                    DashboardMetricCard(title: "Kostenübersicht", value: model.orderedCosts.euroString, subtitle: "von \(project.budget.euroString) Budget", systemImage: "eurosign.circle", tint: project.budget > 0 && model.orderedCosts > project.budget ? BaumioTheme.danger : BaumioTheme.info)
                    DashboardMetricCard(title: "Nächste Termine", value: "\(model.schedule.filter { $0.date >= Calendar.current.startOfDay(for: Date()) }.count)", subtitle: "heute und in der Zukunft", systemImage: "calendar", tint: BaumioTheme.accent)
                    DashboardMetricCard(title: "Offene Aufgaben", value: "\(model.openTasks.count)", subtitle: "aus deinen Daten", systemImage: "checklist", tint: BaumioTheme.success)
                    DashboardMetricCard(title: "Mängel", value: "\(model.openDefects.count)", subtitle: "aus deinen Daten", systemImage: "exclamationmark.triangle", tint: BaumioTheme.warning)
                    DashboardMetricCard(title: "Fällig & überfällig", value: "\(model.dueTodayCount)", subtitle: model.dueTodayCount == 0 ? "alles erledigt" : "Aufgaben, Mängel & Rechnungen", systemImage: model.dueTodayCount == 0 ? "checkmark.circle" : "bell.badge", tint: model.dueTodayCount == 0 ? BaumioTheme.success : BaumioTheme.danger)
                    DashboardMetricCard(title: "Dokumente", value: "\(model.documents.count)", subtitle: "aus deinen Daten", systemImage: "doc.text", tint: BaumioTheme.secondaryText)
                }
            } else {
                EmptyStateView(
                    title: "Noch kein Projekt angelegt",
                    message: "Erstelle dein erstes Bauprojekt unter \"Projekte\" – dann erscheinen hier alle Kennzahlen auf einen Blick.",
                    systemImage: "tray"
                )
            }

            if !model.documents.isEmpty {
                BaumioCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Zuletzt hochgeladene Dokumente")
                            .font(.headline)
                            .foregroundStyle(BaumioTheme.primaryText)
                        ForEach(model.documents.prefix(3)) { document in
                            ItemLine(icon: "doc.text", title: document.title, subtitle: "\(document.category.rawValue) · \(document.uploadDate.formatted(date: .abbreviated, time: .omitted))", tint: BaumioTheme.accent)
                        }
                    }
                }
            }

            if model.selectedProject != nil {
                QuickDefectCard(model: model)
            }

            if let project = model.selectedProject {
                SecondaryButton(title: "Baubericht exportieren", systemImage: "square.and.arrow.up", isLoading: isExportingReport) {
                    runWithProgress($isExportingReport) {
                        if let url = BauberichtPDFExporter.export(model: model, project: project) {
                            bauberichtExport = ShareableURL(url: url)
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Image("BaumioLogoMark")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 28)
                    .accessibilityHidden(true)
            }
        }
        .sheet(item: $bauberichtExport) { shareable in
            ShareSheet(items: [shareable.url])
        }
    }
}


private struct QuickDefectCard: View {
    @Bindable var model: BaumioAppViewModel
    @State private var title = ""
    @State private var showingFullEditor = false
    @FocusState private var focused: Bool

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Schnell-Mangel", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(BaumioTheme.warning)
                HStack(spacing: 8) {
                    TextField("Kurzbeschreibung …", text: $title)
                        .focused($focused)
                        .submitLabel(.send)
                        .onSubmit { sendDefect() }
                    Button(action: sendDefect) {
                        Image(systemName: "paperplane.fill")
                            .foregroundStyle(title.trimmingCharacters(in: .whitespaces).isEmpty ? BaumioTheme.secondaryText : BaumioTheme.warning)
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)
                .background(BaumioTheme.secondaryText.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Button("Detaillierter Mangel …") { showingFullEditor = true }
                    .font(.caption)
                    .foregroundStyle(BaumioTheme.accent)
            }
        }
        .sheet(isPresented: $showingFullEditor) {
            QuickAddView(kind: .defect, model: model)
        }
    }

    private func sendDefect() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.handle { try await model.createDefect(description: trimmed, severity: "mäßig", importance: "wichtig", status: "offen") }
        title = ""
        focused = false
    }
}

struct ProjectProgressCard: View {
    @Bindable var model: BaumioAppViewModel

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Projektfortschritt", systemImage: "chart.bar.fill")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    Spacer()
                    Text("\(model.overallProgress) %")
                        .font(.title3.bold())
                        .foregroundStyle(BaumioTheme.primaryText)
                }
                ProgressBarRow(label: "Aufgaben", value: model.progressTasks, color: BaumioTheme.info)
                ProgressBarRow(label: "Kosten", value: model.progressCosts, color: BaumioTheme.success)
                ProgressBarRow(label: "Material", value: model.progressMaterials, color: BaumioTheme.accent)
                ProgressBarRow(label: "Zeitplan", value: model.progressTimeline, color: Color(hex: "A855F7"))

                HStack {
                    Label("Zeit-Erfassung", systemImage: "clock")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                    Spacer()
                    Text(model.totalTrackedTimeText)
                        .font(.subheadline.bold())
                        .foregroundStyle(BaumioTheme.accent)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Erfasste Zeit gesamt: \(model.totalTrackedTimeText)")
            }
        }
    }
}

struct BudgetChartCard: View {
    @Bindable var model: BaumioAppViewModel

    private struct ChartEntry: Identifiable {
        let id = UUID()
        let label: String
        let value: Decimal
        let color: Color
    }

    private var entries: [ChartEntry] {
        [
            ChartEntry(label: "Budget", value: model.selectedProject?.budget ?? 0, color: BaumioTheme.secondaryText.opacity(0.6)),
            ChartEntry(label: "Geplant", value: model.plannedCosts, color: BaumioTheme.info),
            ChartEntry(label: "Bestellt", value: model.orderedCosts, color: BaumioTheme.accent),
            ChartEntry(label: "Bezahlt", value: model.paidCosts, color: BaumioTheme.success)
        ]
    }

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Kostenübersicht", systemImage: "chart.bar.fill")
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.primaryText)

                Chart(entries) { entry in
                    BarMark(
                        x: .value("Kategorie", entry.label),
                        y: .value("Betrag", NSDecimalNumber(decimal: entry.value).doubleValue)
                    )
                    .foregroundStyle(entry.color)
                    .cornerRadius(4)
                }
                .chartYAxis {
                    AxisMarks { value in
                        AxisValueLabel {
                            if let d = value.as(Double.self) {
                                Text(Decimal(d).euroString)
                                    .font(.caption2)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                        AxisGridLine().foregroundStyle(BaumioTheme.border)
                    }
                }
                .chartXAxis {
                    AxisMarks {
                        AxisValueLabel().foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
                .frame(height: 160)
            }
        }
    }
}

struct ProgressBarRow: View {
    var label: String
    var value: Int
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(BaumioTheme.secondaryText)
                Spacer()
                Text("\(value) %")
                    .font(.subheadline.bold())
                    .foregroundStyle(BaumioTheme.primaryText)
            }
            ProgressView(value: Double(min(max(value, 0), 100)) / 100)
                .tint(color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value) Prozent")
    }
}

struct ProjectsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingProject: Project?
    @State private var deletingProject: Project?

    var body: some View {
        ScreenScaffold(title: "Projekte", subtitle: "Projekt anlegen, bearbeiten und Status verfolgen") {
            if !model.canCreateProject {
                Button { model.selectedSection = .pricing } label: {
                    BaumioCard {
                        HStack {
                            Image(systemName: "crown.fill").foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Unbegrenzte Projekte mit Baumio Pro")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text("Free-Plan: 1 Projekt · \(model.store.proDisplayPrice)/Monat")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                PrimaryButton(title: "Projekt anlegen", systemImage: "plus", action: { showingEditor = true })
            }

            SecondaryButton(title: "KI-Plan importieren", systemImage: "sparkles") {
                model.kiImportAnfrage = KIImportAnfrage()
            }

            if model.projects.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Projekte vorhanden",
                    message: model.usesSupabase ? "Für diesen Supabase-Account wurden noch keine Projekte geladen." : "Lege dein erstes Projekt an.",
                    systemImage: "building.2"
                )
            } else {
                ForEach(model.projects) { project in
                    let isOwned = model.isOwner(of: project)
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            ProjectCoverImage(projectID: project.id)
                            HStack {
                                Text(project.name).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                                Spacer()
                                if !isOwned {
                                    StatusBadge(title: "Geteilt", color: BaumioTheme.info)
                                }
                                if model.selectedProject?.id == project.id {
                                    StatusBadge(title: "Ausgewählt", color: BaumioTheme.accent)
                                }
                                StatusBadge(title: project.status.rawValue, color: project.status == .active ? BaumioTheme.success : BaumioTheme.secondaryText)
                                if isOwned {
                                    Menu {
                                        Button("Bearbeiten") { editingProject = project }
                                        Button("KI-Plan importieren", systemImage: "sparkles") {
                                            model.kiImportAnfrage = KIImportAnfrage(projektID: project.id)
                                        }
                                        Button("Löschen", role: .destructive) {
                                            deletingProject = project
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel("Projekt bearbeiten oder löschen")
                                }
                            }
                            Text(project.address).foregroundStyle(BaumioTheme.secondaryText)
                            Text(project.description).font(.subheadline).foregroundStyle(BaumioTheme.secondaryText)
                            LabeledContent("Budget", value: project.budget.euroString)
                                .foregroundStyle(BaumioTheme.primaryText, BaumioTheme.secondaryText)
                        }
                    }
                    .onTapGesture { model.selectProject(project) }
                    .accessibilityElement(children: .contain)
                    .accessibilityAction(named: "Projekt \(project.name) auswählen") { model.selectProject(project) }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            ProjectEditorView(model: model)
        }
        .sheet(item: $editingProject) { project in
            ProjectEditorView(model: model, editing: project)
        }
        .deleteConfirmation("Projekt löschen?", item: $deletingProject, message: { p in "Das Projekt \"\(p.name)\" und alle zugehörigen Daten werden unwiderruflich gelöscht." }) { p in
            model.handle { try await model.deleteProject(p) }
        }
    }
}

private let tradeTypeOptions = [
    "Elektriker", "Sanitär / Klempner", "Heizung (HKS)", "Dachdecker", "Zimmerer",
    "Maurer", "Maler & Lackierer", "Fliesenleger", "Schreiner / Tischler",
    "Gerüstbauer", "Tiefbau / Erdarbeiten", "Trockenbau", "Bodenleger",
    "Fenster & Türen", "Abbruch & Entsorgung", "Architekt / Planer",
    "Statik & Gutachter", "Sonstiges"
]

struct TradesView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var showingBizCardScanner = false
    @State private var showingContactImport = false
    @State private var showingFavorites = false
    @State private var editingItem: EditingItem?
    @State private var deletingTrade: Trade?
    @State private var searchText = ""

    @AppStorage("favoriteFirmsData") private var favoriteFirmsData: Data = Data()

    private var favoriteFirms: [FavoriteFirm] {
        (try? JSONDecoder().decode([FavoriteFirm].self, from: favoriteFirmsData)) ?? []
    }

    private func saveFavorite(_ trade: Trade) {
        guard !trade.company.isEmpty || !trade.name.isEmpty else { return }
        var current = favoriteFirms
        let fav = FavoriteFirm(from: trade)
        guard !current.contains(where: { $0.company == fav.company && $0.name == fav.name }) else { return }
        current.append(fav)
        favoriteFirmsData = (try? JSONEncoder().encode(current)) ?? Data()
    }

    private func removeFavorite(_ fav: FavoriteFirm) {
        var current = favoriteFirms
        current.removeAll { $0.id == fav.id }
        favoriteFirmsData = (try? JSONEncoder().encode(current)) ?? Data()
    }

    private var filteredTrades: [Trade] {
        guard !searchText.isEmpty else { return model.trades }
        let q = searchText.lowercased()
        return model.trades.filter {
            $0.company.lowercased().contains(q) ||
            $0.name.lowercased().contains(q) ||
            $0.tradeType.lowercased().contains(q) ||
            $0.notes.lowercased().contains(q)
        }
    }

    var body: some View {
        // Favoriten nur einmal pro Rendering dekodieren (nicht pro Karte).
        let favorites = favoriteFirms
        ListScreen(title: "Firmen", subtitle: "Handwerksbetriebe, Kontaktdaten und Kosten") {
            if !model.canCreateTrade {
                Button { model.selectedSection = .pricing } label: {
                    BaumioCard {
                        HStack {
                            Image(systemName: "crown.fill").foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Unbegrenzte Firmen mit Baumio Pro")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text("Free-Plan: 5 Firmen · \(model.store.proDisplayPrice)/Monat")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 10) {
                    PrimaryButton(title: "Firma anlegen", systemImage: "plus", action: { showingEditor = true })
                    Button { showingContactImport = true } label: {
                        Label("Kontakte", systemImage: "person.crop.circle.badge.plus")
                            .font(.headline)
                            .frame(minWidth: 44, minHeight: 44)
                            .padding(.horizontal, 12)
                            .foregroundStyle(BaumioTheme.primaryText)
                            .background(BaumioTheme.elevatedSurface)
                            .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                                    .stroke(BaumioTheme.border, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Kontakt aus Adressbuch importieren")
                    if !favorites.isEmpty {
                        Button { showingFavorites = true } label: {
                            Label("Favoriten", systemImage: "star.fill")
                                .font(.headline)
                                .frame(minWidth: 44, minHeight: 44)
                                .padding(.horizontal, 12)
                                .foregroundStyle(BaumioTheme.accent)
                                .background(BaumioTheme.elevatedSurface)
                                .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                                        .stroke(BaumioTheme.border, lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Aus Favoriten importieren")
                    }
                    if model.isPro {
                        Button { showingBizCardScanner = true } label: {
                            Label("Visitenkarte", systemImage: "camera.viewfinder")
                                .font(.headline)
                                .frame(minWidth: 44, minHeight: 44)
                                .padding(.horizontal, 12)
                                .foregroundStyle(BaumioTheme.primaryText)
                                .background(BaumioTheme.elevatedSurface)
                                .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                                        .stroke(BaumioTheme.border, lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Visitenkarte scannen")
                    }
                }
            }

            if !model.isPro && model.canCreateTrade {
                Button { model.selectedSection = .pricing } label: {
                    BaumioCard {
                        HStack(spacing: 10) {
                            Image(systemName: "camera.viewfinder").foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Visitenkarte mit KI scannen")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text("Pro · Kontaktdaten automatisch erfassen")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "crown.fill").foregroundStyle(BaumioTheme.accent)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if model.trades.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Firmen",
                    message: "Lege Handwerksbetriebe an, um Kosten, Bewertungen und Kontaktdaten zuzuordnen.",
                    systemImage: "person.2"
                )
            } else if filteredTrades.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
            ForEach(filteredTrades) { trade in
                BaumioCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                if !trade.tradeType.isEmpty {
                                    StatusBadge(title: trade.tradeType, color: BaumioTheme.info)
                                }
                                ItemLine(
                                    icon: "building.2",
                                    title: trade.company.isEmpty ? trade.name : trade.company,
                                    subtitle: (!trade.company.isEmpty && !trade.name.isEmpty) ? trade.name : "",
                                    tint: BaumioTheme.accent
                                )
                            }
                            Spacer()
                            Menu {
                                Button("Bearbeiten") { editingItem = .trade(trade) }
                                let isFav = favorites.contains { $0.company == trade.company && $0.name == trade.name }
                                if isFav {
                                    Button("Aus Favoriten entfernen") {
                                        if let fav = favorites.first(where: { $0.company == trade.company && $0.name == trade.name }) {
                                            removeFavorite(fav)
                                        }
                                    }
                                } else {
                                    Button("Als Favorit speichern") { saveFavorite(trade) }
                                }
                                Button("Löschen", role: .destructive) {
                                    deletingTrade = trade
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Firma bearbeiten oder löschen")
                            StatusBadge(title: trade.status.rawValue, color: statusColor(trade.status))
                        }

                        if !trade.phone.isEmpty || !trade.email.isEmpty || !trade.address.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                if !trade.phone.isEmpty {
                                    Label(trade.phone, systemImage: "phone")
                                        .font(.footnote)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                                if !trade.email.isEmpty {
                                    Label(trade.email, systemImage: "envelope")
                                        .font(.footnote)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                                if !trade.address.isEmpty {
                                    Label(trade.address, systemImage: "mappin")
                                        .font(.footnote)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }
                        }

                        if trade.budget > 0 {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Soll")
                                        .font(.caption.bold())
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                    Spacer()
                                    Text(trade.budget.euroString)
                                        .font(.caption.bold())
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                                HStack {
                                    Text("Ist")
                                        .font(.caption.bold())
                                        .foregroundStyle(trade.costs > trade.budget ? BaumioTheme.danger : BaumioTheme.success)
                                    Spacer()
                                    Text(trade.costs.euroString)
                                        .font(.caption.bold())
                                        .foregroundStyle(trade.costs > trade.budget ? BaumioTheme.danger : BaumioTheme.success)
                                }
                                ProgressView(value: trade.budget > 0 ? min(NSDecimalNumber(decimal: trade.costs / trade.budget).doubleValue, 1) : 0)
                                    .tint(trade.costs > trade.budget ? BaumioTheme.danger : BaumioTheme.success)
                            }
                        } else {
                            HStack {
                                Text(trade.costs.euroString)
                                Spacer()
                                StarRating(value: trade.rating)
                            }
                            .font(.subheadline.bold())
                            .foregroundStyle(BaumioTheme.primaryText)
                        }
                        if trade.budget > 0 {
                            StarRating(value: trade.rating)
                        }
                        if !trade.notes.isEmpty {
                            Text(trade.notes).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label("Leistung", systemImage: "gauge.medium")
                                    .font(.caption.bold())
                                    .foregroundStyle(BaumioTheme.secondaryText)
                                Spacer()
                                Text("\(trade.progress) %")
                                    .font(.caption.bold())
                                    .foregroundStyle(trade.progress >= 100 ? BaumioTheme.success : BaumioTheme.primaryText)
                                Stepper("", value: Binding(
                                    get: { trade.progress },
                                    set: { v in model.handle { try await model.updateTradeProgress(trade, progress: v) } }
                                ), in: 0...100, step: 10)
                                .labelsHidden()
                            }
                            ProgressView(value: Double(trade.progress) / 100)
                                .tint(trade.progress >= 100 ? BaumioTheme.success : BaumioTheme.accent)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Firma suchen …")
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .trade, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(isPresented: $showingBizCardScanner) {
            VisitenkarteScannerSheet(model: model)
        }
        .sheet(isPresented: $showingContactImport) {
            ContactImportSheet(model: model)
        }
        .sheet(isPresented: $showingFavorites) {
            FavoriteFirmsSheet(model: model, favoriteFirmsData: $favoriteFirmsData)
        }
        .deleteConfirmation("Firma löschen?", item: $deletingTrade, message: { t in "\(t.company.isEmpty ? t.name : t.company) wird unwiderruflich gelöscht." }) { t in
            model.handle { try await model.deleteTrade(t) }
        }
    }
}

// MARK: - Favoriten-Firmen Sheet

struct FavoriteFirmsSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Binding var favoriteFirmsData: Data
    @Environment(\.dismiss) private var dismiss
    @State private var deletingFavorite: FavoriteFirm?
    @State private var isImporting = false
    @State private var importError: String?

    private var favoriteFirms: [FavoriteFirm] {
        (try? JSONDecoder().decode([FavoriteFirm].self, from: favoriteFirmsData)) ?? []
    }

    private func removeFavorite(_ fav: FavoriteFirm) {
        var current = favoriteFirms
        current.removeAll { $0.id == fav.id }
        favoriteFirmsData = (try? JSONEncoder().encode(current)) ?? Data()
    }

    var body: some View {
        NavigationStack {
            List {
                if favoriteFirms.isEmpty {
                    ContentUnavailableView(
                        "Keine Favoriten",
                        systemImage: "star",
                        description: Text("Speichere Firmen aus einem Projekt als Favorit, um sie in anderen Projekten wiederzuverwenden.")
                    )
                } else {
                    ForEach(favoriteFirms) { fav in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fav.company.isEmpty ? fav.name : fav.company)
                                .font(.headline)
                                .foregroundStyle(BaumioTheme.primaryText)
                            if !fav.tradeType.isEmpty {
                                Text(fav.tradeType)
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            if !fav.phone.isEmpty {
                                Label(fav.phone, systemImage: "phone")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            if !fav.email.isEmpty {
                                Label(fav.email, systemImage: "envelope")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                        .padding(.vertical, 4)
                        // Wischen öffnet nur die Bestätigung (Halten zum Löschen).
                        .swipeActions(edge: .trailing) {
                            Button("Löschen", role: .destructive) { deletingFavorite = fav }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                guard !isImporting else { return }
                                guard model.canCreateTrade else {
                                    importError = "Free-Plan: maximal 5 Firmen. Upgrade auf Baumio Pro für unbegrenzte Firmen."
                                    return
                                }
                                isImporting = true
                                Task {
                                    do {
                                        try await model.createTrade(
                                            name: fav.name,
                                            company: fav.company,
                                            tradeType: fav.tradeType,
                                            address: fav.address,
                                            phone: fav.phone,
                                            email: fav.email,
                                            budget: 0,
                                            notes: ""
                                        )
                                        dismiss()
                                    } catch {
                                        importError = error.localizedDescription
                                    }
                                    isImporting = false
                                }
                            } label: {
                                Label("Hinzufügen", systemImage: "plus.circle.fill")
                            }
                            .tint(BaumioTheme.success)
                        }
                    }
                }
            }
            .navigationTitle("Favoriten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .deleteConfirmation("Favorit löschen?", item: $deletingFavorite, message: { "\($0.company.isEmpty ? $0.name : $0.company) wird aus den Favoriten entfernt." }) { fav in
                removeFavorite(fav)
            }
            .alert("Fehler", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .overlay {
                if isImporting { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.ultraThinMaterial) }
            }
        }
    }
}

struct ScheduleView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var viewMode = "Liste"
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var deletingAppointment: ScheduleItem?
    @State private var isExportingGantt = false
    @State private var exportSheet: ShareableURL?
    @State private var searchText = ""
    @State private var calendarMessage: String?
    @State private var showingCalendarAlert = false
    @State private var bauplanOffen = true
    @State private var materialSheetItem: ScheduleItem?
    private let modes = ["Liste", "Zeitstrahl"]

    private var bauplanSichtbar: Bool {
        model.isPro && !model.bauplanRegeln.isEmpty && !model.schedule.isEmpty
    }

    private var bauplanBefunde: [Befund] {
        guard bauplanSichtbar else { return [] }
        let tradesByID = Dictionary(uniqueKeysWithValues: model.trades.map { ($0.id, $0) })
        let termine: [CheckTermin] = model.schedule
            .filter { $0.status != .blocked }
            .map { a in
                let d = max(1, a.durationDays)
                let g = a.tradeID.flatMap { tradesByID[$0] }
                let start = BauplanCheck.isoDatum(a.date)
                let gewerk = g.map { $0.tradeType.isEmpty ? $0.name : $0.tradeType }
                return CheckTermin(
                    ref: a.id.uuidString,
                    titel: a.title,
                    gewerk: gewerk,
                    start: start,
                    ende: BauplanCheck.plusWerktage(start, d - 1),
                    dauerTage: d,
                    eigenleistung: g.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "eigenleistung" } ?? false
                )
            }
        let material = model.materials.map {
            CheckMaterial(name: $0.name, menge: NSDecimalNumber(decimal: $0.quantity).doubleValue, einheit: $0.unit)
        }
        let kosten = model.costs.map { k -> CheckKosten in
            let g = k.tradeID.flatMap { tradesByID[$0] }
            let gewerk = g.map { $0.tradeType.isEmpty ? $0.name : $0.tradeType }
            return CheckKosten(
                id: k.id.uuidString,
                beschreibung: k.title,
                betrag: NSDecimalNumber(decimal: k.planned).doubleValue,
                kategorie: k.category,
                gewerk: gewerk
            )
        }
        return BauplanCheck.pruefeBauplan(regeln: model.bauplanRegeln, termine: termine, material: material, kosten: kosten, pro: model.isPro, preisfaktor: model.selectedProject?.preisfaktor ?? 1)
    }

    private func bauplanZusammenfassung(warnungen: Int, hinweise: Int) -> String {
        var teile: [String] = []
        if warnungen > 0 { teile.append("\(warnungen) Warnung\(warnungen == 1 ? "" : "en")") }
        if hinweise > 0 { teile.append("\(hinweise) Hinweis\(hinweise == 1 ? "" : "e")") }
        return teile.joined(separator: ", ")
    }

    @ViewBuilder
    private var bauplanCheckCard: some View {
        let befunde = bauplanBefunde
        let warnungen = befunde.filter { $0.schwere == "warnung" }.count
        let hinweise = befunde.count - warnungen
        BaumioCard {
            VStack(alignment: .leading, spacing: 8) {
                Button { bauplanOffen.toggle() } label: {
                    HStack(alignment: .center, spacing: 6) {
                        Text("🔎 Bauplan-Check").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                        if befunde.isEmpty {
                            Text("· keine Auffälligkeiten").font(.subheadline.weight(.semibold)).foregroundStyle(BaumioTheme.success)
                        } else {
                            Text("· " + bauplanZusammenfassung(warnungen: warnungen, hinweise: hinweise))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(warnungen > 0 ? BaumioTheme.accent : BaumioTheme.secondaryText)
                        }
                        Spacer()
                        Text(bauplanOffen ? "▾" : "▸").foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
                .buttonStyle(.plain)
                if bauplanOffen && !befunde.isEmpty {
                    ForEach(befunde) { b in
                        HStack(alignment: .top, spacing: 8) {
                            Text(b.schwere == "warnung" ? "⚠️" : "ℹ️")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.text).font(.caption).foregroundStyle(BaumioTheme.primaryText)
                                if let h = b.hinweis, !h.isEmpty {
                                    Text(h).font(.caption2).foregroundStyle(BaumioTheme.secondaryText)
                                }
                                if let v = b.vorschlag, v.art == "aufgabe" {
                                    Text("Vorschlag: „\(v.titel)“ als Termin oder Aufgabe anlegen.")
                                        .font(.caption2).foregroundStyle(BaumioTheme.accent)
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

    /// Pro: dringendes Material je Termin für die Warnung am Gantt-Balken.
    private var ganttMaterialWarnungen: [UUID: Int] {
        guard model.isPro else { return [:] }
        let plan = model.materialPlan
        var ergebnis: [UUID: Int] = [:]
        for s in model.schedule {
            let n = plan.dringendeMaterialien(fuer: s.id).count
            if n > 0 { ergebnis[s.id] = n }
        }
        return ergebnis
    }

    /// „📦 x/y Material da“ bzw. „Material hinzufügen“ – öffnet die Materialauswahl des Termins.
    @ViewBuilder
    private func materialZeile(_ item: ScheduleItem, plan: MaterialPlan) -> some View {
        let stand = plan.materialDa(fuer: item.id)
        if stand != nil || model.canEditSelectedProject {
            Button {
                if model.canEditSelectedProject { materialSheetItem = item }
            } label: {
                Text(stand.map { "📦 \($0.da)/\($0.gesamt) Material da" } ?? "Material hinzufügen")
                    .font(.footnote.bold())
                    .foregroundStyle(stand == nil ? BaumioTheme.accent : BaumioTheme.primaryText)
                    .frame(minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(!model.canEditSelectedProject)
        }
    }

    private var filteredSchedule: [ScheduleItem] {
        guard !searchText.isEmpty else { return model.schedule }
        let q = searchText.lowercased()
        return model.schedule.filter {
            $0.title.lowercased().contains(q) ||
            $0.trade.lowercased().contains(q) ||
            $0.notes.lowercased().contains(q)
        }
    }

    var body: some View {
        ScreenScaffold(title: "Termine & Zeitstrahl", subtitle: "Terminliste und Bauzeitenplan (Gantt)") {
            PrimaryButton(title: "Termin anlegen", systemImage: "plus", action: { showingEditor = true })

            Picker("Ansicht", selection: $viewMode) {
                ForEach(modes, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)

            if bauplanSichtbar { bauplanCheckCard }

            if viewMode == "Zeitstrahl" {
                BaumioCard {
                    GanttChartView(items: model.schedule, materialWarnungen: ganttMaterialWarnungen)
                }
                if model.isPro {
                    SecondaryButton(title: "Bauzeitenplan als PDF exportieren", systemImage: "square.and.arrow.up", isLoading: isExportingGantt) {
                        runWithProgress($isExportingGantt) {
                            if let url = GanttPDFExporter.export(items: model.schedule, projectName: model.selectedProject?.name ?? "Projekt", date: Date()) {
                                exportSheet = ShareableURL(url: url)
                            }
                        }
                    }
                    .disabled(model.schedule.isEmpty)
                } else {
                    Button { model.selectedSection = .pricing } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(BaumioTheme.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("PDF exportieren – Baumio Pro")
                                    .font(.headline)
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text("Für Architekten, Handwerker und Behörden teilen")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "crown.fill")
                                .foregroundStyle(BaumioTheme.accent)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 16)
                        .background(BaumioTheme.elevatedSurface)
                        .clipShape(RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: BaumioTheme.controlRadius, style: .continuous)
                                .stroke(BaumioTheme.accent.opacity(0.5), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("PDF-Export, erfordert Baumio Pro")
                }
            } else {
                if !model.schedule.isEmpty {
                    SecondaryButton(title: "In Kalender exportieren", systemImage: "calendar.badge.plus") {
                        Task { await exportToCalendar() }
                    }
                }
                if model.schedule.isEmpty {
                    EmptyStateView(isLoading: model.isLoadingData, title: "Keine Termine", message: "Lege deinen ersten Termin an.", systemImage: "calendar")
                } else if filteredSchedule.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
                let materialPlan = model.materialPlan
                ForEach(filteredSchedule) { item in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "calendar", title: item.title, subtitle: {
                                    var s = item.date.formatted(date: .abbreviated, time: .omitted)
                                    if let start = item.startTime {
                                        s += " · " + start.formatted(date: .omitted, time: .shortened)
                                        if let end = item.endTime { s += "–" + end.formatted(date: .omitted, time: .shortened) }
                                    }
                                    return (item.trade.isEmpty ? "" : item.trade + " · ") + s
                                }(), tint: BaumioTheme.accent)
                                Spacer()
                                Menu {
                                    Button("Bearbeiten") { editingItem = .appointment(item) }
                                    Button("Löschen", role: .destructive) {
                                        deletingAppointment = item
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Termin bearbeiten oder löschen")
                            }
                            HStack {
                                StatusBadge(title: item.status.rawValue, color: statusColor(item.status))
                                Text("\(item.durationDays) Tag(e)")
                                    .font(.footnote.bold())
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Text(item.notes).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                            materialZeile(item, plan: materialPlan)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Termin suchen …")
        .sheet(item: $materialSheetItem) { item in
            MaterialZuordnungSheet(model: model, schritt: item)
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .appointment, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(item: $exportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .alert("Kalender-Export", isPresented: $showingCalendarAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(calendarMessage ?? "")
        }
        .deleteConfirmation("Termin löschen?", item: $deletingAppointment, message: { a in "\(a.title) wird unwiderruflich gelöscht." }) { a in
            model.handle { try await model.deleteAppointment(a) }
        }
    }

    private func exportToCalendar() async {
        let store = EKEventStore()
        do {
            let granted: Bool
            if #available(iOS 17, *) {
                granted = try await store.requestWriteOnlyAccessToEvents()
            } else {
                granted = try await store.requestAccess(to: .event)
            }
            guard granted else {
                calendarMessage = "Bitte erlaube Baumio den Zugriff auf deinen Kalender in den Einstellungen."
                showingCalendarAlert = true
                return
            }
            let calendar = store.defaultCalendarForNewEvents
            var added = 0
            var skipped = 0
            // Mit Schreibzugriff können vorhandene Kalendereinträge nicht gelesen werden. Bereits exportierte Termine
            // werden deshalb lokal gemerkt (Termin-ID + Datum), damit ein erneuter Export keine Duplikate erzeugt.
            let exportedKey = "calendarExportedIDs"
            var exported = UserDefaults.standard.dictionary(forKey: exportedKey) as? [String: String] ?? [:]
            for item in filteredSchedule {
                let signature = "\(BaumioDateFormatter.string(from: item.date))|\(item.title)|\(item.durationDays)"
                if exported[item.id.uuidString] == signature { skipped += 1; continue }

                let event = EKEvent(eventStore: store)
                event.title = item.title
                event.notes = item.notes.isEmpty ? nil : item.notes
                event.calendar = calendar

                let isAllDay = item.startTime == nil
                event.isAllDay = isAllDay

                let startDate: Date
                if let t = item.startTime {
                    startDate = Calendar.current.date(bySettingHour: Calendar.current.component(.hour, from: t),
                                                      minute: Calendar.current.component(.minute, from: t),
                                                      second: 0, of: item.date) ?? item.date
                } else {
                    startDate = Calendar.current.startOfDay(for: item.date)
                }
                let endDate: Date
                if isAllDay {
                    endDate = Calendar.current.date(byAdding: .day, value: max(item.durationDays, 1), to: Calendar.current.startOfDay(for: item.date)) ?? startDate
                } else if let t = item.endTime {
                    endDate = Calendar.current.date(bySettingHour: Calendar.current.component(.hour, from: t),
                                                    minute: Calendar.current.component(.minute, from: t),
                                                    second: 0, of: item.date) ?? startDate
                } else {
                    endDate = Calendar.current.date(byAdding: .hour, value: 1, to: startDate) ?? startDate
                }
                event.startDate = startDate
                event.endDate = endDate
                try store.save(event, span: .thisEvent)
                exported[item.id.uuidString] = signature
                added += 1
            }
            UserDefaults.standard.set(exported, forKey: exportedKey)
            calendarMessage = "\(added) Termin\(added == 1 ? "" : "e") in den Kalender exportiert."
                + (skipped > 0 ? " \(skipped) waren bereits exportiert." : "")
        } catch {
            calendarMessage = "Fehler: \(error.localizedDescription)"
        }
        showingCalendarAlert = true
    }
}

struct DiaryView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var deletingEntry: DiaryEntry?

    var body: some View {
        ListScreen(title: "Bautagebuch", subtitle: "Tägliche Einträge, Wetter, Firmen, Fotos und Notizen") {
            PrimaryButton(title: "Eintrag anlegen", systemImage: "plus", action: { showingEditor = true })

            if model.diary.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Einträge",
                    message: "Halte täglich fest, was auf der Baustelle passiert ist – mit Wetter, Firmen und Fotos.",
                    systemImage: "book.pages"
                )
            }

            ForEach(model.diary) { entry in
                BaumioCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            ItemLine(icon: "book.pages", title: entry.date.formatted(date: .long, time: .omitted), subtitle: entry.weather, tint: BaumioTheme.accent)
                            Spacer()
                            Menu {
                                Button("Bearbeiten") { editingItem = .diary(entry) }
                                Button("Löschen", role: .destructive) {
                                    deletingEntry = entry
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Eintrag bearbeiten oder löschen")
                        }
                        Text(entry.completedWork).foregroundStyle(BaumioTheme.primaryText)
                        if !entry.companies.isEmpty {
                            Text("Firmen: \(entry.companies.joined(separator: ", "))").font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                        }
                        PhotoSection(model: model, bucket: "diary-photos", photos: model.diaryPhotos[entry.id] ?? []) { data in
                            model.handle { try await model.addDiaryPhoto(entry, imageData: data) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            // Das Wetter wird erst beim Öffnen des Formulars abgefragt (nicht schon beim Anzeigen der Liste).
            QuickAddView(kind: .diary, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .deleteConfirmation("Eintrag löschen?", item: $deletingEntry, message: { e in "Der Tagebucheintrag vom \(e.date.formatted(date: .long, time: .omitted)) wird unwiderruflich gelöscht." }) { e in
            model.handle { try await model.deleteDiaryEntry(e) }
        }
    }
}

struct TasksView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var deletingTask: TaskItem?
    @State private var searchText = ""

    private var filteredTasks: [TaskItem] {
        let base = searchText.isEmpty ? model.tasks : {
            let q = searchText.lowercased()
            return model.tasks.filter { $0.title.lowercased().contains(q) || $0.trade.lowercased().contains(q) }
        }()
        return base.sorted {
            if $0.isDone != $1.isDone { return !$0.isDone }
            return $0.dueDate < $1.dueDate
        }
    }

    var body: some View {
        ListScreen(title: "Aufgaben", subtitle: "Prioritäten, Fälligkeiten und Filter") {
            PrimaryButton(title: "Aufgabe anlegen", systemImage: "plus", action: { showingEditor = true })

            if model.tasks.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Aufgaben",
                    message: "Lege Aufgaben mit Priorität und Fälligkeit an, damit auf der Baustelle nichts untergeht.",
                    systemImage: "checklist"
                )
            } else if filteredTasks.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }

            ForEach(filteredTasks) { task in
                BaumioCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 12) {
                            Button {
                                model.handle { try await model.toggleTask(task) }
                            } label: {
                                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(task.isDone ? BaumioTheme.success : BaumioTheme.secondaryText)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(task.isDone ? "Aufgabe als offen markieren" : "Aufgabe als erledigt markieren")
                            VStack(alignment: .leading, spacing: 6) {
                                Text(task.title).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                                Text("\(task.trade) · fällig am \(task.dueDate.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.footnote)
                                    .foregroundStyle(!task.isDone && task.dueDate < Date() ? BaumioTheme.danger : BaumioTheme.secondaryText)
                                StatusBadge(title: task.priority.rawValue, color: priorityColor(task.priority))
                            }
                            Spacer()
                            Menu {
                                Button("Bearbeiten") { editingItem = .task(task) }
                                Button("Löschen", role: .destructive) {
                                    deletingTask = task
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Aufgabe bearbeiten oder löschen")
                        }
                        PhotoSection(model: model, bucket: "task-photos", photos: model.taskPhotos[task.id] ?? []) { data in
                            model.handle { try await model.addTaskPhoto(task, imageData: data) }
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Aufgabe suchen …")
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .task, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .deleteConfirmation("Aufgabe löschen?", item: $deletingTask, message: { t in "\(t.title) wird unwiderruflich gelöscht." }) { t in
            model.handle { try await model.deleteTask(t) }
        }
    }
}

struct MaterialsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var deletingMaterial: MaterialItem?
    @State private var searchText = ""
    @State private var statusFilter = "Alle"
    @State private var supplierFilter = "Alle"
    /// Filter nach Bauphase und Raum (nil = alle).
    @State private var phaseFilter: UUID?
    @State private var areaFilter: UUID?
    @State private var csvMaterialSheet: ShareableURL?

    private let statusOptions = ["Alle", "Geplant", "Bestellt", "Geliefert", "Verbaut", "Retour"]
    private let statusUpdates = [
        ("Geplant", "geplant"),
        ("Bestellt", "bestellt"),
        ("Geliefert", "geliefert"),
        ("Verbaut", "verbaut"),
        ("Retour", "retour")
    ]

    private var suppliers: [String] {
        let values = model.materials.map(\.supplier).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return ["Alle"] + Array(Set(values)).sorted()
    }

    private var filteredMaterials: [MaterialItem] {
        model.materials.filter { material in
            let matchesSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || material.name.localizedCaseInsensitiveContains(searchText)
                || material.supplier.localizedCaseInsensitiveContains(searchText)
                || material.articleNumber.localizedCaseInsensitiveContains(searchText)
                || material.notes.localizedCaseInsensitiveContains(searchText)
            let matchesStatus = statusFilter == "Alle" || material.deliveryStatus == statusFilter
            let matchesSupplier = supplierFilter == "Alle" || material.supplier == supplierFilter
            let matchesPhase = phaseFilter == nil || material.phaseID == phaseFilter
            let matchesArea = areaFilter == nil || material.areaID == areaFilter
            return matchesSearch && matchesStatus && matchesSupplier && matchesPhase && matchesArea
        }
    }

    /// Gefilterte Materialien, gruppiert nach Bereich (Reihenfolge nach `sort_order`).
    private var gruppen: [MaterialGruppe] {
        MaterialSortierung.gruppieren(filteredMaterials)
    }

    private func haptik(_ stil: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: stil).impactOccurred()
    }

    var body: some View {
        let plan = model.materialPlan
        List {
            Section {
                VStack(alignment: .leading, spacing: 18) {
                    SectionHeader(title: "Materialliste", subtitle: "Mengen, Einheiten, Preise und Lieferstatus")

                    PrimaryButton(title: "Material anlegen", systemImage: "plus", action: { showingEditor = true })

                    if model.materials.isEmpty {
                        EmptyStateView(isLoading: model.isLoadingData, 
                            title: "Keine Materialien",
                            message: "Erfasse Material mit Menge, Preis und Lieferstatus – die Summen fließen in die Kostenübersicht ein.",
                            systemImage: "shippingbox"
                        )
                    }

                    MaterialJetztBestellenCard(model: model, plan: plan)
                    MaterialVorschlaegeCard(model: model, plan: plan)

                    BaumioCard {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("Material, Händler oder Artikelnummer suchen", text: $searchText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityLabel("Materialsuche")

                            HStack {
                                Picker("Status", selection: $statusFilter) {
                                    ForEach(statusOptions, id: \.self) { Text($0).tag($0) }
                                }
                                .pickerStyle(.menu)

                                Picker("Händler", selection: $supplierFilter) {
                                    ForEach(suppliers, id: \.self) { Text($0).tag($0) }
                                }
                                .pickerStyle(.menu)
                            }

                            if !model.constructionPhases.isEmpty || !model.areas.isEmpty {
                                HStack {
                                    Picker("Bauphase", selection: $phaseFilter) {
                                        Text("Alle Phasen").tag(UUID?.none)
                                        ForEach(model.constructionPhases) { Text($0.name).tag(UUID?.some($0.id)) }
                                    }
                                    .pickerStyle(.menu)

                                    Picker("Raum", selection: $areaFilter) {
                                        Text("Alle Räume").tag(UUID?.none)
                                        ForEach(model.areas) { Text($0.name).tag(UUID?.some($0.id)) }
                                    }
                                    .pickerStyle(.menu)
                                }
                            }
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 20, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(gruppen) { gruppe in
                Section {
                    ForEach(gruppe.items) { material in
                        materialKarte(material, plan: plan)
                            .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            // Nach rechts wischen: bearbeiten (öffnet das bestehende Bearbeiten-Sheet).
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    editingItem = .material(material)
                                } label: {
                                    Label("Bearbeiten", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                            // Nach links wischen: löschen – erst nach Rückfrage (kein Full-Swipe, damit nichts ungefragt verschwindet).
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deletingMaterial = material
                                } label: {
                                    Label("Löschen", systemImage: "trash")
                                }
                            }
                    }
                    // Verschieben innerhalb des Bereichs (im Bearbeiten-Modus über EditButton).
                    .onMove { von, nach in
                        haptik(.medium)
                        model.moveMaterials(bereich: gruppe.bereich, sichtbar: gruppe.items, from: von, to: nach)
                    }
                } header: {
                    Text(gruppe.titel)
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .textCase(nil)
                        .padding(.horizontal, 4)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle("Materialliste")
        .baumioBackground()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // Bearbeiten-Modus: zeigt die Verschieben-Griffe der Einträge.
                EditButton()
                    .disabled(model.materials.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    // Baumio-Pro-Funktion (isPro umfasst Pro und Business).
                    guard model.isPro else {
                        model.actionError = "Der CSV-Export ist eine Baumio-Pro-Funktion."
                        return
                    }
                    if let url = MaterialCSV.writeFile(for: model.materials, projectName: model.selectedProject?.name) {
                        csvMaterialSheet = ShareableURL(url: url)
                    } else {
                        model.actionError = "Die CSV-Datei konnte nicht erstellt werden."
                    }
                } label: {
                    Label("Als CSV exportieren", systemImage: model.isPro ? "tablecells" : "lock.fill")
                }
                .disabled(model.materials.isEmpty)
            }
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .material, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(item: $csvMaterialSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .deleteConfirmation("Material löschen?", item: $deletingMaterial, message: { "\($0.name) wird unwiderruflich gelöscht." }) { material in
            model.handle { try await model.deleteMaterial(material) }
        }
    }

    /// „🔧 Gewerk · 🏗 Phase · 📍 Raum · 🗓 Arbeitsschritt“ – nur vorhandene Teile.
    private func zuordnungsZeile(_ material: MaterialItem) -> String? {
        var teile: [String] = []
        if let id = material.tradeID, let t = model.trades.first(where: { $0.id == id }) {
            teile.append("🔧 " + (t.company.isEmpty ? t.name : t.company))
        }
        if let id = material.phaseID, let p = model.constructionPhases.first(where: { $0.id == id }) {
            teile.append("🏗 " + p.name)
        }
        if let id = material.areaID, let a = model.areas.first(where: { $0.id == id }) {
            teile.append("📍 " + a.name)
        }
        if let id = material.appointmentID, let s = model.schedule.first(where: { $0.id == id }) {
            teile.append("🗓 " + s.title)
        }
        return teile.isEmpty ? nil : teile.joined(separator: " · ")
    }

    /// Eine Materialkarte als Listenzeile.
    @ViewBuilder
    private func materialKarte(_ material: MaterialItem, plan: MaterialPlan) -> some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    if let bild = URL(string: material.imageURL), !material.imageURL.isEmpty {
                        AsyncImage(url: bild) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: 64, height: 64)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    }
                    ItemLine(icon: "shippingbox", title: material.name, subtitle: "\(material.quantity.formatted()) \(material.unit) · \(material.supplier.isEmpty ? "Kein Händler" : material.supplier)", tint: BaumioTheme.accent)
                    Spacer()
                    Menu {
                        Button("Bearbeiten") { editingItem = .material(material) }
                        Button("Löschen", role: .destructive) {
                            deletingMaterial = material
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Material bearbeiten oder löschen")
                }
                if let zuordnung = zuordnungsZeile(material) {
                    Text(zuordnung)
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(material.price.euroString + (material.priceActual != nil ? " (tatsächlich)" : "")).font(.headline)
                        if let ist = material.priceActual, let schaetz = material.priceEstimated, ist != schaetz {
                            let diff = (ist - schaetz) * material.quantity
                            Text("\(diff > 0 ? "+" : "−")\((diff < 0 ? -diff : diff).euroString) gegenüber Schätzung")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(diff > 0 ? BaumioTheme.danger : BaumioTheme.success)
                        }
                    }
                    Spacer()
                    Menu {
                        ForEach(statusUpdates, id: \.0) { title, value in
                            Button(title) {
                                model.handle { try await model.updateMaterialStatus(material, status: value) }
                            }
                        }
                    } label: {
                        StatusBadge(title: material.deliveryStatus, color: material.deliveryStatus == "Geliefert" || material.deliveryStatus == "Verbaut" ? BaumioTheme.success : BaumioTheme.warning)
                    }
                    .accessibilityLabel("Materialstatus ändern")
                }
                .foregroundStyle(BaumioTheme.primaryText)
                if let ampel = model.materialAmpel(material, plan: plan) {
                    MaterialAmpelZeile(text: ampel.text, farbe: ampel.farbe)
                }
                if !material.articleNumber.isEmpty {
                    Text("Artikelnummer: \(material.articleNumber)").font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                }
                if !material.url.isEmpty, let url = URL(string: material.url) {
                    Link(destination: url) {
                        Label("Produktlink öffnen", systemImage: "link")
                            .font(.footnote.bold())
                            .foregroundStyle(BaumioTheme.accent)
                    }
                }
                Text(material.notes).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
            }
        }
    }
}

struct TimeLogsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @AppStorage("baumioTimerStart") private var timerStartTimestamp: Double = 0
    @State private var elapsedSeconds = 0
    @State private var showingTimerSheet = false
    @State private var timerElapsedMinutes = 0
    @State private var csvTimeSheet: ShareableURL?
    @State private var deletingLog: TimeLogItem?

    private var isTimerRunning: Bool { timerStartTimestamp > 0 }

    private var timerDisplayText: String {
        let s = elapsedSeconds
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScreenScaffold(title: "Zeiterfassung", subtitle: "Arbeitszeiten erfassen und auswerten") {
            PrimaryButton(title: "Zeit erfassen", systemImage: "plus", action: { showingEditor = true })

            BaumioCard {
                VStack(spacing: 12) {
                    HStack {
                        Image(systemName: "timer")
                            .foregroundStyle(isTimerRunning ? BaumioTheme.danger : BaumioTheme.accent)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stoppuhr").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            Text(isTimerRunning
                                 ? "Läuft seit \(Date(timeIntervalSince1970: timerStartTimestamp).formatted(date: .omitted, time: .shortened))"
                                 : "Starten → automatisch als Zeiteintrag erfassen")
                                .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                        }
                        Spacer()
                        if isTimerRunning {
                            Text(timerDisplayText)
                                .font(.title2.monospacedDigit().bold())
                                .foregroundStyle(BaumioTheme.danger)
                        }
                    }
                    Button {
                        if isTimerRunning {
                            let seconds = Int(Date().timeIntervalSince1970 - timerStartTimestamp)
                            timerElapsedMinutes = max(1, seconds / 60)
                            timerStartTimestamp = 0
                            elapsedSeconds = 0
                            showingTimerSheet = true
                        } else {
                            timerStartTimestamp = Date().timeIntervalSince1970
                        }
                    } label: {
                        Label(isTimerRunning ? "Stopp & Zeiteintrag anlegen" : "Timer starten",
                              systemImage: isTimerRunning ? "stop.circle.fill" : "play.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isTimerRunning ? BaumioTheme.danger : BaumioTheme.success)
                }
            }

            BaumioCard {
                HStack {
                    Label("Gesamt erfasst", systemImage: "clock")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    Spacer()
                    Text(model.totalTrackedTimeText)
                        .font(.title3.bold())
                        .foregroundStyle(BaumioTheme.accent)
                }
            }

            if model.timeLogs.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Zeiten erfasst",
                    message: "Erfasse Planungs-, Termin- oder Handwerkszeiten, um deinen Aufwand auszuwerten.",
                    systemImage: "clock"
                )
            } else {
                ForEach(model.timeLogs) { log in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "clock", title: log.title, subtitle: "\(log.category.rawValue) · \(log.date.formatted(date: .abbreviated, time: .omitted))", tint: BaumioTheme.accent)
                                Spacer()
                                Text(durationText(log.durationMinutes))
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Menu {
                                    Button("Bearbeiten") { editingItem = .timeLog(log) }
                                    Button("Löschen", role: .destructive) {
                                        deletingLog = log
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Zeiteintrag bearbeiten oder löschen")
                            }
                            if !log.notes.isEmpty {
                                Text(log.notes)
                                    .font(.footnote)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .timeLog, model: model)
        }
        .sheet(isPresented: $showingTimerSheet) {
            QuickAddView(kind: .timeLog, model: model, initialHours: timerElapsedMinutes / 60, initialMinutes: timerElapsedMinutes % 60)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(item: $csvTimeSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .deleteConfirmation("Zeiteintrag löschen?", item: $deletingLog, message: { "\($0.title) wird unwiderruflich gelöscht." }) { log in
            model.handle { try await model.deleteTimeLog(log) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    var rows: [[String]] = [["Titel", "Kategorie", "Datum", "Dauer (min)", "Notizen"]]
                    let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
                    for t in model.timeLogs {
                        rows.append([t.title, t.category.rawValue, fmt.string(from: t.date), "\(t.durationMinutes)", t.notes])
                    }
                    if let url = csvURL(rows, fileName: "Baumio_Zeiten.csv") { csvTimeSheet = ShareableURL(url: url) }
                } label: {
                    Label("Als CSV exportieren", systemImage: "tablecells")
                }
                .disabled(model.timeLogs.isEmpty)
            }
        }
        .onReceive(ticker) { _ in
            guard isTimerRunning else { return }
            elapsedSeconds = Int(Date().timeIntervalSince1970 - timerStartTimestamp)
        }
        .onAppear {
            if isTimerRunning {
                elapsedSeconds = Int(Date().timeIntervalSince1970 - timerStartTimestamp)
            }
        }
    }

    private func durationText(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m) min" }
        if m == 0 { return "\(h) h" }
        return "\(h) h \(m) min"
    }
}

private let handoverTemplates: [(name: String, items: [(item: String, room: String, trade: String)])] = [
    ("Wohnungsübergabe", [
        ("Haustür / Klingel funktioniert", "Eingang", ""),
        ("Briefkasten vorhanden & beschriftet", "Eingang", ""),
        ("Schlüsselübergabe vollständig", "Eingang", ""),
        ("Wände / Decke ohne Schäden", "Wohnzimmer", ""),
        ("Böden ohne Kratzer / Beschädigungen", "Wohnzimmer", ""),
        ("Fenster dicht, Griffe funktionieren", "Wohnzimmer", "Fensterbau"),
        ("Heizkörper heizt gleichmäßig", "Wohnzimmer", "Heizung"),
        ("Küche sauber & vollständig", "Küche", ""),
        ("Wasserhahn / Spüle ohne Leckage", "Küche", "Sanitär"),
        ("Dunstabzug funktioniert", "Küche", "Elektro"),
        ("Fliesen ohne Risse", "Bad / WC", "Fliesenleger"),
        ("Dusche / Badewanne dicht", "Bad / WC", "Sanitär"),
        ("WC spült einwandfrei", "Bad / WC", "Sanitär"),
        ("Lüftung / Fenster vorhanden", "Bad / WC", ""),
        ("Stromzählerstand notiert", "Zähler", "Elektro"),
        ("Wasserzählerstand notiert", "Zähler", "Sanitär"),
    ]),
    ("Neubau-Abnahme", [
        ("Zählerschrank / Sicherungen beschriftet", "Elektro", "Elektro"),
        ("Alle Steckdosen & Schalter geprüft", "Elektro", "Elektro"),
        ("Beleuchtung vollständig funktionsfähig", "Elektro", "Elektro"),
        ("Wasserdruck ausreichend (mind. 2 bar)", "Sanitär", "Sanitär"),
        ("Abflüsse funktionieren, kein Rückstau", "Sanitär", "Sanitär"),
        ("Heizung heizt alle Räume", "Heizung", "Heizung"),
        ("Thermostate / Regelung funktioniert", "Heizung", "Heizung"),
        ("Heizkörper entlüftet", "Heizung", "Heizung"),
        ("Fenster & Türen dicht & schließen korrekt", "Fenster & Türen", "Fensterbau"),
        ("Rollläden / Jalousien funktionieren", "Fenster & Türen", "Fensterbau"),
        ("Außenanlage / Gelände abgeschlossen", "Außenanlage", ""),
        ("Pflasterung / Bodenbelag fertig", "Außenanlage", "Pflasterung"),
    ]),
    ("Sanierung", [
        ("Schutt vollständig entfernt", "Abbruch", ""),
        ("Leitungen ordnungsgemäß gesichert", "Abbruch", ""),
        ("Mauerwerk / Decke ohne neue Risse", "Rohbau", "Maurer"),
        ("Innenputz fertig & trocken", "Ausbau", "Putzer"),
        ("Trockenbau abgehängt & verspachtelt", "Ausbau", "Trockenbau"),
        ("Böden verlegt & verklebt", "Ausbau", "Fußbodenleger"),
        ("Elektroinstallation abgenommen", "Technik", "Elektro"),
        ("Sanitär installiert & dicht", "Technik", "Sanitär"),
        ("Heizungsanlage geprüft", "Technik", "Heizung"),
    ]),
]

struct HandoverProtocolSignatureView: View {
    let trade: String
    @Bindable var model: BaumioAppViewModel
    @Binding var isPresented: Bool
    @State private var step = 0
    @State private var canvas1 = SignatureDrawing()
    @State private var canvas2 = SignatureDrawing()
    @State private var name1 = ""
    @State private var name2 = ""
    @State private var isSaving = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var canvasHeight: CGFloat { horizontalSizeClass == .regular ? 340 : 200 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(step + 1), total: 2)
                    .progressViewStyle(.linear)
                    .tint(BaumioTheme.accent)
                    .padding(.horizontal)
                    .padding(.top, 8)

                if step == 0 {
                    signaturePage(
                        title: "Bauherr unterschreiben",
                        subtitle: "Bitte mit dem Finger oder Apple Pencil unterschreiben – das Datum wird automatisch ergänzt",
                        icon: "person.fill",
                        canvas: $canvas1,
                        name: $name1,
                        namePlaceholder: "Name Bauherr",
                        action: { withAnimation { step = 1 } },
                        actionLabel: "Weiter →"
                    )
                } else {
                    signaturePage(
                        title: "Handwerker / Bauleiter unterschreiben",
                        subtitle: "Zweite Partei bestätigt die Abnahme",
                        icon: "hammer.fill",
                        canvas: $canvas2,
                        name: $name2,
                        namePlaceholder: "Name Handwerker / Bauleiter",
                        action: finalize,
                        actionLabel: isSaving ? "Wird gespeichert …" : "Abnahme abschließen"
                    )
                }
            }
            .navigationTitle("Abnahmeprotokoll unterzeichnen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(step == 0 ? "Abbrechen" : "Zurück") {
                        if step == 0 { isPresented = false } else { withAnimation { step = 0 } }
                    }
                }
            }
            .background(BaumioTheme.background)
        }
        .appAppearance()
        .interactiveDismissDisabled()
    }

    private func signaturePage(title: String, subtitle: String, icon: String, canvas: Binding<SignatureDrawing>, name: Binding<String>, namePlaceholder: String, action: @escaping () -> Void, actionLabel: String) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 36))
                    .foregroundStyle(BaumioTheme.accent)
                Text(title).font(.title3.bold()).foregroundStyle(BaumioTheme.primaryText)
                Text(subtitle).font(.subheadline).foregroundStyle(BaumioTheme.secondaryText)
            }
            .padding(.top, 24)

            TextField(namePlaceholder, text: name)
                .textContentType(.name)
                .textFieldStyle(.roundedBorder)

            BaumioCard {
                SignaturePad(drawing: canvas)
                    .frame(height: canvasHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(BaumioTheme.accent.opacity(0.4), lineWidth: 1)
                    )
            }

            HStack(spacing: 12) {
                SecondaryButton(title: "Löschen", systemImage: "eraser") {
                    canvas.wrappedValue = SignatureDrawing()
                }
                PrimaryButton(title: actionLabel, systemImage: "checkmark.circle.fill", isLoading: isSaving, action: action)
                    .disabled(canvas.wrappedValue.strokes.isEmpty || isSaving)
            }
            Spacer()
        }
        .padding()
    }

    private func finalize() {
        isSaving = true
        Task {
            // Unterschriften als schwarze Tinte auf weißem Grund rendern – unabhängig vom Dark Mode.
            let signedAt = Date()
            guard let sig1 = signaturePNG(from: canvas1, name: name1, date: signedAt), let sig2 = signaturePNG(from: canvas2, name: name2, date: signedAt) else {
                model.actionError = "Die Unterschrift konnte nicht gespeichert werden."
                isSaving = false
                return
            }
            do {
                try await model.finalizeAbnahme(trade: trade, sig1Data: sig1, sig2Data: sig2)
                isPresented = false
            } catch {
                model.actionError = error.localizedDescription
            }
            isSaving = false
        }
    }
}

struct HandoverView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var showingTemplates = false
    @State private var editingItem: EditingItem?
    @State private var exportSheet: ShareableURL?
    @State private var jsonExportSheet: ShareableURL?
    @State private var signingItem: HandoverItem?
    @State private var signingTrade = ""
    @State private var showingProtocolSignature = false
    @State private var resettingAbnahme: AbnahmeRecord?
    @State private var deletingHandoverItem: HandoverItem?
    @State private var openItemsWarning: (trade: String, count: Int)?
    @State private var isExportingPDF = false

    private var groupedByTrade: [(trade: String, items: [HandoverItem])] {
        let groups = Dictionary(grouping: model.handoverItems) { $0.tradeType.isEmpty ? "Allgemein" : $0.tradeType }
        return groups.map { (trade: $0.key, items: $0.value.sorted { $0.item < $1.item }) }
            .sorted { $0.trade < $1.trade }
    }

    private func abnahmeFor(trade: String) -> AbnahmeRecord? {
        model.abnahmen.first { $0.trade.lowercased() == trade.lowercased() }
    }

    private func progressFor(items: [HandoverItem]) -> Int {
        guard !items.isEmpty else { return 0 }
        return Int(Double(items.filter { $0.isDone }.count) / Double(items.count) * 100)
    }

    var body: some View {
        ScreenScaffold(title: "Übergabe & Abnahme", subtitle: "Prüfpunkte je Gewerk abhaken und einzeln unterzeichnen") {
            PrimaryButton(title: "Prüfpunkt anlegen", systemImage: "plus", action: { showingEditor = true })
            SecondaryButton(title: "Vorlage laden / importieren", systemImage: "list.bullet.clipboard") { showingTemplates = true }

            if model.isPro {
                SecondaryButton(title: isExportingPDF ? "Wird erstellt …" : "Protokoll als PDF exportieren", systemImage: "square.and.arrow.up", isLoading: isExportingPDF) {
                    Task { await exportProtocolPDF() }
                }
                .disabled(model.handoverItems.isEmpty || isExportingPDF)
                SecondaryButton(title: "Checkliste als JSON exportieren", systemImage: "square.and.arrow.up.on.square") {
                    if let url = exportChecklistAsJSON() { jsonExportSheet = ShareableURL(url: url) }
                }
                .disabled(model.handoverItems.isEmpty)
            } else {
                Button { model.selectedSection = .pricing } label: {
                    BaumioCard {
                        HStack {
                            Image(systemName: "lock.fill").foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Abnahmeprotokoll als PDF").font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
                                Text("Für Architekten und Behörden – nur in Baumio Pro").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if model.handoverItems.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Prüfpunkte",
                    message: "Lege Prüfpunkte für die Bauabnahme an. Jedes Gewerk wird separat abgenommen.",
                    systemImage: "checkmark.seal"
                )
            } else {
                ForEach(groupedByTrade, id: \.trade) { group in
                    let abnahme = abnahmeFor(trade: group.trade)
                    let isLocked = abnahme?.isSigned == true
                    let progress = progressFor(items: group.items)

                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            // Gewerk-Kopfzeile
                            HStack {
                                Label(group.trade, systemImage: isLocked ? "checkmark.seal.fill" : "hammer")
                                    .font(.headline)
                                    .foregroundStyle(isLocked ? BaumioTheme.success : BaumioTheme.primaryText)
                                Spacer()
                                Text("\(progress) %")
                                    .font(.caption.bold())
                                    .foregroundStyle(progress == 100 ? BaumioTheme.success : BaumioTheme.secondaryText)
                            }
                            ProgressView(value: Double(progress) / 100)
                                .tint(progress == 100 ? BaumioTheme.success : BaumioTheme.accent)

                            // Abnahme-Banner wenn unterzeichnet
                            if let abnahme, let date = abnahme.signedAt {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.seal.fill").foregroundStyle(BaumioTheme.success)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Abgenommen")
                                            .font(.caption.bold())
                                            .foregroundStyle(BaumioTheme.success)
                                        Text(date.formatted(date: .long, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        resettingAbnahme = abnahme
                                    } label: {
                                        Label("Zurücksetzen", systemImage: "arrow.uturn.backward")
                                            .font(.caption)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                    }
                                }
                                .padding(8)
                                .background(BaumioTheme.success.opacity(0.1))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }

                            Divider()

                            // Prüfpunkte
                            ForEach(group.items) { entry in
                                HStack(alignment: .top, spacing: 10) {
                                    Button {
                                        guard !isLocked else { return }
                                        let newStatus: HandoverStatus = entry.isDone ? .offen : .akzeptiert
                                        model.handle { try await model.updateHandoverStatus(entry, status: newStatus) }
                                    } label: {
                                        Image(systemName: entry.isDone ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(entry.isDone ? BaumioTheme.success : BaumioTheme.secondaryText)
                                            .font(.title3)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isLocked)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.item)
                                            .font(.subheadline)
                                            .foregroundStyle(BaumioTheme.primaryText)
                                        if !entry.room.isEmpty {
                                            Text(entry.room)
                                                .font(.caption)
                                                .foregroundStyle(BaumioTheme.secondaryText)
                                        }
                                        if !entry.notes.isEmpty {
                                            Text(entry.notes)
                                                .font(.caption)
                                                .foregroundStyle(BaumioTheme.secondaryText)
                                        }
                                    }
                                    Spacer()
                                    StatusBadge(title: entry.status.rawValue, color: handoverColor(entry.status))
                                    if !isLocked {
                                        Menu {
                                            Button("Bearbeiten") { editingItem = .handover(entry) }
                                            Divider()
                                            ForEach(HandoverStatus.allCases) { status in
                                                Button(status.rawValue) {
                                                    model.handle { try await model.updateHandoverStatus(entry, status: status) }
                                                }
                                            }
                                            Divider()
                                            Button { signingItem = entry } label: {
                                                Label("Einzelunterschrift", systemImage: "signature")
                                            }
                                            Divider()
                                            Button("Löschen", role: .destructive) {
                                                deletingHandoverItem = entry
                                            }
                                        } label: {
                                            Image(systemName: "ellipsis.circle")
                                                .foregroundStyle(BaumioTheme.secondaryText)
                                                .frame(width: 44, height: 44)
                                        }
                                    }
                                }
                            }

                            if !isLocked {
                                Divider()
                                Button {
                                    let open = group.items.filter { !$0.isDone && $0.status != .vorbehalt }.count
                                    if open > 0 {
                                        openItemsWarning = (group.trade, open)
                                    } else {
                                        signingTrade = group.trade
                                        showingProtocolSignature = true
                                    }
                                } label: {
                                    Label("Abnahme für \(group.trade) unterzeichnen", systemImage: "signature")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(BaumioTheme.accent)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .handover, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(item: $exportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .sheet(item: $jsonExportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .sheet(isPresented: $showingTemplates) {
            HandoverTemplateSheet(model: model)
        }
        .sheet(item: $signingItem) { item in
            SignatureCaptureView(item: item, model: model)
        }
        .sheet(isPresented: $showingProtocolSignature) {
            HandoverProtocolSignatureView(trade: signingTrade, model: model, isPresented: $showingProtocolSignature)
        }
        .deleteConfirmation("Abnahme zurücksetzen?", item: $resettingAbnahme, message: {
            "Die Unterschriften der Abnahme „\($0.trade)“ werden gelöscht und die Prüfpunkte wieder freigegeben."
        }) { abnahme in
            model.handle { try await model.deleteAbnahme(abnahme) }
        }
        .deleteConfirmation("Prüfpunkt löschen?", item: $deletingHandoverItem, message: { "\($0.item) wird unwiderruflich gelöscht." }) { entry in
            model.handle { try await model.deleteHandoverItem(entry) }
        }
        .alert("Offene Prüfpunkte", isPresented: Binding(get: { openItemsWarning != nil }, set: { if !$0 { openItemsWarning = nil } })) {
            Button("Abbrechen", role: .cancel) { openItemsWarning = nil }
            Button("Trotzdem unterzeichnen") {
                if let warning = openItemsWarning {
                    signingTrade = warning.trade
                    showingProtocolSignature = true
                }
                openItemsWarning = nil
            }
        } message: {
            if let warning = openItemsWarning {
                Text("Bei „\(warning.trade)“ sind noch \(warning.count) Prüfpunkt\(warning.count == 1 ? "" : "e") offen. Nach der Unterschrift sind alle Punkte dieses Gewerks gesperrt.")
            }
        }
    }

    /// Erstellt das Abnahmeprotokoll inklusive der gespeicherten digitalen Unterschriften.
    private func exportProtocolPDF() async {
        isExportingPDF = true
        defer { isExportingPDF = false }
        var signatures: [HandoverPDFSignature] = []
        for abnahme in model.abnahmen where abnahme.isSigned {
            signatures.append(HandoverPDFSignature(
                trade: abnahme.trade,
                signedAt: abnahme.signedAt,
                sig1: await loadSignatureImage(abnahme.sig1Path),
                sig2: await loadSignatureImage(abnahme.sig2Path)
            ))
        }
        let page = HandoverPDFPage(
            items: model.handoverItems,
            projectName: model.selectedProject?.name ?? "Projekt",
            exportDate: Date(),
            project: model.selectedProject,
            signatures: signatures
        )
        if let url = PDFExporter.export(page, fileName: "Abnahmeprotokoll.pdf") {
            exportSheet = ShareableURL(url: url)
        } else {
            model.actionError = "Das PDF konnte nicht erstellt werden."
        }
    }

    private func loadSignatureImage(_ path: String?) async -> UIImage? {
        guard let path,
              let url = try? await model.photoURL(bucket: "signatures", path: path),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)
    }

    private func exportChecklistAsJSON() -> URL? {
        let items = model.handoverItems.map { entry -> [String: String] in
            ["item": entry.item, "room": entry.room, "tradeType": entry.tradeType, "notes": entry.notes,
             "status": entry.status.supabaseValue, "isDone": entry.isDone ? "true" : "false"]
        }
        let wrapper: [String: Any] = [
            "name": model.selectedProject?.name ?? "Meine Checkliste",
            "exportDate": ISO8601DateFormatter().string(from: Date()),
            "items": items
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: wrapper, options: .prettyPrinted) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Baumio_Checkliste_\(Int(Date().timeIntervalSince1970)).json")
        do { try data.write(to: url) } catch { return nil }
        return url
    }

    private func handoverColor(_ status: HandoverStatus) -> Color {
        switch status {
        case .offen: BaumioTheme.warning
        case .akzeptiert: BaumioTheme.success
        case .vorbehalt: BaumioTheme.info
        case .abgelehnt: BaumioTheme.danger
        }
    }
}

struct HandoverTemplateSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false
    @State private var loadedTemplate: String? = nil
    @State private var showingImporter = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Wähle eine Vorlage oder importiere eine eigene JSON-Datei.")
                        .font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                }

                Section("Eigene Vorlage") {
                    Button {
                        showingImporter = true
                    } label: {
                        HStack {
                            Label("JSON-Datei importieren", systemImage: "square.and.arrow.down")
                                .foregroundStyle(BaumioTheme.accent)
                            Spacer()
                            if isLoading {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isLoading)
                    if let importError {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.danger)
                    }
                    if let loadedTemplate, loadedTemplate.hasPrefix("Import") {
                        Label(loadedTemplate, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.success)
                    }
                    Text("Format: JSON-Datei aus Baumio-Export oder mit Feldern \"item\", \"room\", \"tradeType\".")
                        .font(.caption2)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }

                Section("Integrierte Vorlagen") {
                    ForEach(handoverTemplates, id: \.name) { template in
                        Button {
                            loadTemplate(template)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(template.name).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                                    Text("\(template.items.count) Prüfpunkte")
                                        .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                                }
                                Spacer()
                                if loadedTemplate == template.name {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(BaumioTheme.success)
                                } else if isLoading {
                                    ProgressView()
                                } else {
                                    Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }
                        }
                        .disabled(isLoading)
                    }
                }
            }
            .navigationTitle("Vorlage laden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                importFromJSON(result)
            }
        }
    }

    private func importFromJSON(_ result: Result<URL, Error>) {
        importError = nil
        guard model.isPro else {
            importError = "JSON-Import ist ab Baumio Pro verfügbar."
            return
        }
        switch result {
        case .failure:
            importError = "Datei konnte nicht geöffnet werden."
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawItems = json["items"] as? [[String: String]] else {
                importError = "Ungültiges Format. Erwartet: Baumio-JSON mit \"items\"-Array."
                return
            }
            let wasTruncated = rawItems.count > 200
            let limitedItems = Array(rawItems.prefix(200))
            let entries = limitedItems.compactMap { dict -> (item: String, room: String, trade: String, status: String)? in
                guard let item = dict["item"], !item.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return (item: item, room: dict["room"] ?? "", trade: dict["tradeType"] ?? "", status: dict["status"] ?? "offen")
            }
            guard !entries.isEmpty else {
                importError = "Keine gültigen Prüfpunkte gefunden."
                return
            }
            isLoading = true
            Task {
                var created = 0
                var firstError: String?
                for entry in entries {
                    do {
                        try await model.createHandoverItem(item: entry.item, room: entry.room, tradeType: entry.trade)
                        created += 1
                        if entry.status != "offen", let last = model.handoverItems.last {
                            try? await model.updateHandoverStatus(last, status: HandoverStatus(supabaseValue: entry.status))
                        }
                    } catch {
                        if firstError == nil { firstError = error.localizedDescription }
                    }
                }
                if let err = firstError {
                    importError = "\(created) von \(entries.count) Punkten importiert. Fehler: \(err)"
                } else if wasTruncated {
                    loadedTemplate = "\(created) Punkte geladen (Datei hatte \(rawItems.count) Einträge, max. 200)"
                } else {
                    loadedTemplate = "Import (\(created) Punkte geladen)"
                }
                isLoading = false
            }
        }
    }

    private func loadTemplate(_ template: (name: String, items: [(item: String, room: String, trade: String)])) {
        isLoading = true
        Task {
            do {
                for entry in template.items {
                    try await model.createHandoverItem(item: entry.item, room: entry.room, tradeType: entry.trade)
                }
                loadedTemplate = template.name
            } catch {
                model.actionError = error.localizedDescription
            }
            isLoading = false
        }
    }
}

struct DocumentsView: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.openURL) private var openURL

    @State private var photoItem: PhotosPickerItem?
    @State private var showingFileImporter = false
    @State private var showingCamera = false
    @State private var docType = "sonstiges"
    @State private var isBusy = false
    @State private var message: String?
    @State private var isError = false
    @State private var deletingDocument: DocumentItem?

    private let docTypes: [(value: String, label: String)] = [
        ("vertrag", "Vertrag"), ("angebot", "Angebot"), ("rechnung", "Rechnung"),
        ("genehmigung", "Genehmigung"), ("plan", "Plan"), ("protokoll", "Protokoll"), ("sonstiges", "Sonstiges")
    ]

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    var body: some View {
        ScreenScaffold(title: "Dokumente", subtitle: "Dateien und Fotos sicher im privaten Speicher") {
            storageCard
            uploadCard

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(isError ? BaumioTheme.warning : BaumioTheme.success)
            }

            ForEach(DocumentCategory.allCases) { category in
                let docs = model.documents.filter { $0.category == category }
                if !docs.isEmpty {
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(category.rawValue).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            ForEach(docs) { document in
                                documentRow(document)
                            }
                        }
                    }
                }
            }

            if model.documents.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Dokumente",
                    message: "Lade dein erstes Dokument oder Foto hoch – es wird komprimiert und privat gespeichert.",
                    systemImage: "doc.text"
                )
            }
        }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $showingCamera) {
            CameraCapturePicker { data in
                let compressed = ImageCompression.compressedJPEG(from: data, maxDimension: 2000) ?? data
                Task {
                    isBusy = true
                    defer { isBusy = false }
                    do {
                        let stamp = Date().formatted(date: .abbreviated, time: .omitted)
                        try await model.uploadDocument(name: "Foto \(stamp)", docType: docType, data: compressed, contentType: "image/jpeg", fileExtension: "jpg")
                        show("Foto hochgeladen.", isError: false)
                    } catch { model.actionError = error.localizedDescription }
                }
            }
        }
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            handlePhotoSelection(newItem)
        }
        .deleteConfirmation("Dokument löschen?", item: $deletingDocument, message: { "\($0.title) wird unwiderruflich gelöscht." }) { document in
            model.handle { try await model.deleteDocument(document) }
        }
    }

    private var storageCard: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Speicher", systemImage: "internaldrive")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    Spacer()
                    Text("\(Self.byteFormatter.string(fromByteCount: Int64(model.storageUsedBytes))) / \(Self.byteFormatter.string(fromByteCount: Int64(model.storageLimitBytes)))")
                        .font(.subheadline.bold())
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                ProgressView(value: model.storageUsedFraction)
                    .tint(model.storageUsedFraction > 0.9 ? BaumioTheme.danger : BaumioTheme.accent)
                if !model.isPro {
                    Text("Free-Plan: 500 MB · mit Baumio Pro 5 GB")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
        }
    }

    private var uploadCard: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Kategorie", selection: $docType) {
                    ForEach(docTypes, id: \.value) { Text($0.label).tag($0.value) }
                }
                .pickerStyle(.menu)

                HStack(spacing: 8) {
                    if CameraCapturePicker.isAvailable {
                        Button { showingCamera = true } label: {
                            Label("Kamera", systemImage: "camera")
                                .font(.footnote.bold())
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(BaumioTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: BaumioTheme.controlRadius))
                        }
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Bibliothek", systemImage: "photo")
                            .font(.footnote.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(BaumioTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: BaumioTheme.controlRadius))
                    }
                    Button { showingFileImporter = true } label: {
                        Label("PDF/Datei", systemImage: "doc.badge.plus")
                            .font(.footnote.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(BaumioTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: BaumioTheme.controlRadius))
                    }
                }
                .foregroundStyle(BaumioTheme.primaryText)
                .disabled(isBusy || model.selectedProject == nil)

                if isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Wird hochgeladen …").font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
            }
        }
    }

    private func documentRow(_ document: DocumentItem) -> some View {
        HStack {
            Button {
                openDocument(document)
            } label: {
                ItemLine(icon: "doc.text", title: document.title, subtitle: document.fileSize > 0 ? Self.byteFormatter.string(fromByteCount: Int64(document.fileSize)) : document.fileType, tint: BaumioTheme.accent)
            }
            .buttonStyle(.plain)
            Spacer()
            Button(role: .destructive) {
                deletingDocument = document
            } label: {
                Image(systemName: "trash").foregroundStyle(BaumioTheme.danger).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dokument löschen")
        }
    }

    private func openDocument(_ document: DocumentItem) {
        Task {
            do {
                let url = try await model.documentURL(document)
                openURL(url)
            } catch {
                show(error.localizedDescription, isError: true)
            }
        }
    }

    private func handlePhotoSelection(_ item: PhotosPickerItem) {
        Task {
            isBusy = true
            defer { isBusy = false; photoItem = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    model.actionError = "Foto konnte nicht geladen werden."; return
                }
                let compressed = ImageCompression.compressedJPEG(from: data) ?? data
                let stamp = Date().formatted(date: .abbreviated, time: .omitted)
                try await model.uploadDocument(name: "Foto \(stamp)", docType: docType, data: compressed, contentType: "image/jpeg", fileExtension: "jpg")
                show("Foto hochgeladen.", isError: false)
            } catch {
                model.actionError = error.localizedDescription
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            model.actionError = error.localizedDescription
            return
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                isBusy = true
                defer { isBusy = false }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    // Datei abseits des Main-Threads lesen, damit die Oberfläche bei großen Dateien nicht einfriert.
                    var data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                    let ext = url.pathExtension.lowercased()
                    var contentType = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
                    if UTType(filenameExtension: ext)?.conforms(to: .image) == true, let c = ImageCompression.compressedJPEG(from: data) {
                        data = c
                        contentType = "image/jpeg"
                    }
                    try await model.uploadDocument(name: url.deletingPathExtension().lastPathComponent, docType: docType, data: data, contentType: contentType, fileExtension: ext)
                    show("Datei hochgeladen.", isError: false)
                } catch {
                    model.actionError = error.localizedDescription
                }
            }
        }
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        self.isError = isError
    }
}

/// „Noch X Testscans“ für Nutzer ohne Pro; lädt den Stand beim Erscheinen.
struct TestScanBadge: View {
    let model: BaumioAppViewModel

    var body: some View {
        Group {
            if !model.isPro, let remaining = model.testScansRemaining {
                Text(remaining == 1 ? "Noch 1 Testscan" : "Noch \(remaining) Testscans")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BaumioTheme.secondaryText)
                    .accessibilityLabel(remaining == 1 ? "Noch 1 Testscan übrig" : "Noch \(remaining) Testscans übrig")
            }
        }
        .task { await model.refreshTestScanStatus() }
    }
}

/// Reduziert Bilder vor dem Upload (Auflösung + JPEG-Kompression) für kleinere Dateien.
enum ImageCompression {
    static func compressedJPEG(from data: Data, maxDimension: CGFloat = 1600, quality: CGFloat = 0.7) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: quality)
    }
}

private struct MonthlyPaidEntry: Identifiable {
    let id = UUID()
    let month: Date
    let amount: Double
}

struct CostsView: View {
    @Bindable var model: BaumioAppViewModel

    /// Materialposten in der Kostenübersicht: bearbeitbar (gleicher Editor wie in der Materialliste), außer bei Lesezugriff.
    @ViewBuilder
    private func materialZeile(_ m: MaterialItem) -> some View {
        let canEdit = model.canEditSelectedProject
        let inhalt = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.name).font(.subheadline).foregroundStyle(BaumioTheme.primaryText)
                Text("\(m.quantity.formatted()) \(m.unit) · \((m.price * m.quantity).euroString)\(m.priceActual != nil ? " (tatsächlich)" : "") · \(m.deliveryStatus)")
                    .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
            }
            Spacer(minLength: 0)
            StatusBadge(title: "aus Materialliste", color: BaumioTheme.secondaryText)
            if canEdit {
                Image(systemName: "pencil").font(.caption).foregroundStyle(BaumioTheme.accent)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        if canEdit {
            Button { editingItem = .material(m) } label: { inhalt }
                .buttonStyle(.plain)
                .accessibilityLabel("\(m.name) bearbeiten")
        } else {
            inhalt
        }
        Divider()
    }

    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var showingScanner = false
    @State private var deletingCost: CostItem?
    @State private var searchText = ""
    @State private var csvExportSheet: ShareableURL?
    @State private var abgleichCost: CostItem?

    private var filteredCosts: [CostItem] {
        let base = searchText.isEmpty ? model.costs : {
            let q = searchText.lowercased()
            return model.costs.filter {
                $0.title.lowercased().contains(q) ||
                $0.category.lowercased().contains(q) ||
                $0.trade.lowercased().contains(q) ||
                $0.supplier.lowercased().contains(q) ||
                $0.invoiceReference.lowercased().contains(q)
            }
        }()
        let now = Date()
        return base.sorted {
            let aOverdue = $0.dueDate.map { $0 < now } ?? false && !["bezahlt", "storniert"].contains($0.status.lowercased())
            let bOverdue = $1.dueDate.map { $0 < now } ?? false && !["bezahlt", "storniert"].contains($1.status.lowercased())
            if aOverdue != bOverdue { return aOverdue }
            switch ($0.dueDate, $1.dueDate) {
            case (let a?, let b?): return a < b
            case (nil, _?): return false
            case (_?, nil): return true
            case (nil, nil): return false
            }
        }
    }

    var body: some View {
        ScreenScaffold(title: "Kosten", subtitle: "Budgetvergleich und Rechnungen") {
            if model.canCreateCost {
                PrimaryButton(title: "Kosten erfassen", systemImage: "plus", action: { showingEditor = true })
                if model.isPro {
                    SecondaryButton(title: "Rechnung scannen", systemImage: "doc.viewfinder") {
                        showingScanner = true
                    }
                }
            } else {
                Button { model.selectedSection = .pricing } label: {
                    BaumioCard {
                        HStack {
                            Image(systemName: "lock.fill").foregroundStyle(BaumioTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Limit erreicht (\(BaumioAppViewModel.freeCostLimit) Positionen)").font(.subheadline.bold()).foregroundStyle(BaumioTheme.primaryText)
                                Text("Mit Pro: unbegrenzte Kostenpositionen, vollständige Budget-Übersicht").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
            }
            if model.costs.isEmpty && model.materials.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Kosten vorhanden",
                    message: model.usesSupabase ? "Für diesen Supabase-Account wurden noch keine Kosten geladen." : "Erfasse die ersten Kosten für dein Projekt.",
                    systemImage: "eurosign.circle"
                )
            } else {
                AdaptiveGrid(minimum: 170) {
                    DashboardMetricCard(title: "Budget", value: (model.selectedProject?.budget ?? 0).euroString, subtitle: "\(availableBudget.euroString) verfügbar", systemImage: "target")
                    DashboardMetricCard(title: "Geplant", value: model.plannedCosts.euroString, subtitle: "inkl. Materialliste", systemImage: "sum", tint: BaumioTheme.info)
                    DashboardMetricCard(title: "Bestellt", value: model.orderedCosts.euroString, subtitle: "aktuelle Aufträge", systemImage: "cart")
                    DashboardMetricCard(title: "Bezahlt", value: model.paidCosts.euroString, subtitle: "Rechnungen bezahlt", systemImage: "checkmark.seal", tint: BaumioTheme.success)
                }
                if let project = model.selectedProject, project.eigenkapital > 0 || project.kredit > 0 || !model.funding.isEmpty {
                    FinanzierungsCard(project: project, foerderungSumme: model.funding.reduce(0) { $0 + $1.maxAmount }, geplanteSumme: model.plannedCosts)
                }
                if !tradesWithBudget.isEmpty {
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Budget-Ampel").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            ForEach(tradesWithBudget) { trade in
                                let label = trade.tradeType.isEmpty ? trade.company : trade.tradeType
                                let ratio = trade.budget > 0 ? NSDecimalNumber(decimal: trade.costs / trade.budget).doubleValue : 0
                                VStack(spacing: 4) {
                                    HStack(spacing: 8) {
                                        Circle().fill(ampelColor(trade.costs, budget: trade.budget)).frame(width: 10, height: 10)
                                        Text(label).font(.subheadline).foregroundStyle(BaumioTheme.primaryText)
                                        Spacer()
                                        Text(trade.costs.euroString).font(.subheadline.bold()).foregroundStyle(ampelColor(trade.costs, budget: trade.budget))
                                        Text("/ \(trade.budget.euroString)").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                                    }
                                    ProgressView(value: min(ratio, 1)).tint(ampelColor(trade.costs, budget: trade.budget))
                                }
                            }
                        }
                    }
                }
                if !monthlyCosts.isEmpty {
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Ausgaben pro Monat").font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            Chart(monthlyCosts) { entry in
                                BarMark(
                                    x: .value("Monat", entry.month, unit: .month),
                                    y: .value("Bezahlt", entry.amount)
                                )
                                .foregroundStyle(BaumioTheme.accent)
                                .cornerRadius(4)
                            }
                            .frame(height: 160)
                            .chartXAxis {
                                AxisMarks(values: .stride(by: .month)) { _ in
                                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                                }
                            }
                        }
                    }
                }
                if !model.costs.isEmpty && filteredCosts.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
                ForEach(filteredCosts) { cost in
                    let overBudget = cost.paid > cost.planned && cost.planned > 0
                    let isOverdue = cost.dueDate.map { $0 < Date() } ?? false
                        && !["bezahlt", "storniert"].contains(cost.status.lowercased())
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "eurosign.circle", title: cost.title, subtitle: [cost.category, cost.trade].filter { !$0.isEmpty }.joined(separator: " · "), tint: overBudget ? BaumioTheme.danger : BaumioTheme.accent)
                                Spacer()
                                if isOverdue {
                                    StatusBadge(title: "Überfällig", color: BaumioTheme.danger)
                                }
                                if overBudget {
                                    StatusBadge(title: "Überschritten", color: BaumioTheme.danger)
                                }
                                Menu {
                                    Button("Bearbeiten") { editingItem = .cost(cost) }
                                    if model.isPro, let positionen = cost.details?.positionen, !positionen.isEmpty {
                                        Button("Mit Angebot abgleichen (KI)") { abgleichCost = cost }
                                    }
                                    Button("Löschen", role: .destructive) {
                                        deletingCost = cost
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Kosten bearbeiten oder löschen")
                            }
                            HStack {
                                Text("Geplant: \(cost.planned.euroString)")
                                Spacer()
                                Text("Bestellt: \(cost.ordered.euroString)")
                            }
                            .font(.footnote.bold())
                            .foregroundStyle(BaumioTheme.secondaryText)
                            HStack {
                                Text("Bezahlt: \(cost.paid.euroString)")
                                    .foregroundStyle(overBudget ? BaumioTheme.danger : BaumioTheme.secondaryText)
                                Spacer()
                                Menu {
                                    Button("Offen") { model.handle { try await model.updateCostStatus(cost, status: "offen") } }
                                    Button("Beauftragt") { model.handle { try await model.updateCostStatus(cost, status: "beauftragt") } }
                                    Button("Bezahlt") { model.handle { try await model.updateCostStatus(cost, status: "bezahlt") } }
                                    Button("Storniert") { model.handle { try await model.updateCostStatus(cost, status: "storniert") } }
                                } label: {
                                    StatusBadge(title: cost.status, color: cost.status.lowercased() == "bezahlt" ? BaumioTheme.success : BaumioTheme.info)
                                }
                                .accessibilityLabel("Kostenstatus ändern")
                            }
                            .font(.footnote.bold())
                            if !cost.invoiceReference.isEmpty {
                                Text("Rechnung: \(cost.invoiceReference)").font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            if let bis = cost.skontoBis, let prozent = cost.skontoProzent,
                               Skonto.istLaufend(bis: bis, status: cost.status) {
                                Label("Skonto: \(Skonto.prozentText(prozent)) % bis \(Skonto.datumText(bis)) – \(Skonto.ersparnis(betrag: cost.planned, prozent: prozent).euroString) sparen",
                                      systemImage: "percent")
                                    .font(.footnote.bold())
                                    .foregroundStyle(BaumioTheme.success)
                            }
                            if let due = cost.dueDate {
                                Label("Fällig: \(due.formatted(date: .abbreviated, time: .omitted))", systemImage: "calendar.badge.exclamationmark")
                                    .font(.footnote)
                                    .foregroundStyle(isOverdue ? BaumioTheme.danger : BaumioTheme.secondaryText)
                            }
                            if cost.isInvoice {
                                HStack(spacing: 8) {
                                    if cost.laborAmount > 0 {
                                        Label("Arbeit: \(cost.laborAmount.euroString)", systemImage: "person.fill")
                                    }
                                    if cost.machineAmount > 0 {
                                        Label("Maschine: \(cost.machineAmount.euroString)", systemImage: "wrench")
                                    }
                                    if cost.travelAmount > 0 {
                                        Label("Fahrt: \(cost.travelAmount.euroString)", systemImage: "car")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.success)
                            }
                            PhotoSection(model: model, bucket: "cost-photos", photos: model.costPhotos[cost.id] ?? []) { data in
                                model.handle { try await model.addCostPhoto(cost, imageData: data) }
                            }
                        }
                    }
                    .overlay(alignment: .leading) {
                        if overBudget || isOverdue {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(isOverdue && !overBudget ? BaumioTheme.warning : BaumioTheme.danger)
                                .frame(width: 3)
                                .padding(.vertical, 4)
                        }
                    }
                }

                if !model.materials.isEmpty {
                    let totals = model.materialCostTotals
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "shippingbox", title: "Materialliste", subtitle: "\(model.materials.count) Positionen · Summe", tint: BaumioTheme.accent)
                                Spacer()
                                StatusBadge(title: "aus Materialliste", color: BaumioTheme.secondaryText)
                            }
                            HStack {
                                Text("Geplant: \(totals.planned.euroString)")
                                Spacer()
                                Text("Bestellt: \(totals.ordered.euroString)")
                            }
                            .font(.footnote.bold())
                            .foregroundStyle(BaumioTheme.secondaryText)
                            Text("Bezahlt: \(totals.paid.euroString)")
                                .font(.footnote.bold())
                                .foregroundStyle(BaumioTheme.secondaryText)
                            DisclosureGroup("Einzelne Posten (\(model.materials.count))") {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(model.materials) { m in
                                        materialZeile(m)
                                    }
                                }
                            }
                            .font(.footnote.bold())
                            .tint(BaumioTheme.accent)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Kosten suchen …")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    var rows: [[String]] = [["Titel", "Geplant (€)", "Bezahlt (€)", "Kategorie", "Status", "Lieferant", "Rechnungsnummer"]]
                    for c in model.costs {
                        rows.append([c.title, "\(c.planned)", "\(c.paid)", c.category, c.status, c.supplier, c.invoiceReference])
                    }
                    if let url = csvURL(rows, fileName: "Baumio_Kosten.csv") { csvExportSheet = ShareableURL(url: url) }
                } label: {
                    Label("Als CSV exportieren", systemImage: "tablecells")
                }
                .disabled(model.costs.isEmpty)
            }
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .cost, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(isPresented: $showingScanner) {
            DocumentScannerSheet(docType: .rechnung, model: model)
        }
        .sheet(item: $abgleichCost) { cost in
            RechnungAbgleichSheet(cost: cost, model: model)
        }
        .sheet(item: $csvExportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .deleteConfirmation("Kostenposition löschen?", item: $deletingCost, message: { c in "\(c.title) wird unwiderruflich gelöscht." }) { c in
            model.handle { try await model.deleteCost(c) }
        }
    }

    private var availableBudget: Decimal {
        (model.selectedProject?.budget ?? 0) - model.plannedCosts
    }

    private var tradesWithBudget: [Trade] {
        model.trades.filter { $0.budget > 0 }
    }

    private func ampelColor(_ costs: Decimal, budget: Decimal) -> Color {
        guard budget > 0 else { return BaumioTheme.success }
        let ratio = NSDecimalNumber(decimal: costs / budget).doubleValue
        if ratio >= 1.0 { return BaumioTheme.danger }
        if ratio >= 0.8 { return BaumioTheme.warning }
        return BaumioTheme.success
    }

    private var monthlyCosts: [MonthlyPaidEntry] {
        let calendar = Calendar.current
        var grouped: [Date: Double] = [:]
        for cost in model.costs {
            guard let date = cost.paymentDate ?? cost.invoiceDate, cost.paid > 0 else { continue }
            let comps = calendar.dateComponents([.year, .month], from: date)
            guard let monthStart = calendar.date(from: comps) else { continue }
            grouped[monthStart, default: 0] += NSDecimalNumber(decimal: cost.paid).doubleValue
        }
        return grouped.map { MonthlyPaidEntry(month: $0.key, amount: $0.value) }
            .sorted { $0.month < $1.month }
    }
}

struct OffersView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var showingScanner = false
    @State private var showingVergleich = false
    @State private var deletingOffer: OfferItem?

    private var groupedOffers: [(scope: String, offers: [OfferItem])] {
        var groups: [(scope: String, offers: [OfferItem])] = []
        var usedIDs = Set<UUID>()

        // Zuerst nach expliziter Ausschreibungsbezeichnung (scope) gruppieren
        let byScope = Dictionary(grouping: model.offers.filter { !$0.scope.isEmpty }) { $0.scope }
        for (key, values) in byScope.sorted(by: { $0.key < $1.key }) {
            guard values.count >= 2 else { continue }
            groups.append((scope: key, offers: values.sorted { $0.amount < $1.amount }))
            values.forEach { usedIDs.insert($0.id) }
        }

        // Fallback: verbleibende Angebote nach Gewerk (trade) gruppieren
        let remaining = model.offers.filter { !usedIDs.contains($0.id) && !$0.trade.isEmpty }
        let byTrade = Dictionary(grouping: remaining) { $0.trade }
        for (key, values) in byTrade.sorted(by: { $0.key < $1.key }) {
            guard values.count >= 2 else { continue }
            groups.append((scope: key, offers: values.sorted { $0.amount < $1.amount }))
            values.forEach { usedIDs.insert($0.id) }
        }

        return groups
    }

    private var ungroupedOffers: [OfferItem] {
        let groupedIDs = Set(groupedOffers.flatMap { $0.offers.map { $0.id } })
        return model.offers.filter { !groupedIDs.contains($0.id) }
    }

    var body: some View {
        ListScreen(title: "Angebote", subtitle: "Angebotsvergleich nach Anbieter, Betrag und Gewerk") {
            PrimaryButton(title: "Angebot anlegen", systemImage: "plus", action: { showingEditor = true })
            if model.isPro {
                SecondaryButton(title: "Angebot scannen", systemImage: "doc.viewfinder") {
                    showingScanner = true
                }
                if model.offers.count >= 2 {
                    SecondaryButton(title: "Angebote per KI vergleichen", systemImage: "sparkles") {
                        showingVergleich = true
                    }
                }
            }

            if model.offers.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Angebote vorhanden",
                    message: "Erfasse Angebote von verschiedenen Firmen. Mit einer Ausschreibungsbezeichnung werden sie automatisch verglichen.",
                    systemImage: "doc.badge.clock"
                )
            }

            if !groupedOffers.isEmpty {
                Text("Angebotsvergleiche")
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.primaryText)
                    .padding(.top, 4)

                ForEach(groupedOffers, id: \.scope) { group in
                    OfferComparisonCard(scope: group.scope, offers: group.offers, model: model) { offer in
                        editingItem = .offer(offer)
                    }
                }
            }

            if !ungroupedOffers.isEmpty {
                Text(groupedOffers.isEmpty ? "Angebote" : "Einzelangebote")
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.primaryText)
                    .padding(.top, 4)
                ForEach(ungroupedOffers) { offer in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "doc.badge.clock", title: offer.provider, subtitle: offer.title.isEmpty ? offer.amount.euroString : "\(offer.title) · \(offer.amount.euroString)", tint: BaumioTheme.accent)
                                Spacer()
                                Menu {
                                    Button("Bearbeiten") { editingItem = .offer(offer) }
                                    Button("Löschen", role: .destructive) {
                                        deletingOffer = offer
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Angebot bearbeiten oder löschen")
                                Menu {
                                    Button("Erhalten") { model.handle { try await model.updateOfferStatus(offer, status: "Erhalten") } }
                                    Button("Angenommen") { model.handle { try await model.updateOfferStatus(offer, status: "Angenommen") } }
                                    Button("Abgelehnt") { model.handle { try await model.updateOfferStatus(offer, status: "Abgelehnt") } }
                                } label: {
                                    StatusBadge(title: offer.status, color: offer.status == "Angenommen" ? BaumioTheme.success : offer.status == "Abgelehnt" ? BaumioTheme.danger : BaumioTheme.secondaryText)
                                }
                                .accessibilityLabel("Angebotsstatus ändern")
                            }
                            if let validUntil = offer.validUntil {
                                Text("Gültig bis: \(validUntil.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption)
                                    .foregroundStyle(validUntil < Date() ? BaumioTheme.danger : BaumioTheme.secondaryText)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .offer, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(isPresented: $showingScanner) {
            DocumentScannerSheet(docType: .angebot, model: model)
        }
        .sheet(isPresented: $showingVergleich) {
            AngebotsvergleichSheet(model: model)
        }
        .deleteConfirmation("Angebot löschen?", item: $deletingOffer, message: { "Das Angebot von \($0.provider) wird unwiderruflich gelöscht." }) { offer in
            model.handle { try await model.deleteOffer(offer) }
        }
    }
}

// MARK: - Visitenkarten-Scanner

struct VisitenkarteScannerSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss
    private var consent: AIScanConsentService { AIScanConsentService.shared }

    enum Step { case consent, picking, scanning, confirming }
    @State private var step: Step = .consent
    @State private var pickerItem: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var errorMessage: String?
    @State private var isSaving = false

    @State private var vName = ""
    @State private var vCompany = ""
    @State private var vTradeType = ""
    @State private var vAddress = ""
    @State private var vPhone = ""
    @State private var vEmail = ""
    @State private var vNotes = ""
    @State private var vBudget = ""

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .consent:   consentView
                case .picking:   pickingView
                case .scanning:  scanningView
                case .confirming: confirmingView
                }
            }
            .navigationTitle("Visitenkarte scannen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                if step == .confirming {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSaving ? "Speichert …" : "Speichern") {
                            Task { await save() }
                        }
                        .disabled(isSaving || (vCompany.trimmingCharacters(in: .whitespaces).isEmpty && vName.trimmingCharacters(in: .whitespaces).isEmpty))
                    }
                }
            }
        }
        .onAppear { if consent.isGranted { step = .picking } }
        // Serverstand kann nach dem Öffnen eintreffen (Zustimmung von Web oder früherer Installation).
        .onChange(of: consent.isGranted) { _, granted in
            if granted && step == .consent { step = .picking }
        }
        .sheet(isPresented: $showingCamera) {
            CameraCapturePicker { data in
                Task { await processImageData(data, mimeType: "image/jpeg") }
            }
        }
    }

    private var consentView: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "person.text.rectangle")
                    .font(.system(size: 60)).foregroundStyle(BaumioTheme.accent)
                Text("KI-Visitenkartenscan")
                    .font(.title2.bold())
                Text(LocalizedStringKey(AIScanConsentText.body))
                    .font(.body).multilineTextAlignment(.center).foregroundStyle(BaumioTheme.secondaryText)
                PrimaryButton(title: AIScanConsentText.confirmButton, systemImage: "checkmark") {
                    model.grantAIScanConsent()
                    step = .picking
                }
            }
            .padding(32)
        }
    }

    private var pickingView: some View {
        VStack(spacing: 32) {
            Spacer()
            Image(systemName: "person.text.rectangle").font(.system(size: 72)).foregroundStyle(BaumioTheme.accent)
            Text("Visitenkarte fotografieren oder aus der Mediathek wählen")
                .font(.headline).multilineTextAlignment(.center).padding(.horizontal)
            TestScanBadge(model: model)
            VStack(spacing: 12) {
                if CameraCapturePicker.isAvailable {
                    Button { showingCamera = true } label: {
                        Label("Kamera", systemImage: "camera")
                            .frame(maxWidth: .infinity).padding()
                            .background(BaumioTheme.accent).foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.horizontal)
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Foto aus Bibliothek", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity).padding()
                        .background(BaumioTheme.elevatedSurface).foregroundStyle(BaumioTheme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: 12)).padding(.horizontal)
                }
                .onChange(of: pickerItem) { _, item in
                    guard item != nil else { return }
                    Task { await processPickedImage() }
                }
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(BaumioTheme.danger)
                    .multilineTextAlignment(.center).padding(.horizontal)
            }
            Spacer()
        }
    }

    private var scanningView: some View {
        VStack(spacing: 24) {
            Spacer()
            ProgressView().scaleEffect(2)
            Text("KI liest Visitenkarte …").font(.headline).foregroundStyle(BaumioTheme.secondaryText)
            Spacer()
        }
    }

    private var confirmingView: some View {
        Form {
            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(BaumioTheme.warning) }
            }
            Section("Erkannte Felder – bitte prüfen") {
                LabeledContent("Name") {
                    TextField("Ansprechpartner", text: $vName).multilineTextAlignment(.trailing)
                }
                LabeledContent("Firma") {
                    TextField("Firmenname", text: $vCompany).multilineTextAlignment(.trailing)
                }
                Picker("Gewerksart", selection: $vTradeType) {
                    Text("Bitte wählen").tag("")
                    ForEach(tradeTypeOptions, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Adresse") {
                    TextField("Adresse", text: $vAddress).multilineTextAlignment(.trailing)
                }
                LabeledContent("Telefon") {
                    TextField("Telefonnummer", text: $vPhone).multilineTextAlignment(.trailing)
                        .keyboardType(.phonePad)
                }
                LabeledContent("E-Mail") {
                    TextField("E-Mail-Adresse", text: $vEmail).multilineTextAlignment(.trailing)
                        .keyboardType(.emailAddress).autocorrectionDisabled()
                }
                TextField("Budget (€)", text: $vBudget).decimalOnly($vBudget)
                TextField("Notizen", text: $vNotes, axis: .vertical).lineLimit(2...4)
            }
        }
    }

    private func processPickedImage() async {
        guard let item = pickerItem else { return }
        step = .scanning
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "Bild konnte nicht geladen werden."
                step = .picking; return
            }
            await processImageData(data, mimeType: "image/jpeg")
        } catch {
            errorMessage = error.localizedDescription
            step = .picking
        }
    }

    private func processImageData(_ data: Data, mimeType: String) async {
        step = .scanning
        do {
            // Wie beim Dokumenten-Scan verkleinern und nach JPEG wandeln (HEIC/Originalgröße würde abgelehnt).
            let compressed = ImageCompression.compressedJPEG(from: data) ?? data
            let result = try await model.scanVisitenkarte(imageData: compressed, mimeType: "image/jpeg")
            vName = result.name
            vCompany = result.company
            vTradeType = result.tradeType
            vAddress = result.address
            vPhone = result.phone
            vEmail = result.email
            step = .confirming
        } catch {
            errorMessage = error.localizedDescription
            step = .picking
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let parsedBudget = Decimal(string: vBudget.replacingOccurrences(of: ",", with: ".")) ?? 0
            let name = vCompany.isEmpty ? vName : vCompany
            try await model.createTrade(name: name, company: vCompany, tradeType: vTradeType, address: vAddress, phone: vPhone, email: vEmail, budget: parsedBudget, notes: vNotes)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - KI-Dokumentenscanner

struct DocumentScannerSheet: View {
    enum DocType { case rechnung, angebot }
    enum Step { case consent, picking, scanning, confirming }

    let docType: DocType
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss
    private var consent: AIScanConsentService { AIScanConsentService.shared }

    @State private var step: Step = .consent
    @State private var pickerItem: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var showingFilePicker = false
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var scannedImageData: Data?
    @State private var scannedMimeType: String = "image/jpeg"
    @State private var saveAsDocument = true

    // Rechnung-Felder
    @State private var rFirma = ""
    @State private var rBetrag = ""
    @State private var rNummer = ""
    @State private var rDatum = Date()
    @State private var rFaellig = Date()
    @State private var rGewerk = ""
    @State private var rArbeit = ""
    @State private var rFahrt = ""
    @State private var rStatus = "offen"
    @State private var rNotes = ""
    @State private var rDetails: BelegDetails?
    @State private var rSkontoProzent: Double?
    @State private var rSkontoTage: Int?
    @State private var rSkontoBis: Date?
    @State private var rDatumErkannt = false

    // Angebot-Felder
    @State private var aFirma = ""
    @State private var aBetrag = ""
    @State private var aNummer = ""
    @State private var aLeistung = ""
    @State private var aGueltigBis = Date()
    @State private var aGewerk = ""
    @State private var aScope = ""
    @State private var aNotes = ""
    @State private var aDetails: BelegDetails?

    /// Skonto nur bei 0 < Prozent ≤ 20 und bekanntem Enddatum (sonst Rechnungsdatum + Tage).
    private var rSkonto: Skonto.Regel? {
        Skonto.regel(prozent: rSkontoProzent, bis: rSkontoBis, tage: rSkontoTage, rechnungsdatum: rDatumErkannt ? rDatum : nil)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .consent:   consentView
                case .picking:   pickingView
                case .scanning:  scanningView
                case .confirming: confirmingView
                }
            }
            .navigationTitle(docType == .rechnung ? "Rechnung scannen" : "Angebot scannen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                if step == .confirming {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSaving ? "Speichert …" : "Speichern") {
                            Task { await save() }
                        }
                        .disabled(isSaving)
                    }
                }
            }
        }
        .onAppear { if consent.isGranted { step = .picking } }
        // Serverstand kann nach dem Öffnen eintreffen (Zustimmung von Web oder früherer Installation).
        .onChange(of: consent.isGranted) { _, granted in
            if granted && step == .consent { step = .picking }
        }
        .sheet(isPresented: $showingCamera) {
            CameraCapturePicker { data in
                Task { await processImageData(data, mimeType: "image/jpeg") }
            }
        }
        .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Datei abseits des Main-Threads lesen.
                guard let data = try? await Task.detached(priority: .userInitiated, operation: { try Data(contentsOf: url) }).value else {
                    errorMessage = "PDF konnte nicht gelesen werden."
                    return
                }
                await processImageData(data, mimeType: "application/pdf")
            }
        }
    }

    // ── Consent ──────────────────────────────────────────────
    private var consentView: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "doc.viewfinder")
                    .font(.system(size: 60))
                    .foregroundStyle(BaumioTheme.accent)
                Text("KI-Dokumentenscan")
                    .font(.title2.bold())
                Text(LocalizedStringKey(AIScanConsentText.body))
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(BaumioTheme.secondaryText)
                PrimaryButton(title: AIScanConsentText.confirmButton, systemImage: "checkmark") {
                    model.grantAIScanConsent()
                    step = .picking
                }
            }
            .padding(32)
        }
    }

    // ── Picker ───────────────────────────────────────────────
    private var pickingView: some View {
        VStack(spacing: 32) {
            Spacer()
            Image(systemName: docType == .rechnung ? "doc.text.viewfinder" : "doc.badge.plus")
                .font(.system(size: 72))
                .foregroundStyle(BaumioTheme.accent)
            Text(docType == .rechnung
                 ? "Rechnung fotografieren oder aus der Mediathek wählen"
                 : "Angebot fotografieren oder aus der Mediathek wählen")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            TestScanBadge(model: model)
            VStack(spacing: 12) {
                if CameraCapturePicker.isAvailable {
                    Button { showingCamera = true } label: {
                        Label("Kamera", systemImage: "camera")
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(BaumioTheme.accent)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.horizontal)
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Foto aus Bibliothek", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(BaumioTheme.elevatedSurface)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal)
                }
                .onChange(of: pickerItem) { _, item in
                    guard item != nil else { return }
                    Task { await processPickedImage() }
                }
                Button { showingFilePicker = true } label: {
                    Label("PDF aus Dateien wählen", systemImage: "doc.fill")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(BaumioTheme.elevatedSurface)
                        .foregroundStyle(BaumioTheme.primaryText)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            Spacer()
        }
    }

    // ── Scanning ─────────────────────────────────────────────
    private var scanningView: some View {
        VStack(spacing: 24) {
            Spacer()
            ProgressView().scaleEffect(2)
            Text("KI analysiert das Dokument …")
                .font(.headline)
                .foregroundStyle(BaumioTheme.secondaryText)
            Spacer()
        }
    }

    // ── Bestätigung ──────────────────────────────────────────
    private var confirmingView: some View {
        Form {
            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(BaumioTheme.warning) }
            }
            Section {
                Toggle("Scan als Dokument speichern", isOn: $saveAsDocument)
                    .tint(BaumioTheme.accent)
            }
            if docType == .rechnung {
                Section("Erkannte Felder – bitte prüfen") {
                    LabeledContent("Firma") {
                        TextField("Firma / Aussteller", text: $rFirma).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Betrag (€)") {
                        TextField("0,00", text: $rBetrag).multilineTextAlignment(.trailing).decimalOnly($rBetrag)
                    }
                    LabeledContent("Rechnungsnummer") {
                        TextField("–", text: $rNummer).multilineTextAlignment(.trailing)
                    }
                    DatePicker("Rechnungsdatum", selection: $rDatum, displayedComponents: .date)
                    DatePicker("Fällig am", selection: $rFaellig, displayedComponents: .date)
                    LabeledContent("Gewerk") {
                        TextField("optional", text: $rGewerk).multilineTextAlignment(.trailing)
                    }
                }
                Section("Kostenaufteilung §35a (optional)") {
                    LabeledContent("Arbeitskosten (€)") {
                        TextField("0,00", text: $rArbeit).multilineTextAlignment(.trailing).decimalOnly($rArbeit)
                    }
                    LabeledContent("Fahrtkosten (€)") {
                        TextField("0,00", text: $rFahrt).multilineTextAlignment(.trailing).decimalOnly($rFahrt)
                    }
                }
                Section("Status") {
                    Picker("Status", selection: $rStatus) {
                        Text("Offen").tag("offen")
                        Text("Beauftragt").tag("beauftragt")
                        Text("Bezahlt").tag("bezahlt")
                    }
                }
                if let regel = rSkonto {
                    Section("Skonto") {
                        Label(Skonto.formularHinweis(regel), systemImage: "percent")
                            .font(.footnote)
                    }
                }
                Section("Notizen") {
                    TextField("Notizen (optional)", text: $rNotes, axis: .vertical).lineLimit(2...4)
                }
            } else {
                Section("Erkannte Felder – bitte prüfen") {
                    LabeledContent("Firma") {
                        TextField("Firma / Anbieter", text: $aFirma).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Betrag (€)") {
                        TextField("0,00", text: $aBetrag).multilineTextAlignment(.trailing).decimalOnly($aBetrag)
                    }
                    LabeledContent("Leistung / Titel") {
                        TextField("–", text: $aLeistung).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Angebotsnummer") {
                        TextField("–", text: $aNummer).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Gewerk") {
                        TextField("optional", text: $aGewerk).multilineTextAlignment(.trailing)
                    }
                    DatePicker("Gültig bis", selection: $aGueltigBis, displayedComponents: .date)
                }
                Section("Vergleichsgruppe") {
                    TextField("Ausschreibung (optional)", text: $aScope)
                    Text("Gleiche Bezeichnung bei mehreren Firmen → automatischer Preisvergleich.")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                Section("Notizen") {
                    TextField("Notizen (optional)", text: $aNotes, axis: .vertical).lineLimit(2...4)
                }
            }
        }
    }

    // ── Logik ────────────────────────────────────────────────
    private func processPickedImage() async {
        guard let item = pickerItem else { return }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            errorMessage = "Bild konnte nicht geladen werden."
            pickerItem = nil
            return
        }
        await processImageData(data)
        pickerItem = nil
    }

    private func processImageData(_ data: Data, mimeType: String = "image/jpeg") async {
        step = .scanning
        errorMessage = nil
        let isImage = mimeType.hasPrefix("image/")
        let finalData = isImage ? (ImageCompression.compressedJPEG(from: data, maxDimension: 2000) ?? data) : data
        let finalMime = isImage ? "image/jpeg" : mimeType
        // Der Server akzeptiert maximal 4 MB (Base64 vergrößert um ca. ein Drittel) – früh und verständlich abbrechen.
        if finalData.count > 3_000_000 {
            errorMessage = "Die Datei ist zu groß (max. ca. 3 MB). Bitte ein kleineres Foto oder PDF wählen."
            step = .picking
            return
        }
        do {
            switch docType {
            case .rechnung:
                let result = try await model.scanRechnung(imageData: finalData, mimeType: finalMime)
                prefillRechnung(result)
            case .angebot:
                let result = try await model.scanAngebot(imageData: finalData, mimeType: finalMime)
                prefillAngebot(result)
            }
            scannedImageData = finalData
            scannedMimeType = finalMime
            step = .confirming
        } catch {
            errorMessage = error.localizedDescription
            step = .picking
        }
    }

    private func prefillRechnung(_ r: RechnungScanResult) {
        rFirma  = r.firma
        rBetrag = r.betrag > 0 ? NSDecimalNumber(decimal: r.betrag).stringValue : ""
        rNummer = r.rechnungsnummer
        rGewerk = r.gewerk
        rArbeit = r.arbeitskosten > 0 ? NSDecimalNumber(decimal: r.arbeitskosten).stringValue : ""
        rFahrt  = r.fahrkosten > 0 ? NSDecimalNumber(decimal: r.fahrkosten).stringValue : ""
        if let d = r.datum        { rDatum  = d }
        rDatumErkannt = r.datum != nil
        if let f = r.faelligAm   { rFaellig = f }
        rDetails = r.details
        rSkontoProzent = r.skontoProzent
        rSkontoTage = r.skontoTage
        rSkontoBis = r.skontoBis
    }

    private func prefillAngebot(_ a: AngebotScanResult) {
        aFirma     = a.firma
        aBetrag    = a.betrag > 0 ? NSDecimalNumber(decimal: a.betrag).stringValue : ""
        aNummer    = a.angebotsnummer
        aLeistung  = a.leistung
        aGewerk    = a.gewerk
        aDetails   = a.details
        if let d = a.gueltigBis { aGueltigBis = d }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            if docType == .rechnung {
                let betrag = Decimal(string: rBetrag.replacingOccurrences(of: ",", with: ".")) ?? 0
                let labor  = Decimal(string: rArbeit.replacingOccurrences(of: ",", with: ".")) ?? 0
                let fahrt  = Decimal(string: rFahrt.replacingOccurrences(of: ",", with: ".")) ?? 0
                let hasInvoice = betrag > 0
                try await model.createCost(
                    title: rFirma.isEmpty ? "Rechnung" : rFirma,
                    amount: betrag,
                    // Nur mit erfassten Arbeits-/Fahrtkosten als Lohn werten – sonst würde der ganze Betrag (inkl. Material) als §35a-relevant gelten.
                    category: (labor > 0 || fahrt > 0) ? "lohn" : "sonstiges",
                    status: rStatus,
                    invoiceReference: rNummer,
                    notes: rNotes,
                    invoiceDate: hasInvoice ? rDatum : nil,
                    dueDate: hasInvoice ? rFaellig : nil,
                    laborAmount: labor,
                    travelAmount: fahrt,
                    details: rDetails,
                    skonto: hasInvoice ? rSkonto : nil
                )
                if saveAsDocument, let data = scannedImageData {
                    let ext = scannedMimeType.contains("pdf") ? "pdf" : "jpg"
                    let docName = rFirma.isEmpty ? "Rechnung" : "Rechnung \(rFirma)"
                    do {
                        try await model.uploadDocument(name: docName, docType: "rechnung", data: data, contentType: scannedMimeType, fileExtension: ext)
                    } catch {
                        model.actionError = "Die Rechnung wurde gespeichert, der Scan konnte aber nicht abgelegt werden: \(error.localizedDescription)"
                    }
                }
            } else {
                let betrag = Decimal(string: aBetrag.replacingOccurrences(of: ",", with: ".")) ?? 0
                try await model.createOffer(
                    title: aLeistung.isEmpty ? aFirma : aLeistung,
                    company: aFirma,
                    amount: betrag,
                    validUntil: aGueltigBis,
                    status: "Erhalten",
                    notes: aNotes,
                    scope: aScope,
                    details: aDetails
                )
                if saveAsDocument, let data = scannedImageData {
                    let ext = scannedMimeType.contains("pdf") ? "pdf" : "jpg"
                    let docName = aFirma.isEmpty ? "Angebot" : "Angebot \(aFirma)"
                    do {
                        try await model.uploadDocument(name: docName, docType: "angebot", data: data, contentType: scannedMimeType, fileExtension: ext)
                    } catch {
                        model.actionError = "Das Angebot wurde gespeichert, der Scan konnte aber nicht abgelegt werden: \(error.localizedDescription)"
                    }
                }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct OfferComparisonCard: View {
    let scope: String
    let offers: [OfferItem]
    @Bindable var model: BaumioAppViewModel
    let onEdit: (OfferItem) -> Void
    @State private var deletingOffer: OfferItem?

    private var cheapest: OfferItem? { offers.min(by: { $0.amount < $1.amount }) }
    private var mostExpensive: OfferItem? { offers.max(by: { $0.amount < $1.amount }) }
    private var hasAccepted: Bool { offers.contains { $0.status == "Angenommen" } }

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(scope, systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    Spacer()
                    Text("\(offers.count) Angebote")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }

                // Preisbalken-Vergleich
                if let maxAmount = mostExpensive?.amount, maxAmount > 0 {
                    VStack(spacing: 6) {
                        ForEach(offers) { offer in
                            let fraction = maxAmount > 0
                                ? CGFloat(truncating: (offer.amount / maxAmount) as NSDecimalNumber)
                                : 0
                            let isCheapest = offer.id == cheapest?.id
                            HStack(spacing: 8) {
                                Text(offer.provider)
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.primaryText)
                                    .frame(width: 80, alignment: .leading)
                                    .lineLimit(1)
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(isCheapest ? BaumioTheme.success : BaumioTheme.warning.opacity(0.7))
                                        .frame(width: max(4, geo.size.width * fraction), height: 20)
                                }
                                .frame(height: 20)
                                Text(offer.amount.euroString)
                                    .font(.caption.bold())
                                    .foregroundStyle(isCheapest ? BaumioTheme.success : BaumioTheme.primaryText)
                                    .frame(width: 80, alignment: .trailing)
                                if isCheapest && offers.count > 1 {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(BaumioTheme.success)
                                        .font(.caption)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Divider()
                ForEach(offers) { offer in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(offer.provider).font(.subheadline.bold())
                                if offer.status == "Angenommen" {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(BaumioTheme.success).font(.caption)
                                } else if offer.status == "Abgelehnt" {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(BaumioTheme.secondaryText).font(.caption)
                                }
                            }
                            if let validUntil = offer.validUntil {
                                Text("bis \(validUntil.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption)
                                    .foregroundStyle(validUntil < Date() ? BaumioTheme.danger : BaumioTheme.secondaryText)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(offer.amount.euroString)
                                .font(.subheadline.bold())
                                .foregroundStyle(offer.id == cheapest?.id ? BaumioTheme.success : BaumioTheme.primaryText)
                            if let cheapestOffer = cheapest, offer.id != cheapestOffer.id, cheapestOffer.amount > 0 {
                                Text("+\((offer.amount - cheapestOffer.amount).euroString)")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.warning)
                            } else if offer.id == cheapest?.id && offers.count > 1 {
                                Text("günstigstes")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.success)
                            }
                        }
                        Menu {
                            Button("Bearbeiten") { onEdit(offer) }
                            Button("Erhalten") { model.handle { try await model.updateOfferStatus(offer, status: "Erhalten") } }
                            Button("Annehmen") { model.handle { try await model.updateOfferStatus(offer, status: "Angenommen") } }
                            Button("Ablehnen") { model.handle { try await model.updateOfferStatus(offer, status: "Abgelehnt") } }
                            Button("Löschen", role: .destructive) { deletingOffer = offer }
                        } label: {
                            Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
                if let cheapestOffer = cheapest, !hasAccepted {
                    Divider()
                    Button {
                        model.handle { try await model.acceptOfferAndCreateCost(cheapestOffer) }
                    } label: {
                        Label("Günstigstes annehmen & als Kosten erfassen", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.bold())
                            .foregroundStyle(BaumioTheme.success)
                    }
                }
            }
        }
        .deleteConfirmation("Angebot löschen?", item: $deletingOffer, message: { "Das Angebot von \($0.provider) wird unwiderruflich gelöscht." }) { offer in
            model.handle { try await model.deleteOffer(offer) }
        }
    }
}

/// Lädt ein privates Foto per signierter URL und zeigt es als Thumbnail.
struct RemoteThumbnail: View {
    @Bindable var model: BaumioAppViewModel
    let bucket: String
    let path: String
    @State private var url: URL?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                ZStack {
                    BaumioTheme.elevatedSurface
                    Image(systemName: "photo.slash")
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            } else if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if phase.error != nil {
                        ZStack {
                            BaumioTheme.elevatedSurface
                            Image(systemName: "photo.slash").foregroundStyle(BaumioTheme.secondaryText)
                        }
                    } else {
                        BaumioTheme.elevatedSurface
                    }
                }
            } else {
                BaumioTheme.elevatedSurface
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: path) {
            // Signierte URLs sind eine Stunde gültig – für die Anzeige nicht bei jedem Erscheinen neu anfordern.
            if let cached = Self.urlCache[path], cached.expires > Date() {
                url = cached.url
                return
            }
            do {
                let signed = try await model.photoURL(bucket: bucket, path: path)
                Self.urlCache[path] = (signed, Date().addingTimeInterval(50 * 60))
                url = signed
            } catch {
                failed = true
            }
        }
    }

    @MainActor private static var urlCache: [String: (url: URL, expires: Date)] = [:]
}

/// Titelbild eines Projekts aus lokalem FileManager-Cache.
struct ProjectCoverImage: View {
    let projectID: UUID
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .listRowInsets(EdgeInsets())
            }
        }
        .task(id: projectID) { await loadImageAsync() }
    }

    private func loadImageAsync() async {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("project_cover_\(projectID.uuidString).jpg")
        let loaded = await Task.detached(priority: .background) {
            (try? Data(contentsOf: url)).flatMap { UIImage(data: $0) }
        }.value
        image = loaded
    }
}

/// Foto-Streifen mit Hinzufügen-Button (komprimiert vor dem Upload).
// MARK: - Signature pad (Finger, Apple Pencil, Maus)
/// Unterschrift als Liste von Linienzügen in Pad-Koordinaten.
struct SignatureDrawing: Equatable {
    var strokes: [[CGPoint]] = []

    var bounds: CGRect {
        let points = strokes.flatMap { $0 }
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    fileprivate func path(offsetBy offset: CGPoint = .zero) -> Path {
        var path = Path()
        for stroke in strokes {
            guard let first = stroke.first else { continue }
            let start = CGPoint(x: first.x + offset.x, y: first.y + offset.y)
            path.move(to: start)
            if stroke.count == 1 {
                // Einzelner Punkt → kleiner Punkt zeichnen.
                path.addLine(to: CGPoint(x: start.x + 0.1, y: start.y))
            }
            for point in stroke.dropFirst() {
                path.addLine(to: CGPoint(x: point.x + offset.x, y: point.y + offset.y))
            }
        }
        return path
    }
}

/// Reines SwiftUI-Unterschriftenfeld. Funktioniert zuverlässig mit dem Finger auf dem iPhone
/// (PKCanvasView reagierte in Sheets nicht zuverlässig auf Fingereingaben).
private struct SignaturePad: View {
    @Binding var drawing: SignatureDrawing

    var body: some View {
        Canvas { context, _ in
            context.stroke(
                drawing.path(),
                with: .color(.black),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
            )
        }
        .background(Color.white)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if value.translation == .zero || drawing.strokes.isEmpty || !isDrawingStroke {
                        drawing.strokes.append([value.location])
                        isDrawingStroke = true
                    } else {
                        drawing.strokes[drawing.strokes.count - 1].append(value.location)
                    }
                }
                .onEnded { _ in isDrawingStroke = false }
        )
        .overlay(alignment: .bottomLeading) {
            if drawing.strokes.isEmpty {
                Text("Hier unterschreiben")
                    .font(.footnote)
                    .foregroundStyle(Color.gray.opacity(0.6))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .light)
    }

    @State private var isDrawingStroke = false
}

/// Rendert eine Unterschrift als PNG: schwarze Tinte auf weißem Hintergrund mit etwas Rand.
/// Unter der Unterschrift stehen Name (optional) und Datum/Uhrzeit der Unterschrift.
private func signaturePNG(from drawing: SignatureDrawing, name: String = "", date: Date = Date()) -> Data? {
    guard !drawing.strokes.isEmpty else { return nil }
    let ink = drawing.bounds.insetBy(dx: -12, dy: -12)
    guard ink.width > 0, ink.height > 0 else { return nil }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "de_DE")
    formatter.dateFormat = "dd.MM.yyyy, HH:mm 'Uhr'"
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let caption = trimmedName.isEmpty ? formatter.string(from: date) : "\(trimmedName) · \(formatter.string(from: date))"
    let attributes: [NSAttributedString.Key: Any] = [
        .font: UIFont.systemFont(ofSize: 11, weight: .medium),
        .foregroundColor: UIColor.darkGray
    ]
    let captionSize = (caption as NSString).size(withAttributes: attributes)
    let captionHeight = captionSize.height + 8

    let size = CGSize(width: max(ink.width, captionSize.width + 16), height: ink.height + captionHeight)
    let inkOrigin = CGPoint(x: (size.width - ink.width) / 2, y: 0)
    let offset = CGPoint(x: inkOrigin.x - ink.minX, y: inkOrigin.y - ink.minY)

    let format = UIGraphicsImageRendererFormat()
    format.scale = 2
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        let cg = context.cgContext
        cg.setStrokeColor(UIColor.black.cgColor)
        cg.setLineWidth(2.5)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.addPath(drawing.path(offsetBy: offset).cgPath)
        cg.strokePath()
        (caption as NSString).draw(
            at: CGPoint(x: (size.width - captionSize.width) / 2, y: ink.height + 2),
            withAttributes: attributes
        )
    }
    return image.pngData()
}

private struct SignatureCaptureView: View {
    let item: HandoverItem
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var drawing = SignatureDrawing()
    @State private var signerName = ""
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Zeichne deine Unterschrift mit dem Finger im weißen Feld. Das Datum wird automatisch ergänzt.")
                    .font(.subheadline)
                    .foregroundStyle(BaumioTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                TextField("Name des Unterzeichners", text: $signerName)
                    .textContentType(.name)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                SignaturePad(drawing: $drawing)
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(BaumioTheme.secondaryText.opacity(0.3), lineWidth: 1))
                    .padding(.horizontal)

                Button("Löschen") { drawing = SignatureDrawing() }
                    .foregroundStyle(BaumioTheme.danger)

                Spacer()
            }
            .padding(.top)
            .navigationTitle("Digitale Unterschrift")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Speichern") {
                            guard !drawing.strokes.isEmpty else { return }
                            isSaving = true
                            Task {
                                if let data = signaturePNG(from: drawing, name: signerName) {
                                    model.handle { try await model.saveHandoverSignature(item, imageData: data) }
                                }
                                dismiss()
                            }
                        }
                        .disabled(drawing.strokes.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(!drawing.strokes.isEmpty)
    }
}

// MARK: - Inline comment section for defects
private struct CommentSection: View {
    let defect: DefectItem
    @Bindable var model: BaumioAppViewModel
    @State private var newComment = ""
    @State private var isExpanded = false
    @State private var deletingComment: DefectComment?
    @FocusState private var isInputFocused: Bool

    private var comments: [DefectComment] { model.defectComments[defect.id] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left")
                        .font(.footnote)
                    Text(comments.isEmpty ? "Kommentar hinzufügen" : "\(comments.count) Kommentar\(comments.count == 1 ? "" : "e")")
                        .font(.footnote.bold())
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(BaumioTheme.accent)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(comments) { comment in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                if !comment.author.isEmpty {
                                    Text(comment.author)
                                        .font(.caption.bold())
                                        .foregroundStyle(BaumioTheme.primaryText)
                                }
                                Text(comment.text)
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                                Text(comment.createdAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(BaumioTheme.secondaryText.opacity(0.7))
                            }
                            Spacer()
                            Button(role: .destructive) {
                                deletingComment = comment
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.danger)
                            }
                            .accessibilityLabel("Kommentar löschen")
                        }
                        .padding(8)
                        .background(BaumioTheme.secondaryText.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 8) {
                        TextField("Neuer Kommentar …", text: $newComment, axis: .vertical)
                            .font(.footnote)
                            .focused($isInputFocused)
                            .lineLimit(1...3)
                        Button {
                            let trimmed = newComment.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            model.handle { try await model.addDefectComment(defect, text: trimmed) }
                            newComment = ""
                            isInputFocused = false
                        } label: {
                            Image(systemName: "paperplane.fill")
                                .foregroundStyle(newComment.trimmingCharacters(in: .whitespaces).isEmpty ? BaumioTheme.secondaryText : BaumioTheme.accent)
                        }
                        .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(8)
                    .background(BaumioTheme.secondaryText.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .deleteConfirmation("Kommentar löschen?", item: $deletingComment, message: { _ in "Der Kommentar wird unwiderruflich gelöscht." }) { comment in
            model.handle { try await model.deleteDefectComment(comment) }
        }
    }
}

struct PhotoSection: View {
    @Bindable var model: BaumioAppViewModel
    let bucket: String
    let photos: [PhotoRef]
    let onPick: (Data) -> Void
    @State private var item: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var viewingPhoto: PhotoRef?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(photos) { photo in
                            Button {
                                viewingPhoto = photo
                            } label: {
                                RemoteThumbnail(model: model, bucket: bucket, path: photo.storagePath)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Foto öffnen")
                        }
                    }
                }
            }
            HStack(spacing: 16) {
                if CameraCapturePicker.isAvailable {
                    Button { showingCamera = true } label: {
                        Label("Kamera", systemImage: "camera")
                            .font(.footnote.bold())
                            .foregroundStyle(BaumioTheme.accent)
                    }
                }
                PhotosPicker(selection: $item, matching: .images) {
                    Label("Bibliothek", systemImage: "photo")
                        .font(.footnote.bold())
                        .foregroundStyle(BaumioTheme.accent)
                }
            }
        }
        .sheet(isPresented: $showingCamera) {
            CameraCapturePicker { data in
                onPick(ImageCompression.compressedJPEG(from: data) ?? data)
            }
        }
        .sheet(item: $viewingPhoto) { photo in
            PhotoViewerSheet(model: model, bucket: bucket, photo: photo)
        }
        .onChange(of: item) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    onPick(ImageCompression.compressedJPEG(from: data) ?? data)
                }
                item = nil
            }
        }
    }
}

/// Vollbild-Ansicht eines Fotos mit Löschfunktion.
struct PhotoViewerSheet: View {
    @Bindable var model: BaumioAppViewModel
    let bucket: String
    let photo: PhotoRef
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var loadFailed = false
    @State private var confirmingDelete = false
    @State private var isDeleting = false

    var body: some View {
        NavigationStack {
            Group {
                if loadFailed {
                    ContentUnavailableView("Foto nicht verfügbar", systemImage: "photo.slash")
                } else if let url {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else if phase.error != nil {
                            ContentUnavailableView("Laden fehlgeschlagen", systemImage: "exclamationmark.triangle")
                        } else {
                            ProgressView()
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BaumioTheme.background)
            .navigationTitle("Foto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(isDeleting)
                    .accessibilityLabel("Foto löschen")
                }
            }
            .deleteConfirmation("Foto löschen?", isPresented: $confirmingDelete, message: "Das Foto wird unwiderruflich gelöscht.") {
                isDeleting = true
                Task {
                    do {
                        try await model.deletePhoto(bucket: bucket, photo: photo)
                        dismiss()
                    } catch {
                        model.actionError = error.localizedDescription
                        isDeleting = false
                    }
                }
            }
            .task {
                do { url = try await model.photoURL(bucket: bucket, path: photo.storagePath) }
                catch { loadFailed = true }
            }
        }
        .appAppearance()
    }
}

struct DefectsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: EditingItem?
    @State private var deletingDefect: DefectItem?
    @State private var exportSheet: ShareableURL?
    @State private var showingFloorPlan = false
    @State private var tradeFilter = "Alle"
    @State private var statusFilter = "Alle"
    @State private var searchText = ""
    @State private var isExportingWithFloorPlan = false
    @State private var isExportingDefectPDF = false
    @State private var showingExportOptions = false
    @State private var showingExportPaywall = false
    @State private var showingMangelFoto = false
    @State private var ruegeDefect: DefectItem?

    private var tradeOptions: [String] {
        let names = model.defects.map(\.trade).filter { !$0.isEmpty }
        return ["Alle"] + Array(Set(names)).sorted()
    }

    private var filteredDefects: [DefectItem] {
        model.defects.filter { d in
            let matchesTrade = tradeFilter == "Alle" || d.trade == tradeFilter
            let matchesStatus = statusFilter == "Alle" || d.status == statusFilter
            let matchesSearch = searchText.isEmpty ||
                d.title.lowercased().contains(searchText.lowercased()) ||
                d.description.lowercased().contains(searchText.lowercased()) ||
                d.responsible.lowercased().contains(searchText.lowercased())
            return matchesTrade && matchesStatus && matchesSearch
        }.sorted {
            let aOpen = $0.status != "Behoben"
            let bOpen = $1.status != "Behoben"
            if aOpen != bOpen { return aOpen }
            return $0.deadline < $1.deadline
        }
    }

    /// Pro: PDF, Export nach Gewerk und Grundriss.
    @ViewBuilder
    private var proActions: some View {
        SecondaryButton(title: "Mängelliste als PDF", systemImage: "square.and.arrow.up", isLoading: isExportingDefectPDF) {
            runWithProgress($isExportingDefectPDF) {
                if let url = PDFExporter.export(DefectsPDFPage(defects: model.defects, projectName: model.selectedProject?.name ?? "Projekt", exportDate: Date(), project: model.selectedProject), fileName: "Maengelliste.pdf") {
                    exportSheet = ShareableURL(url: url)
                }
            }
        }
        .disabled(model.defects.isEmpty)

        // Nach Gewerk gruppierter Export mit Mail-Versand.
        SecondaryButton(title: "Mängelliste exportieren", systemImage: "envelope") {
            showingExportOptions = true
        }
        .disabled(model.defects.isEmpty)

        if !model.floorPlans.isEmpty && !model.defects.filter({ $0.pinX != nil }).isEmpty {
            SecondaryButton(
                title: isExportingWithFloorPlan ? "Wird erstellt …" : "PDF mit Grundriss & Legende",
                systemImage: "map",
                isLoading: isExportingWithFloorPlan
            ) {
                isExportingWithFloorPlan = true
                Task {
                    if let url = await exportDefectsWithFloorPlan() {
                        exportSheet = ShareableURL(url: url)
                    }
                    isExportingWithFloorPlan = false
                }
            }
            .disabled(model.defects.isEmpty || isExportingWithFloorPlan)
        }

        SecondaryButton(title: "Grundriss", systemImage: "map") {
            showingFloorPlan = true
        }

        SecondaryButton(title: "Mangel per Foto & Sprache", systemImage: "sparkles") {
            showingMangelFoto = true
        }
    }

    /// Gratis: Hinweis auf die Grenze statt PDF-Buttons und Grundriss.
    private var freeDefectHint: some View {
        let reached = !model.canCreateDefect
        return Button { model.selectedSection = .pricing } label: {
            BaumioCard {
                HStack {
                    Image(systemName: reached ? "lock.fill" : "crown.fill").foregroundStyle(BaumioTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reached ? "\(BaumioAppViewModel.freeDefectLimit) Gratis-Mängel erreicht" : "\(BaumioAppViewModel.freeDefectLimit) Mängel pro Projekt gratis")
                            .font(.subheadline.bold())
                            .foregroundStyle(BaumioTheme.primaryText)
                        Text("Mit Baumio Pro: unbegrenzt Mängel, PDF-Export und Grundriss.")
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(BaumioTheme.secondaryText)
                }
            }
        }
    }

    var body: some View {
        ScreenScaffold(title: "Mängel-Matrix", subtitle: model.isPro ? "Fristen, Verantwortliche, Prioritäten und PDF-Export" : "Fristen, Verantwortliche und Prioritäten") {
            if model.canCreateDefect {
                PrimaryButton(title: "Mangel erfassen", systemImage: "plus", action: { showingEditor = true })
            }

            if model.isPro {
                // PDF, Export und Grundriss sind Pro. Gratis-Nutzer sehen stattdessen den Hinweis unten.
                proActions
            } else {
                freeDefectHint
            }

            if model.defects.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Mängel erfasst",
                    message: "Dokumentiere Mängel mit Foto, Frist und Verantwortlichem – optional direkt auf dem Grundriss.",
                    systemImage: "exclamationmark.triangle"
                )
            } else if filteredDefects.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }

            if !model.defects.isEmpty {
                BaumioCard {
                    HStack {
                        Picker("Gewerk", selection: $tradeFilter) {
                            ForEach(tradeOptions, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                        Picker("Status", selection: $statusFilter) {
                            ForEach(["Alle", "Offen", "Gemeldet", "In Bearbeitung", "Behoben"], id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                }
            }

            ForEach(filteredDefects) { defect in
                BaumioCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(defect.title).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            Spacer()
                            Menu {
                                Button("Bearbeiten") { editingItem = .defect(defect) }
                                if model.isPro {
                                    Button("Mängelrüge als PDF") { ruegeDefect = defect }
                                }
                                Button("Löschen", role: .destructive) {
                                    deletingDefect = defect
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Mangel bearbeiten oder löschen")
                            StatusBadge(title: defect.priority.rawValue, color: priorityColor(defect.priority))
                        }
                        Text(defect.description).foregroundStyle(BaumioTheme.secondaryText)
                        Text("\(defect.trade) · Verantwortlich: \(defect.responsible)")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                        HStack {
                            Menu {
                                Button("Offen") {
                                    model.handle { try await model.updateDefectStatus(defect, status: "offen") }
                                }
                                Button("Gemeldet") {
                                    model.handle { try await model.updateDefectStatus(defect, status: "gemeldet") }
                                }
                                Button("In Bearbeitung") {
                                    model.handle { try await model.updateDefectStatus(defect, status: "in_bearbeitung") }
                                }
                                Button("Behoben") {
                                    model.handle { try await model.updateDefectStatus(defect, status: "behoben") }
                                }
                            } label: {
                                StatusBadge(title: defect.status, color: defect.status == "Behoben" ? BaumioTheme.success : defect.status == "Offen" ? BaumioTheme.warning : BaumioTheme.info)
                            }
                            .accessibilityLabel("Mangelstatus ändern")
                            Text("Frist: \(defect.deadline.formatted(date: .abbreviated, time: .omitted))")
                                .font(.footnote.bold())
                                .foregroundStyle(defect.status != "Behoben" && defect.deadline < Date() ? BaumioTheme.danger : BaumioTheme.secondaryText)
                            Spacer()
                            Button {
                                let next = defect.status == "Behoben" ? "offen" : "behoben"
                                model.handle { try await model.updateDefectStatus(defect, status: next) }
                            } label: {
                                Image(systemName: defect.status == "Behoben" ? "checkmark.circle.fill" : "checkmark.circle")
                                    .foregroundStyle(defect.status == "Behoben" ? BaumioTheme.success : BaumioTheme.secondaryText)
                                    .font(.title3)
                            }
                            .accessibilityLabel(defect.status == "Behoben" ? "Als offen markieren" : "Als behoben markieren")
                        }
                        PhotoSection(model: model, bucket: "defect-photos", photos: model.defectPhotos[defect.id] ?? []) { data in
                            model.handle { try await model.addDefectPhoto(defect, imageData: data) }
                        }
                        CommentSection(defect: defect, model: model)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Mangel suchen …")
        .sheet(isPresented: $showingEditor) {
            QuickAddView(kind: .defect, model: model)
        }
        .sheet(item: $editingItem) { item in
            QuickAddView(editing: item, model: model)
        }
        .sheet(item: $exportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
        .sheet(isPresented: $showingFloorPlan) {
            FloorPlanView(model: model)
        }
        .sheet(isPresented: $showingExportOptions) {
            DefectExportSheet(model: model)
        }
        .sheet(isPresented: $showingExportPaywall) {
            PaywallView(model: model)
        }
        .sheet(isPresented: $showingMangelFoto) {
            MangelFotoSheet(model: model)
        }
        .sheet(item: $ruegeDefect) { defect in
            MaengelrugeSheet(defect: defect, model: model)
        }
        .deleteConfirmation("Mangel löschen?", item: $deletingDefect, message: { d in "\(d.title) wird unwiderruflich gelöscht." }) { d in
            model.handle { try await model.deleteDefect(d) }
        }
    }

    // Lädt Grundrissbilder und erstellt PDF mit nummerierten Markierungen + Legende
    @MainActor
    private func exportDefectsWithFloorPlan() async -> URL? {
        let defects = model.defects
        // Globale Nummerierung: Reihenfolge wie in model.defects
        let numberedDefects = Array(defects.enumerated()).map { (number: $0.offset + 1, defect: $0.element) }

        var floorPlanDataList: [FloorPlanPinData] = []

        for floorPlan in model.floorPlans {
            let pinned = numberedDefects.filter {
                $0.defect.floorPlanID == floorPlan.id && $0.defect.pinX != nil && $0.defect.pinY != nil
            }
            guard !pinned.isEmpty else { continue }

            // Bild herunterladen
            guard let url = try? await model.photoURL(bucket: "floor-plans", path: floorPlan.storagePath),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { continue }

            let pins = pinned.map { entry in
                (number: entry.number, x: entry.defect.pinX!, y: entry.defect.pinY!, title: entry.defect.title, trade: entry.defect.trade, status: entry.defect.status)
            }
            floorPlanDataList.append(FloorPlanPinData(label: floorPlan.label, image: image, pins: pins))
        }

        let page = DefectsPDFPage(
            defects: defects,
            projectName: model.selectedProject?.name ?? "Projekt",
            exportDate: Date(),
            project: model.selectedProject,
            floorPlanData: floorPlanDataList
        )
        return PDFExporter.export(page, fileName: "Maengelliste_Grundriss.pdf")
    }
}

struct FloorPlanView: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var placingDefect: DefectItem? = nil
    @State private var floorPlanURL: URL? = nil
    @State private var selectedFloorPlanID: UUID? = nil
    @State private var showingAddFloorPlan = false
    @State private var renamingFloorPlan: FloorPlan? = nil
    @State private var deletingFloorPlan: FloorPlan?
    @State private var renameLabel = ""

    private var activeFloorPlan: FloorPlan? {
        model.floorPlans.first { $0.id == selectedFloorPlanID } ?? model.floorPlans.first
    }

    private var pinnedDefects: [DefectItem] {
        guard let fp = activeFloorPlan else { return [] }
        return model.defects.filter { $0.pinX != nil && $0.pinY != nil && $0.floorPlanID == fp.id }
    }

    private var unpinnedDefects: [DefectItem] {
        guard let fp = activeFloorPlan else { return model.defects.filter { $0.pinX == nil } }
        return model.defects.filter { $0.pinX == nil || $0.floorPlanID != fp.id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.floorPlans.isEmpty {
                    emptyState
                } else if horizontalSizeClass == .regular {
                    // ScrollView, damit der Inhalt auch auf niedrigen Displays (z. B. iPhone Duo quer) erreichbar bleibt.
                    ScrollView {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 12) {
                                floorPicker
                                floorPlanCanvas
                            }
                            .frame(maxWidth: .infinity)
                            VStack(spacing: 12) {
                                pinControls
                            }
                            .frame(minWidth: 240, idealWidth: 280, maxWidth: 320)
                        }
                        .padding()
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            floorPicker
                            floorPlanCanvas
                            pinControls
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Grundrisse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAddFloorPlan = true } label: {
                        Image(systemName: "plus")
                    }
                }
                if let fp = activeFloorPlan {
                    ToolbarItem(placement: .secondaryAction) {
                        Menu {
                            Button {
                                renameLabel = fp.label
                                renamingFloorPlan = fp
                            } label: { Label("Umbenennen", systemImage: "pencil") }
                            Button(role: .destructive) {
                                deletingFloorPlan = fp
                            } label: { Label("Stockwerk löschen", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }
            .background(BaumioTheme.background)
            .task(id: activeFloorPlan?.storagePath) {
                guard let path = activeFloorPlan?.storagePath else { floorPlanURL = nil; return }
                floorPlanURL = try? await model.photoURL(bucket: "floor-plans", path: path)
            }
            .onChange(of: model.floorPlans) { _, newPlans in
                if selectedFloorPlanID == nil || !newPlans.contains(where: { $0.id == selectedFloorPlanID }) {
                    selectedFloorPlanID = newPlans.first?.id
                }
            }
            .sheet(isPresented: $showingAddFloorPlan) {
                AddFloorPlanSheet(model: model, isPresented: $showingAddFloorPlan)
            }
            .alert("Stockwerk umbenennen", isPresented: Binding(
                get: { renamingFloorPlan != nil },
                set: { if !$0 { renamingFloorPlan = nil } }
            )) {
                TextField("Bezeichnung", text: $renameLabel)
                Button("Speichern") {
                    if let fp = renamingFloorPlan, !renameLabel.trimmingCharacters(in: .whitespaces).isEmpty {
                        model.handle { try await model.renameFloorPlan(fp, label: renameLabel) }
                    }
                    renamingFloorPlan = nil
                }
                Button("Abbrechen", role: .cancel) { renamingFloorPlan = nil }
            }
            .deleteConfirmation("Stockwerk löschen?", item: $deletingFloorPlan, message: {
                "„\($0.label)“ wird gelöscht. Die Grundriss-Pins der zugeordneten Mängel gehen verloren."
            }) { fp in
                model.handle { try await model.deleteFloorPlan(fp) }
            }
        }
        .appAppearance()
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 24) {
                EmptyStateView(
                    title: "Noch keine Grundrisse",
                    message: "Lade Grundrisse für jedes Stockwerk hoch, um Mängel direkt auf dem Plan zu verorten.",
                    systemImage: "map"
                )
                .padding(.top, 40)
                PrimaryButton(title: "Ersten Grundriss hochladen", systemImage: "plus") {
                    showingAddFloorPlan = true
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var floorPicker: some View {
        if model.floorPlans.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.floorPlans) { fp in
                        Button {
                            selectedFloorPlanID = fp.id
                        } label: {
                            Text(fp.label)
                                .font(.subheadline.bold())
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(fp.id == (selectedFloorPlanID ?? model.floorPlans.first?.id) ? BaumioTheme.accent : BaumioTheme.surface)
                                .foregroundStyle(fp.id == (selectedFloorPlanID ?? model.floorPlans.first?.id) ? Color.black : BaumioTheme.primaryText)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        } else if let fp = model.floorPlans.first {
            Text(fp.label)
                .font(.headline)
                .foregroundStyle(BaumioTheme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var floorPlanCanvas: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 8) {
                if pinnedDefects.isEmpty && placingDefect == nil {
                    Label("Tippe auf einen Mangel unten, um ihn zu pinnen", systemImage: "pin")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                ZoomableFloorPlan(
                    url: floorPlanURL,
                    onTap: { x, y in
                        guard let placing = placingDefect, let fp = activeFloorPlan else { return }
                        model.handle {
                            try await model.updateDefectPin(placing, x: x, y: y)
                            try await model.setDefectFloorPlan(placing, floorPlanID: fp.id)
                        }
                        placingDefect = nil
                    }
                ) { size, zoom in
                    ForEach(pinnedDefects) { defect in
                        if let px = defect.pinX, let py = defect.pinY {
                            PinMarker(defect: defect) {
                                model.handle { try await model.clearDefectPin(defect) }
                            }
                            .scaleEffect(1 / zoom)
                            .position(x: px * size.width, y: py * size.height)
                        }
                    }
                }
            }
        }
    }

    private var pinControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(placingDefect == nil ? "Mängel ohne Pin:" : "Tippe auf den Grundriss …")
                    .font(.caption.bold())
                    .foregroundStyle(placingDefect == nil ? BaumioTheme.secondaryText : BaumioTheme.accent)
                Spacer()
                if placingDefect != nil {
                    Button("Abbrechen") { placingDefect = nil }
                        .font(.caption.bold()).foregroundStyle(BaumioTheme.danger)
                }
            }
            if placingDefect == nil {
                let toPin = unpinnedDefects
                if toPin.isEmpty {
                    Text("Alle Mängel sind gepinnt.")
                        .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                } else {
                    ForEach(toPin) { defect in
                        Button { placingDefect = defect } label: {
                            HStack {
                                Image(systemName: "pin.circle").foregroundStyle(BaumioTheme.secondaryText)
                                Text(defect.title).foregroundStyle(BaumioTheme.primaryText).font(.subheadline)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }
}

struct AddFloorPlanSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Binding var isPresented: Bool
    @State private var label = "Erdgeschoss"
    @State private var pickerItem: PhotosPickerItem?
    @State private var imageData: Data? = nil
    @State private var isUploading = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Bezeichnung") {
                    TextField("z. B. Erdgeschoss, 1. OG, Keller", text: $label)
                }
                Section("Grundriss-Bild") {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label(imageData == nil ? "Bild auswählen" : "Bild gewählt ✓", systemImage: imageData == nil ? "photo.badge.plus" : "checkmark.circle.fill")
                            .foregroundStyle(imageData == nil ? BaumioTheme.accent : BaumioTheme.success)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BaumioTheme.background)
            .navigationTitle("Stockwerk hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isUploading ? "Lädt …" : "Hochladen") {
                        guard let data = imageData, !label.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        isUploading = true
                        model.handle {
                            let compressed = ImageCompression.compressedJPEG(from: data) ?? data
                            try await model.addFloorPlan(imageData: compressed, label: label)
                            isPresented = false
                        }
                    }
                    .disabled(imageData == nil || label.trimmingCharacters(in: .whitespaces).isEmpty || isUploading)
                }
            }
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task {
                imageData = try? await newItem.loadTransferable(type: Data.self)
                pickerItem = nil
            }
        }
        .appAppearance()
    }
}

private struct PinMarker: View {
    let defect: DefectItem
    let onRemove: () -> Void

    var body: some View {
        Button(action: onRemove) {
            VStack(spacing: 2) {
                Image(systemName: "pin.fill")
                    .font(.title3)
                    .foregroundStyle(priorityColor(defect.priority))
                Text(defect.title.prefix(12))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
            }
            // Touch-Ziel 44 pt; wegen scaleEffect(1/zoom) bleibt es auch gezoomt 44 pt groß.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Pin entfernen: \(defect.title)")
    }
}

struct FundingView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingItem: FundingItem?
    @State private var deletingFunding: FundingItem?
    @State private var showingKfWCheck = false

    var body: some View {
        ScreenScaffold(title: "Fördertracker", subtitle: "KfW 261 / 455, BAFA BEG EM, Fristen und Beträge") {
            PrimaryButton(title: "Förderung anlegen", systemImage: "plus", action: { showingEditor = true })
            if model.isPro {
                SecondaryButton(title: "KfW-458-Check per KI", systemImage: "sparkles") { showingKfWCheck = true }
            }

            BaumioCard {
                Text("Kein Rechts- oder Steuerrat. Förderbedingungen immer mit zugelassenem Energie-Effizienz-Experten abstimmen.")
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.warning)
            }

            if model.funding.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Förderungen erfasst",
                    message: "Lege KfW 458 oder BAFA BEG an und berechne deinen voraussichtlichen Förderbetrag.",
                    systemImage: "leaf"
                )
            } else {
                ForEach(model.funding) { item in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top) {
                                ItemLine(icon: "leaf", title: item.name, subtitle: item.provider.isEmpty ? "Förderung" : item.provider, tint: BaumioTheme.success)
                                Spacer()
                                StatusBadge(
                                    title: item.status,
                                    color: item.status == "Bewilligt" || item.status == "Ausgezahlt" ? BaumioTheme.success : item.status == "Abgelehnt" ? BaumioTheme.danger : BaumioTheme.info
                                )
                                Menu {
                                    Button("Bearbeiten") { editingItem = item }
                                    Button("Löschen", role: .destructive) {
                                        deletingFunding = item
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Förderung bearbeiten oder löschen")
                            }

                            if item.hasKfWData {
                                Divider()
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Voraussichtliche Förderung")
                                            .font(.caption)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                        Text(item.estimatedRefund.euroString)
                                            .font(.title3.bold())
                                            .foregroundStyle(BaumioTheme.success)
                                    }
                                    Spacer()
                                    if item.kfwFoerdersatz > 0 {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text("Fördersatz")
                                                .font(.caption)
                                                .foregroundStyle(BaumioTheme.secondaryText)
                                            Text("\(item.kfwFoerdersatz) %")
                                                .font(.headline)
                                                .foregroundStyle(item.kfwFoerdersatz == 70 ? BaumioTheme.warning : BaumioTheme.accent)
                                        }
                                    }
                                }

                                if item.maxAmount > 0 {
                                    Text("Förderfähige Kosten (Max.): \(item.maxAmount.euroString)")
                                        .font(.caption)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }

                                // Aktive BEG-Boni
                                if item.programType.usesBEGBoni {
                                    let activeBoni: [String] = {
                                        var boni: [String] = []
                                        if item.kfwGrundfoerderung { boni.append("Grundförderung +30 %") }
                                        if item.kfwKlimabonus      { boni.append("Klimabonus +16 %") }
                                        if item.kfwEinkommensbonus && item.kfwEffizienzbonus {
                                            boni.append("Einkommensbonus +40 %")
                                        } else if item.kfwEinkommensbonus {
                                            boni.append("Einkommensbonus +30 %")
                                        } else if item.kfwEffizienzbonus {
                                            boni.append("Einkommensbonus +10 %")
                                        }
                                        return boni
                                    }()
                                    if !activeBoni.isEmpty {
                                        Text(activeBoni.joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(BaumioTheme.success)
                                    }
                                }
                            } else if item.amount > 0 {
                                Text(item.amount.euroString).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                            }

                            // Verknüpfte förderfähige Positionen
                            let eligibleCount = model.eligibleItemCount(for: item.id)
                            if eligibleCount > 0 {
                                Divider()
                                let eligibleSum = model.eligibleTotal(for: item.id)
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Verknüpfte Kosten")
                                            .font(.caption)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                        Text(eligibleSum.euroString)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(BaumioTheme.primaryText)
                                    }
                                    Spacer()
                                    Text("\(eligibleCount) Position\(eligibleCount == 1 ? "" : "en")")
                                        .font(.caption)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                }
                            }

                            if let docDead = item.documentDeadline {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.badge.clock").font(.caption2)
                                    Text("Dokumente bis: \(docDead.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption.bold())
                                }
                                .foregroundStyle(docDead < Date() ? BaumioTheme.danger : BaumioTheme.warning)
                            }

                            if let deadline = item.deadline {
                                Text("Antragsfrist: \(deadline.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.footnote)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                            }

                            if !item.notes.isEmpty {
                                Text(item.notes).font(.footnote).foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            FundingEditorView(model: model)
        }
        .sheet(isPresented: $showingKfWCheck) {
            KfWCheckSheet(model: model)
        }
        .sheet(item: $editingItem) { item in
            FundingEditorView(model: model, editing: item)
        }
        .deleteConfirmation("Förderung löschen?", item: $deletingFunding, message: { f in "\(f.name) wird unwiderruflich gelöscht." }) { f in
            model.handle { try await model.deleteFunding(f) }
        }
    }
}

struct FundingEditorView: View {
    @Bindable var model: BaumioAppViewModel
    var editing: FundingItem? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var programType: FundingProgramType = .sonstige
    @State private var name = ""
    @State private var provider = ""
    @State private var maxAmountStr = ""
    @State private var manualGrantRateStr = ""
    @State private var status = "geplant"
    @State private var deadline = Date().addingTimeInterval(60 * 60 * 24 * 90)
    @State private var hasDocDeadline = false
    @State private var documentDeadline = Date().addingTimeInterval(60 * 60 * 24 * 60)
    @State private var kfwG = false   // Grundförderung 30 %
    @State private var kfwK = false   // Klimageschwindigkeitsbonus 16 %
    @State private var einkommensTier = 0  // 0=kein, 1=+10%, 2=+30%, 3=+40%
    @State private var notes = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showingDeleteConfirmation = false

    private var maxAmount: Decimal {
        Decimal(string: maxAmountStr.replacingOccurrences(of: ",", with: ".")) ?? 0
    }
    private var manualGrantRate: Int? {
        guard !programType.usesBEGBoni, let r = Int(manualGrantRateStr), r > 0 else { return nil }
        return r
    }
    private var foerdersatz: Int {
        if let r = manualGrantRate { return min(r, 100) }
        var pct = 0
        if kfwG { pct += 30 }
        if kfwK { pct += 16 }
        switch einkommensTier {
        case 1: pct += 10
        case 2: pct += 30
        case 3: pct += 40
        default: break
        }
        return pct
    }
    private var estimatedRefund: Decimal {
        guard maxAmount > 0, foerdersatz > 0 else { return 0 }
        return maxAmount * Decimal(foerdersatz) / 100
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Programm", selection: $programType) {
                        ForEach(FundingProgramType.allCases) { prog in
                            Text(prog.displayName).tag(prog)
                        }
                    }
                    if programType != .sonstige {
                        Text(programType.programDescription)
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                } header: {
                    Text("Förderprogramm auswählen")
                }
                .onChange(of: programType) { _, newType in
                    guard editing == nil else { return }
                    if !newType.defaultProvider.isEmpty { provider = newType.defaultProvider }
                    if newType.defaultMaxAmount > 0 { maxAmountStr = "\(newType.defaultMaxAmount)" }
                    if newType.defaultGrantRate > 0 { manualGrantRateStr = "\(newType.defaultGrantRate)" }
                    if name.isEmpty { name = newType.displayName }
                }

                Section("Details") {
                    TextField("Name", text: $name)
                    TextField("Anbieter (KfW, BAFA …)", text: $provider)
                    Picker("Status", selection: $status) {
                        Text("Geplant").tag("geplant")
                        Text("Beantragt").tag("beantragt")
                        Text("Bewilligt").tag("bewilligt")
                        Text("Ausgezahlt").tag("ausgezahlt")
                        Text("Abgelehnt").tag("abgelehnt")
                    }
                }

                Section("Betrag & Fristen") {
                    HStack {
                        Text(programType == .kfwKredit261 ? "Kreditbetrag (€)" : "Förderfähige Kosten (€)")
                        Spacer()
                        TextField("z. B. 30000", text: $maxAmountStr)
                            .multilineTextAlignment(.trailing)
                            .decimalOnly($maxAmountStr)
                    }
                    if !programType.usesBEGBoni {
                        HStack {
                            Text(programType == .kfwKredit261 ? "Tilgungszuschuss (%)" : "Fördersatz (%)")
                            Spacer()
                            TextField("z. B. 45", text: $manualGrantRateStr)
                                .multilineTextAlignment(.trailing)
                                .integerOnly($manualGrantRateStr)
                        }
                    }
                    DatePicker("Antragsfrist", selection: $deadline, displayedComponents: .date)
                    Toggle("Dokumentenfrist eintragen", isOn: $hasDocDeadline)
                    if hasDocDeadline {
                        DatePicker("Alle Dokumente bis", selection: $documentDeadline, displayedComponents: .date)
                    }
                }

                if programType.usesBEGBoni {
                    Section {
                        Toggle(isOn: $kfwG) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Grundförderung +30 %").font(.subheadline.bold())
                                Text("Neueinbau klimafreundliche Heizung (Wärmepumpe, Biomasse, Wärmenetz)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Toggle(isOn: $kfwK) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Klimageschwindigkeitsbonus +16 %").font(.subheadline.bold())
                                Text("Ersatz Öl-/Kohle-/Gas- oder alter Heizung. Sinkt ab 01.02.2027 alle 6 Monate um 4 %.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Picker("Einkommensbonus", selection: $einkommensTier) {
                            Text("Kein Einkommensbonus").tag(0)
                            Text("+10 % — Einkommen ≤ 50.000 €").tag(1)
                            Text("+30 % — Einkommen ≤ 40.000 €").tag(2)
                            Text("+40 % — Einkommen ≤ 30.000 €").tag(3)
                        }
                        Text("Familien mit mind. 1 minderjährigem Kind: anzusetzendes Einkommen −10.000 €.")
                            .font(.caption).foregroundStyle(.secondary)
                    } header: {
                        Text("BEG EM Boni – neu ab 21.07.2026 (kombinierbar)")
                    } footer: {
                        Text("Förderhöchstbetrag: 28.000 € / erste Wohneinheit (sinkt ab 01.02.2027 halbjährlich um 750 €). Effizienz- und Emissionsbonus entfallen.")
                    }
                }

                if foerdersatz > 0 || estimatedRefund > 0 {
                    Section("Berechnung") {
                        HStack {
                            Text(programType == .kfwKredit261 ? "Tilgungszuschuss" : "Gesamt-Fördersatz")
                            Spacer()
                            Text("\(foerdersatz) %")
                                .font(.headline)
                                .foregroundStyle(BaumioTheme.success)
                        }
                        if estimatedRefund > 0 {
                            HStack {
                                Text(programType == .kfwKredit261 ? "Max. Tilgungszuschuss" : "Voraussichtliche Förderung")
                                Spacer()
                                Text(estimatedRefund.euroString)
                                    .font(.title3.bold())
                                    .foregroundStyle(BaumioTheme.success)
                            }
                            if programType.usesBEGBoni {
                                Text("Förderhöchstbetrag beachten: max. 28.000 € / erste WE.")
                                    .font(.caption).foregroundStyle(BaumioTheme.secondaryText)
                            }
                        }
                    }
                }

                if programType == .heizungsfoerderungBEG {
                    Section("Pflichtdokumente BEG EM") {
                        Label("Grundbuchauszug oder Eigentümernachweis", systemImage: "doc.text")
                        Label("Meldebescheinigung (Selbstnutzer)", systemImage: "doc.text")
                        Label("Bestätigung Energieeffizienz-Experte (BEG)", systemImage: "doc.text")
                        Label("Kostenvoranschläge / Schlussrechnungen", systemImage: "doc.text")
                    }
                    .font(.footnote)
                } else if programType == .kfwKredit261 {
                    Section("Hinweis KfW 261") {
                        Text("Der Tilgungszuschuss richtet sich nach der Effizienzhaus-Stufe (EH 40, 55, 70, 85). Ab 21.07.2026: Tilgungszuschüsse pauschal um 10 % reduziert. Förderhöchstbetrag: 150.000 € / WE. Energieberater (BEG) ist Pflicht.")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                } else if programType == .kfwZuschuss455 {
                    Section("Förderfähige Maßnahmen KfW 455") {
                        Label("Wärmedämmung Fassade / Dach / Keller", systemImage: "house")
                        Label("Neue Fenster und Außentüren", systemImage: "window.horizontal")
                        Label("Heizungsoptimierung", systemImage: "flame")
                        Label("Sommerlicher Wärmeschutz", systemImage: "sun.max")
                    }
                    .font(.footnote)
                }

                Section("Notizen") {
                    TextField("Notizen (optional)", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }

                if let error = errorMessage {
                    Section { Text(error).foregroundStyle(BaumioTheme.danger) }
                }

                if editing != nil {
                    Section {
                        Button("Förderung löschen", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    }
                }
            }
            .navigationTitle(editing == nil ? "Förderung anlegen" : "Förderung bearbeiten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Speichert …" : "Speichern") { Task { await save() } }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving || model.selectedProject == nil)
                }
            }
        }
        .baumioBackground()
        .onAppear { prefill() }
        .deleteConfirmation("Förderung löschen?", isPresented: $showingDeleteConfirmation, message: "\(editing?.name ?? "Diese Förderung") wird unwiderruflich gelöscht.") {
            guard let item = editing else { return }
            Task {
                do {
                    try await model.deleteFunding(item)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func prefill() {
        guard let item = editing else { return }
        programType = item.programType
        name = item.name
        provider = item.provider.isEmpty ? item.programType.defaultProvider : item.provider
        maxAmountStr = item.maxAmount > 0 ? "\(item.maxAmount)" : ""
        if let r = item.manualGrantRate { manualGrantRateStr = "\(r)" }
        status = item.status.lowercased()
        if let d = item.deadline { deadline = d }
        if let dd = item.documentDeadline { documentDeadline = dd; hasDocDeadline = true }
        kfwG = item.kfwGrundfoerderung
        kfwK = item.kfwKlimabonus
        // Einkommensbonus-Tier aus 2-Bit dekodieren (E=kfwEinkommensbonus, F=kfwEffizienzbonus)
        einkommensTier = item.kfwEinkommensbonus && item.kfwEffizienzbonus ? 3
                       : item.kfwEinkommensbonus ? 2
                       : item.kfwEffizienzbonus  ? 1 : 0
        notes = item.notes
    }

    private func save() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        let useProvider = provider.isEmpty ? programType.defaultProvider : provider
        do {
            // Einkommensbonus-Tier in 2 Bits kodieren
            let encE = einkommensTier == 2 || einkommensTier == 3
            let encF = einkommensTier == 1 || einkommensTier == 3
            if let item = editing {
                try await model.updateFunding(item, name: name, provider: useProvider, maxAmount: maxAmount,
                                              status: status, deadline: deadline,
                                              documentDeadline: hasDocDeadline ? documentDeadline : nil,
                                              kfwG: kfwG, kfwK: kfwK, kfwE: encE, kfwF: encF,
                                              notes: notes, programType: programType, manualGrantRate: manualGrantRate)
            } else {
                try await model.createFunding(name: name, provider: useProvider, maxAmount: maxAmount,
                                              status: status, deadline: deadline,
                                              documentDeadline: hasDocDeadline ? documentDeadline : nil,
                                              kfwG: kfwG, kfwK: kfwK, kfwE: encE, kfwF: encF,
                                              notes: notes, programType: programType, manualGrantRate: manualGrantRate)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct TaxesView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var exportSheet: ShareableURL?
    @State private var isExportingTax = false

    private var taxRelevantCosts: [CostItem] { model.costs.filter { $0.taxRelevantAmount > 0 } }
    private var materialCosts: [CostItem] { model.costs.filter { $0.category.lowercased() == "material" } }
    private var taxRelevantSum: Decimal { taxRelevantCosts.reduce(0) { $0 + $1.taxRelevantAmount } }

    var body: some View {
        ScreenScaffold(title: "§35a EStG Steuerexport", subtitle: "Handwerkerleistungen für die Steuererklärung") {
            AdaptiveGrid(minimum: 170) {
                DashboardMetricCard(title: "Arbeitskosten", value: taxRelevantSum.euroString, subtitle: "§35a-relevant", systemImage: "wrench.and.screwdriver", tint: BaumioTheme.success)
                DashboardMetricCard(title: "Positionen", value: "\(taxRelevantCosts.count)", subtitle: "inkl. Rechnungsaufteilung", systemImage: "list.bullet")
            }

            SecondaryButton(title: "Als PDF exportieren", systemImage: "square.and.arrow.up", isLoading: isExportingTax) {
                runWithProgress($isExportingTax) {
                    if let url = PDFExporter.export(TaxPDFPage(laborCosts: taxRelevantCosts, materialCosts: materialCosts, projectName: model.selectedProject?.name ?? "Projekt", exportDate: Date()), fileName: "35a-Steuerexport.pdf") {
                        exportSheet = ShareableURL(url: url)
                    }
                }
            }
            .disabled(taxRelevantCosts.isEmpty)

            if taxRelevantCosts.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Keine Arbeitskosten erfasst",
                    message: "Erfasse Kosten mit Kategorie Lohn oder erfasse Handwerkerrechnungen mit Arbeits-/Fahrt-/Maschinenkosten.",
                    systemImage: "wrench.and.screwdriver"
                )
            } else {
                ForEach(taxRelevantCosts) { cost in
                    BaumioCard {
                        HStack {
                            ItemLine(icon: "wrench.and.screwdriver", title: cost.title, subtitle: cost.trade.isEmpty ? "Arbeitskosten" : cost.trade, tint: BaumioTheme.success)
                            Spacer()
                            Text(cost.taxRelevantAmount.euroString).font(.headline).foregroundStyle(BaumioTheme.primaryText)
                        }
                    }
                }
            }

            BaumioCard {
                Text("Hinweis: Baumio bietet keine Steuerberatung. Nach §35a EStG sind i. d. R. Arbeits-, Fahrt- und Maschinenkosten (nicht Material) begünstigt. Bitte mit dem Steuerberater abstimmen.")
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.warning)
            }
        }
        .sheet(item: $exportSheet) { shareable in
            ShareSheet(items: [shareable.url])
        }
    }
}

struct ReviewsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingEditor = false
    @State private var editingReview: ReviewItem?
    @State private var deletingReview: ReviewItem?

    var body: some View {
        ListScreen(title: "Bewertungen", subtitle: "Handwerker bewerten und Weiterempfehlung festhalten") {
            PrimaryButton(title: "Bewertung anlegen", systemImage: "plus", action: { showingEditor = true })

            if model.reviews.isEmpty {
                EmptyStateView(isLoading: model.isLoadingData, 
                    title: "Noch keine Bewertungen",
                    message: model.trades.isEmpty ? "Lege zuerst eine Firma an, um sie bewerten zu können." : "Bewerte deine Handwerker nach Qualität, Pünktlichkeit, Kommunikation und Preis-Leistung.",
                    systemImage: "star"
                )
            } else {
                ForEach(model.reviews) { review in
                    BaumioCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                ItemLine(icon: "star", title: review.company, subtitle: review.trade, tint: BaumioTheme.accent)
                                Spacer()
                                StarRating(value: review.stars)
                                Menu {
                                    Button("Bearbeiten") { editingReview = review }
                                    Button("Löschen", role: .destructive) {
                                        deletingReview = review
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(BaumioTheme.secondaryText).font(.title3).frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("Bewertung bearbeiten oder löschen")
                            }
                            if !review.notes.isEmpty {
                                Text(review.notes).foregroundStyle(BaumioTheme.secondaryText)
                            }
                            StatusBadge(title: review.recommended ? "Weiterempfehlung" : "Keine Empfehlung", color: review.recommended ? BaumioTheme.success : BaumioTheme.warning)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            ReviewEditorView(model: model)
        }
        .sheet(item: $editingReview) { review in
            ReviewEditorView(model: model, editing: review)
        }
        .deleteConfirmation("Bewertung löschen?", item: $deletingReview, message: { r in "Die Bewertung von \(r.company) wird unwiderruflich gelöscht." }) { r in
            model.handle { try await model.deleteReview(r) }
        }
    }
}

struct ReviewEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    var editing: ReviewItem? = nil
    @State private var tradeID: UUID?
    @State private var quality = 5
    @State private var punctuality = 5
    @State private var communication = 5
    @State private var pricePerformance = 5
    @State private var recommended = true
    @State private var notes = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var selectedTrade: Trade? {
        model.trades.first { $0.id == tradeID }
    }

    var body: some View {
        NavigationStack {
            Form {
                if editing != nil {
                    Section("Gewerk") {
                        Text(editing?.trade ?? "").foregroundStyle(BaumioTheme.secondaryText)
                    }
                } else if model.trades.isEmpty {
                    Text("Bitte lege zuerst eine Firma an.")
                        .foregroundStyle(BaumioTheme.warning)
                } else {
                    Section("Gewerk") {
                        Picker("Handwerker", selection: $tradeID) {
                            ForEach(model.trades) { trade in
                                Text(trade.company.isEmpty ? trade.name : "\(trade.name) · \(trade.company)").tag(Optional(trade.id))
                            }
                        }
                    }
                }

                Section("Bewertung (1–5)") {
                    Stepper("Qualität: \(quality)", value: $quality, in: 1...5)
                    Stepper("Pünktlichkeit: \(punctuality)", value: $punctuality, in: 1...5)
                    Stepper("Kommunikation: \(communication)", value: $communication, in: 1...5)
                    Stepper("Preis-Leistung: \(pricePerformance)", value: $pricePerformance, in: 1...5)
                    Toggle("Weiterempfehlung", isOn: $recommended)
                }
                Section("Notizen") {
                    TextField("Notizen", text: $notes, axis: .vertical).lineLimit(3...6)
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(BaumioTheme.warning)
                }
            }
            .navigationTitle(editing == nil ? "Bewertung" : "Bewertung bearbeiten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Speichert …" : "Speichern") {
                        Task { await save() }
                    }
                    .disabled((editing == nil && selectedTrade == nil) || isSaving)
                }
            }
            .onAppear {
                if let review = editing {
                    quality = review.quality > 0 ? review.quality : review.stars
                    punctuality = review.punctuality > 0 ? review.punctuality : review.stars
                    communication = review.communication > 0 ? review.communication : review.stars
                    pricePerformance = review.pricePerformance > 0 ? review.pricePerformance : review.stars
                    recommended = review.recommended
                    notes = review.notes
                } else if tradeID == nil {
                    tradeID = model.trades.first?.id
                }
            }
        }
        .baumioBackground()
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            if let review = editing {
                try await model.updateReview(review, quality: quality, punctuality: punctuality, communication: communication, pricePerformance: pricePerformance, recommended: recommended, notes: notes)
            } else {
                guard let trade = selectedTrade else { return }
                try await model.createReview(trade: trade, quality: quality, punctuality: punctuality, communication: communication, pricePerformance: pricePerformance, recommended: recommended, notes: notes)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Links zu Nutzungsbedingungen und Datenschutz – müssen im Kaufprozess erreichbar sein.
private struct LegalLinksRow: View {
    var body: some View {
        HStack(spacing: 16) {
            if let terms = URL(string: "https://www.baumio.eu/agb") {
                Link("Nutzungsbedingungen", destination: terms)
            }
            if let privacy = URL(string: "https://www.baumio.eu/datenschutz") {
                Link("Datenschutz", destination: privacy)
            }
        }
        .font(.footnote)
        .foregroundStyle(BaumioTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Zeigt Fehler und Hinweise des Kaufvorgangs (z. B. „Abo wiederhergestellt“).
private struct StoreMessages: View {
    var store: StoreManager

    var body: some View {
        if let error = store.purchaseError {
            Text(error)
                .font(.footnote)
                .foregroundStyle(BaumioTheme.warning)
        } else if let info = store.infoMessage {
            Text(info)
                .font(.footnote)
                .foregroundStyle(BaumioTheme.success)
        }
    }
}

struct PricingView: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.openURL) private var openURL
    @State private var showingManageSubscriptions = false

    private var subtitle: String {
        if model.isBusiness { return "Baumio Business ist aktiv" }
        if model.isPro { return "Baumio Pro ist aktiv" }
        return "\(model.store.trialTitle), danach \(model.store.proDisplayPrice)/Monat"
    }

    /// Preise und Testzeitraum kommen aus StoreKit – die statischen Texte in `DemoData` dienen nur als Fallback.
    private func displayedPlan(_ plan: PricingPlan) -> PricingPlan {
        guard plan.planType == "pro" else { return plan }
        var copy = plan
        copy.price = "\(model.store.proDisplayPrice) / Monat"
        copy.subtitle = "\(model.store.trialTitle), danach monatlich kündbar über Apple-Abos."
        copy.buttonTitle = model.store.trialTitle
        return copy
    }

    var body: some View {
        ScreenScaffold(title: "Abo", subtitle: subtitle) {
            if model.isBusiness {
                BaumioCard {
                    HStack {
                        Label("Baumio Business ist aktiv", systemImage: "building.2.fill")
                            .font(.headline)
                            .foregroundStyle(BaumioTheme.primaryText)
                        Spacer()
                        StatusBadge(title: "Business", color: BaumioTheme.accent)
                    }
                }
            } else if model.isPro {
                BaumioCard {
                    HStack {
                        Label("Baumio Pro ist aktiv", systemImage: "crown.fill")
                            .font(.headline)
                            .foregroundStyle(BaumioTheme.primaryText)
                        Spacer()
                        StatusBadge(title: "Pro", color: BaumioTheme.success)
                    }
                }
            }

            AdaptiveGrid(minimum: 280) {
                ForEach(model.pricingPlans.filter { $0.planType != "business" }, id: \.name) { plan in
                    PricingCard(plan: displayedPlan(plan)) {
                        model.choosePlan(plan)
                    }
                }
            }

            StoreMessages(store: model.store)

            SecondaryButton(title: "Käufe wiederherstellen", systemImage: "arrow.clockwise") {
                Task { await model.restorePurchases() }
            }

            SecondaryButton(title: "Abo verwalten", systemImage: "gearshape") {
                showingManageSubscriptions = true
            }

            LegalLinksRow()

            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Apple-Hinweis")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Abos werden in der iOS-App ausschließlich über Apple In-App-Käufe (StoreKit 2) abgeschlossen. Die Abrechnung läuft über deinen Apple-Account, das Abo verlängert sich automatisch und ist jederzeit über die Apple-Abo-Einstellungen kündbar.")
                        .font(.footnote)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
        }
        .manageSubscriptionsSheet(isPresented: $showingManageSubscriptions)
    }
}

struct PaywallView: View {
    @Bindable var model: BaumioAppViewModel
    var lockedSection: BaumioSection? = nil
    @State private var showingPurchaseError = false

    private var isButtonBusy: Bool {
        model.store.isPurchasing || model.store.isLoadingProducts
    }

    var body: some View {
        ScreenScaffold(title: lockedSection?.rawValue ?? "Baumio Pro", subtitle: lockedSection == nil ? nil : "Diese Funktion ist Teil von Baumio Pro") {

            if let lockedSection {
                BaumioCard {
                    HStack(spacing: 12) {
                        Image(systemName: "lock.fill")
                            .font(.title3)
                            .foregroundStyle(BaumioTheme.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(lockedSection.rawValue) ist in Baumio Pro enthalten")
                                .font(.headline)
                                .foregroundStyle(BaumioTheme.primaryText)
                            Text("\(model.store.trialTitle) – dann \(model.store.proDisplayPrice)/Monat")
                                .font(.subheadline)
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                    }
                }
            }

            BaumioCard {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Label("Baumio Pro", systemImage: "crown.fill")
                            .font(.title2.bold())
                            .foregroundStyle(BaumioTheme.primaryText)
                        Spacer()
                        StatusBadge(title: model.store.trialBadge, color: BaumioTheme.success)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        if model.store.isLoadingProducts {
                            ProgressView()
                                .frame(height: 40)
                        } else {
                            Text(model.store.proDisplayPrice)
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .foregroundStyle(BaumioTheme.accent)
                        }
                        Text("pro Monat · monatlich kündbar")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        FeatureRow(title: "§35a: Bis zu 1.200 € Steuern sparen – mit einem Klick")
                        FeatureRow(title: "KfW 261 / 455 & BAFA BEG EM: Förderungen bis 28.000 € nicht verpassen")
                        FeatureRow(title: "Unbegrenzt Mängel (Berliner Standard) + PDF & Grundriss")
                        FeatureRow(title: "Bauzeitenplan als PDF – für Architekten & Ämter")
                        FeatureRow(title: "Angebots-Vergleich – günstigsten Handwerker finden")
                        FeatureRow(title: "Handwerker bewerten & Übergabeprotokoll")
                        FeatureRow(title: "KI-gestützte Rechnungs- & Angebotserkennung")
                        FeatureRow(title: "Unbegrenzte Projekte & Gewerke · 5 GB Speicher")
                    }

                    PrimaryButton(
                        title: model.store.isPurchasing ? "Wird verarbeitet …" : (model.store.isLoadingProducts ? "Laden …" : model.store.trialTitle),
                        systemImage: "crown.fill"
                    ) {
                        Task {
                            await model.purchasePro()
                            if model.store.purchaseError != nil {
                                showingPurchaseError = true
                            }
                        }
                    }
                    .disabled(isButtonBusy)
                    .opacity(isButtonBusy ? 0.6 : 1)

                    SecondaryButton(title: "Käufe wiederherstellen", systemImage: "arrow.clockwise") {
                        Task { await model.restorePurchases() }
                    }
                    .disabled(isButtonBusy)

                    if let info = model.store.infoMessage {
                        Text(info)
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.success)
                    }

                    LegalLinksRow()

                    Text("Abrechnung über deinen Apple-Account. Das Abo verlängert sich automatisch, sofern es nicht 24 Stunden vor Ablauf gekündigt wird. Verwaltung und Kündigung über die Apple-Abo-Einstellungen.")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
        }
        .alert("Kauf nicht möglich", isPresented: $showingPurchaseError) {
            Button("OK") { model.store.purchaseError = nil; showingPurchaseError = false }
        } message: {
            Text(model.store.purchaseError ?? "Unbekannter Fehler")
        }
        .task {
            if model.store.products.isEmpty {
                await model.store.loadProducts()
            }
        }
    }
}

struct TabCustomizationView: View {
    @Bindable var model: BaumioAppViewModel
    @AppStorage("customTabSections") private var tabString = "Projekte,Termine"
    @Environment(\.dismiss) private var dismiss

    private static let pinnableOrder: [BaumioSection] = [
        .projects, .trades, .schedule, .diary, .tasks,
        .materials, .timeTracking, .handover, .documents, .costs,
        .offers, .defects, .funding, .taxes, .reviews
    ]

    private var pinned: [BaumioSection] {
        TabBarLayout.storedSlots(from: tabString)
            .filter { Self.pinnableOrder.contains($0) }
    }

    private var available: [BaumioSection] {
        Self.pinnableOrder.filter { !pinned.contains($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(pinned) { section in
                        row(section, isPinned: true)
                    }
                    .onMove { source, dest in
                        var arr = pinned
                        arr.move(fromOffsets: source, toOffset: dest)
                        save(arr)
                    }
                } header: {
                    HStack {
                        Text("In der Tab-Leiste (\(pinned.count)/\(TabBarLayout.slotCount))")
                        Spacer()
                        Text("Halten zum Sortieren")
                            .font(.caption2)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                } footer: {
                    Text("Die Leiste lautet: Start, Platz 1, Neu erfassen (+), Platz 2, Mehr. Tippe auf einen Bereich, um ihn hinzuzufügen oder zu entfernen.")
                        .font(.caption)
                }

                Section("Verfügbar") {
                    ForEach(available) { section in
                        row(section, isPinned: false)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BaumioTheme.background)
            .navigationTitle("Tab-Leiste anpassen")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .appAppearance()
    }

    private func row(_ section: BaumioSection, isPinned: Bool) -> some View {
        Button {
            toggle(section)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: section.systemImage)
                    .frame(width: 22)
                    .foregroundStyle(isPinned ? BaumioTheme.accent : BaumioTheme.secondaryText)
                Text(section.rawValue)
                    .foregroundStyle(BaumioTheme.primaryText)
                Spacer()
                if section.requiresPro && !model.isPro {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                Image(systemName: isPinned ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundStyle(isPinned ? BaumioTheme.accent : BaumioTheme.secondaryText)
                    .font(.title3)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isPinned && pinned.count >= TabBarLayout.slotCount)
        .opacity(!isPinned && pinned.count >= TabBarLayout.slotCount ? 0.4 : 1)
    }

    private func toggle(_ section: BaumioSection) {
        var arr = pinned
        if let idx = arr.firstIndex(of: section) {
            guard arr.count > 1 else { return } // mindestens 1 Tab behalten
            arr.remove(at: idx)
        } else {
            guard arr.count < TabBarLayout.slotCount else { return }
            arr.append(section)
        }
        save(arr)
    }

    private func save(_ sections: [BaumioSection]) {
        tabString = sections.map(\.rawValue).joined(separator: ",")
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    helpSection("Erste Schritte", entries: [
                        ("house.fill", "Dashboard", "Auf einen Blick: Fortschritt, Kostenübersicht, nächste Termine, offene Aufgaben und Mängel deines Bauprojekts."),
                        ("folder.badge.plus", "Projekt anlegen", "Beim ersten Start führt dich der Einrichtungs-Assistent durch Name, Adresse, Budget und Zeitraum – in drei kurzen Schritten."),
                        ("building.2.crop.circle", "Projektwechsel", "Oben im Dashboard zwischen mehreren Projekten wechseln. Neue Projekte legst du unter „Projekte“ an.")
                    ])

                    helpSection("Baustelle & Planung", entries: [
                        ("calendar", "Termine", "Plane und verwalte alle Bau-Termine. Termine können mit Gewerken verknüpft werden."),
                        ("checkmark.square", "Aufgaben", "To-Do-Liste für die Baustelle. Aufgaben erhalten eine Priorität und ein Fälligkeitsdatum."),
                        ("book.closed", "Bautagebuch", "Tägliche Einträge mit Wetter, Temperatur, Fotos und Notizen. Das Wetter wird automatisch vom aktuellen Standort abgerufen."),
                        ("shippingbox", "Materialien", "Verwalte Bestellungen, Lieferungen und Lagerbestand deiner Baumaterialien."),
                        ("clock", "Zeiterfassung", "Erfasse Arbeitszeiten mit Kategorie, Datum und Dauer – oder per Stoppuhr.")
                    ])

                    helpSection("Finanzen & Kosten", entries: [
                        ("eurosign.circle", "Kosten & Budget", "Buche Ausgaben, ordne sie einer Firma zu und verfolge dein Budget. Die Budget-Ampel unter „Kosten“ zeigt sofort, ob du im grünen Bereich bist."),
                        ("doc.text.magnifyingglass", "Angebote", "Speichere und vergleiche Angebote von Handwerkern. Akzeptierte Angebote fließen automatisch in die Kosten ein."),
                        ("building.columns", "Förderungen", "Behalte den Überblick über beantragte Förderungen und deren Status (KfW, BAFA u. a.)."),
                        ("percent", "Steuern", "Exportiere §35a-relevante Arbeitskosten als PDF für die Steuererklärung.")
                    ])

                    helpSection("Qualität & Abnahme", entries: [
                        ("exclamationmark.triangle", "Mängel", "Dokumentiere Baumängel mit Fotos, Gewerk, Verantwortlichem und Fristdatum. Mit dem Quick-Complete-Button schnell als 'Behoben' markieren. Gratis: 3 Mängel pro Projekt. Pro: unbegrenzt, mit PDF-Export und Grundriss."),
                        ("map", "Grundriss-Pin", "Lade einen Grundriss hoch und verorte Mängel direkt als Pin auf dem Plan. Tippe im Mängel-Bereich auf 'Grundriss', dann auf einen Mangel."),
                        ("checkmark.seal", "Übergabe & Abnahme", "Erstelle eine strukturierte Abnahme-Checkliste. Wenn alle Punkte abgehakt sind, unterschreiben beide Parteien digital – das Protokoll wird gesperrt und erhält einen Zeitstempel."),
                        ("signature", "Beidseitige Unterschrift", "Beim Finalisieren unterschreibt zuerst der Bauherr, dann der Handwerker. Danach ist das Protokoll unveränderlich."),
                        ("star.bubble", "Bewertungen", "Bewerte Handwerker nach Abschluss der Arbeiten – hilfreich für künftige Projekte.")
                    ])

                    helpSection("Gewerke & Dokumente", entries: [
                        ("wrench.and.screwdriver", "Gewerke & Firmen", "Verwalte alle beteiligten Firmen und Kontakte. Kontakte können direkt aus dem iPhone-Adressbuch importiert werden."),
                        ("folder", "Dokumente", "Lade Pläne, Verträge und Bescheide hoch. Dokumente werden nach Kategorie sortiert und privat gespeichert.")
                    ])

                    helpSection("KI-Plan importieren", entries: [
                        ("sparkles", "In 3 Schritten", "1. Plane dein Vorhaben mit ChatGPT, Claude oder einer anderen KI. 2. Schick deiner KI den Vorbereitungs-Prompt (in der App unter „KI-Plan importieren“ mit „Text kopieren“): Projekt, Arbeitsschritte mit Gewerk, wer ausführt (Handwerker oder Eigenleistung), Dauer in Arbeitstagen und Abhängigkeiten, Kosten in Euro, Material mit Menge und Einzelpreis, To-dos und offene Fragen. 3. Antwort einfügen, prüfen (jeden Eintrag an/aus, Eigenleistung je Gewerk, Startdatum) und übernehmen."),
                        ("square.stack.3d.up", "Was landet wo?", "Arbeitsschritte → Bauzeitplan (Arbeitstage, Abhängigkeiten), Gewerke → Firmen/Gewerke, Bauabschnitte → Bauphasen, Lohn/Pauschalen → Kosten, Produkte → Material, To-dos → Aufgaben, offene Fragen auf Wunsch → „Klären: …“-Aufgaben."),
                        ("lightbulb", "Tipps & Eigenleistung", "Dauer in Arbeitstagen angeben, sonst schätzt die KI. Abhängigkeiten ausdrücklich nennen, sonst gilt die Listenreihenfolge. Material nicht zusätzlich als Kosten aufführen. Eigenleistung setzen: Baumio legt „Eigenleistung“ mit dem Gewerk als Typ an und markiert Lohnkosten bei Eigenleistung."),
                        ("arrow.triangle.2.circlepath", "Plan überarbeitet? Aktualisieren", "Hast du den Plan mit deiner KI weiterentwickelt, lass dir den kompletten neuen Stand geben und importiere ihn ins selbe Projekt. Baumio gleicht mit dem früheren Import ab: Neues wird ergänzt, Geändertes (z. B. Dauer, Menge, Betrag) zeigt alt → neu und wird aktualisiert, Einträge, die nicht mehr im Plan stehen, werden nur gelöscht, wenn du sie anhakst. Erledigte Aufgaben und Termine, bezahlte Kosten, bestelltes Material und bereits begonnene Termine bleiben immer unverändert (🔒). Hast du einen Eintrag nach dem Import selbst geändert, bleibt deine Version, außer du hakst die Änderung an."),
                        ("arrow.uturn.backward", "Import rückgängig machen", "Hat ein Import nicht gepasst, wähle im KI-Import dasselbe Projekt und tippe auf „Letzten Import rückgängig machen“. Neu angelegte Termine, Kosten, Material und Aufgaben werden entfernt; was beim Aktualisieren geändert oder gelöscht wurde, kommt in den vorherigen Stand zurück. Es geht immer nur der letzte Import eines Projekts. Was du inzwischen erledigt, bezahlt, bestellt oder selbst geändert hast, bleibt erhalten."),
                        ("lock.shield", "Limits & Datenschutz", "Free: 3 KI-Importe pro Woche, 1 Projekt, 5 Gewerke pro Projekt. Pro: unbegrenzt. Der Text wird nur zur Auswertung an den KI-Dienst übermittelt und nicht gespeichert."),
                    ])

                    helpSection("Bauplan-Check", entries: [
                        ("magnifyingglass", "Was wird geprüft?", "Warte- und Trocknungszeiten (z. B. Estrich bis zur Belegreife), Reihenfolge (z. B. Rohinstallation vor Beplankung) und fehlende Pflichtschritte (z. B. CM-Messung, Druckprobe). Mit Pro zusätzlich: plausible Dauer und auffällige Lohnkosten. Rückbau/Abbruch wie „Rückbau Fliesen“ gilt nicht als neue Arbeit."),
                        ("crown", "Free vs. Pro", "Free prüft Wartezeiten, Reihenfolge und fehlende Schritte. Pro prüft zusätzlich Dauer und Kosten und zeigt den Bauplan-Check als Karte im Bauzeitplan (Termine & Zeitstrahl)."),
                        ("eurosign.circle", "Kosten (Pro)", "Das Preisniveau deiner Region stellst du unter Projekt bearbeiten → Preisniveau deiner Region ein (ländlich −15 %, Großstadt +15 %, teurer Ballungsraum +30 %)."),
                        ("info.circle", "Richtwerte = Orientierung", "Die Richtwerte dienen nur der Orientierung und ersetzen keine Fachplanung, Statik oder Herstellervorgaben. Herstellerangaben und Messungen vor Ort haben Vorrang. Der Check ist rein lesend."),
                    ])

                    helpSection("App anpassen", entries: [
                        ("square.grid.2x2", "Tab-Leiste anpassen", "Wähle frei, welche 2 Bereiche neben Start und dem Plus-Button unten erscheinen. Alle anderen sind über 'Mehr' erreichbar."),
                        ("crown", "Baumio Pro", "Schaltet PDF-Export, Förderungs-Tracker, Steuer-Übersicht, Mängel, Angebotsvergleich und mehr frei. Monatliches Abo, jederzeit über die Apple-Abo-Einstellungen kündbar.")
                    ])
                }
                .padding(16)
                .frame(maxWidth: horizontalSizeClass == .regular ? 720 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Hilfe & Handbuch")
            .navigationBarTitleDisplayMode(.large)
            .scrollContentBackground(.hidden)
            .background(BaumioTheme.background)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                        .foregroundStyle(BaumioTheme.accent)
                }
            }
        }
    }

    @ViewBuilder
    private func helpSection(_ title: String, entries: [(String, String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(BaumioTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            BaumioCard {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        if index > 0 {
                            Divider().padding(.leading, 44)
                        }
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: entry.0)
                                .font(.body)
                                .foregroundStyle(BaumioTheme.accent)
                                .frame(width: 28, alignment: .center)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.1)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text(entry.2)
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                }
            }
        }
    }
}

struct SettingsView: View {
    @Bindable var model: BaumioAppViewModel
    @State private var showingDeleteConfirm = false
    @State private var showingProfileEditor = false
    @State private var showingMembers = false
    @State private var showingTeamOverview = false
    @State private var showingTabCustomizer = false
    @State private var showingHelp = false
    @State private var showingRevokeAIConsent = false
    @State private var showingRevokeKIPruefung = false
    @State private var dsgvoExport: ShareableURL?
    @AppStorage("appearanceMode") private var appearanceRaw = AppearanceMode.dark.rawValue
    @Environment(\.requestReview) private var requestReview
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let privacyURL = URL(string: "https://www.baumio.eu/datenschutz")
    private let termsURL = URL(string: "https://www.baumio.eu/agb")
    private let imprintURL = URL(string: "https://www.baumio.eu/impressum")

    var body: some View {
        ScreenScaffold(title: "Einstellungen", subtitle: "Profil, Datenschutz, Sprache und Account") {
            Button {
                showingProfileEditor = true
            } label: {
                SettingsRow(
                    icon: "person.crop.circle",
                    title: "Profil",
                    subtitle: model.displayName.isEmpty ? model.profileEmail : "\(model.displayName) · \(model.profileEmail)"
                )
            }
            .buttonStyle(.plain)

            SettingsRow(icon: "globe", title: "Sprache", subtitle: "Deutsch")
            BaumioCard {
                VStack(alignment: .leading, spacing: 10) {
                    ItemLine(icon: "moon.fill", title: "Darstellung", subtitle: "Dunkel, hell oder wie das Gerät", tint: BaumioTheme.accent)
                    Picker("Darstellung", selection: $appearanceRaw) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if horizontalSizeClass == .compact {
                Button {
                    showingTabCustomizer = true
                } label: {
                    SettingsRow(icon: "square.grid.2x2", title: "Tab-Leiste anpassen", subtitle: "Wähle, welche Bereiche unten erscheinen")
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showingTabCustomizer) {
                    TabCustomizationView(model: model)
                }
            }

            Button {
                model.handle { try await model.loadProjectMembers() }
                showingMembers = true
            } label: {
                HStack {
                    SettingsRow(
                        icon: "person.2",
                        title: "Projektmitglieder",
                        subtitle: model.projectMembers.isEmpty ? "Personen zum Projekt einladen" : "\(model.projectMembers.count) Mitglied\(model.projectMembers.count == 1 ? "" : "er")"
                    )
                    if !model.pendingInvites.isEmpty {
                        Text("\(model.pendingInvites.count)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(BaumioTheme.danger)
                            .clipShape(Capsule())
                    }
                }
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingMembers) {
                MembersView(model: model)
            }

            if model.isBusiness {
                Button {
                    model.handle { try await model.loadAllTeamMembers() }
                    showingTeamOverview = true
                } label: {
                    SettingsRow(icon: "person.3.fill", title: "Team-Übersicht", subtitle: "Alle Mitglieder aller Projekte")
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showingTeamOverview) {
                    TeamOverviewView(model: model)
                }
            }

            Button {
                showingHelp = true
            } label: {
                SettingsRow(icon: "questionmark.circle", title: "Hilfe & Handbuch", subtitle: "Alle Funktionen auf einen Blick erklärt")
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingHelp) {
                HelpView()
            }

            Text("Rechtliches")
                .font(.caption.bold())
                .foregroundStyle(BaumioTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)

            SettingsLinkRow(icon: "hand.raised", title: "Datenschutzerklärung", subtitle: "baumio.eu/datenschutz", url: privacyURL)
            SettingsLinkRow(icon: "doc.text", title: "AGB", subtitle: "baumio.eu/agb", url: termsURL)
            SettingsLinkRow(icon: "building.columns", title: "Impressum", subtitle: "baumio.eu/impressum", url: imprintURL)

            Text("Daten & Benachrichtigungen")
                .font(.caption.bold())
                .foregroundStyle(BaumioTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)

            Button {
                if let url = model.exportDSGVOData() {
                    dsgvoExport = ShareableURL(url: url)
                }
            } label: {
                SettingsRow(icon: "person.text.rectangle", title: "DSGVO-Export", subtitle: "Alle deine Daten als Textdatei exportieren")
            }
            .buttonStyle(.plain)

            if KIPruefungConsentService.shared.isGranted {
                Button {
                    showingRevokeKIPruefung = true
                } label: {
                    SettingsRow(icon: "sparkles", title: "KI-Prüfungen: Zustimmung widerrufen", subtitle: "Angebotsvergleich, Rechnungsabgleich, KfW-Check und Mangel per Foto sperren")
                }
                .buttonStyle(.plain)
                .confirmationDialog("Zustimmung für KI-Prüfungen widerrufen?", isPresented: $showingRevokeKIPruefung, titleVisibility: .visible) {
                    Button("Zustimmung widerrufen", role: .destructive) {
                        KIPruefungConsentService.shared.revoke()
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Die KI-Prüfungen sind danach gesperrt, bis du erneut zustimmst.")
                }
            }

            if AIScanConsentService.shared.isGranted {
                Button {
                    showingRevokeAIConsent = true
                } label: {
                    SettingsRow(icon: "sparkles", title: "KI-Scan-Einwilligung widerrufen", subtitle: "Rechnungen, Angebote und Visitenkarten nicht mehr per KI scannen")
                }
                .buttonStyle(.plain)
                .confirmationDialog("KI-Scan-Einwilligung widerrufen?", isPresented: $showingRevokeAIConsent, titleVisibility: .visible) {
                    Button("Einwilligung widerrufen", role: .destructive) {
                        model.revokeAIScanConsent()
                    }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Der KI-Scan ist danach gesperrt, bis du erneut zustimmst.")
                }
            }

            Button {
                model.scheduleLocalNotifications()
            } label: {
                SettingsRow(icon: "bell.badge", title: "Benachrichtigungen aktivieren", subtitle: "Erinnerungen für Termine, Mängel, Förderungen & Angebote")
            }
            .buttonStyle(.plain)

            if model.notificationPermissionDenied {
                BaumioCard {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.slash").foregroundStyle(BaumioTheme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Benachrichtigungen blockiert")
                                .font(.subheadline.bold())
                                .foregroundStyle(BaumioTheme.primaryText)
                            Text("In den Systemeinstellungen für Baumio aktivieren")
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                        Spacer()
                        Button("Öffnen") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.footnote.bold())
                        .foregroundStyle(BaumioTheme.accent)
                    }
                }
            }

            Button {
                requestReview()
            } label: {
                SettingsRow(icon: "star.bubble", title: "Baumio bewerten", subtitle: "Hilf uns mit einer App Store-Bewertung")
            }
            .buttonStyle(.plain)

            Text("Konto")
                .font(.caption.bold())
                .foregroundStyle(BaumioTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)

            Button {
                model.logout()
            } label: {
                SettingsRow(icon: "arrow.right.square", title: "Abmelden", subtitle: "Von diesem Gerät abmelden")
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                showingDeleteConfirm = true
            } label: {
                BaumioCard {
                    ItemLine(icon: "exclamationmark.triangle.fill", title: "Konto löschen", subtitle: "Konto und alle Daten unwiderruflich löschen", tint: BaumioTheme.danger)
                }
            }
            .buttonStyle(.plain)

        }
        .sheet(isPresented: $showingDeleteConfirm) {
            DeleteAccountSheet(model: model)
        }
        .sheet(isPresented: $showingProfileEditor) {
            ProfileEditorView(model: model)
        }
        .sheet(item: $dsgvoExport) { shareable in
            ShareSheet(items: [shareable.url])
        }
    }
}

/// Bestätigungs-Sheet zum endgültigen Löschen des Kontos (App-Store-Richtlinie 5.1.1(v)).
struct DeleteAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    @State private var confirmation = ""
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var showingManageSubscriptions = false

    private var isConfirmed: Bool {
        confirmation.trimmingCharacters(in: .whitespaces).uppercased() == "LÖSCHEN"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(BaumioTheme.danger)
                        .accessibilityHidden(true)
                    Text("Konto endgültig löschen?")
                        .font(.title2.bold())
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Alle Projekte, Kosten, Mängel, Fotos, Dokumente und dein Profil werden unwiderruflich gelöscht. Das kann nicht rückgängig gemacht werden.")
                        .foregroundStyle(BaumioTheme.primaryText)
                    Text("Ein laufendes Abo musst du separat kündigen, falls es nicht über Stripe/Web läuft (z. B. in den Apple-ID-Einstellungen unter „Abos“).")
                        .font(.subheadline)
                        .foregroundStyle(BaumioTheme.secondaryText)
                    Button("Apple-Abos verwalten") { showingManageSubscriptions = true }
                        .font(.subheadline.bold())
                        .foregroundStyle(BaumioTheme.accent)
                        .manageSubscriptionsSheet(isPresented: $showingManageSubscriptions)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Tippe zur Bestätigung LÖSCHEN ein")
                            .font(.footnote.bold())
                            .foregroundStyle(BaumioTheme.secondaryText)
                        TextField("LÖSCHEN", text: $confirmation)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .disabled(isDeleting)
                            .padding(12)
                            .background(BaumioTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Bestätigung: LÖSCHEN eingeben")
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.warning)
                    }

                    Button(role: .destructive) {
                        deleteAccount()
                    } label: {
                        HStack {
                            if isDeleting { ProgressView().tint(.white) }
                            Text(isDeleting ? "Wird gelöscht …" : "Konto endgültig löschen")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BaumioTheme.danger)
                    .disabled(!isConfirmed || isDeleting)

                    Button("Abbrechen") { dismiss() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .disabled(isDeleting)
                }
                .padding()
            }
            .baumioBackground()
            .navigationTitle("Konto löschen")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(isDeleting)
    }

    private func deleteAccount() {
        isDeleting = true
        errorMessage = nil
        Task {
            do {
                try await model.deleteAccount()
            } catch {
                errorMessage = error.localizedDescription
                isDeleting = false
            }
        }
    }
}

struct ProfileEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Anzeigename") {
                    TextField("Dein Name", text: $name)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Anzeigename")
                }
                Section("E-Mail") {
                    Text(model.profileEmail)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
                Section {
                    Text("Der Anzeigename wird nur auf diesem Gerät gespeichert. Die E-Mail-Adresse kannst du über die Web-App ändern.")
                        .font(.footnote)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
            .navigationTitle("Profil bearbeiten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        model.updateDisplayName(name)
                        dismiss()
                    }
                }
            }
            .onAppear { name = model.displayName }
        }
        .baumioBackground()
    }
}

/// Einstellungs-Zeile, die eine externe Webseite (z. B. Rechtstext) im Browser öffnet.
struct SettingsLinkRow: View {
    var icon: String
    var title: String
    var subtitle: String
    var url: URL?

    var body: some View {
        Group {
            if let url {
                Link(destination: url) {
                    rowContent
                }
                .buttonStyle(.plain)
            } else {
                rowContent
            }
        }
    }

    private var rowContent: some View {
        BaumioCard {
            HStack {
                ItemLine(icon: icon, title: title, subtitle: subtitle, tint: BaumioTheme.accent)
                Spacer()
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(BaumioTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Öffnet \(subtitle) im Browser")
    }
}

struct ScreenScaffold<Content: View>: View {
    var title: String
    var subtitle: String? = nil
    var onRefresh: (() async -> Void)? = nil
    let content: Content

    init(title: String, subtitle: String? = nil, onRefresh: (() async -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.onRefresh = onRefresh
        self.content = content()
    }

    private var scroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                SectionHeader(title: title, subtitle: subtitle)
                content
            }
            .padding(20)
        }
        .navigationTitle(title)
        .baumioBackground()
    }

    var body: some View {
        if let onRefresh {
            scroll.refreshable { await onRefresh() }
        } else {
            scroll
        }
    }
}

struct ListScreen<Content: View>: View {
    var title: String
    var subtitle: String
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScreenScaffold(title: title, subtitle: subtitle) {
            content
        }
    }
}

struct AdaptiveGrid<Content: View>: View {
    var minimum: CGFloat
    let content: Content

    init(minimum: CGFloat, @ViewBuilder content: () -> Content) {
        self.minimum = minimum
        self.content = content()
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 14)], spacing: 14) {
            content
        }
    }
}

struct BrandHeader: View {
    var compact = false

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 12) {
                    Image("BaumioLogoMark")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Baumio")
                            .font(.title2.bold())
                            .foregroundStyle(BaumioTheme.primaryText)
                        Text("KOORDINATOR")
                            .font(.caption.bold())
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
            } else {
                Image("BaumioLogoWide")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Baumio, regelt deine Baustelle")
    }
}

struct EditIconButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(BaumioTheme.accent)
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Bearbeiten")
    }
}

struct ItemLine: View {
    var icon: String
    var title: String
    var subtitle: String
    var tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(BaumioTheme.primaryText)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(BaumioTheme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StarRating: View {
    var value: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { index in
                Image(systemName: index <= value ? "star.fill" : "star")
                    .foregroundStyle(index <= value ? BaumioTheme.accent : BaumioTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("\(value) von 5 Sternen")
    }
}

struct SettingsRow: View {
    var icon: String
    var title: String
    var subtitle: String

    var body: some View {
        BaumioCard {
            ItemLine(icon: icon, title: title, subtitle: subtitle, tint: BaumioTheme.accent)
        }
    }
}

enum QuickAddKind: String {
    case trade
    case appointment
    case diary
    case task
    case material
    case cost
    case offer
    case defect
    case timeLog
    case handover
    case funding

    var title: String {
        switch self {
        case .trade: "Firma anlegen"
        case .appointment: "Termin anlegen"
        case .diary: "Bautagebuch-Eintrag"
        case .task: "Aufgabe anlegen"
        case .material: "Material anlegen"
        case .cost: "Kosten erfassen"
        case .offer: "Angebot anlegen"
        case .defect: "Mangel erfassen"
        case .timeLog: "Zeit erfassen"
        case .handover: "Prüfpunkt anlegen"
        case .funding: "Förderung anlegen"
        }
    }

    var primaryPlaceholder: String {
        switch self {
        case .trade: "Ansprechpartner (optional)"
        case .appointment: "Termintitel"
        case .diary: "Erledigte Arbeiten"
        case .task: "Aufgabentitel"
        case .material: "Materialname"
        case .cost: "Kostenposition"
        case .offer: "Angebotstitel"
        case .defect: "Beschreibung des Mangels"
        case .timeLog: "Tätigkeit"
        case .handover: "Prüfpunkt (z. B. Fenster dicht)"
        case .funding: "Förderprogramm (z. B. KfW 261)"
        }
    }
}

enum EditingItem: Identifiable {
    case trade(Trade)
    case appointment(ScheduleItem)
    case diary(DiaryEntry)
    case task(TaskItem)
    case material(MaterialItem)
    case cost(CostItem)
    case offer(OfferItem)
    case defect(DefectItem)
    case handover(HandoverItem)
    case timeLog(TimeLogItem)

    var id: UUID {
        switch self {
        case .trade(let item): item.id
        case .appointment(let item): item.id
        case .diary(let item): item.id
        case .task(let item): item.id
        case .material(let item): item.id
        case .cost(let item): item.id
        case .offer(let item): item.id
        case .defect(let item): item.id
        case .handover(let item): item.id
        case .timeLog(let item): item.id
        }
    }

    var kind: QuickAddKind {
        switch self {
        case .trade: .trade
        case .appointment: .appointment
        case .diary: .diary
        case .task: .task
        case .material: .material
        case .cost: .cost
        case .offer: .offer
        case .defect: .defect
        case .handover: .handover
        case .timeLog: .timeLog
        }
    }
}

/// Wandelt eine angezeigte Statusbezeichnung zurück in den Supabase-Rohwert.
func rawStatusValue(_ display: String) -> String {
    switch display {
    case "In Bearbeitung": "in_bearbeitung"
    case "Offen": "offen"
    case "Gemeldet": "gemeldet"
    case "Behoben": "behoben"
    case "Geplant": "geplant"
    case "Bestellt": "bestellt"
    case "Geliefert": "geliefert"
    case "Verbaut": "verbaut"
    case "Retour": "retour"
    case "Beauftragt": "beauftragt"
    case "Bezahlt": "bezahlt"
    case "Storniert": "storniert"
    case "Lohn": "lohn"
    case "Material": "material"
    case "Nebenkosten": "nebenkosten"
    case "Planung": "planung"
    case "Förderung": "foerderung"
    case "Sonstiges": "sonstiges"
    case "Bewölkt": "bewölkt"
    case "Sonnig": "sonnig"
    case "Regnerisch": "regnerisch"
    case "Schnee": "schnee"
    case "Sturm": "sturm"
    default: display.lowercased()
    }
}

func appointmentStatusValue(_ status: WorkStatus) -> String {
    switch status {
    case .planned: "geplant"
    case .active: "bestaetigt"
    case .done: "abgeschlossen"
    case .blocked: "abgesagt"
    }
}

func todoPriorityValue(_ priority: Priority) -> String {
    switch priority {
    case .high: "high"
    case .medium: "normal"
    case .low: "low"
    }
}

private func decimalPlainString(_ value: Decimal) -> String {
    NSDecimalNumber(decimal: value).stringValue
}

/// Zustand der Statuszeile unter dem Produktlink.
enum LinkVorschauStatus: Equatable {
    case leer
    case laedt
    case uebernommen([String])
    case nichtsNeues
    case keineDaten

    var text: String? {
        switch self {
        case .leer: nil
        case .laedt: "Produktdaten werden gelesen …"
        case .uebernommen(let felder): "Übernommen: " + felder.joined(separator: ", ")
        case .nichtsNeues: "Keine neuen Daten übernommen"
        case .keineDaten: "Keine Produktdaten gefunden"
        }
    }
}

struct QuickAddView: View {
    @Environment(\.dismiss) private var dismiss
    let kind: QuickAddKind
    let editing: EditingItem?
    @Bindable var model: BaumioAppViewModel
    @State private var title: String
    @State private var secondary: String
    @State private var amount: String
    @State private var unit: String
    @State private var notes: String
    @State private var date: Date
    @State private var endDate: Date
    @State private var status: String
    @State private var category: String
    @State private var severity: String
    @State private var importance: String
    @State private var temperature: String
    @State private var supplier: String
    @State private var articleNumber: String
    @State private var hours: String
    @State private var minutes: String
    @State private var timeCategory: TimeLogCategory
    @State private var dependsOnID: UUID?
    @State private var budget: String
    @State private var invoiceReference: String
    @State private var defectTrade: String
    @State private var defectResponsible: String
    @State private var defectDeadline: Date
    @State private var fundingItemID: UUID?
    @State private var offerScope: String
    @State private var isInvoice: Bool
    @State private var invoiceDate: Date
    @State private var costDueDate: Date
    @State private var laborAmountStr: String
    @State private var machineAmountStr: String
    @State private var travelAmountStr: String
    @State private var warrantyEnd: Date
    @State private var costPaymentDate: Date
    @State private var isAllDay: Bool
    @State private var appointmentStartTime: Date
    @State private var appointmentEndTime: Date
    @State private var appointmentDays: Int
    @State private var costTradeID: UUID?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var quickAddPhotoData: Data?
    @State private var quickAddPhotoItem: PhotosPickerItem?
    @State private var showingQuickAddCamera = false
    @State private var priceActualText: String = ""
    @State private var materialURL: String = ""
    /// Produktbild aus der Linkvorschau (wird als image_url mitgespeichert).
    @State private var materialImageURL: String = ""
    @State private var linkStatus: LinkVorschauStatus = .leer
    /// Bereits ausgewertete Links – jeder Link wird nur einmal automatisch gelesen.
    @State private var ausgewerteteLinks: Set<String> = []
    @State private var materialBereich: String = ""
    /// Zeigt das Freitextfeld, auch solange es noch leer ist („Eigener Bereich …“ gewählt).
    @State private var materialBereichEigen = false
    /// Zuordnung des Materials (leer = „– keine –“).
    @State private var materialTradeID: UUID?
    @State private var materialPhaseID: UUID?
    @State private var materialAreaID: UUID?
    @State private var materialAppointmentID: UUID?
    /// Terminplanung (leer = Richtwert/Standard/keine Angabe).
    @State private var materialLieferzeit: String = ""
    @State private var materialPuffer: String = ""
    @State private var materialBesteller: String = ""
    @State private var materialFestesDatum: Date?
    @State private var materialBestellbarNachID: UUID?
    @State private var materialLiefertermin: Date?
    @State private var neuerRaumName = ""
    @State private var neuerRaumAktiv = false
    @State private var legtRaumAn = false
    @State private var defectPinX: Double? = nil
    @State private var defectPinY: Double? = nil
    @State private var defectFloorPlanID: UUID? = nil
    @State private var quickAddFloorPlanURL: URL? = nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(kind: QuickAddKind, model: BaumioAppViewModel,
         initialWeather: String = "", initialTemperature: String = "",
         initialHours: Int = 0, initialMinutes: Int = 0) {
        self.kind = kind
        self.editing = nil
        self._model = Bindable(wrappedValue: model)
        _title = State(initialValue: "")
        _secondary = State(initialValue: initialWeather)
        _amount = State(initialValue: "")
        _unit = State(initialValue: "")
        _notes = State(initialValue: "")
        _date = State(initialValue: Date())
        // Neue Angebote sind standardmäßig 30 Tage gültig (statt „bis heute“).
        _endDate = State(initialValue: kind == .offer ? (Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()) : Date())
        _appointmentDays = State(initialValue: 1)
        _costTradeID = State(initialValue: nil)
        _status = State(initialValue: kind == .task ? "normal" : kind == .cost ? "offen" : kind == .defect ? "gemeldet" : kind == .offer ? "Erhalten" : "geplant")
        _category = State(initialValue: "sonstiges")
        _severity = State(initialValue: "mäßig")
        _importance = State(initialValue: "wichtig")
        _temperature = State(initialValue: initialTemperature)
        _supplier = State(initialValue: "")
        _articleNumber = State(initialValue: "")
        _fundingItemID = State(initialValue: nil)
        _offerScope = State(initialValue: "")
        _hours = State(initialValue: initialHours > 0 ? "\(initialHours)" : "")
        _minutes = State(initialValue: initialMinutes > 0 ? "\(initialMinutes)" : "")
        _timeCategory = State(initialValue: .planung)
        _dependsOnID = State(initialValue: nil)
        _budget = State(initialValue: "")
        _invoiceReference = State(initialValue: "")
        _defectTrade = State(initialValue: "")
        _defectResponsible = State(initialValue: "")
        _defectDeadline = State(initialValue: Date())
        _isInvoice = State(initialValue: false)
        _invoiceDate = State(initialValue: Date())
        _costDueDate = State(initialValue: Date())
        _laborAmountStr = State(initialValue: "")
        _machineAmountStr = State(initialValue: "")
        _travelAmountStr = State(initialValue: "")
        _warrantyEnd = State(initialValue: Date())
        _costPaymentDate = State(initialValue: Date())
        _isAllDay = State(initialValue: true)
        _appointmentStartTime = State(initialValue: Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date())
        _appointmentEndTime = State(initialValue: Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date())
    }

    init(editing: EditingItem, model: BaumioAppViewModel) {

        self.kind = editing.kind
        self.editing = editing
        self._model = Bindable(wrappedValue: model)

        // Defaults
        var title = ""
        var secondary = ""
        var amount = ""
        var unit = ""
        var notes = ""
        var date = Date()
        var endDate = Date()
        var status = "geplant"
        var category = "sonstiges"
        var severity = "mäßig"
        var importance = "wichtig"
        let temperature = ""
        var supplier = ""
        var articleNumber = ""
        var dependsOnID: UUID? = nil
        var budget = ""
        var invoiceReference = ""
        var offerScope = ""
        var defectTrade = ""
        var defectResponsible = ""
        var defectDeadline = Date()
        var defectPinX: Double? = nil
        var defectPinY: Double? = nil
        var defectFloorPlanID: UUID? = nil
        var isAllDay = true
        var appointmentStartTime = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
        var appointmentEndTime = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        var hoursStr = ""
        var minutesStr = ""
        var timeCategory: TimeLogCategory = .planung
        var fundingItemID: UUID? = nil
        var appointmentDays = 1
        var costTradeID: UUID? = nil

        switch editing {
        case .trade(let item):
            title = item.name
            secondary = item.company
            category = item.tradeType
            unit = item.address
            supplier = item.phone
            articleNumber = item.email
            notes = item.notes
            budget = item.budget > 0 ? decimalPlainString(item.budget) : ""
        case .appointment(let item):
            title = item.title
            date = item.date
            notes = item.notes
            status = appointmentStatusValue(item.status)
            dependsOnID = item.dependsOn
            appointmentDays = item.durationDays
            isAllDay = item.startTime == nil
            if let st = item.startTime { appointmentStartTime = st }
            if let et = item.endTime { appointmentEndTime = et }
            unit = item.location
        case .diary(let item):
            title = item.notes
            date = item.date
            secondary = rawStatusValue(item.weather)
            supplier = item.companies.joined(separator: ", ")
        case .task(let item):
            title = item.title
            status = todoPriorityValue(item.priority)
            date = item.dueDate
        case .material(let item):
            title = item.name
            amount = item.quantity.formatted()
            unit = item.unit
            supplier = item.supplier
            articleNumber = item.articleNumber
            secondary = item.priceEstimated.map(decimalPlainString) ?? ""
            status = rawStatusValue(item.deliveryStatus)
            notes = item.notes
            fundingItemID = item.fundingItemID
        case .cost(let item):
            title = item.title
            amount = decimalPlainString(item.planned)
            category = rawStatusValue(item.category)
            status = rawStatusValue(item.status)
            invoiceReference = item.invoiceReference
            notes = item.notes
            fundingItemID = item.fundingItemID
            supplier = item.supplier
            costTradeID = item.tradeID
        case .offer(let item):
            title = item.title.isEmpty ? item.provider : item.title
            secondary = item.provider
            amount = decimalPlainString(item.amount)
            endDate = item.validUntil ?? Date()
            status = item.status
            notes = item.notes
            fundingItemID = item.fundingItemID
            offerScope = item.scope
        case .defect(let item):
            title = item.description
            severity = item.severity
            importance = item.importance
            status = rawStatusValue(item.status)
            defectTrade = item.trade
            defectResponsible = item.responsible
            defectDeadline = item.deadline
            defectPinX = item.pinX
            defectPinY = item.pinY
            defectFloorPlanID = item.floorPlanID
        case .handover(let item):
            title = item.item
            secondary = item.room
            unit = item.tradeType
            notes = item.notes
        case .timeLog(let item):
            title = item.title
            date = item.date
            notes = item.notes
            timeCategory = item.category
            let h = item.durationMinutes / 60
            let m = item.durationMinutes % 60
            hoursStr = h > 0 ? "\(h)" : ""
            minutesStr = m > 0 ? "\(m)" : ""
        }

        var isInvoice = false
        var invoiceDate = Date()
        var costDueDate = Date()
        var laborAmountStr = ""
        var machineAmountStr = ""
        var travelAmountStr = ""
        var warrantyEnd = Date()
        var costPaymentDate = Date()

        if case .cost(let item) = editing {
            isInvoice = item.isInvoice
            invoiceDate = item.invoiceDate ?? Date()
            costDueDate = item.dueDate ?? Date()
            laborAmountStr = item.laborAmount > 0 ? decimalPlainString(item.laborAmount) : ""
            machineAmountStr = item.machineAmount > 0 ? decimalPlainString(item.machineAmount) : ""
            travelAmountStr = item.travelAmount > 0 ? decimalPlainString(item.travelAmount) : ""
            warrantyEnd = item.warrantyEnd ?? Date()
            costPaymentDate = item.paymentDate ?? Date()
        }

        let initialMaterialURL: String
        if case .material(let item) = editing { initialMaterialURL = item.url } else { initialMaterialURL = "" }
        let initialPriceActual: String
        if case .material(let item) = editing { initialPriceActual = item.priceActual.map(decimalPlainString) ?? "" } else { initialPriceActual = "" }

        _title = State(initialValue: title)
        _secondary = State(initialValue: secondary)
        _amount = State(initialValue: amount)
        _unit = State(initialValue: unit)
        _notes = State(initialValue: notes)
        _date = State(initialValue: date)
        _endDate = State(initialValue: endDate)
        _status = State(initialValue: status)
        _category = State(initialValue: category)
        _severity = State(initialValue: severity)
        _importance = State(initialValue: importance)
        _temperature = State(initialValue: temperature)
        _supplier = State(initialValue: supplier)
        _articleNumber = State(initialValue: articleNumber)
        _hours = State(initialValue: hoursStr)
        _minutes = State(initialValue: minutesStr)
        _timeCategory = State(initialValue: timeCategory)
        _dependsOnID = State(initialValue: dependsOnID)
        _budget = State(initialValue: budget)
        _invoiceReference = State(initialValue: invoiceReference)
        _defectTrade = State(initialValue: defectTrade)
        _defectResponsible = State(initialValue: defectResponsible)
        _fundingItemID = State(initialValue: fundingItemID)
        _offerScope = State(initialValue: offerScope)
        _defectDeadline = State(initialValue: defectDeadline)
        _defectPinX = State(initialValue: defectPinX)
        _defectPinY = State(initialValue: defectPinY)
        _defectFloorPlanID = State(initialValue: defectFloorPlanID)
        _isInvoice = State(initialValue: isInvoice)
        _invoiceDate = State(initialValue: invoiceDate)
        _costDueDate = State(initialValue: costDueDate)
        _laborAmountStr = State(initialValue: laborAmountStr)
        _machineAmountStr = State(initialValue: machineAmountStr)
        _travelAmountStr = State(initialValue: travelAmountStr)
        _warrantyEnd = State(initialValue: warrantyEnd)
        _costPaymentDate = State(initialValue: costPaymentDate)
        _isAllDay = State(initialValue: isAllDay)
        _appointmentStartTime = State(initialValue: appointmentStartTime)
        _appointmentEndTime = State(initialValue: appointmentEndTime)
        _materialURL = State(initialValue: initialMaterialURL)
        if case .material(let item) = editing {
            _materialBereich = State(initialValue: item.bereich)
            _materialImageURL = State(initialValue: item.imageURL)
            _materialTradeID = State(initialValue: item.tradeID)
            _materialPhaseID = State(initialValue: item.phaseID)
            _materialAreaID = State(initialValue: item.areaID)
            _materialAppointmentID = State(initialValue: item.appointmentID)
            _materialLieferzeit = State(initialValue: item.leadTimeDays.map(String.init) ?? "")
            _materialPuffer = State(initialValue: item.bufferDays.map(String.init) ?? "")
            _materialBesteller = State(initialValue: item.orderer ?? "")
            _materialFestesDatum = State(initialValue: item.neededDate.flatMap { BaumioDateFormatter.shared.date(from: $0) })
            _materialBestellbarNachID = State(initialValue: item.orderAfterAppointmentID)
            _materialLiefertermin = State(initialValue: item.deliveryDate.flatMap { BaumioDateFormatter.shared.date(from: $0) })
            // Der bereits gespeicherte Link wird beim Öffnen nicht erneut ausgewertet.
            _ausgewerteteLinks = State(initialValue: [item.url])
        }
        _priceActualText = State(initialValue: initialPriceActual)
        _appointmentDays = State(initialValue: appointmentDays)
        _costTradeID = State(initialValue: costTradeID)
        _quickAddPhotoData = State(initialValue: nil)
        _quickAddPhotoItem = State(initialValue: nil)
        _showingQuickAddCamera = State(initialValue: false)
    }

    private var navigationTitle: String {
        editing == nil ? kind.title : "Bearbeiten"
    }

    /// Pflichtangabe: Haupttext – bei Firmen genügt alternativ der Firmenname.
    private var hasRequiredText: Bool {
        let main = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .trade { return !main.isEmpty || !secondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !main.isEmpty
    }

    /// Foto-Uploads laufen nach dem Speichern des Eintrags – Fehler werden angezeigt statt verschluckt.
    private func attachPhoto(_ upload: () async throws -> Void) async {
        do { try await upload() } catch {
            model.actionError = "Der Eintrag wurde gespeichert, das Foto aber nicht: \(error.localizedDescription)"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(kind.title) {
                    TextField(kind.primaryPlaceholder, text: $title)

                    if kind == .trade {
                        Picker("Gewerksart", selection: $category) {
                            Text("Gewerksart wählen …").tag("")
                            ForEach(tradeTypeOptions, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Firmenname", text: $secondary)
                        AddressAutofillField(placeholder: "Adresse", text: $unit)
                        TextField("Telefon", text: $supplier)
                            .keyboardType(.phonePad)
                        TextField("E-Mail", text: $articleNumber)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Budget (€)", text: $budget)
                            .decimalOnly($budget)
                    }

                    if kind == .appointment {
                        DatePicker("Datum", selection: $date, displayedComponents: .date)
                        Stepper("Dauer: \(appointmentDays) Tag\(appointmentDays == 1 ? "" : "e")", value: $appointmentDays, in: 1...365)
                        Toggle("Ganztägig", isOn: $isAllDay)
                        AddressAutofillField(placeholder: "Ort (optional)", text: $unit)
                        if !isAllDay {
                            DatePicker("Startzeit", selection: $appointmentStartTime, displayedComponents: .hourAndMinute)
                            DatePicker("Endzeit", selection: $appointmentEndTime, displayedComponents: .hourAndMinute)
                        }
                        Picker("Status", selection: $status) {
                            Text("Geplant").tag("geplant")
                            Text("Bestätigt").tag("bestaetigt")
                            Text("Abgeschlossen").tag("abgeschlossen")
                            Text("Abgesagt").tag("abgesagt")
                        }
                        if !model.schedule.isEmpty {
                            Picker("Abhängt von", selection: $dependsOnID) {
                                Text("Keine Abhängigkeit").tag(UUID?.none)
                                ForEach(model.schedule.filter { s in editing.map({ $0.id != s.id }) ?? true }) { s in
                                    Text(s.title).tag(Optional(s.id))
                                }
                            }
                        }
                    }

                    if kind == .diary {
                        DatePicker("Datum", selection: $date, displayedComponents: .date)
                        Picker("Wetter", selection: $secondary) {
                            Text("Sonnig").tag("sonnig")
                            Text("Bewölkt").tag("bewölkt")
                            Text("Regnerisch").tag("regnerisch")
                            Text("Schnee").tag("schnee")
                            Text("Sturm").tag("sturm")
                        }
                        TextField("Temperatur (°C)", text: $temperature)
                            .decimalOnly($temperature)
                        TextField("Anwesende Handwerker, kommagetrennt", text: $supplier)
                    }

                    if kind == .task {
                        Picker("Priorität", selection: $status) {
                            Text("Hoch").tag("high")
                            Text("Normal").tag("normal")
                            Text("Niedrig").tag("low")
                        }
                        DatePicker("Fällig am", selection: $date, displayedComponents: .date)
                    }

                    if kind == .material {
                        TextField("Menge", text: $amount)
                            .decimalOnly($amount)
                        TextField("Einheit", text: $unit)
                        TextField("Lieferant", text: $supplier)
                        materialBereichPicker
                        materialZuordnungPickers
                        TextField("Artikelnummer", text: $articleNumber)
                        TextField("Preis/Einheit geschätzt (€)", text: $secondary)
                            .decimalOnly($secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Tatsächlicher Preis/Einheit (€)", text: $priceActualText)
                                .decimalOnly($priceActualText)
                            Text("leer = geschätzter Preis gilt")
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                        let summe = materialLiveSumme
                        Text("Gesamt: \(summe.betrag.euroString) (\(summe.tatsaechlich ? "tatsächlicher Preis" : "geschätzt"))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BaumioTheme.primaryText)
                        materialLinkBereich
                        Picker("Status", selection: $status) {
                            Text("Geplant").tag("geplant")
                            Text("Bestellt").tag("bestellt")
                            Text("Geliefert").tag("geliefert")
                            Text("Verbaut").tag("verbaut")
                            Text("Retour").tag("retour")
                        }
                        DatePicker("Bestellt am", selection: $date, displayedComponents: .date)
                        materialTerminFelder
                    }

                    if kind == .cost {
                        TextField("Betrag brutto (€)", text: $amount)
                            .decimalOnly($amount)
                        Picker("Kategorie", selection: $category) {
                            Text("Lohn").tag("lohn")
                            Text("Material").tag("material")
                            Text("Nebenkosten").tag("nebenkosten")
                            Text("Planung").tag("planung")
                            Text("Förderung").tag("foerderung")
                            Text("Sonstiges").tag("sonstiges")
                        }
                        Picker("Status", selection: $status) {
                            Text("Offen").tag("offen")
                            Text("Beauftragt").tag("beauftragt")
                            Text("Bezahlt").tag("bezahlt")
                            Text("Storniert").tag("storniert")
                        }
                        TextField("Rechnungsnummer (optional)", text: $invoiceReference)
                            .keyboardType(.asciiCapable)
                            .autocorrectionDisabled()
                        if category == "material" {
                            TextField("Lieferant (optional)", text: $supplier)
                                .autocorrectionDisabled()
                        }
                        if !model.trades.isEmpty {
                            Picker("Firma (optional)", selection: $costTradeID) {
                                Text("Keine Zuordnung").tag(UUID?.none)
                                ForEach(model.trades) { trade in
                                    Text(trade.company.isEmpty ? trade.name : trade.company).tag(Optional(trade.id))
                                }
                            }
                        }
                        Toggle("Als Handwerkerrechnung erfassen", isOn: $isInvoice)
                    }

                    if kind == .cost && isInvoice {
                        DatePicker("Rechnungsdatum", selection: $invoiceDate, displayedComponents: .date)
                        DatePicker("Fällig am", selection: $costDueDate, displayedComponents: .date)
                        TextField("Arbeitskosten (€)", text: $laborAmountStr).decimalOnly($laborAmountStr)
                        TextField("Maschinenkosten (€)", text: $machineAmountStr).decimalOnly($machineAmountStr)
                        TextField("Fahrtkosten (€)", text: $travelAmountStr).decimalOnly($travelAmountStr)
                        let labor = Decimal(string: laborAmountStr.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let machine = Decimal(string: machineAmountStr.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let travel = Decimal(string: travelAmountStr.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let total = Decimal(string: amount.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let material = total - labor - machine - travel
                        if total > 0 {
                            Text("Materialanteil (nicht §35a): \(max(material, 0).euroString)")
                                .font(.footnote)
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                        DatePicker("Gewährleistung bis", selection: $warrantyEnd, displayedComponents: .date)
                        DatePicker("Bezahlt am", selection: $costPaymentDate, displayedComponents: .date)
                    }

                    if kind == .offer {
                        TextField("Ausschreibung / Vergleichsgruppe (optional)", text: $offerScope)
                        if kind == .offer {
                            Text("Tipp: Gleiche Ausschreibungsbezeichnung bei mehreren Firmen → automatischer Preisvergleich in der Übersicht.")
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                        }
                        TextField("Anbieter", text: $secondary)
                        TextField("Betrag (€)", text: $amount)
                            .decimalOnly($amount)
                        DatePicker("Gültig bis", selection: $endDate, displayedComponents: .date)
                        Picker("Status", selection: $status) {
                            Text("Geplant").tag("Geplant")
                            Text("Angefragt").tag("Angefragt")
                            Text("Erhalten").tag("Erhalten")
                            Text("Angenommen").tag("Angenommen")
                            Text("Abgelehnt").tag("Abgelehnt")
                        }
                    }

                    if kind == .defect || kind == .diary || kind == .cost || kind == .task {
                        if let data = quickAddPhotoData, let uiImage = UIImage(data: data) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 180)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        HStack(spacing: 16) {
                            if CameraCapturePicker.isAvailable {
                                Button { showingQuickAddCamera = true } label: {
                                    Label("Kamera", systemImage: "camera")
                                        .font(.footnote.bold())
                                        .foregroundStyle(BaumioTheme.accent)
                                }
                                .buttonStyle(.plain)
                            }
                            PhotosPicker(selection: $quickAddPhotoItem, matching: .images) {
                                Label("Foto wählen", systemImage: "photo")
                                    .font(.footnote.bold())
                                    .foregroundStyle(BaumioTheme.accent)
                            }
                            if quickAddPhotoData != nil {
                                Button(role: .destructive) { quickAddPhotoData = nil } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(BaumioTheme.danger)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if kind == .defect {
                        Picker("Schadensgrad", selection: $severity) {
                            Text("Geringfügig").tag("geringfügig")
                            Text("Mäßig").tag("mäßig")
                            Text("Deutlich").tag("deutlich")
                            Text("Sehr stark").tag("sehr stark")
                        }
                        Picker("Wichtigkeit", selection: $importance) {
                            Text("Unwichtig").tag("unwichtig")
                            Text("Eher unwichtig").tag("eher unwichtig")
                            Text("Wichtig").tag("wichtig")
                            Text("Sehr wichtig").tag("sehr wichtig")
                        }
                        Picker("Status", selection: $status) {
                            Text("Offen").tag("offen")
                            Text("Gemeldet").tag("gemeldet")
                            Text("In Bearbeitung").tag("in_bearbeitung")
                            Text("Behoben").tag("behoben")
                        }
                        if model.trades.isEmpty {
                            TextField("Gewerk (z. B. Elektriker)", text: $defectTrade)
                        } else {
                            Picker("Gewerk", selection: $defectTrade) {
                                Text("Kein Gewerk").tag("")
                                ForEach(model.trades) { t in
                                    Text(t.name).tag(t.name)
                                }
                            }
                        }
                        TextField("Verantwortlicher", text: $defectResponsible)
                        DatePicker("Frist", selection: $defectDeadline, displayedComponents: .date)

                        // Grundriss ist Pro. Für Gratis-Nutzer bleibt die Pin-Position eines bestehenden Mangels
                        // in den State-Werten erhalten und wird beim Speichern unverändert zurückgeschrieben.
                        if model.isPro && !model.floorPlans.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Position auf Grundriss (optional)")
                                        .font(.caption)
                                        .foregroundStyle(BaumioTheme.secondaryText)
                                    Spacer()
                                    if defectPinX != nil {
                                        Button("Entfernen") {
                                            defectPinX = nil
                                            defectPinY = nil
                                        }
                                        .font(.caption)
                                        .foregroundStyle(BaumioTheme.danger)
                                    }
                                }
                                if model.floorPlans.count > 1 {
                                    Picker("Stockwerk", selection: $defectFloorPlanID) {
                                        Text("Bitte wählen").tag(UUID?.none)
                                        ForEach(model.floorPlans) { fp in
                                            Text(fp.label).tag(Optional(fp.id))
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }
                                ZoomableFloorPlan(
                                    url: quickAddFloorPlanURL,
                                    onTap: { x, y in
                                        defectPinX = x
                                        defectPinY = y
                                        if defectFloorPlanID == nil {
                                            defectFloorPlanID = model.floorPlans.first?.id
                                        }
                                    }
                                ) { size, zoom in
                                    if let px = defectPinX, let py = defectPinY {
                                        Circle()
                                            .fill(BaumioTheme.danger)
                                            .frame(width: 18, height: 18)
                                            .shadow(color: .black.opacity(0.4), radius: 3)
                                            .scaleEffect(1 / zoom)
                                            .position(x: px * size.width, y: py * size.height)
                                    }
                                }
                                .overlay(alignment: .bottom) {
                                    if defectPinX == nil {
                                        Text("Antippen um Position zu markieren")
                                            .font(.caption2)
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(.black.opacity(0.45))
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                            .padding(6)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(BaumioTheme.accent.opacity(0.3), lineWidth: 1)
                                )
                            }
                        }
                    }

                    if kind == .timeLog {
                        Picker("Kategorie", selection: $timeCategory) {
                            ForEach(TimeLogCategory.allCases) { Text($0.rawValue).tag($0) }
                        }
                        DatePicker("Datum", selection: $date, displayedComponents: .date)
                        HStack {
                            Picker("Stunden", selection: Binding(
                                get: { Int(hours) ?? 0 },
                                set: { hours = "\($0)" }
                            )) {
                                ForEach(0...24, id: \.self) { Text("\($0) Std").tag($0) }
                            }
                            Picker("Minuten", selection: Binding(
                                get: { Int(minutes) ?? 0 },
                                set: { minutes = "\($0)" }
                            )) {
                                ForEach(0...59, id: \.self) { Text("\($0) Min").tag($0) }
                            }
                        }
                    }

                    if kind == .handover {
                        TextField("Raum (optional)", text: $secondary)
                        TextField("Gewerk (optional)", text: $unit)
                    }

                    // .funding wird über FundingEditorView verwaltet – kein QuickAdd-Block nötig

                    if kind == .cost || kind == .material || kind == .offer {
                        if !model.funding.isEmpty {
                            Toggle("Förderfähige Kosten", isOn: Binding(
                                get: { fundingItemID != nil },
                                set: { on in
                                    if !on { fundingItemID = nil }
                                    else if fundingItemID == nil { fundingItemID = model.funding.first?.id }
                                }
                            ))
                            if fundingItemID != nil {
                                Picker("Förderprogramm", selection: Binding(
                                    get: { fundingItemID ?? model.funding.first?.id ?? UUID() },
                                    set: { fundingItemID = $0 }
                                )) {
                                    ForEach(model.funding) { f in
                                        Text(f.name).tag(f.id)
                                    }
                                }
                            }
                        }
                    }

                    // Aufgaben, Mängel und Bautagebuch haben kein eigenes Notizfeld (der Haupttext ist die Beschreibung).
                    if kind != .task && kind != .defect && kind != .diary {
                        TextField("Notizen", text: $notes, axis: .vertical)
                            .lineLimit(3...6)
                    }
                }

                if let selectedProject = model.selectedProject {
                    Section("Projekt") {
                        Text(selectedProject.name)
                    }
                } else {
                    Section {
                        Text("Bitte zuerst ein Projekt anlegen oder auswählen.")
                            .foregroundStyle(BaumioTheme.warning)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(BaumioTheme.warning)
                    }
                }
            }
            .navigationTitle(navigationTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Speichert" : "Speichern") {
                        Task { await save() }
                    }
                    .disabled(!hasRequiredText || isSaving || model.selectedProject == nil)
                }
            }
        }
        .baumioBackground()
        .task {
            // Wetter für Bautagebuch automatisch eintragen wenn Formular für einen neuen Eintrag öffnet
            if kind == .diary && editing == nil && secondary.isEmpty {
                if let result = await fetchCurrentWeather() {
                    secondary = result.weather
                    if temperature.isEmpty { temperature = result.temp }
                }
            }
        }
        .task(id: materialURL) {
            // Debounce: wird der Link innerhalb von 0,8 s weiter geändert, bricht SwiftUI diesen Task ab.
            guard kind == .material else { return }
            let link = materialURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if link.isEmpty {
                // Link geleert → Produktbild entfällt (image_url = null).
                materialImageURL = ""
                linkStatus = .leer
                return
            }
            guard Self.istHTTPSLink(link), !ausgewerteteLinks.contains(link) else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await linkVorschauLaden(link)
        }
        .task(id: defectFloorPlanID) {
            guard kind == .defect, model.isPro else { return }
            if defectFloorPlanID == nil { defectFloorPlanID = model.floorPlans.first?.id }
            guard let fp = model.floorPlans.first(where: { $0.id == defectFloorPlanID }) else { return }
            quickAddFloorPlanURL = try? await model.photoURL(bucket: "floor-plans", path: fp.storagePath)
        }
        .sheet(isPresented: $showingQuickAddCamera) {
            CameraCapturePicker { data in
                quickAddPhotoData = ImageCompression.compressedJPEG(from: data) ?? data
            }
        }
        .onChange(of: quickAddPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    quickAddPhotoData = ImageCompression.compressedJPEG(from: data) ?? data
                }
                quickAddPhotoItem = nil
            }
        }
    }

    private static func istHTTPSLink(_ link: String) -> Bool {
        link.lowercased().hasPrefix("https://")
    }

    /// Link + Vorschaubild + Statuszeile + „Übernehmen“ im Material-Formular.
    @ViewBuilder
    private var materialLinkBereich: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Produktlink (optional)", text: $materialURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            let hatLink = Self.istHTTPSLink(materialURL.trimmingCharacters(in: .whitespacesAndNewlines))
            if !materialImageURL.isEmpty || linkStatus != .leer || hatLink {
                HStack(alignment: .center, spacing: 10) {
                    if let bild = URL(string: materialImageURL), !materialImageURL.isEmpty {
                        AsyncImage(url: bild) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: 56, height: 56)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    }
                    if let text = linkStatus.text {
                        Text(text)
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    if hatLink {
                        Button("Übernehmen") {
                            let link = materialURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task { await linkVorschauLaden(link) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(linkStatus == .laedt)
                    }
                }
            }
        }
    }

    /// Liest die Produktdaten und füllt NUR leere Felder; Nutzereingaben werden nie überschrieben.
    private func linkVorschauLaden(_ link: String) async {
        linkStatus = .laedt
        let vorschau = await model.linkVorschau(url: link)
        // Link wurde inzwischen geändert oder geleert → Ergebnis verwerfen.
        guard materialURL.trimmingCharacters(in: .whitespacesAndNewlines) == link else { return }
        ausgewerteteLinks.insert(link)
        guard let vorschau else {
            linkStatus = .keineDaten
            return
        }

        var uebernommen: [String] = []
        func leer(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let name = vorschau.name, leer(title) { title = name; uebernommen.append("Name") }
        if let preis = vorschau.preis, preis > 0, leer(secondary),
           let dezimal = Decimal(string: String(preis)) {
            secondary = decimalPlainString(dezimal)
            uebernommen.append("Preis")
        }
        if let nummer = vorschau.artikelnummer, leer(articleNumber) { articleNumber = nummer; uebernommen.append("Artikelnummer") }
        if let lieferant = vorschau.lieferant, leer(supplier) { supplier = lieferant; uebernommen.append("Lieferant") }
        if let bild = vorschau.bildURL {
            materialImageURL = bild
            uebernommen.append("Bild")
        }

        let hatDaten = vorschau.name != nil || vorschau.preis != nil || vorschau.artikelnummer != nil
            || vorschau.lieferant != nil || vorschau.bildURL != nil
        linkStatus = !uebernommen.isEmpty ? .uebernommen(uebernommen) : (hatDaten ? .nichtsNeues : .keineDaten)

        // Bereinigter Link (ohne Tracking-Parameter) ersetzt die Eingabe; auch ihn nicht erneut auswerten.
        if vorschau.link != link, Self.istHTTPSLink(vorschau.link) {
            ausgewerteteLinks.insert(vorschau.link)
            materialURL = vorschau.link
        }
    }

    private func save() async {
        errorMessage = nil
        if kind == .appointment && !isAllDay && appointmentEndTime <= appointmentStartTime {
            errorMessage = "Die Endzeit muss nach der Startzeit liegen."
            return
        }
        isSaving = true
        defer { isSaving = false }

        do {
            if let editing {
                try await update(editing)
            } else {
                try await create()
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func create() async throws {
        switch kind {
        case .trade:
            let parsedBudget = Decimal(string: budget.replacingOccurrences(of: ",", with: ".")) ?? 0
            try await model.createTrade(name: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? secondary : title, company: secondary, tradeType: category, address: unit, phone: supplier, email: articleNumber, budget: parsedBudget, notes: notes)
        case .appointment:
            try await model.createAppointment(title: title, date: date, notes: notes, startTime: isAllDay ? nil : appointmentStartTime, endTime: isAllDay ? nil : appointmentEndTime, status: status, dependsOn: dependsOnID, durationDays: appointmentDays, location: unit)
        case .diary:
            let createdDiary = try await model.createDiaryEntry(date: date, notes: title, weather: secondary.isEmpty ? "bewölkt" : secondary, temperature: Int(temperature), presentTrades: supplier)
            if let data = quickAddPhotoData { await attachPhoto { try await model.addDiaryPhoto(createdDiary, imageData: data) } }
        case .task:
            let createdTask = try await model.createTask(title: title, priority: status == "geplant" ? "normal" : status, dueDate: date)
            if let data = quickAddPhotoData { await attachPhoto { try await model.addTaskPhoto(createdTask, imageData: data) } }
        case .material:
            // Bestell- und Lieferdatum nur für tatsächlich bestelltes Material setzen.
            let isOrdered = status != "geplant"
            try await model.createMaterial(name: title, quantity: decimal(amount, fallback: 1), unit: unit, supplier: supplier, articleNumber: articleNumber, price: decimal(secondary), priceActual: optionalDecimal(priceActualText), status: status, orderDate: isOrdered ? date : nil, deliveryDate: materialTerminAngaben.deliveryDate.flatMap { BaumioDateFormatter.shared.date(from: $0) }, notes: notes, fundingItemID: fundingItemID, url: materialURL, bereich: materialBereich, imageURL: materialImageURL, tradeID: materialTradeID, phaseID: materialPhaseID, areaID: materialAreaID, appointmentID: materialAppointmentID, termin: materialTerminAngaben)
        case .cost:
            let createdCost = try await model.createCost(
                title: title, amount: decimal(amount), category: category,
                status: status == "geplant" ? "offen" : status,
                invoiceReference: invoiceReference, notes: notes, fundingItemID: fundingItemID,
                invoiceDate: isInvoice ? invoiceDate : nil,
                dueDate: isInvoice ? costDueDate : nil,
                laborAmount: isInvoice ? decimal(laborAmountStr) : 0,
                machineAmount: isInvoice ? decimal(machineAmountStr) : 0,
                travelAmount: isInvoice ? decimal(travelAmountStr) : 0,
                warrantyEnd: isInvoice ? warrantyEnd : nil,
                paymentDate: isInvoice ? costPaymentDate : nil,
                supplier: supplier,
                tradeID: costTradeID
            )
            if let data = quickAddPhotoData { await attachPhoto { try await model.addCostPhoto(createdCost, imageData: data) } }
        case .offer:
            try await model.createOffer(title: title, company: secondary, amount: decimal(amount), validUntil: endDate, status: status, notes: notes, fundingItemID: fundingItemID, scope: offerScope)
        case .defect:
            let createdDefect = try await model.createDefect(description: title, trade: defectTrade, responsible: defectResponsible, deadline: defectDeadline, severity: severity, importance: importance, status: status, floorPlanID: defectFloorPlanID, pinX: defectPinX, pinY: defectPinY)
            if let data = quickAddPhotoData { await attachPhoto { try await model.addDefectPhoto(createdDefect, imageData: data) } }
        case .timeLog:
            let totalMinutes = (Int(hours) ?? 0) * 60 + (Int(minutes) ?? 0)
            guard totalMinutes > 0 else {
                throw SupabaseError.requestFailed("Bitte gib eine Dauer größer als 0 an.")
            }
            try await model.createTimeLog(title: title, category: timeCategory, date: date, durationMinutes: totalMinutes, notes: notes)
        case .handover:
            try await model.createHandoverItem(item: title, room: secondary, tradeType: unit, notes: notes)
        case .funding:
            try await model.createFunding(name: title, provider: secondary, maxAmount: decimal(amount),
                                          status: status == "geplant" ? "geplant" : status,
                                          deadline: date, documentDeadline: nil,
                                          kfwG: false, kfwK: false, kfwE: false, kfwF: false, notes: notes)
        }
    }

    private func update(_ editing: EditingItem) async throws {
        switch editing {
        case .trade(let item):
            let parsedBudget = Decimal(string: budget.replacingOccurrences(of: ",", with: ".")) ?? 0
            try await model.updateTrade(item, name: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? secondary : title, company: secondary, tradeType: category, address: unit, phone: supplier, email: articleNumber, budget: parsedBudget, notes: notes)
        case .appointment(let item):
            try await model.updateAppointment(item, title: title, date: date, notes: notes, startTime: isAllDay ? nil : appointmentStartTime, endTime: isAllDay ? nil : appointmentEndTime, status: status, dependsOn: dependsOnID, durationDays: appointmentDays, location: unit)
        case .diary(let item):
            try await model.updateDiaryEntry(item, date: date, notes: title, weather: secondary.isEmpty ? "bewölkt" : secondary, temperature: Int(temperature), presentTrades: supplier)
        case .task(let item):
            try await model.updateTask(item, title: title, priority: status == "geplant" ? "normal" : status, dueDate: date)
        case .material(let item):
            try await model.updateMaterial(item, name: title, quantity: decimal(amount, fallback: 1), unit: unit, supplier: supplier, articleNumber: articleNumber, priceEstimated: optionalDecimal(secondary), priceActual: optionalDecimal(priceActualText), status: status, notes: notes, fundingItemID: fundingItemID, url: materialURL, bereich: materialBereich, imageURL: materialImageURL, tradeID: materialTradeID, phaseID: materialPhaseID, areaID: materialAreaID, appointmentID: materialAppointmentID, termin: materialTerminAngaben)
        case .cost(let item):
            try await model.updateCost(
                item, title: title, amount: decimal(amount), category: category,
                status: status == "geplant" ? "offen" : status,
                invoiceReference: invoiceReference, notes: notes, fundingItemID: fundingItemID,
                invoiceDate: isInvoice ? invoiceDate : nil,
                dueDate: isInvoice ? costDueDate : nil,
                laborAmount: isInvoice ? decimal(laborAmountStr) : 0,
                machineAmount: isInvoice ? decimal(machineAmountStr) : 0,
                travelAmount: isInvoice ? decimal(travelAmountStr) : 0,
                warrantyEnd: isInvoice ? warrantyEnd : nil,
                paymentDate: isInvoice ? costPaymentDate : nil,
                supplier: supplier,
                tradeID: costTradeID
            )
        case .offer(let item):
            try await model.updateOffer(item, title: title, company: secondary, amount: decimal(amount), validUntil: endDate, notes: notes, fundingItemID: fundingItemID, scope: offerScope)
            // Der im Formular gewählte Status wird getrennt gespeichert.
            if status != item.status {
                try await model.updateOfferStatus(item, status: status)
            }
        case .defect(let item):
            try await model.updateDefect(item, description: title, trade: defectTrade, responsible: defectResponsible, deadline: defectDeadline, severity: severity, importance: importance, status: status, floorPlanID: defectFloorPlanID, pinX: defectPinX, pinY: defectPinY)
        case .handover(let item):
            try await model.updateHandoverItem(item, itemText: title, room: secondary, tradeType: unit, notes: notes)
        case .timeLog(let item):
            let totalMinutes = (Int(hours) ?? 0) * 60 + (Int(minutes) ?? 0)
            guard totalMinutes > 0 else {
                throw SupabaseError.requestFailed("Bitte gib eine Dauer größer als 0 an.")
            }
            try await model.updateTimeLog(item, title: title, category: timeCategory, date: date, durationMinutes: totalMinutes, notes: notes)
        }
    }

    private func decimal(_ value: String, fallback: Decimal = 0) -> Decimal {
        Decimal(string: value.replacingOccurrences(of: ",", with: ".")) ?? fallback
    }

    /// Leeres oder ungültiges Feld → nil (wird als `null` gespeichert).
    private func optionalDecimal(_ value: String) -> Decimal? {
        let t = value.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : Decimal(string: t.replacingOccurrences(of: ",", with: "."))
    }

    /// Bereich wählen (Vorschläge) oder frei eintippen.
    @ViewBuilder
    private var materialBereichPicker: some View {
        let eigenTag = "__eigen"
        let vorschlaege = MaterialSortierung.vorschlaege
        let istEigen = materialBereichEigen || (!materialBereich.isEmpty && !vorschlaege.contains(materialBereich))
        Picker("Bereich", selection: Binding(
            get: { istEigen ? eigenTag : materialBereich },
            set: { neu in
                if neu == eigenTag {
                    materialBereichEigen = true
                } else {
                    materialBereichEigen = false
                    materialBereich = neu
                }
            }
        )) {
            Text(MaterialSortierung.ohneBereich).tag("")
            ForEach(vorschlaege, id: \.self) { Text($0).tag($0) }
            Text("Eigener Bereich …").tag(eigenTag)
        }
        if istEigen {
            TextField("Bereich (z. B. Terrasse)", text: $materialBereich)
        }
    }

    /// Gewerk, Bauphase/Etappe, Raum/Bereich und Arbeitsschritt zuordnen.
    @ViewBuilder
    private var materialZuordnungPickers: some View {
        let neuerRaumTag = UUID(uuidString: "00000000-0000-0000-0000-00000000A12E")
        Picker("Gewerk", selection: $materialTradeID) {
            Text("– keine –").tag(UUID?.none)
            ForEach(model.trades) { trade in
                Text(trade.company.isEmpty ? trade.name : trade.company).tag(UUID?.some(trade.id))
            }
        }
        Picker("Bauphase / Etappe", selection: $materialPhaseID) {
            Text("– keine –").tag(UUID?.none)
            ForEach(model.constructionPhases) { phase in
                Text(phase.name).tag(UUID?.some(phase.id))
            }
        }
        Picker("Raum / Bereich", selection: Binding<UUID?>(
            get: { neuerRaumAktiv ? neuerRaumTag : materialAreaID },
            set: { neu in
                if neu == neuerRaumTag {
                    neuerRaumAktiv = true
                } else {
                    neuerRaumAktiv = false
                    materialAreaID = neu
                }
            }
        )) {
            Text("– keine –").tag(UUID?.none)
            ForEach(model.areas) { area in
                Text(area.floor.isEmpty ? area.name : "\(area.name) (\(area.floor))").tag(UUID?.some(area.id))
            }
            Text("＋ Neuer Raum …").tag(neuerRaumTag)
        }
        if neuerRaumAktiv {
            HStack {
                TextField("Name des neuen Raums", text: $neuerRaumName)
                    .submitLabel(.done)
                Button(legtRaumAn ? "Wird angelegt …" : "Anlegen") {
                    legeRaumAn()
                }
                .disabled(legtRaumAn || neuerRaumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        Picker("Arbeitsschritt", selection: Binding<UUID?>(
            get: { materialAppointmentID },
            set: { neu in
                materialAppointmentID = neu
                // Gewerk und Bauphase vom Termin übernehmen, solange sie noch leer sind.
                guard let neu, let termin = model.schedule.first(where: { $0.id == neu }) else { return }
                if materialTradeID == nil { materialTradeID = termin.tradeID }
                if materialPhaseID == nil { materialPhaseID = termin.phaseID }
            }
        )) {
            Text("– keine –").tag(UUID?.none)
            ForEach(model.schedule) { termin in
                Text("\(termin.title) · \(Self.terminTag.string(from: termin.date))").tag(UUID?.some(termin.id))
            }
        }
    }

    /// Terminplanung: Lieferzeit, Besteller, Puffer, festes Datum, „Bestellbar erst nach“ und Liefertermin.
    @ViewBuilder
    private var materialTerminFelder: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Lieferzeit in Arbeitstagen (Richtwert \(MaterialTerminRechner.lieferzeitRichtwert(title)))", text: $materialLieferzeit)
                .keyboardType(.numberPad)
            Text("leer = Richtwert gilt")
                .font(.caption)
                .foregroundStyle(BaumioTheme.secondaryText)
        }
        Picker("Wer bestellt?", selection: $materialBesteller) {
            Text("Offen").tag("")
            Text("Ich").tag("selbst")
            Text("Handwerker").tag("handwerker")
        }
        VStack(alignment: .leading, spacing: 4) {
            TextField("Puffer vor dem Schritt in Arbeitstagen (Standard \(MaterialTerminRechner.pufferStandard))", text: $materialPuffer)
                .keyboardType(.numberPad)
            Text("leer = Standard gilt")
                .font(.caption)
                .foregroundStyle(BaumioTheme.secondaryText)
        }
        Toggle("Festes Datum statt Bauzeitplan", isOn: Binding(
            get: { materialFestesDatum != nil },
            set: { materialFestesDatum = $0 ? (materialFestesDatum ?? Date()) : nil }
        ))
        if materialFestesDatum != nil {
            DatePicker("Gebraucht am", selection: Binding(
                get: { materialFestesDatum ?? Date() },
                set: { materialFestesDatum = $0 }
            ), displayedComponents: .date)
        }
        Picker("Bestellbar erst nach", selection: $materialBestellbarNachID) {
            Text("– keine –").tag(UUID?.none)
            ForEach(model.schedule) { termin in
                Text("\(termin.title) · \(Self.terminTag.string(from: termin.date))").tag(UUID?.some(termin.id))
            }
        }
        if status == "bestellt" {
            Toggle("Liefertermin bekannt", isOn: Binding(
                get: { materialLiefertermin != nil },
                set: { materialLiefertermin = $0 ? (materialLiefertermin ?? Date()) : nil }
            ))
            if materialLiefertermin != nil {
                DatePicker("Liefertermin", selection: Binding(
                    get: { materialLiefertermin ?? Date() },
                    set: { materialLiefertermin = $0 }
                ), displayedComponents: .date)
            }
        }
    }

    /// Die Terminangaben des Formulars; geleerte Felder werden als `null` gespeichert.
    private var materialTerminAngaben: MaterialTerminAngaben {
        MaterialTerminAngaben(
            leadTimeDays: Int(materialLieferzeit.trimmingCharacters(in: .whitespaces)),
            neededDate: materialFestesDatum.map(BaumioDateFormatter.string(from:)),
            bufferDays: Int(materialPuffer.trimmingCharacters(in: .whitespaces)),
            orderer: materialBesteller.isEmpty ? nil : materialBesteller,
            orderAfterAppointmentID: materialBestellbarNachID,
            deliveryDate: materialLiefertermin.map(BaumioDateFormatter.string(from:))
        )
    }

    private static let terminTag: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM."
        return f
    }()

    /// Legt den Raum an (ohne Duplikat) und wählt ihn aus.
    private func legeRaumAn() {
        let name = neuerRaumName
        legtRaumAn = true
        model.handle {
            defer { legtRaumAn = false }
            let area = try await model.findOrCreateArea(name: name)
            materialAreaID = area.id
            neuerRaumAktiv = false
            neuerRaumName = ""
        }
    }

    /// Live-Summe im Material-Editor: Menge × (tatsächlicher, sonst geschätzter Einzelpreis).
    private var materialLiveSumme: (betrag: Decimal, tatsaechlich: Bool) {
        let menge = decimal(amount, fallback: 1)
        let ist = optionalDecimal(priceActualText)
        return (menge * (ist ?? optionalDecimal(secondary) ?? 0), ist != nil)
    }
}

struct ProjectEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    var editing: Project? = nil
    @State private var name = ""
    @State private var budget = ""
    @State private var description = ""
    @State private var address = ""
    @State private var status: ProjectStatus = .planned
    @State private var startDate = Date()
    @State private var endDate = Date().addingTimeInterval(60 * 60 * 24 * 180)
    @State private var eigenkapital = ""
    @State private var kredit = ""
    /// Regionales Preisniveau (nur beim Bearbeiten). Wird nur gesendet, wenn der Nutzer es ändert.
    @State private var preisfaktor = 1.0
    @State private var preisfaktorGeaendert = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var coverImageData: Data?
    @State private var coverPhotoItem: PhotosPickerItem?
    @State private var showingCoverCamera = false
    @State private var showingDeleteConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Titelbild") {
                    if let data = coverImageData, let uiImage = UIImage(data: data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .listRowInsets(EdgeInsets())
                    }
                    HStack(spacing: 16) {
                        if CameraCapturePicker.isAvailable {
                            Button { showingCoverCamera = true } label: {
                                Label("Kamera", systemImage: "camera")
                                    .font(.footnote.bold())
                                    .foregroundStyle(BaumioTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        PhotosPicker(selection: $coverPhotoItem, matching: .images) {
                            Label("Foto wählen", systemImage: "photo")
                                .font(.footnote.bold())
                                .foregroundStyle(BaumioTheme.accent)
                        }
                        if coverImageData != nil {
                            Button(role: .destructive) { coverImageData = nil } label: {
                                Image(systemName: "trash").foregroundStyle(BaumioTheme.danger)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("Projekt") {
                    TextField("Projektname", text: $name)
                        .accessibilityLabel("Projektname")
                    TextField("Budget (€)", text: $budget)
                        .decimalOnly($budget)
                        .accessibilityLabel("Budget")
                    Picker("Status", selection: $status) {
                        ForEach(ProjectStatus.allCases) { Text($0.rawValue).tag($0) }
                    }
                    DatePicker("Startdatum", selection: $startDate, displayedComponents: .date)
                    DatePicker("Geplantes Ende", selection: $endDate, displayedComponents: .date)
                    AddressAutofillField(placeholder: "Adresse (optional)", text: $address)
                    TextField("Beschreibung", text: $description, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityLabel("Beschreibung")
                }

                if editing != nil {
                    Section {
                        Picker("Preisniveau deiner Region", selection: Binding(
                            get: { preisfaktor },
                            set: { preisfaktor = $0; preisfaktorGeaendert = true }
                        )) {
                            ForEach(Self.preisniveaus, id: \.faktor) { Text($0.titel).tag($0.faktor) }
                            if !Self.preisniveaus.contains(where: { abs($0.faktor - preisfaktor) < 0.001 }) {
                                Text("Eigener Wert (×\(preisfaktor.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_DE")))))").tag(preisfaktor)
                            }
                        }
                    } footer: {
                        Text("Der Bauplan-Check passt die üblichen Handwerkerpreise daran an.")
                    }
                }

                Section("Finanzierung") {
                    TextField("Eigenkapital (€)", text: $eigenkapital)
                        .decimalOnly($eigenkapital)
                        .accessibilityLabel("Eigenkapital")
                    TextField("Baudarlehen / Kredit (€)", text: $kredit)
                        .decimalOnly($kredit)
                        .accessibilityLabel("Baudarlehen")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(BaumioTheme.warning)
                    }
                }

                if editing != nil {
                    Section {
                        Button("Projekt löschen", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    }
                } else {
                    Section {
                        Text("Adresse und Objekt werden in der Web-App über die Tabelle objects verwaltet.")
                            .font(.footnote)
                            .foregroundStyle(BaumioTheme.secondaryText)
                    }
                }
            }
            .navigationTitle(editing == nil ? "Projekt anlegen" : "Projekt bearbeiten")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Speichert" : "Speichern") {
                        Task { await save() }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
        .baumioBackground()
        .onAppear { prefill() }
        .deleteConfirmation("Projekt löschen?", isPresented: $showingDeleteConfirmation, message: "Das Projekt \"\(editing?.name ?? "")\" und alle zugehörigen Daten (Kosten, Mängel, Fotos, Dokumente) werden unwiderruflich gelöscht.") {
            Task {
                if let project = editing {
                    do {
                        try await model.deleteProject(project)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
        .sheet(isPresented: $showingCoverCamera) {
            CameraCapturePicker { data in
                coverImageData = ImageCompression.compressedJPEG(from: data) ?? data
            }
        }
        .onChange(of: coverPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    coverImageData = ImageCompression.compressedJPEG(from: data) ?? data
                }
                coverPhotoItem = nil
            }
        }
    }

    private static func coverImageURL(for projectID: UUID) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("project_cover_\(projectID.uuidString).jpg")
    }

    private static let preisniveaus: [(faktor: Double, titel: String)] = [
        (0.85, "Ländlich (ca. −15 %)"),
        (1.0, "Bundesdurchschnitt"),
        (1.15, "Großstadt (ca. +15 %)"),
        (1.3, "Teurer Ballungsraum, z. B. München (ca. +30 %)"),
    ]

    private func prefill() {
        guard let project = editing else { return }
        name = project.name
        budget = project.budget > 0 ? NSDecimalNumber(decimal: project.budget).stringValue : ""
        description = project.description
        address = project.address
        status = project.status
        startDate = project.startDate
        endDate = project.plannedEndDate
        eigenkapital = project.eigenkapital > 0 ? NSDecimalNumber(decimal: project.eigenkapital).stringValue : ""
        kredit = project.kredit > 0 ? NSDecimalNumber(decimal: project.kredit).stringValue : ""
        preisfaktor = project.preisfaktor
        coverImageData = try? Data(contentsOf: Self.coverImageURL(for: project.id))
    }

    private func save() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        let parsedBudget = Decimal(string: budget.replacingOccurrences(of: ",", with: ".")) ?? 0
        let parsedEigenkapital = Decimal(string: eigenkapital.replacingOccurrences(of: ",", with: ".")) ?? 0
        let parsedKredit = Decimal(string: kredit.replacingOccurrences(of: ",", with: ".")) ?? 0
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let project = editing {
                try await model.updateProject(project, name: trimmedName, budget: parsedBudget, status: status, description: description.trimmingCharacters(in: .whitespacesAndNewlines), startDate: startDate, endDate: endDate, eigenkapital: parsedEigenkapital, kredit: parsedKredit, address: address.trimmingCharacters(in: .whitespacesAndNewlines), preisfaktor: preisfaktorGeaendert ? preisfaktor : nil)
                saveCoverImage(for: project.id)
            } else {
                try await model.createProject(name: trimmedName, budget: parsedBudget, status: status, description: description.trimmingCharacters(in: .whitespacesAndNewlines), startDate: startDate, endDate: endDate, address: address.trimmingCharacters(in: .whitespacesAndNewlines))
                // `createProject` wählt das neue Projekt automatisch aus.
                if let created = model.selectedProject {
                    saveCoverImage(for: created.id)
                }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveCoverImage(for projectID: UUID) {
        let url = Self.coverImageURL(for: projectID)
        if let data = coverImageData {
            try? data.write(to: url)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: – Team-Übersicht (Business)

struct TeamOverviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel

    private var byProject: [(name: String, members: [ProjectMember])] {
        let grouped = Dictionary(grouping: model.allTeamMembers) { $0.projectID }
        return grouped.map { (key, members) in
            let name = members.first?.projectName ?? model.projects.first(where: { $0.id == key })?.name ?? "Projekt"
            return (name: name, members: members)
        }.sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.allTeamMembers.isEmpty {
                    ContentUnavailableView("Noch keine Mitglieder", systemImage: "person.3", description: Text("Lade Mitglieder in deine Projekte ein und sie erscheinen hier."))
                } else {
                    ForEach(byProject, id: \.name) { group in
                        Section(group.name) {
                            ForEach(group.members) { member in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(member.invitedEmail)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Text(member.role.displayName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    StatusBadge(
                                        title: member.status == .accepted ? "Aktiv" : "Ausstehend",
                                        color: member.status == .accepted ? BaumioTheme.success : BaumioTheme.warning
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Team-Übersicht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

// MARK: – Projektmitglieder

struct MembersView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: BaumioAppViewModel
    @State private var inviteEmail = ""
    @State private var inviteRole: MemberRole = .viewer
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var shareItem: ShareableText?
    @State private var removingMember: ProjectMember?

    var body: some View {
        NavigationStack {
            List {
                if !model.pendingInvites.isEmpty {
                    Section("Offene Einladungen für dich") {
                        ForEach(model.pendingInvites) { invite in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(invite.projectName.isEmpty ? "Projekt-Einladung" : invite.projectName)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(BaumioTheme.primaryText)
                                Text(invite.role.displayName)
                                    .font(.caption)
                                    .foregroundStyle(BaumioTheme.secondaryText)
                                HStack(spacing: 12) {
                                    Button("Annehmen") {
                                        model.handle { try await model.acceptInvite(invite) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(BaumioTheme.success)
                                    Button("Ablehnen", role: .destructive) {
                                        model.handle { try await model.declineInvite(invite) }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                .font(.subheadline)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                Section {
                    if model.isBusiness {
                        Label("Unbegrenzte Mitglieder (Business)", systemImage: "building.2.fill")
                            .font(.caption)
                            .foregroundStyle(BaumioTheme.accent)
                    } else if model.isPro {
                        let used = model.projectMembers.count
                        let max = model.maxMembersPerProject
                        HStack {
                            Text("\(used) von \(max) Mitglieder genutzt (Pro)")
                                .font(.caption)
                                .foregroundStyle(used >= max ? BaumioTheme.warning : BaumioTheme.secondaryText)
                            Spacer()
                            if used >= max {
                                Text("Limit erreicht")
                                    .font(.caption.bold())
                                    .foregroundStyle(BaumioTheme.warning)
                            }
                        }
                    }

                    let atLimit = !model.isBusiness && model.isPro && model.projectMembers.count >= model.maxMembersPerProject

                    if atLimit {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pro-Limit erreicht")
                                .font(.subheadline.bold())
                                .foregroundStyle(BaumioTheme.primaryText)
                            Text("Mit Business kannst du unbegrenzt Architekten, Bauleiter und Partner einladen.")
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.secondaryText)
                            Button("Auf Business upgraden") {
                                model.selectedSection = .pricing
                            }
                            .font(.caption.bold())
                            .foregroundStyle(BaumioTheme.accent)
                        }
                        .padding(.vertical, 4)
                    } else {
                        TextField("E-Mail-Adresse", text: $inviteEmail)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Picker("Rolle", selection: $inviteRole) {
                            ForEach(MemberRole.allCases) { Text($0.displayName).tag($0) }
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(BaumioTheme.danger)
                        }
                        Button(isSaving ? "Einladen …" : "Einladen") {
                            Task { await invite() }
                        }
                        .disabled(inviteEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                    }
                } header: {
                    Text("Mitglieder einladen")
                }

                if !model.projectMembers.isEmpty {
                    Section("Aktuell eingeladen") {
                        ForEach(model.projectMembers) { member in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(member.invitedEmail)
                                        .font(.subheadline)
                                        .foregroundStyle(BaumioTheme.primaryText)
                                    HStack(spacing: 6) {
                                        Text(member.role.displayName)
                                            .font(.caption)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                        Text("·")
                                            .font(.caption)
                                            .foregroundStyle(BaumioTheme.secondaryText)
                                        Text(member.status == .accepted ? "Akzeptiert" : "Ausstehend")
                                            .font(.caption)
                                            .foregroundStyle(member.status == .accepted ? BaumioTheme.success : BaumioTheme.warning)
                                    }
                                }
                                Spacer()
                                Image(systemName: member.status == .accepted ? "checkmark.circle.fill" : "clock")
                                    .foregroundStyle(member.status == .accepted ? BaumioTheme.success : BaumioTheme.warning)
                            }
                            .swipeActions(edge: .trailing) {
                                Button("Entfernen", role: .destructive) { removingMember = member }
                            }
                        }
                    }
                }

                Section {
                    Text("Eingeladene Personen erhalten Zugriff auf alle Daten des aktuell gewählten Projekts. Pro-Abo erforderlich.")
                        .font(.caption)
                        .foregroundStyle(BaumioTheme.secondaryText)
                }
            }
            .navigationTitle("Projektmitglieder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .onAppear {
                model.handle { try await model.loadPendingInvites() }
            }
            .deleteConfirmation("Mitglied entfernen?", item: $removingMember, message: { "\($0.invitedEmail) verliert den Zugriff auf das Projekt." }) { member in
                model.handle { try await model.removeMember(member) }
            }
            .sheet(item: $shareItem) { item in
                ShareLink(item: item.text) {
                    Label("Einladung teilen", systemImage: "square.and.arrow.up")
                }
                .padding()
                .presentationDetents([.height(120)])
            }
        }
    }

    private func invite() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        let emailToInvite = inviteEmail
        let projectName = model.selectedProject?.name ?? "Baumio-Projekt"
        do {
            try await model.inviteMember(email: emailToInvite, role: inviteRole)
            inviteEmail = ""
            shareItem = ShareableText(text: """
                Du wurdest zu „\(projectName)" auf Baumio eingeladen!

                So startest du:
                1. Lade Baumio kostenlos im App Store: https://baumio.eu/download
                2. Erstelle ein Konto mit genau dieser E-Mail: \(emailToInvite.trimmingCharacters(in: .whitespacesAndNewlines))
                3. Öffne Einstellungen → Projektmitglieder → Einladung annehmen

                Fertig – du siehst dann das Projekt direkt in deiner Projektliste.
                """)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: – Finanzierungsübersicht

struct FinanzierungsCard: View {
    let project: Project
    let foerderungSumme: Decimal
    let geplanteSumme: Decimal

    private var gesamtFinanzierung: Decimal { project.eigenkapital + project.kredit + foerderungSumme }
    private var differenz: Decimal { gesamtFinanzierung - geplanteSumme }
    private var hatLuecke: Bool { differenz < 0 }

    var body: some View {
        BaumioCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "building.columns")
                        .foregroundStyle(BaumioTheme.accent)
                    Text("Finanzierungsübersicht")
                        .font(.headline)
                        .foregroundStyle(BaumioTheme.primaryText)
                }

                HStack(spacing: 8) {
                    if project.eigenkapital > 0 {
                        finanzTile("Eigenkapital", project.eigenkapital, color: BaumioTheme.success)
                    }
                    if project.kredit > 0 {
                        finanzTile("Baudarlehen", project.kredit, color: BaumioTheme.info)
                    }
                    if foerderungSumme > 0 {
                        finanzTile("Förderungen", foerderungSumme, color: BaumioTheme.accent)
                    }
                }

                Divider()

                VStack(spacing: 6) {
                    finanzRow("Gesamtfinanzierung", gesamtFinanzierung, bold: true)
                    finanzRow("Geplante Kosten", geplanteSumme)
                    HStack {
                        Text(hatLuecke ? "Finanzierungslücke" : "Puffer")
                            .font(.subheadline)
                            .foregroundStyle(hatLuecke ? BaumioTheme.danger : BaumioTheme.success)
                        Spacer()
                        Text((hatLuecke ? -differenz : differenz).euroString)
                            .font(.subheadline.bold())
                            .foregroundStyle(hatLuecke ? BaumioTheme.danger : BaumioTheme.success)
                    }
                }
            }
        }
    }

    private func finanzTile(_ label: String, _ amount: Decimal, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(amount.euroString)
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(label)
                .font(.caption2)
                .foregroundStyle(BaumioTheme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(BaumioTheme.elevatedSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func finanzRow(_ label: String, _ amount: Decimal, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(bold ? .subheadline.bold() : .subheadline)
                .foregroundStyle(BaumioTheme.secondaryText)
            Spacer()
            Text(amount.euroString)
                .font(bold ? .subheadline.bold() : .subheadline)
                .foregroundStyle(BaumioTheme.primaryText)
        }
    }
}

func statusColor(_ status: WorkStatus) -> Color {
    switch status {
    case .planned: BaumioTheme.secondaryText
    case .active: BaumioTheme.accent
    case .done: BaumioTheme.success
    case .blocked: BaumioTheme.danger
    }
}

func priorityColor(_ priority: Priority) -> Color {
    switch priority {
    case .low: BaumioTheme.secondaryText
    case .medium: BaumioTheme.warning
    case .high: BaumioTheme.danger
    }
}

extension Decimal {
    private static let euroFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "EUR"
        formatter.locale = Locale(identifier: "de_DE")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    var euroString: String {
        Self.euroFormatter.string(from: NSDecimalNumber(decimal: self)) ?? "0,00 €"
    }
}
