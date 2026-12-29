import Foundation
import Observation
import StoreKit
import UserNotifications
import UIKit

@MainActor
@Observable
final class BaumioAppViewModel {
    var hasCompletedOnboarding = false
    var isAuthenticated = false
    var selectedSection: BaumioSection = .dashboard
    var selectedProject: Project?
    var email = ""
    var password = ""
    var authError: String?
    var authInfo: String?
    /// true, wenn der Login an einer unbestätigten E-Mail scheiterte → Button „Mail erneut senden“.
    var showResendConfirmation = false
    var isLoading = false
    /// true, solange Projektliste oder Projektdaten vom Server geladen werden (Skeleton statt Leer-Zustand).
    var isLoadingData = false
    /// Fehler einer Aktion (Status ändern, Löschen …) – wird als Alert angezeigt.
    var actionError: String? {
        didSet {
            // Gratis-Grenzen zeigen den Premium-Hinweis statt eines Fehler-Toasts.
            if let actionError, actionError == PlanLimitPresenter.lastText { self.actionError = nil }
        }
    }
    /// Wird auf true gesetzt wenn der Nutzer Benachrichtigungen in den Systemeinstellungen blockiert hat.
    var notificationPermissionDenied = false

    /// Plan aus Supabase: "free", "pro" oder "business" (plattformübergreifend, auch für die Website).
    var profilePlan: String = "free"
    let store = StoreManager()
    var allTeamMembers: [ProjectMember] = []

    /// Im kostenlosen Plan: 1 Projekt, 5 Gewerke, 10 Kostenpositionen, 3 Mängel pro Projekt.
    static let freeProjectLimit = 1
    static let freeTradeLimit = 5
    static let freeCostLimit = 10
    static let freeDefectLimit = 3

    var projects: [Project]
    var trades: [Trade]
    var schedule: [ScheduleItem]
    var diary: [DiaryEntry]
    var tasks: [TaskItem]
    var materials: [MaterialItem]
    var documents: [DocumentItem]
    var costs: [CostItem]
    var offers: [OfferItem]
    var defects: [DefectItem]
    var funding: [FundingItem]
    var reviews: [ReviewItem]
    var timeLogs: [TimeLogItem] = []
    var handoverItems: [HandoverItem] = []
    var floorPlans: [FloorPlan] = []
    /// Bauphasen/Etappen und Räume/Bereiche des Projekts (Zuordnung von Material).
    var constructionPhases: [ConstructionPhase] = []
    var areas: [ProjectArea] = []
    /// Sichtbare Bauplan-Richtwerte (nur geprüfte, aktive Regeln).
    var bauplanRegeln: [Richtwert] = []
    private var bauplanRegelnLoaded = false
    var abnahmen: [AbnahmeRecord] = []
    var projectMembers: [ProjectMember] = []
    var pendingInvites: [ProjectMember] = []
    var displayName = UserDefaults.standard.string(forKey: "baumio.displayName") ?? ""
    /// true, solange eine gespeicherte Sitzung beim App-Start wiederhergestellt wird (zeigt einen Ladebildschirm statt des Onboardings).
    var isRestoringSession = false
    var triggerReviewRequest = false
    /// Fotos je Mangel, Tagebucheintrag, Kostenposition und Aufgabe (Schlüssel = Eintrags-ID).
    var defectPhotos: [UUID: [PhotoRef]] = [:]
    var diaryPhotos: [UUID: [PhotoRef]] = [:]
    var costPhotos: [UUID: [PhotoRef]] = [:]
    var taskPhotos: [UUID: [PhotoRef]] = [:]
    /// Kommentare je Mangel (Schlüssel = Mangel-ID).
    var defectComments: [UUID: [DefectComment]] = [:]
    let pricingPlans = DemoData.pricingPlans

    private let supabase = SupabaseService()
    private var supabaseSession: SupabaseSession?
    private var sessionExpiresAt: Date?
    private var loadDetailsTask: Task<Void, Error>?
    /// Laufende Token-Erneuerung – parallele Aufrufe teilen sich eine Anfrage (Refresh-Tokens rotieren).
    private var refreshTask: Task<Void, Error>?
    private var isTouchingPlatform = false

    init() {
        projects = DemoData.projects
        trades = DemoData.trades
        schedule = DemoData.schedule
        diary = DemoData.diary
        tasks = DemoData.tasks
        materials = DemoData.materials
        documents = DemoData.documents
        costs = DemoData.costs
        offers = DemoData.offers
        defects = DemoData.defects
        funding = DemoData.funding
        reviews = DemoData.reviews
        selectedProject = DemoData.projects.first

        // Kauf, Wiederherstellen oder Verlängerung → Server prüft die Transaktion und setzt profiles.plan.
        store.onEntitlementChanged = { [weak self] snapshot in
            await self?.syncEntitlementToServer(snapshot)
        }

        if !supabase.isConfigured {
            authInfo = "Demo-Modus: Supabase ist vorbereitet, aber noch nicht konfiguriert."
        } else if SessionStore.load()?.refreshToken != nil {
            isRestoringSession = true
        }
    }

    var usesSupabase: Bool {
        supabase.isConfigured
    }

    /// Pro ist freigeschaltet, wenn ein aktives App-Abo besteht ODER der Supabase-Status pro/business ist.
    var isPro: Bool {
        store.isSubscribed || profilePlan == "pro" || profilePlan == "business"
    }

    /// Business ist ausschließlich manuell über Supabase vergeben.
    var isBusiness: Bool {
        profilePlan == "business"
    }

    /// Max. Mitglieder pro Projekt: Free = 0, Pro = 2, Business = unbegrenzt.
    var maxMembersPerProject: Int {
        isBusiness ? 999 : (isPro ? 2 : 0)
    }

    var canCreateProject: Bool {
        // Nur eigene Projekte zählen – geteilte Projekte (Einladungen) belegen das Limit nicht.
        isPro || projects.filter { isOwner(of: $0) }.count < Self.freeProjectLimit
    }

    var canCreateTrade: Bool {
        isPro || trades.count < Self.freeTradeLimit
    }

    var canCreateCost: Bool {
        isPro || costs.count < Self.freeCostLimit
    }

    /// Alle vorhandenen Mängel des Projekts zählen, auch behobene.
    var canCreateDefect: Bool {
        isPro || defects.count < Self.freeDefectLimit
    }

    var openTasks: [TaskItem] {
        tasks.filter { !$0.isDone }
    }

    var dueTodayCount: Int {
        let tomorrow = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date.distantFuture)
        let dueTasks = tasks.filter { !$0.isDone && $0.dueDate < tomorrow }.count
        let dueDefects = defects.filter { $0.status != "Behoben" && $0.deadline < tomorrow }.count
        let dueInvoices = costs.filter {
            guard let due = $0.dueDate else { return false }
            return due < tomorrow && !["bezahlt", "storniert"].contains($0.status.lowercased())
        }.count
        return dueTasks + dueDefects + dueInvoices
    }

    // MARK: - Projektfortschritt (wie im Portal: Mittel aus 4 Dimensionen)

    var progressTasks: Int {
        guard !tasks.isEmpty else { return 0 }
        return Int((Double(tasks.filter(\.isDone).count) / Double(tasks.count) * 100).rounded())
    }

    var progressCosts: Int {
        selectedProject?.progressByCosts ?? 0
    }

    var progressMaterials: Int {
        guard !materials.isEmpty else { return 0 }
        let ordered = materials.filter { ["Bestellt", "Geliefert", "Verbaut"].contains($0.deliveryStatus) }.count
        return Int((Double(ordered) / Double(materials.count) * 100).rounded())
    }

    var progressTimeline: Int {
        guard !schedule.isEmpty else { return 0 }
        let done = schedule.filter { $0.status == .done }.count
        return Int((Double(done) / Double(schedule.count) * 100).rounded())
    }

    var overallProgress: Int {
        Int((Double(progressTasks + progressCosts + progressMaterials + progressTimeline) / 4.0).rounded())
    }

    var totalTrackedMinutes: Int {
        timeLogs.reduce(0) { $0 + $1.durationMinutes }
    }

    /// Formatiert Minuten als "X h Y min".
    var totalTrackedTimeText: String {
        let minutes = totalTrackedMinutes
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        if rest == 0 { return "\(hours) h" }
        return "\(hours) h \(rest) min"
    }

    /// Plan/Bestellt/Bezahlt-Anteile einer Materialposition – exakt wie die Website:
    /// Betrag = Einzelpreis × Menge; verbaut → bezahlt, bestellt/geliefert → beauftragt.
    func materialCostShares(_ material: MaterialItem) -> (planned: Decimal, ordered: Decimal, paid: Decimal) {
        let total = material.price * material.quantity
        let planned = total
        let ordered = ["Bestellt", "Geliefert", "Verbaut"].contains(material.deliveryStatus) ? total : 0
        let paid = material.deliveryStatus == "Verbaut" ? total : 0
        return (planned, ordered, paid)
    }

    /// Materialsummen (für die zusammengefasste Zeile in der Kostenliste).
    var materialCostTotals: (planned: Decimal, ordered: Decimal, paid: Decimal) {
        materials.reduce((planned: 0, ordered: 0, paid: 0)) { acc, material in
            let s = materialCostShares(material)
            return (acc.planned + s.planned, acc.ordered + s.ordered, acc.paid + s.paid)
        }
    }

    /// Stornierte Positionen zählen in keiner Summe mit.
    private var activeCosts: [CostItem] {
        costs.filter { $0.status.lowercased() != "storniert" }
    }

    var paidCosts: Decimal {
        activeCosts.reduce(0) { $0 + $1.paid } + materials.reduce(0) { $0 + materialCostShares($1).paid }
    }

    var plannedCosts: Decimal {
        activeCosts.reduce(0) { $0 + $1.planned } + materials.reduce(0) { $0 + materialCostShares($1).planned }
    }

    var orderedCosts: Decimal {
        activeCosts.reduce(0) { $0 + $1.ordered } + materials.reduce(0) { $0 + materialCostShares($1).ordered }
    }

    var openDefects: [DefectItem] {
        defects.filter { $0.status != "Behoben" }
    }

    func startFree() {
        hasCompletedOnboarding = true

        if supabase.isConfigured {
            authInfo = "Bitte registriere dich oder logge dich ein, damit Baumio deine Supabase-Daten lädt."
            isAuthenticated = false
        } else {
            isAuthenticated = true
        }
    }

    func showLogin() {
        hasCompletedOnboarding = true
        isAuthenticated = false
    }

    func login() async {
        showResendConfirmation = false
        authError = nil
        authInfo = nil
        email = email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard email.contains("@"), password.count >= 6 else {
            authError = "Bitte gib eine gültige E-Mail-Adresse und ein Passwort mit mindestens 6 Zeichen ein."
            return
        }

        guard supabase.isConfigured else {
            authInfo = "Demo-Modus aktiv. Trage SUPABASE_URL und SUPABASE_ANON_KEY ein, um echte Anmeldung zu nutzen."
            isAuthenticated = true
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            setSession(try await supabase.signIn(email: email, password: password))
            persistSession()
            clearLocalData()
            try await loadProjects()
            await refreshProStatus()
            registerDeviceIfNeeded(force: true)
            password = ""
            isAuthenticated = true
        } catch {
            showResendConfirmation = (error as? SupabaseError).map { if case .emailNotConfirmed = $0 { true } else { false } } ?? false
            authError = error.localizedDescription
        }
    }

    /// Sendet die Bestätigungs-Mail erneut (Button nach „E-Mail noch nicht bestätigt“).
    func resendConfirmationEmail() async {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@") else { return }
        do {
            try await supabase.resendConfirmation(email: address)
            showResendConfirmation = false
            authError = nil
            authInfo = "Wir haben dir die Bestätigungs-Mail erneut geschickt."
        } catch {
            authError = error.localizedDescription
        }
    }

    /// Stellt eine gespeicherte Sitzung beim App-Start wieder her (angemeldet bleiben).
    func restoreSession() async {
        defer { isRestoringSession = false }
        guard supabaseSession == nil, supabase.isConfigured, let stored = SessionStore.load(), let refreshToken = stored.refreshToken else { return }
        do {
            let refreshed = try await supabase.refreshSession(refreshToken: refreshToken)
            setSession(refreshed)
            persistSession()
            hasCompletedOnboarding = true
            try await loadProjects()
            await refreshProStatus()
            registerDeviceIfNeeded()
            isAuthenticated = true
        } catch is URLError {
            // Kein Netz beim App-Start: gespeicherte Sitzung behalten und die App trotzdem öffnen.
            // Der Token gilt als abgelaufen und wird bei der ersten Anfrage erneuert (Pull-to-Refresh lädt die Daten).
            supabaseSession = stored
            sessionExpiresAt = .distantPast
            store.accountToken = stored.user?.id
            hasCompletedOnboarding = true
            isAuthenticated = true
            actionError = "Keine Internetverbindung. Ziehe zum Aktualisieren nach unten, sobald du wieder online bist."
        } catch {
            // Auth-Fehler (Token widerrufen, abgelaufen) → Session löschen
            SessionStore.clear()
        }
    }

    func logout() {
        loadDetailsTask?.cancel()
        loadDetailsTask = nil
        supabaseSession = nil
        SessionStore.clear()
        Task {
            await ErrorLogger.shared.clearSession()
            await DeviceRegistrationService.shared.resetThrottle()
        }
        store.reset()
        AIScanConsentService.shared.resetLocal()
        KIPruefungConsentService.shared.revoke()
        UserDefaults.standard.removeObject(forKey: "favoriteFirmsData")
        UserDefaults.standard.removeObject(forKey: "baumio.displayName")
        UserDefaults.standard.removeObject(forKey: "notificationsEnabled")
        UserDefaults.standard.removeObject(forKey: "calendarExportedIDs")
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        displayName = ""
        profilePlan = "free"
        email = ""
        password = ""
        clearLocalData()
        isAuthenticated = false
        selectedSection = .dashboard
    }

    /// Löscht das Konto über den Web-Endpunkt (Storage, Stripe-Abo, Account) und entfernt danach alle lokalen Daten.
    func deleteAccount() async throws {
        let accessToken = try await validAccessToken()
        try await AccountDeletionService.deleteAccount(accessToken: accessToken)

        // Der Account existiert nicht mehr: Sitzung lokal verwerfen (kein Server-Logout, das Token ist ungültig).
        logout()
        await DeviceRegistrationService.shared.wipe()
        wipeLocalAppData()
        hasCompletedOnboarding = true
        authInfo = "Dein Konto wurde gelöscht."
    }

    /// Entfernt UserDefaults, Caches, temporäre und heruntergeladene Dateien sowie geplante Benachrichtigungen.
    private func wipeLocalAppData() {
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        URLCache.shared.removeAllCachedResponses()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        let fileManager = FileManager.default
        var directories = [fileManager.temporaryDirectory]
        directories += fileManager.urls(for: .cachesDirectory, in: .userDomainMask)
        directories += fileManager.urls(for: .documentDirectory, in: .userDomainMask)
        for directory in directories {
            let items = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for item in items { try? fileManager.removeItem(at: item) }
        }
    }

    /// Meldet das Gerät im Hintergrund an (nach Login, bei Rückkehr in den Vordergrund – höchstens alle 6 Stunden).
    func registerDeviceIfNeeded(force: Bool = false) {
        guard let accessToken = supabaseSession?.accessToken else { return }
        Task { await DeviceRegistrationService.shared.register(accessToken: accessToken, force: force) }
    }

    // MARK: - KI-Scan-Einwilligung

    /// Erteilt die Einwilligung (lokal sofort, Server im Hintergrund).
    func grantAIScanConsent() {
        AIScanConsentService.shared.grant()
        syncAIScanConsent()
    }

    /// Widerruft die Einwilligung (lokal sofort, Server im Hintergrund).
    func revokeAIScanConsent() {
        AIScanConsentService.shared.revoke()
        syncAIScanConsent()
    }

    /// Sendet offene Entscheidungen nach und übernimmt den Serverstand (nach Login, Start und Rückkehr in den Vordergrund).
    func syncAIScanConsent() {
        guard supabaseSession != nil, supabase.isConfigured else { return }
        Task {
            guard let token = try? await validAccessToken() else { return }
            await AIScanConsentService.shared.sync(accessToken: token)
        }
    }

    private func persistSession() {
        if let supabaseSession {
            SessionStore.save(supabaseSession)
        }
    }

    private func setSession(_ session: SupabaseSession) {
        supabaseSession = session
        let userID = session.user?.id
        let token = session.accessToken
        store.accountToken = userID
        Task { await ErrorLogger.shared.setSession(userID: userID, accessToken: token) }
        if let expiresIn = session.expiresIn {
            sessionExpiresAt = Date().addingTimeInterval(Double(expiresIn))
        }
    }

    /// Erneuert den Access-Token (z. B. nach einem 401). Parallele Aufrufe teilen sich eine einzige Anfrage,
    /// da Supabase Refresh-Tokens rotiert. Wirft `missingSession` wenn kein Refresh-Token vorhanden ist.
    private func ensureFreshToken() async throws {
        if let refreshTask {
            return try await refreshTask.value
        }
        guard let refreshToken = supabaseSession?.refreshToken else {
            throw SupabaseError.missingSession
        }
        let task = Task { @MainActor in
            let refreshed = try await self.supabase.refreshSession(refreshToken: refreshToken)
            self.setSession(refreshed)
            self.persistSession()
        }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    /// Liefert einen gültigen Access-Token und erneuert ihn vorher, wenn er in weniger als 120 Sekunden abläuft.
    private func validAccessToken() async throws -> String {
        guard supabaseSession != nil else { throw SupabaseError.missingSession }
        if let expiresAt = sessionExpiresAt, expiresAt.timeIntervalSinceNow < 120 {
            try await ensureFreshToken()
        }
        guard let token = supabaseSession?.accessToken else { throw SupabaseError.missingSession }
        return token
    }

    func signInWithApple(idToken: String, nonce: String) async {
        authError = nil
        authInfo = nil

        guard supabase.isConfigured else {
            authInfo = "Sign in with Apple ist vorbereitet. Im Demo-Modus ohne Supabase wird fortgefahren."
            hasCompletedOnboarding = true
            isAuthenticated = true
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            setSession(try await supabase.signInWithApple(idToken: idToken, nonce: nonce))
            persistSession()
            await markAppleSignupSource()
            clearLocalData()
            try await loadProjects()
            await refreshProStatus()
            registerDeviceIfNeeded(force: true)
            hasCompletedOnboarding = true
            isAuthenticated = true
        } catch {
            authError = error.localizedDescription
        }
    }

    func register() async {
        authError = nil
        authInfo = nil
        email = email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard email.contains("@"), password.count >= 6 else {
            authError = "Die Registrierung benötigt eine gültige E-Mail-Adresse und ein sicheres Passwort."
            return
        }

        guard supabase.isConfigured else {
            authInfo = "Registrierung ist vorbereitet. Im Demo-Modus wird ohne Supabase fortgefahren."
            isAuthenticated = true
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            if let session = try await supabase.signUp(email: email, password: password) {
                setSession(session)
                persistSession()
            } else {
                password = ""
                authInfo = "Fast geschafft. Bitte bestätige deine E-Mail, dann kannst du dich anmelden."
                return
            }
            clearLocalData()
            try await loadProjects()
            await refreshProStatus()
            registerDeviceIfNeeded(force: true)
            password = ""
            isAuthenticated = true
        } catch {
            password = ""
            authError = error.localizedDescription
        }
    }

    /// Liest den Pro-Status aus Supabase und gleicht ihn mit dem App-Abo ab.
    func refreshProStatus() async {
        await store.refreshSubscriptionStatus()

        guard let userID = supabaseSession?.user?.id else { return }
        do {
            let token = try await validAccessToken()
            profilePlan = try await supabase.fetchPlan(userID: userID, accessToken: token)
        } catch {
            // Profil noch nicht angelegt o. Ä. – Pro bleibt beim App-Abo-Status.
        }

        // Läuft das Abo lokal, der Server kennt es aber nicht (z. B. Verlängerung ohne Server-Benachrichtigung),
        // einmal nachmelden. Die Funktion lässt Geschenke und Stripe unangetastet.
        if store.isSubscribed, profilePlan == "free" {
            await syncEntitlementToServer()
        }
    }

    /// Meldet die Pro-Transaktion still an den Server (`verify-apple-transaction`) und lädt danach den Plan neu.
    /// Gedrosselt (12 h je `originalTransactionID`, neue Transaktions-ID sofort). Ohne `snapshot` gilt die aktuelle Berechtigung.
    /// Fehler werden nur geloggt, nie angezeigt: `isPro` gilt lokal weiter über StoreKit.
    func syncEntitlementToServer(_ snapshot: StoreTransactionSnapshot? = nil) async {
        guard supabase.isConfigured, supabaseSession?.user?.id != nil else { return }
        guard let transaction = await resolveTransaction(snapshot), store.shouldReport(transaction) else { return }
        do {
            let token = try await validAccessToken()
            try await supabase.verifyAppleTransaction(jws: transaction.jws, accessToken: token)
            store.markReported(transaction)
            if let userID = supabaseSession?.user?.id {
                profilePlan = try await supabase.fetchPlan(userID: userID, accessToken: token)
            }
        } catch {
            ErrorLogger.report(error, context: "store.verify-apple-transaction", level: .warn)
        }
    }

    private func resolveTransaction(_ snapshot: StoreTransactionSnapshot?) async -> StoreTransactionSnapshot? {
        if let snapshot { return snapshot }
        return await store.currentProTransaction()
    }

    /// Meldet die Nutzung der iOS-App (`touch_platform`, für „Nach 7 Tagen aktiv“), höchstens alle 6 Stunden.
    /// Fehler werden nur geloggt.
    func touchPlatformIfNeeded() {
        guard supabase.isConfigured, !isTouchingPlatform, let userID = supabaseSession?.user?.id else { return }
        let key = ReportThrottle.platformKey(userID: userID)
        let throttle = ReportThrottle()
        guard throttle.shouldSend(key: key, interval: ReportThrottle.platformInterval) else { return }
        isTouchingPlatform = true
        Task {
            defer { isTouchingPlatform = false }
            do {
                let token = try await validAccessToken()
                try await supabase.touchPlatform(accessToken: token)
                throttle.markSent(key: key)
            } catch {
                ErrorLogger.report(error, context: "usage.touch_platform", level: .warn)
            }
        }
    }

    /// Nach „Mit Apple anmelden“: Registrierungsquelle auf „ios“ setzen, falls noch leer. Fehler werden nur geloggt.
    private func markAppleSignupSource() async {
        guard let userID = supabaseSession?.user?.id else { return }
        do {
            let token = try await validAccessToken()
            try await supabase.setSignupSourceIfEmpty(userID: userID, accessToken: token)
        } catch {
            ErrorLogger.report(error, context: "signup.source", level: .warn)
        }
    }

    /// Startet den Pro-Kauf via StoreKit und spiegelt den Status nach Supabase.
    @discardableResult
    func purchasePro() async -> Bool {
        // Supabase-User-ID als appAccountToken mitgeben → ermöglicht die serverseitige Zuordnung.
        // Der Plan in `profiles` wird serverseitig (über die Transaktion mit appAccountToken) gesetzt – die App schreibt ihn nicht.
        return await store.purchasePro(appAccountToken: supabaseSession?.user?.id)
    }

    func restorePurchases() async {
        await store.restore()
    }

    var currentUserID: UUID? { supabaseSession?.user?.id }

    func isOwner(of project: Project) -> Bool {
        // Kein ownerUserID → Demo-Modus → als eigenes Projekt behandeln
        guard let ownerID = project.ownerUserID else { return true }
        return ownerID == currentUserID
    }

    // MARK: - KI-Plan-Import

    /// Gesetzt → der Import-Screen „KI-Plan importieren“ wird als Sheet gezeigt (Vorauswahl optional).
    var kiImportAnfrage: KIImportAnfrage?

    /// Eigene Projekte, in die importiert werden darf (geteilte Projekte nicht).
    var importZielProjekte: [Project] { projects.filter { isOwner(of: $0) } }

    /// Führt eine Anfrage mit gültigem Token aus und wiederholt sie einmal nach abgelaufenem JWT.
    private func mitToken<T>(_ work: (String) async throws -> T) async throws -> T {
        let token = try await validAccessToken()
        do {
            return try await work(token)
        } catch SupabaseError.unauthorized {
            try await ensureFreshToken()
            return try await work(try await validAccessToken())
        }
    }

    /// Bestand früherer KI-Importe und Gewerknamen des Zielprojekts. Fehler → leerer Bestand.
    func ladePlanBestand(projektID: UUID) async -> (bestand: PlanBestand, gewerke: [String]) {
        let bestand = (try? await mitToken { try await supabase.ladePlanBestand(projectID: projektID, accessToken: $0) }) ?? PlanBestand()
        let gewerke = (try? await mitToken { await supabase.ladeGewerkNamen(projectID: projektID, accessToken: $0) }) ?? []
        return (bestand, gewerke)
    }

    func planAuswerten(text: String, bestehendeGewerke: [String], bestand: PlanBestand) async throws -> ImportPlan {
        try await mitToken {
            try await supabase.planAuswerten(text: text, bestehendeGewerke: bestehendeGewerke, bestand: bestand, accessToken: $0)
        }
    }

    /// Produktdaten zu einem Link lesen. Fehler werden still als `nil` behandelt.
    func linkVorschau(url: String) async -> LinkVorschau? {
        try? await mitToken { try await supabase.linkVorschau(url: url, accessToken: $0) }
    }

    /// Speichert den Plan (RPC) und lädt danach die Projektdaten neu; das Zielprojekt wird ausgewählt.
    func importierePlan(daten: [String: Any]) async throws -> PlanImportErgebnis {
        let ergebnis = try await mitToken { try await supabase.importierePlan(daten: daten, accessToken: $0) }
        try? await refreshProjectList()
        if let id = UUID(uuidString: ergebnis.projektID), let ziel = projects.first(where: { $0.id == id }) {
            selectProject(ziel)
        }
        return ergebnis
    }

    /// Nimmt den letzten KI-Import zurück und lädt danach die Projektdaten neu.
    func importRueckgaengig(importID: String) async throws -> ImportRueckgaengigErgebnis {
        let ergebnis = try await mitToken { try await supabase.importRueckgaengig(importID: importID, accessToken: $0) }
        try? await refreshProjectList()
        if let id = UUID(uuidString: ergebnis.projektID), let ziel = projects.first(where: { $0.id == id }) {
            selectProject(ziel)
        }
        return ergebnis
    }

    func loadProjects() async throws {
        isLoadingData = true
        defer { isLoadingData = false }
        let accessToken = try await validAccessToken()
        projects = try await supabase.fetchProjects(accessToken: accessToken)
        try? await loadPendingInvites()
        selectedProject = projects.first
        if let selectedProject {
            try await loadDetails(for: selectedProject)
        }
    }

    /// Lädt nur die Projektliste neu (z. B. nach dem Annehmen einer Einladung) und behält die aktuelle Auswahl.
    func refreshProjectList() async throws {
        let accessToken = try await validAccessToken()
        let fetched = try await supabase.fetchProjects(accessToken: accessToken)
        projects = fetched
        if let current = selectedProject, !fetched.contains(where: { $0.id == current.id }) {
            selectedProject = fetched.first
            clearProjectScopedData()
            if let next = selectedProject { try? await loadDetails(for: next) }
        } else if selectedProject == nil, let first = fetched.first {
            selectedProject = first
            try? await loadDetails(for: first)
        }
    }

    func selectProject(_ project: Project) {
        loadDetailsTask?.cancel()
        selectedProject = project
        clearProjectScopedData()
        isLoadingData = true
        loadDetailsTask = Task {
            do {
                try await loadDetails(for: project)
            } catch is CancellationError {
                // Neues Projekt wurde ausgewählt — veraltetes Laden verwerfen
            } catch SupabaseError.unauthorized {
                do {
                    try await ensureFreshToken()
                    try await loadDetails(for: project)
                } catch is CancellationError {
                } catch {
                    actionError = error.localizedDescription
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Führt eine Aktion aus und zeigt Fehler zentral als Alert an.
    /// Bei abgelaufenem JWT (401) wird der Token automatisch erneuert und die Aktion einmal wiederholt.
    func handle(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch SupabaseError.unauthorized {
                do {
                    try await ensureFreshToken()
                    try await work()
                } catch {
                    actionError = error.localizedDescription
                    if case SupabaseError.unauthorized = error { logout() }
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Manuelles Neuladen (Pull-to-Refresh).
    func reload() async {
        guard supabaseSession != nil else { return }
        do {
            // Ohne geladene Projekte (z. B. nach einem Start ohne Netz) zuerst die Projektliste holen.
            if selectedProject == nil || projects.isEmpty {
                try await loadProjects()
                await refreshProStatus()
            } else {
                try await reloadSelectedProjectDetails()
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    func deleteTimeLog(_ item: TimeLogItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "time_logs", id: item.id, accessToken: context.accessToken)
        timeLogs.removeAll { $0.id == item.id }
    }

    func deleteHandoverItem(_ item: HandoverItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "handover_items", id: item.id, accessToken: context.accessToken)
        handoverItems.removeAll { $0.id == item.id }
    }

    func updateProject(_ project: Project, name: String, budget: Decimal, status: ProjectStatus, description: String, startDate: Date, endDate: Date, eigenkapital: Decimal = 0, kredit: Decimal = 0, address: String = "", preisfaktor: Double? = nil) async throws {
        let accessToken = try await validAccessToken()
        try await supabase.update(
            UpdateSupabaseProject(name: name, status: status.supabaseValue, budget: budget,
                                  startDate: BaumioDateFormatter.string(from: startDate),
                                  endDate: BaumioDateFormatter.string(from: endDate),
                                  description: description.nilIfEmpty,
                                  eigenkapital: eigenkapital,
                                  kredit: kredit,
                                  address: address.nilIfEmpty ?? (project.address.isEmpty ? nil : ""),
                                  preisfaktor: preisfaktor),
            in: "projects", id: project.id, accessToken: accessToken
        )
        if let i = projects.firstIndex(where: { $0.id == project.id }) {
            projects[i].name = name
            projects[i].budget = budget
            projects[i].status = status
            projects[i].description = description
            projects[i].address = address
            projects[i].startDate = startDate
            projects[i].plannedEndDate = endDate
            projects[i].eigenkapital = eigenkapital
            projects[i].kredit = kredit
            if let preisfaktor { projects[i].preisfaktor = preisfaktor }
        }
        if selectedProject?.id == project.id {
            selectedProject?.name = name
            selectedProject?.budget = budget
            selectedProject?.status = status
            selectedProject?.description = description
            selectedProject?.address = address
            selectedProject?.startDate = startDate
            selectedProject?.plannedEndDate = endDate
            selectedProject?.eigenkapital = eigenkapital
            selectedProject?.kredit = kredit
            if let preisfaktor { selectedProject?.preisfaktor = preisfaktor }
        }
    }

    func deleteProject(_ project: Project) async throws {
        let accessToken = try await validAccessToken()
        try await supabase.delete(from: "projects", id: project.id, accessToken: accessToken)
        projects.removeAll { $0.id == project.id }
        if selectedProject?.id == project.id {
            selectedProject = projects.first
            clearProjectScopedData()
            if let newProject = selectedProject {
                try? await loadDetails(for: newProject)
            }
        }
    }

    func deleteTrade(_ trade: Trade) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "trades", id: trade.id, accessToken: context.accessToken)
        trades.removeAll { $0.id == trade.id }
        recalcTradeDerived()
    }

    func updateTradeProgress(_ trade: Trade, progress: Int) async throws {
        let context = try await supabaseContext()
        struct Patch: Encodable { let progress: Int }
        try await supabase.update(Patch(progress: progress), in: "trades", id: trade.id, accessToken: context.accessToken)
        if let idx = trades.firstIndex(where: { $0.id == trade.id }) {
            trades[idx].progress = progress
        }
    }

    func deleteAppointment(_ item: ScheduleItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "appointments", id: item.id, accessToken: context.accessToken)
        schedule.removeAll { $0.id == item.id }
    }

    func deleteTask(_ task: TaskItem) async throws {
        let context = try await supabaseContext()
        await removePhotoFiles(bucket: "task-photos", photos: taskPhotos[task.id] ?? [], accessToken: context.accessToken)
        try await supabase.delete(from: "project_todos", id: task.id, accessToken: context.accessToken)
        tasks.removeAll { $0.id == task.id }
        taskPhotos.removeValue(forKey: task.id)
        await refreshStorageUsage()
    }

    /// Verschiebt Materialposten innerhalb eines Bereichs: Liste sofort lokal aktualisieren, `sort_order` der betroffenen
    /// Zeilen danach speichern. Schlägt das Speichern fehl, wird die vorherige Reihenfolge wiederhergestellt
    /// (bereits gespeicherte Zeilen werden zurückgeschrieben) und die Fehlermeldung angezeigt.
    func moveMaterials(bereich: String, sichtbar: [MaterialItem], from: IndexSet, to: Int) {
        let changes = MaterialSortierung.neueSortierung(materialien: materials, bereich: bereich, sichtbar: sichtbar, von: from, nach: to)
        guard !changes.isEmpty else { return }
        let snapshot = materials
        func applyLocally() {
            for index in materials.indices {
                if let order = changes[materials[index].id] { materials[index].sortOrder = order }
            }
        }
        applyLocally() // sofort sichtbar, noch vor dem Netzwerkaufruf
        handle { [self] in
            // `handle` wiederholt den Block nach einem Token-Refresh; die lokale Änderung ist dann evtl. schon zurückgesetzt.
            applyLocally()
            var saved: [UUID] = []
            do {
                let context = try await supabaseContext()
                for (id, order) in changes {
                    try await supabase.update(UpdateSupabaseMaterialSortOrder(sortOrder: order), in: "materials", id: id, accessToken: context.accessToken)
                    saved.append(id)
                }
            } catch {
                materials = snapshot
                // Best effort: schon gespeicherte Zeilen auf den alten Wert zurücksetzen, damit Server und App übereinstimmen.
                if let context = try? await supabaseContext() {
                    for id in saved {
                        guard let old = snapshot.first(where: { $0.id == id })?.sortOrder else { continue }
                        try? await supabase.update(UpdateSupabaseMaterialSortOrder(sortOrder: old), in: "materials", id: id, accessToken: context.accessToken)
                    }
                }
                throw error
            }
        }
    }

    /// Legt einen Raum/Bereich an (oder liefert den gleichnamigen vorhandenen zurück – ohne Groß-/Kleinschreibung).
    func findOrCreateArea(name: String) async throws -> ProjectArea {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw AppError.validation("Bitte einen Raumnamen eingeben.") }
        if let existing = areas.first(where: { $0.name.compare(clean, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return existing
        }
        let context = try await supabaseContext()
        let rows: [SupabaseAreaRow] = try await supabase.insertReturning(NewSupabaseArea(projectID: context.projectID, name: clean), into: "areas", accessToken: context.accessToken)
        guard let created = rows.first?.appArea else { throw SupabaseError.invalidResponse }
        areas.append(created)
        areas.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return created
    }

    func deleteMaterial(_ material: MaterialItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "materials", id: material.id, accessToken: context.accessToken)
        materials.removeAll { $0.id == material.id }
    }

    func deleteCost(_ cost: CostItem) async throws {
        let context = try await supabaseContext()
        await removePhotoFiles(bucket: "cost-photos", photos: costPhotos[cost.id] ?? [], accessToken: context.accessToken)
        try await supabase.delete(from: "costs", id: cost.id, accessToken: context.accessToken)
        costs.removeAll { $0.id == cost.id }
        costPhotos.removeValue(forKey: cost.id)
        recalcTradeDerived()
        await refreshStorageUsage()
    }

    func deleteOffer(_ offer: OfferItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "quotes", id: offer.id, accessToken: context.accessToken)
        offers.removeAll { $0.id == offer.id }
    }

    func deleteDefect(_ defect: DefectItem) async throws {
        let context = try await supabaseContext()
        await removePhotoFiles(bucket: "defect-photos", photos: defectPhotos[defect.id] ?? [], accessToken: context.accessToken)
        try await supabase.delete(from: "defects", id: defect.id, accessToken: context.accessToken)
        defects.removeAll { $0.id == defect.id }
        defectComments.removeValue(forKey: defect.id)
        defectPhotos.removeValue(forKey: defect.id)
        await refreshStorageUsage()
    }

    func addDefectComment(_ defect: DefectItem, text: String) async throws {
        let context = try await supabaseContext()
        let author = supabaseSession?.user?.email ?? ""
        let rows: [SupabaseDefectCommentRow] = try await supabase.insertReturning(
            NewSupabaseDefectComment(defectID: defect.id, text: text, author: author.isEmpty ? nil : author),
            into: "defect_comments",
            accessToken: context.accessToken
        )
        if let row = rows.first {
            defectComments[defect.id, default: []].append(row.appComment)
        }
    }

    func deleteDefectComment(_ comment: DefectComment) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "defect_comments", id: comment.id, accessToken: context.accessToken)
        defectComments[comment.defectID]?.removeAll { $0.id == comment.id }
    }

    func saveHandoverSignature(_ item: HandoverItem, imageData: Data) async throws {
        let context = try await supabaseContext()
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let path = "\(userID.uuidString.lowercased())/handover/\(item.id.uuidString.lowercased()).png"
        try await supabase.uploadToStorage(bucket: "signatures", path: path, data: imageData, contentType: "image/png", accessToken: context.accessToken)
        try await supabase.update(
            UpdateSupabaseHandoverItem(item: item.item, room: item.room.isEmpty ? nil : item.room, tradeType: item.tradeType.isEmpty ? nil : item.tradeType, notes: item.notes.isEmpty ? nil : item.notes, signatureURL: path),
            in: "handover_items", id: item.id, accessToken: context.accessToken
        )
        if let idx = handoverItems.firstIndex(where: { $0.id == item.id }) {
            handoverItems[idx].signatureURL = path
        }
    }

    func deleteHandoverSignature(_ item: HandoverItem) async throws {
        guard let path = item.signatureURL else { return }
        let context = try await supabaseContext()
        try? await supabase.deleteFromStorage(bucket: "signatures", path: path, accessToken: context.accessToken)
        try await supabase.update(
            UpdateSupabaseHandoverItem(item: item.item, room: item.room.isEmpty ? nil : item.room, tradeType: item.tradeType.isEmpty ? nil : item.tradeType, notes: item.notes.isEmpty ? nil : item.notes, signatureURL: nil),
            in: "handover_items", id: item.id, accessToken: context.accessToken
        )
        if let idx = handoverItems.firstIndex(where: { $0.id == item.id }) {
            handoverItems[idx].signatureURL = nil
        }
    }

    func deleteDiaryEntry(_ entry: DiaryEntry) async throws {
        let context = try await supabaseContext()
        await removePhotoFiles(bucket: "diary-photos", photos: diaryPhotos[entry.id] ?? [], accessToken: context.accessToken)
        try await supabase.delete(from: "diary_entries", id: entry.id, accessToken: context.accessToken)
        diary.removeAll { $0.id == entry.id }
        diaryPhotos.removeValue(forKey: entry.id)
        await refreshStorageUsage()
    }

    func deleteReview(_ review: ReviewItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "trade_ratings", id: review.id, accessToken: context.accessToken)
        reviews.removeAll { $0.id == review.id }
        recalcTradeDerived()
    }

    func uploadFloorPlan(imageData: Data) async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject else { throw SupabaseError.missingProject }
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let path = "\(userID.uuidString.lowercased())/floorplans/\(project.id.uuidString.lowercased()).jpg"
        try await supabase.uploadToStorage(bucket: "floor-plans", path: path, data: imageData, contentType: "image/jpeg", accessToken: context.accessToken)
        try await supabase.update(UpdateSupabaseProjectFloorPlan(floorPlanPath: path), in: "projects", id: project.id, accessToken: context.accessToken)
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx].floorPlanPath = path
            selectedProject = projects[idx]
        }
    }

    func removeFloorPlan() async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject, let path = project.floorPlanPath else { return }
        try? await supabase.deleteFromStorage(bucket: "floor-plans", path: path, accessToken: context.accessToken)
        try await supabase.update(UpdateSupabaseProjectFloorPlan(floorPlanPath: nil), in: "projects", id: project.id, accessToken: context.accessToken)
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx].floorPlanPath = nil
            selectedProject = projects[idx]
        }
    }

    func addFloorPlan(imageData: Data, label: String) async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject else { throw SupabaseError.missingProject }
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        guard imageData.count <= Self.maxPhotoBytes else {
            throw SupabaseError.requestFailed("Der Grundriss ist zu groß (\(imageData.count / 1_048_576) MB). Maximal 10 MB.")
        }
        guard canUpload(imageData.count) else {
            throw SupabaseError.requestFailed("Speicherlimit erreicht. Upgrade auf Baumio Pro für 5 GB.")
        }
        let sortOrder = floorPlans.count
        let path = "\(userID.uuidString.lowercased())/floorplans/\(project.id.uuidString.lowercased())-\(UUID().uuidString.lowercased()).jpg"
        try await supabase.uploadToStorage(bucket: "floor-plans", path: path, data: imageData, contentType: "image/jpeg", accessToken: context.accessToken)
        let rows: [SupabaseFloorPlanRow] = try await supabase.insertReturning(
            NewSupabaseFloorPlan(projectID: project.id, label: label, storagePath: path, sortOrder: sortOrder),
            into: "floor_plans", accessToken: context.accessToken
        )
        if let created = rows.first?.appFloorPlan { floorPlans.append(created) }
    }

    func deleteFloorPlan(_ fp: FloorPlan) async throws {
        let context = try await supabaseContext()
        try? await supabase.deleteFromStorage(bucket: "floor-plans", path: fp.storagePath, accessToken: context.accessToken)
        try await supabase.delete(from: "floor_plans", id: fp.id, accessToken: context.accessToken)
        floorPlans.removeAll { $0.id == fp.id }
        defects.indices.forEach { if defects[$0].floorPlanID == fp.id { defects[$0].floorPlanID = nil } }
    }

    func renameFloorPlan(_ fp: FloorPlan, label: String) async throws {
        struct UpdateLabel: Encodable, Sendable { let label: String }
        let context = try await supabaseContext()
        try await supabase.update(UpdateLabel(label: label), in: "floor_plans", id: fp.id, accessToken: context.accessToken)
        if let i = floorPlans.firstIndex(where: { $0.id == fp.id }) { floorPlans[i].label = label }
    }

    func updateDefectPin(_ defect: DefectItem, x: Double, y: Double) async throws {
        let context = try await supabaseContext()
        let encoded = DefectMetaCoder.encode(trade: defect.trade, responsible: defect.responsible, deadline: defect.deadline, userNotes: defect.description, pinX: x, pinY: y)
        try await supabase.update(UpdateSupabaseDefectDescription(description: encoded), in: "defects", id: defect.id, accessToken: context.accessToken)
        if let i = defects.firstIndex(where: { $0.id == defect.id }) {
            defects[i].pinX = x
            defects[i].pinY = y
        }
    }

    func finalizeHandover(sig1Data: Data, sig2Data: Data) async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject else { throw SupabaseError.missingProject }
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let sig1Path = "\(userID.uuidString.lowercased())/handover-protocol/\(project.id.uuidString.lowercased())-bauherr.png"
        let sig2Path = "\(userID.uuidString.lowercased())/handover-protocol/\(project.id.uuidString.lowercased())-handwerker.png"
        try await supabase.uploadToStorage(bucket: "signatures", path: sig1Path, data: sig1Data, contentType: "image/png", accessToken: context.accessToken)
        try await supabase.uploadToStorage(bucket: "signatures", path: sig2Path, data: sig2Data, contentType: "image/png", accessToken: context.accessToken)
        let signedAt = ISO8601DateFormatter().string(from: Date())
        try await supabase.update(
            UpdateSupabaseHandoverSignature(handoverSignedAt: signedAt, handoverSig1Path: sig1Path, handoverSig2Path: sig2Path),
            in: "projects", id: project.id, accessToken: context.accessToken
        )
        let now = Date()
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx].handoverSignedAt = now
            projects[idx].handoverSig1Path = sig1Path
            projects[idx].handoverSig2Path = sig2Path
            selectedProject = projects[idx]
        }
    }

    func resetHandoverSignature() async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject else { throw SupabaseError.missingProject }
        try await supabase.update(
            UpdateSupabaseHandoverSignature(handoverSignedAt: nil, handoverSig1Path: nil, handoverSig2Path: nil),
            in: "projects", id: project.id, accessToken: context.accessToken
        )
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx].handoverSignedAt = nil
            projects[idx].handoverSig1Path = nil
            projects[idx].handoverSig2Path = nil
            selectedProject = projects[idx]
        }
    }

    func finalizeAbnahme(trade: String, sig1Data: Data, sig2Data: Data) async throws {
        let context = try await supabaseContext()
        guard let project = selectedProject else { throw SupabaseError.missingProject }
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let timestamp = Int(Date().timeIntervalSince1970)
        let sig1Path = "\(userID.uuidString.lowercased())/abnahmen/\(project.id.uuidString.lowercased())-\(timestamp)-bauherr.png"
        let sig2Path = "\(userID.uuidString.lowercased())/abnahmen/\(project.id.uuidString.lowercased())-\(timestamp)-handwerker.png"
        try await supabase.uploadToStorage(bucket: "signatures", path: sig1Path, data: sig1Data, contentType: "image/png", accessToken: context.accessToken)
        try await supabase.uploadToStorage(bucket: "signatures", path: sig2Path, data: sig2Data, contentType: "image/png", accessToken: context.accessToken)
        do {
            let signedAt = ISO8601DateFormatter().string(from: Date())
            let rows: [SupabaseAbnahmeRow] = try await supabase.insertReturning(
                NewSupabaseAbnahme(projectID: project.id, userID: userID, trade: trade),
                into: "abnahmen",
                accessToken: context.accessToken
            )
            guard let row = rows.first else { throw SupabaseError.invalidResponse }
            try await supabase.update(
                UpdateSupabaseAbnahme(signedAt: signedAt, sig1Path: sig1Path, sig2Path: sig2Path),
                in: "abnahmen", id: row.id, accessToken: context.accessToken
            )
            var record = row.appAbnahme
            record.signedAt = Date()
            record.sig1Path = sig1Path
            record.sig2Path = sig2Path
            abnahmen.append(record)
        } catch {
            try? await supabase.deleteFromStorage(bucket: "signatures", path: sig1Path, accessToken: context.accessToken)
            try? await supabase.deleteFromStorage(bucket: "signatures", path: sig2Path, accessToken: context.accessToken)
            throw error
        }
    }

    func deleteAbnahme(_ abnahme: AbnahmeRecord) async throws {
        let context = try await supabaseContext()
        if let path = abnahme.sig1Path {
            try? await supabase.deleteFromStorage(bucket: "signatures", path: path, accessToken: context.accessToken)
        }
        if let path = abnahme.sig2Path {
            try? await supabase.deleteFromStorage(bucket: "signatures", path: path, accessToken: context.accessToken)
        }
        try await supabase.delete(from: "abnahmen", id: abnahme.id, accessToken: context.accessToken)
        abnahmen.removeAll { $0.id == abnahme.id }
    }

    func clearDefectPin(_ defect: DefectItem) async throws {
        let context = try await supabaseContext()
        let encoded = DefectMetaCoder.encode(trade: defect.trade, responsible: defect.responsible, deadline: defect.deadline, userNotes: defect.description, pinX: nil, pinY: nil)
        try await supabase.update(UpdateSupabaseDefectDescription(description: encoded), in: "defects", id: defect.id, accessToken: context.accessToken)
        if let i = defects.firstIndex(where: { $0.id == defect.id }) {
            defects[i].pinX = nil
            defects[i].pinY = nil
        }
    }

    private func loadDetails(for project: Project) async throws {
        isLoadingData = true
        // Veraltete (abgebrochene) Ladevorgänge dürfen das Flag eines neueren nicht zurücksetzen.
        defer { if selectedProject?.id == project.id { isLoadingData = false } }
        let accessToken = try await validAccessToken()
        let details = try await supabase.fetchProjectDetails(projectID: project.id, accessToken: accessToken)
        try Task.checkCancellation()
        // Nach einem Projektwechsel während des Ladens veraltete Daten verwerfen.
        guard selectedProject?.id == project.id else { throw CancellationError() }
        trades = details.trades
        schedule = details.schedule
        if !bauplanRegelnLoaded, let rules = try? await supabase.fetchBauplanRegeln(accessToken: accessToken) {
            bauplanRegeln = rules
            bauplanRegelnLoaded = true
        }
        tasks = details.tasks
        materials = details.materials
        constructionPhases = details.phases
        areas = details.areas
        costs = details.costs
        offers = details.offers
        defects = details.defects
        diary = details.diary
        documents = details.documents
        timeLogs = details.timeLogs
        handoverItems = details.handoverItems
        funding = details.funding
        reviews = details.reviews
        // Stabil nach sort_order (Web-Uploads können gleiche Werte haben → Reihenfolge der Antwort bleibt dann erhalten).
        floorPlans = details.floorPlans.enumerated()
            .sorted { $0.element.sortOrder != $1.element.sortOrder ? $0.element.sortOrder < $1.element.sortOrder : $0.offset < $1.offset }
            .map(\.element)
        abnahmen = details.abnahmen
        recalcTradeDerived()
        await refreshStorageUsage()
        await loadPhotos(accessToken: accessToken, projectID: project.id)
        await scheduleNotificationsIfEnabled()
    }

    /// Berechnet die abgeleiteten Werte der Firmen: Ist-Kosten (ohne stornierte Positionen) und durchschnittliche Bewertung.
    /// Außerdem wird jeder Kostenposition der Firmenname zugeordnet.
    private func recalcTradeDerived() {
        for index in trades.indices {
            let id = trades[index].id
            trades[index].costs = costs
                .filter { $0.tradeID == id && $0.status.lowercased() != "storniert" }
                .reduce(Decimal(0)) { $0 + $1.planned }
            let stars = reviews.filter { $0.tradeID == id }.map(\.stars)
            trades[index].rating = stars.isEmpty ? 0 : Int((Double(stars.reduce(0, +)) / Double(stars.count)).rounded())
        }
        for index in costs.indices {
            guard let tradeID = costs[index].tradeID, let trade = trades.first(where: { $0.id == tradeID }) else {
                costs[index].trade = ""
                continue
            }
            costs[index].trade = trade.company.isEmpty ? trade.name : trade.company
        }
    }

    private func loadPhotos(accessToken: String, projectID: UUID) async {
        async let fetchDefect = groupedPhotos(table: "defect_photos", parentColumn: "defect_id", ids: defects.map(\.id), accessToken: accessToken)
        async let fetchDiary = groupedPhotos(table: "diary_photos", parentColumn: "diary_entry_id", ids: diary.map(\.id), accessToken: accessToken)
        async let fetchCost = groupedPhotos(table: "cost_photos", parentColumn: "cost_id", ids: costs.map(\.id), accessToken: accessToken)
        async let fetchTask = groupedPhotos(table: "task_photos", parentColumn: "task_id", ids: tasks.map(\.id), accessToken: accessToken)
        async let fetchComments = groupedComments(defectIDs: defects.map(\.id), accessToken: accessToken)
        let defectResult = try? await fetchDefect
        let diaryResult = try? await fetchDiary
        let costResult = try? await fetchCost
        let taskResult = try? await fetchTask
        let commentResult = try? await fetchComments
        // Nur übernehmen, wenn noch dasselbe Projekt aktiv ist; bei Fehlern bleiben die bisherigen Werte erhalten.
        guard selectedProject?.id == projectID, !Task.isCancelled else { return }
        if let defectResult { defectPhotos = defectResult }
        if let diaryResult { diaryPhotos = diaryResult }
        if let costResult { costPhotos = costResult }
        if let taskResult { taskPhotos = taskResult }
        if let commentResult { defectComments = commentResult }
        if defectResult == nil || diaryResult == nil || costResult == nil || taskResult == nil || commentResult == nil {
            actionError = "Fotos oder Kommentare konnten nicht vollständig geladen werden. Ziehe zum Aktualisieren nach unten."
        }
    }

    private func groupedComments(defectIDs: [UUID], accessToken: String) async throws -> [UUID: [DefectComment]] {
        let rows = try await supabase.fetchDefectComments(defectIDs: defectIDs, accessToken: accessToken)
        var result: [UUID: [DefectComment]] = [:]
        for row in rows {
            result[row.defectID, default: []].append(row.appComment)
        }
        return result
    }

    private func groupedPhotos(table: String, parentColumn: String, ids: [UUID], accessToken: String) async throws -> [UUID: [PhotoRef]] {
        let rows = try await supabase.fetchPhotos(table: table, parentColumn: parentColumn, parentIDs: ids, accessToken: accessToken)
        var result: [UUID: [PhotoRef]] = [:]
        for row in rows {
            guard let parent = row.parent else { continue }
            result[parent, default: []].append(PhotoRef(id: row.id, storagePath: row.storagePath))
        }
        return result
    }

    func photoURL(bucket: String, path: String) async throws -> URL {
        let accessToken = try await validAccessToken()
        return try await supabase.createSignedURL(bucket: bucket, path: path, accessToken: accessToken)
    }

    /// Löscht ein einzelnes Foto (Datei im Storage und Datenbankzeile) und entfernt es aus der lokalen Anzeige.
    func deletePhoto(bucket: String, photo: PhotoRef) async throws {
        let accessToken = try await validAccessToken()
        let table: String
        switch bucket {
        case "defect-photos": table = "defect_photos"
        case "diary-photos": table = "diary_photos"
        case "cost-photos": table = "cost_photos"
        case "task-photos": table = "task_photos"
        default: throw SupabaseError.requestFailed("Unbekannter Foto-Speicher.")
        }
        try? await supabase.deleteFromStorage(bucket: bucket, path: photo.storagePath, accessToken: accessToken)
        try await supabase.delete(from: table, id: photo.id, accessToken: accessToken)
        switch bucket {
        case "defect-photos": defectPhotos = defectPhotos.mapValues { $0.filter { $0.id != photo.id } }
        case "diary-photos": diaryPhotos = diaryPhotos.mapValues { $0.filter { $0.id != photo.id } }
        case "cost-photos": costPhotos = costPhotos.mapValues { $0.filter { $0.id != photo.id } }
        default: taskPhotos = taskPhotos.mapValues { $0.filter { $0.id != photo.id } }
        }
        await refreshStorageUsage()
    }

    /// Entfernt die Bilddateien eines Eintrags aus dem Storage, bevor der Eintrag gelöscht wird (sonst bleiben sie als Waisen liegen).
    private func removePhotoFiles(bucket: String, photos: [PhotoRef], accessToken: String) async {
        for photo in photos {
            try? await supabase.deleteFromStorage(bucket: bucket, path: photo.storagePath, accessToken: accessToken)
        }
    }

    func addDefectPhoto(_ defect: DefectItem, imageData: Data) async throws {
        let context = try await supabaseContext()
        let path = try await uploadPhoto(bucket: "defect-photos", parentID: defect.id, imageData: imageData)
        do {
            let rows: [SupabasePhotoRow] = try await supabase.insertReturning(NewSupabaseDefectPhoto(defectID: defect.id, storagePath: path, fileSize: imageData.count), into: "defect_photos", accessToken: context.accessToken)
            if let row = rows.first {
                defectPhotos[defect.id, default: []].append(PhotoRef(id: row.id, storagePath: row.storagePath))
            }
            await refreshStorageUsage()
        } catch {
            try? await supabase.deleteFromStorage(bucket: "defect-photos", path: path, accessToken: context.accessToken)
            throw error
        }
    }

    func addDiaryPhoto(_ entry: DiaryEntry, imageData: Data) async throws {
        let context = try await supabaseContext()
        let path = try await uploadPhoto(bucket: "diary-photos", parentID: entry.id, imageData: imageData)
        do {
            let rows: [SupabasePhotoRow] = try await supabase.insertReturning(NewSupabaseDiaryPhoto(diaryEntryID: entry.id, storagePath: path, fileSize: imageData.count), into: "diary_photos", accessToken: context.accessToken)
            if let row = rows.first {
                diaryPhotos[entry.id, default: []].append(PhotoRef(id: row.id, storagePath: row.storagePath))
            }
            await refreshStorageUsage()
        } catch {
            try? await supabase.deleteFromStorage(bucket: "diary-photos", path: path, accessToken: context.accessToken)
            throw error
        }
    }

    func addCostPhoto(_ cost: CostItem, imageData: Data) async throws {
        let context = try await supabaseContext()
        let path = try await uploadPhoto(bucket: "cost-photos", parentID: cost.id, imageData: imageData)
        do {
            let rows: [SupabasePhotoRow] = try await supabase.insertReturning(NewSupabaseCostPhoto(costID: cost.id, storagePath: path, fileSize: imageData.count), into: "cost_photos", accessToken: context.accessToken)
            if let row = rows.first {
                costPhotos[cost.id, default: []].append(PhotoRef(id: row.id, storagePath: row.storagePath))
            }
            await refreshStorageUsage()
        } catch {
            try? await supabase.deleteFromStorage(bucket: "cost-photos", path: path, accessToken: context.accessToken)
            throw error
        }
    }

    func addTaskPhoto(_ task: TaskItem, imageData: Data) async throws {
        let context = try await supabaseContext()
        let path = try await uploadPhoto(bucket: "task-photos", parentID: task.id, imageData: imageData)
        do {
            let rows: [SupabasePhotoRow] = try await supabase.insertReturning(NewSupabaseTaskPhoto(taskID: task.id, storagePath: path, fileSize: imageData.count), into: "task_photos", accessToken: context.accessToken)
            if let row = rows.first {
                taskPhotos[task.id, default: []].append(PhotoRef(id: row.id, storagePath: row.storagePath))
            }
            await refreshStorageUsage()
        } catch {
            try? await supabase.deleteFromStorage(bucket: "task-photos", path: path, accessToken: context.accessToken)
            throw error
        }
    }

    private static let maxPhotoBytes = 10 * 1_048_576  // 10 MB

    private func uploadPhoto(bucket: String, parentID: UUID, imageData: Data) async throws -> String {
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let accessToken = try await validAccessToken()
        guard imageData.count <= Self.maxPhotoBytes else {
            throw SupabaseError.requestFailed("Das Foto ist zu groß (\(imageData.count / 1_048_576) MB). Maximal 10 MB pro Bild.")
        }
        guard canUpload(imageData.count) else {
            throw SupabaseError.requestFailed("Speicherlimit erreicht (\(storageLimitBytes / 1_048_576) MB). Upgrade auf Baumio Pro für 5 GB.")
        }
        // Zufälliger Zusatz verhindert Namenskollisionen bei mehreren Fotos in derselben Sekunde.
        let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        let path = "\(userID.uuidString.lowercased())/\(parentID.uuidString.lowercased())/\(stamp).jpg"
        try await supabase.uploadToStorage(bucket: bucket, path: path, data: imageData, contentType: "image/jpeg", accessToken: accessToken)
        return path
    }

    func createProject(name: String, budget: Decimal, status: ProjectStatus, description: String?, startDate: Date? = nil, endDate: Date? = nil, address: String = "") async throws {
        guard canCreateProject else {
            throw SupabaseError.requestFailed("Im kostenlosen Plan ist 1 Projekt möglich. Mit Baumio Pro legst du unbegrenzt viele Projekte an.")
        }
        guard let userID = supabaseSession?.user?.id else {
            throw SupabaseError.missingSession
        }
        let accessToken = try await validAccessToken()

        let newProject = NewSupabaseProject(
            userID: userID,
            name: name,
            status: status.supabaseValue,
            budget: budget,
            startDate: startDate.map(BaumioDateFormatter.string(from:)),
            endDate: endDate.map(BaumioDateFormatter.string(from:)),
            description: description?.isEmpty == true ? nil : description,
            address: address.nilIfEmpty
        )

        let createdProject = try await supabase.createProject(newProject, accessToken: accessToken)
        projects.insert(createdProject, at: 0)
        selectedProject = createdProject
        clearProjectScopedData()
    }

    func createTrade(name: String, company: String, tradeType: String = "", address: String = "", phone: String = "", email: String = "", budget: Decimal = 0, notes: String) async throws {
        guard canCreateTrade else {
            throw SupabaseError.requestFailed("Im kostenlosen Plan sind bis zu 5 Firmen möglich. Mit Baumio Pro sind es unbegrenzt viele.")
        }
        let context = try await supabaseContext()
        let encodedNotes = TradeContactCoder.encode(address: address, phone: phone, email: email, userNotes: notes)
        let rows: [SupabaseTradeRow] = try await supabase.insertReturning(NewSupabaseTrade(projectID: context.projectID, name: name, company: company.nilIfEmpty, tradeType: tradeType.nilIfEmpty, status: "angefragt", budget: budget > 0 ? budget : nil, notes: encodedNotes), into: "trades", accessToken: context.accessToken)
        if let created = rows.first?.appTrade { trades.append(created) }
        recalcTradeDerived()
    }

    func createAppointment(title: String, date: Date, notes: String, startTime: Date? = nil, endTime: Date? = nil, status: String = "geplant", dependsOn: UUID? = nil, durationDays: Int = 1, location: String = "") async throws {
        let context = try await supabaseContext()
        let encodedNotes = AppointmentTimeCoder.encode(startTime: startTime, endTime: endTime, dependsOn: dependsOn, durationDays: durationDays, userNotes: notes)
        let rows: [SupabaseAppointmentRow] = try await supabase.insertReturning(NewSupabaseAppointment(projectID: context.projectID, title: title, date: BaumioDateFormatter.string(from: date), notes: encodedNotes, status: status, location: location.nilIfEmpty), into: "appointments", accessToken: context.accessToken)
        if let created = rows.first?.appScheduleItem {
            schedule.append(created)
            schedule.sort { $0.date < $1.date }
        }
    }

    @discardableResult
    func createTask(title: String, priority: String, dueDate: Date?) async throws -> TaskItem {
        let context = try await supabaseContext()
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let rows: [SupabaseTodoRow] = try await supabase.insertReturning(
            NewSupabaseTodo(projectID: context.projectID, userID: userID, title: title, priority: priority, dueDate: dueDate.map(BaumioDateFormatter.string(from:))),
            into: "project_todos",
            accessToken: context.accessToken
        )
        guard let created = rows.first?.appTask else { throw SupabaseError.requestFailed("Aufgabe konnte nicht angelegt werden") }
        tasks.append(created)
        return created
    }

    func createMaterial(name: String, quantity: Decimal, unit: String, supplier: String, articleNumber: String, price: Decimal, priceActual: Decimal? = nil, status: String, orderDate: Date?, deliveryDate: Date?, notes: String, fundingItemID: UUID? = nil, url: String = "", bereich: String = "", imageURL: String = "", tradeID: UUID? = nil, phaseID: UUID? = nil, areaID: UUID? = nil, appointmentID: UUID? = nil, termin: MaterialTerminAngaben = MaterialTerminAngaben()) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, userNotes: notes)
        let termin = termin.begrenzt
        // Neue Posten kommen ans Ende der manuellen Reihenfolge.
        let nextSortOrder = (materials.map(\.sortOrder).max() ?? -1) + 1
        let rows: [SupabaseMaterialRow] = try await supabase.insertReturning(
            NewSupabaseMaterial(
                projectID: context.projectID,
                name: name,
                quantity: quantity,
                unit: unit.isEmpty ? "Stück" : unit,
                supplier: supplier.nilIfEmpty,
                articleNumber: articleNumber.nilIfEmpty,
                priceEstimated: price,
                priceActual: priceActual,
                status: status,
                orderDate: orderDate.map(BaumioDateFormatter.string(from:)),
                deliveryDate: deliveryDate.map(BaumioDateFormatter.string(from:)),
                notes: encodedNotes,
                link: url.nilIfEmpty,
                url: url.nilIfEmpty,
                imageURL: url.nilIfEmpty == nil ? nil : imageURL.nilIfEmpty,
                bereich: MaterialSortierung.normalisiert(bereich).nilIfEmpty,
                sortOrder: nextSortOrder,
                tradeID: tradeID,
                phaseID: phaseID,
                areaID: areaID,
                appointmentID: appointmentID,
                leadTimeDays: termin.leadTimeDays,
                neededDate: termin.neededDate,
                bufferDays: termin.bufferDays,
                orderer: termin.orderer,
                orderAfterAppointmentID: termin.orderAfterAppointmentID
            ),
            into: "materials",
            accessToken: context.accessToken
        )
        if let created = rows.first?.appMaterial { materials.append(created) }
        await scheduleNotificationsIfEnabled()
    }

    @discardableResult
    func createCost(
        title: String, amount: Decimal, category: String, status: String,
        invoiceReference: String = "", notes: String, fundingItemID: UUID? = nil,
        invoiceDate: Date? = nil, dueDate: Date? = nil,
        laborAmount: Decimal = 0, machineAmount: Decimal = 0, travelAmount: Decimal = 0,
        warrantyEnd: Date? = nil, paymentDate: Date? = nil, supplier: String = "",
        tradeID: UUID? = nil,
        details: BelegDetails? = nil, skonto: Skonto.Regel? = nil
    ) async throws -> CostItem {
        guard canCreateCost else {
            throw SupabaseError.requestFailed("Im kostenlosen Plan sind bis zu \(Self.freeCostLimit) Kostenpositionen möglich. Mit Baumio Pro kannst du unbegrenzt budgetieren.")
        }
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, tradeID: tradeID, userNotes: notes)
        let rows: [SupabaseCostRow] = try await supabase.insertReturning(
            NewSupabaseCost(
                projectID: context.projectID, description: title, category: category,
                costType: "rechnung", amount: amount, status: status,
                invoiceNumber: invoiceReference.nilIfEmpty, notes: encodedNotes,
                invoiceDate: invoiceDate.map(BaumioDateFormatter.string(from:)),
                dueDate: dueDate.map(BaumioDateFormatter.string(from:)),
                laborAmount: laborAmount > 0 ? laborAmount : nil,
                machineAmount: machineAmount > 0 ? machineAmount : nil,
                travelAmount: travelAmount > 0 ? travelAmount : nil,
                warrantyEnd: warrantyEnd.map(BaumioDateFormatter.string(from:)),
                paymentDate: paymentDate.map(BaumioDateFormatter.string(from:)),
                supplier: supplier.nilIfEmpty,
                details: details,
                skontoProzent: skonto?.prozent,
                skontoBis: skonto.map { BaumioDateFormatter.string(from: $0.bis) }
            ),
            into: "costs", accessToken: context.accessToken
        )
        guard let created = rows.first?.appCost else { throw SupabaseError.requestFailed("Kosten konnten nicht angelegt werden") }
        costs.append(created)
        recalcTradeDerived()
        return costs.first(where: { $0.id == created.id }) ?? created
    }

    func createOffer(title: String, company: String, amount: Decimal, validUntil: Date?, status: String, notes: String, fundingItemID: UUID? = nil, scope: String = "", details: BelegDetails? = nil) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, userNotes: notes)
        let rows: [SupabaseQuoteRow] = try await supabase.insertReturning(NewSupabaseQuote(projectID: context.projectID, title: title, company: company.nilIfEmpty, amount: amount, validUntil: validUntil.map(BaumioDateFormatter.string(from:)), notes: encodedNotes, scope: scope.nilIfEmpty, details: details), into: "quotes", accessToken: context.accessToken)
        if let created = rows.first?.appOffer {
            offers.append(created)
            // Der gewählte Status wird beim Anlegen nicht mitgeschickt – direkt nachziehen.
            if created.status != status {
                try await updateOfferStatus(created, status: status)
            }
        }
    }

    @discardableResult
    func createDefect(description: String, trade: String = "", responsible: String = "", deadline: Date = Date(), severity: String, importance: String, status: String, floorPlanID: UUID? = nil, pinX: Double? = nil, pinY: Double? = nil, category: String? = nil, tradeID: UUID? = nil) async throws -> DefectItem {
        guard canCreateDefect else {
            // Wie die Server-Grenze: Premium-Hinweis zeigen, kein Fehler-Toast und kein Fehlerlog.
            PlanLimitPresenter.present(text: PlanLimit.defectsText)
            throw SupabaseError.planLimit(table: "defects", text: PlanLimit.defectsText)
        }
        let context = try await supabaseContext()
        let encoded = DefectMetaCoder.encode(trade: trade, responsible: responsible, deadline: deadline, userNotes: description, pinX: pinX, pinY: pinY)
        let rows: [SupabaseDefectRow] = try await supabase.insertReturning(NewSupabaseDefect(projectID: context.projectID, description: encoded, severity: severity, importance: importance, status: status, floorPlanID: floorPlanID, category: category, tradeID: tradeID), into: "defects", accessToken: context.accessToken)
        guard let created = rows.first?.appDefect else { throw SupabaseError.requestFailed("Mangel konnte nicht angelegt werden") }
        defects.append(created)
        return created
    }

    func setDefectFloorPlan(_ defect: DefectItem, floorPlanID: UUID?) async throws {
        struct UpdateFloorPlanID: Encodable, Sendable {
            let floorPlanID: UUID?
            enum CodingKeys: String, CodingKey { case floorPlanID = "floor_plan_id" }
        }
        let context = try await supabaseContext()
        try await supabase.update(UpdateFloorPlanID(floorPlanID: floorPlanID), in: "defects", id: defect.id, accessToken: context.accessToken)
        if let i = defects.firstIndex(where: { $0.id == defect.id }) { defects[i].floorPlanID = floorPlanID }
    }

    // MARK: - Dokumente / Speicher

    var storageUsedBytes: Int = 0

    /// Speicherlimit nach Plan: Free 500 MB, Pro/Business 5 GB (wie die Website).
    var storageLimitBytes: Int {
        isPro ? 5_368_709_120 : 524_288_000
    }

    var storageUsedFraction: Double {
        guard storageLimitBytes > 0 else { return 0 }
        return min(Double(storageUsedBytes) / Double(storageLimitBytes), 1)
    }

    func canUpload(_ size: Int) -> Bool {
        storageUsedBytes + size <= storageLimitBytes
    }

    func refreshStorageUsage() async {
        guard let userID = supabaseSession?.user?.id else { return }
        do {
            let token = try await validAccessToken()
            storageUsedBytes = try await supabase.fetchStorageUsage(userID: userID, accessToken: token)
        } catch {
            // View bleibt unverändert – Verbrauch konnte nicht geladen werden.
        }
    }

    private static let maxDocumentBytes = 100 * 1_048_576  // 100 MB

    func uploadDocument(name: String, docType: String, data: Data, contentType: String, fileExtension: String) async throws {
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let accessToken = try await validAccessToken()
        guard let projectID = selectedProject?.id else { throw SupabaseError.missingProject }
        guard data.count <= Self.maxDocumentBytes else {
            throw SupabaseError.requestFailed("Das Dokument ist zu groß (\(data.count / 1_048_576) MB). Maximal 100 MB pro Datei.")
        }
        guard canUpload(data.count) else {
            throw SupabaseError.requestFailed("Speicherlimit erreicht (\(storageLimitBytes / 1_048_576) MB). Upgrade auf Baumio Pro für 5 GB.")
        }

        let safeName = name.isEmpty ? "dokument" : name
        let sanitized = safeName.replacingOccurrences(of: "[^a-zA-Z0-9._-]", with: "_", options: .regularExpression)
        let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        let ext = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        let path = "\(userID.uuidString.lowercased())/\(projectID.uuidString.lowercased())/\(stamp)_\(sanitized)\(ext)"

        try await supabase.uploadToStorage(bucket: "documents", path: path, data: data, contentType: contentType, accessToken: accessToken)
        do {
            let rows: [SupabaseDocumentRow] = try await supabase.insertReturning(
                NewSupabaseDocument(projectID: projectID, name: safeName, docType: docType, storagePath: path, fileSize: data.count),
                into: "documents",
                accessToken: accessToken
            )
            if let created = rows.first?.appDocument { documents.insert(created, at: 0) }
        } catch {
            // Datei ohne Datenbankeintrag wieder entfernen.
            try? await supabase.deleteFromStorage(bucket: "documents", path: path, accessToken: accessToken)
            throw error
        }
        await refreshStorageUsage()
    }

    func documentURL(_ document: DocumentItem) async throws -> URL {
        let accessToken = try await validAccessToken()
        guard !document.storagePath.isEmpty else { throw SupabaseError.requestFailed("Für dieses Dokument ist keine Datei hinterlegt.") }
        return try await supabase.createSignedURL(bucket: "documents", path: document.storagePath, accessToken: accessToken)
    }

    func deleteDocument(_ document: DocumentItem) async throws {
        let context = try await supabaseContext()
        if !document.storagePath.isEmpty {
            try? await supabase.deleteFromStorage(bucket: "documents", path: document.storagePath, accessToken: context.accessToken)
        }
        try await supabase.delete(from: "documents", id: document.id, accessToken: context.accessToken)
        documents.removeAll { $0.id == document.id }
        await refreshStorageUsage()
    }

    // MARK: - Fördertracker & Bewertungen

    func createFunding(name: String, provider: String, maxAmount: Decimal, status: String,
                       deadline: Date?, documentDeadline: Date?,
                       kfwG: Bool, kfwK: Bool, kfwE: Bool, kfwF: Bool,
                       notes: String, programType: FundingProgramType = .sonstige,
                       manualGrantRate: Int? = nil) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingKfWCoder.encode(programType: programType, maxAmount: maxAmount, rate: manualGrantRate, documentDeadline: documentDeadline, g: kfwG, k: kfwK, e: kfwE, f: kfwF, userNotes: notes)
        let pct = manualGrantRate ?? kfwFoerdersatzCalc(g: kfwG, k: kfwK, e: kfwE, f: kfwF)
        let estimated: Decimal = pct > 0 ? maxAmount * Decimal(pct) / 100 : maxAmount
        let rows: [SupabaseSubsidyRow] = try await supabase.insertReturning(
            NewSupabaseSubsidy(projectID: context.projectID, name: name, provider: provider.nilIfEmpty, amount: estimated > 0 ? estimated : nil, status: status, deadline: deadline.map(BaumioDateFormatter.string(from:)), notes: encodedNotes.nilIfEmpty),
            into: "subsidies",
            accessToken: context.accessToken
        )
        if let created = rows.first?.appFunding { funding.append(created) }
    }

    func updateFunding(_ item: FundingItem, name: String, provider: String, maxAmount: Decimal, status: String,
                       deadline: Date?, documentDeadline: Date?,
                       kfwG: Bool, kfwK: Bool, kfwE: Bool, kfwF: Bool,
                       notes: String, programType: FundingProgramType = .sonstige,
                       manualGrantRate: Int? = nil) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingKfWCoder.encode(programType: programType, maxAmount: maxAmount, rate: manualGrantRate, documentDeadline: documentDeadline, g: kfwG, k: kfwK, e: kfwE, f: kfwF, userNotes: notes)
        let pct = manualGrantRate ?? kfwFoerdersatzCalc(g: kfwG, k: kfwK, e: kfwE, f: kfwF)
        let estimated: Decimal = pct > 0 ? maxAmount * Decimal(pct) / 100 : maxAmount
        try await supabase.update(
            UpdateSupabaseSubsidy(name: name, provider: provider.nilIfEmpty, amount: estimated > 0 ? estimated : nil, status: status, deadline: deadline.map(BaumioDateFormatter.string(from:)), notes: encodedNotes.nilIfEmpty),
            in: "subsidies", id: item.id, accessToken: context.accessToken
        )
        if let idx = funding.firstIndex(where: { $0.id == item.id }) {
            funding[idx] = FundingItem(id: item.id, name: name, provider: provider, amount: estimated,
                                       status: status.displayStatus, deadline: deadline,
                                       referenceNumber: item.referenceNumber, notes: notes,
                                       maxAmount: maxAmount, documentDeadline: documentDeadline,
                                       kfwGrundfoerderung: kfwG, kfwKlimabonus: kfwK,
                                       kfwEinkommensbonus: kfwE, kfwEffizienzbonus: kfwF,
                                       programType: programType, manualGrantRate: manualGrantRate)
        }
    }

    /// Summe aller Kosten/Materialien/Angebote, die einer Förderung zugeordnet sind.
    func eligibleTotal(for fundingID: UUID) -> Decimal {
        let costTotal = costs.filter { $0.fundingItemID == fundingID }.reduce(Decimal(0)) { $0 + $1.planned }
        let materialTotal = materials.filter { $0.fundingItemID == fundingID }.reduce(Decimal(0)) { total, m in
            total + m.price * m.quantity
        }
        let offerTotal = offers.filter { $0.fundingItemID == fundingID }.reduce(Decimal(0)) { $0 + $1.amount }
        return costTotal + materialTotal + offerTotal
    }

    func eligibleItemCount(for fundingID: UUID) -> Int {
        costs.filter { $0.fundingItemID == fundingID }.count
        + materials.filter { $0.fundingItemID == fundingID }.count
        + offers.filter { $0.fundingItemID == fundingID }.count
    }

    func deleteFunding(_ item: FundingItem) async throws {
        let context = try await supabaseContext()
        try await supabase.delete(from: "subsidies", id: item.id, accessToken: context.accessToken)
        funding.removeAll { $0.id == item.id }
    }

    private func kfwFoerdersatzCalc(g: Bool, k: Bool, e: Bool, f: Bool) -> Int {
        var pct = 0
        if g { pct += 30 }
        if k { pct += 16 }
        if e && f  { pct += 40 }
        else if e  { pct += 30 }
        else if f  { pct += 10 }
        return pct
    }

    func updateReview(_ review: ReviewItem, quality: Int, punctuality: Int, communication: Int, pricePerformance: Int, recommended: Bool, notes: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseTradeRating(quality: quality, punctuality: punctuality, communication: communication, pricePerformance: pricePerformance, wouldRecommend: recommended, notes: notes.nilIfEmpty), in: "trade_ratings", id: review.id, accessToken: context.accessToken)
        if let i = reviews.firstIndex(where: { $0.id == review.id }) {
            let stars = Int((Double(quality + punctuality + communication + pricePerformance) / 4.0).rounded())
            reviews[i].stars = stars
            reviews[i].notes = notes
            reviews[i].recommended = recommended
            reviews[i].quality = quality
            reviews[i].punctuality = punctuality
            reviews[i].communication = communication
            reviews[i].pricePerformance = pricePerformance
        }
        recalcTradeDerived()
    }

    func createReview(trade: Trade, quality: Int, punctuality: Int, communication: Int, pricePerformance: Int, recommended: Bool, notes: String) async throws {
        let context = try await supabaseContext()
        let rows: [SupabaseTradeRatingRow] = try await supabase.insertReturning(
            NewSupabaseTradeRating(projectID: context.projectID, tradeID: trade.id, quality: quality, punctuality: punctuality, communication: communication, pricePerformance: pricePerformance, wouldRecommend: recommended, notes: notes.nilIfEmpty),
            into: "trade_ratings",
            accessToken: context.accessToken
        )
        // Mit der echten Server-ID anlegen, damit Bearbeiten und Löschen sofort funktionieren.
        if let row = rows.first {
            reviews.append(row.appReview(trade: SupabaseTradeRow(id: trade.id, name: trade.name, company: trade.company.isEmpty ? nil : trade.company, tradeType: nil, status: nil, notes: nil, budget: nil, progress: nil)))
        } else {
            let stars = Int((Double(quality + punctuality + communication + pricePerformance) / 4.0).rounded())
            reviews.append(ReviewItem(company: trade.company.isEmpty ? trade.name : trade.company, trade: trade.name, stars: stars, notes: notes, recommended: recommended, tradeID: trade.id))
        }
        recalcTradeDerived()
    }

    // MARK: - Übergabeprotokoll

    var handoverProgress: Int {
        guard !handoverItems.isEmpty else { return 0 }
        let done = handoverItems.filter { $0.status == .akzeptiert }.count
        return Int((Double(done) / Double(handoverItems.count) * 100).rounded())
    }

    func createHandoverItem(item: String, room: String, tradeType: String, notes: String = "") async throws {
        let context = try await supabaseContext()
        let rows: [SupabaseHandoverRow] = try await supabase.insertReturning(
            NewSupabaseHandover(projectID: context.projectID, item: item, room: room.nilIfEmpty, tradeType: tradeType.nilIfEmpty, status: "offen", notes: notes.nilIfEmpty),
            into: "handover_items",
            accessToken: context.accessToken
        )
        if let created = rows.first?.appHandoverItem { handoverItems.append(created) }
    }

    func updateHandoverItem(_ handoverItem: HandoverItem, itemText: String, room: String, tradeType: String, notes: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseHandoverItem(item: itemText, room: room.nilIfEmpty, tradeType: tradeType.nilIfEmpty, notes: notes.nilIfEmpty, signatureURL: handoverItem.signatureURL), in: "handover_items", id: handoverItem.id, accessToken: context.accessToken)
        if let i = handoverItems.firstIndex(where: { $0.id == handoverItem.id }) {
            handoverItems[i].item = itemText
            handoverItems[i].room = room
            handoverItems[i].tradeType = tradeType
            handoverItems[i].notes = notes
        }
    }

    func updateHandoverStatus(_ handoverItem: HandoverItem, status: HandoverStatus) async throws {
        let context = try await supabaseContext()
        let done = status == .akzeptiert
        try await supabase.update(UpdateSupabaseHandover(status: status.supabaseValue, isDone: done), in: "handover_items", id: handoverItem.id, accessToken: context.accessToken)
        if let index = handoverItems.firstIndex(where: { $0.id == handoverItem.id }) {
            handoverItems[index].status = status
            handoverItems[index].isDone = done
        }
    }

    func updateTimeLog(_ log: TimeLogItem, title: String, category: TimeLogCategory, date: Date, durationMinutes: Int, notes: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseTimeLog(title: title, category: category.supabaseValue, logDate: BaumioDateFormatter.string(from: date), durationMinutes: durationMinutes, description: notes.nilIfEmpty), in: "time_logs", id: log.id, accessToken: context.accessToken)
        if let i = timeLogs.firstIndex(where: { $0.id == log.id }) {
            timeLogs[i].title = title
            timeLogs[i].category = category
            timeLogs[i].date = date
            timeLogs[i].durationMinutes = durationMinutes
            timeLogs[i].notes = notes
        }
    }

    func createTimeLog(title: String, category: TimeLogCategory, date: Date, durationMinutes: Int, notes: String) async throws {
        let context = try await supabaseContext()
        let rows: [SupabaseTimeLogRow] = try await supabase.insertReturning(
            NewSupabaseTimeLog(projectID: context.projectID, title: title, category: category.supabaseValue, logDate: BaumioDateFormatter.string(from: date), durationMinutes: durationMinutes, description: notes.nilIfEmpty),
            into: "time_logs",
            accessToken: context.accessToken
        )
        if let created = rows.first?.appTimeLog { timeLogs.append(created) }
    }

    @discardableResult
    func createDiaryEntry(date: Date, notes: String, weather: String, temperature: Int?, presentTrades: String) async throws -> DiaryEntry {
        let context = try await supabaseContext()
        let companies = presentTrades.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let rows: [SupabaseDiaryRow] = try await supabase.insertReturning(NewSupabaseDiaryEntry(projectID: context.projectID, date: BaumioDateFormatter.string(from: date), weather: weather.nilIfEmpty ?? "bewölkt", temperature: temperature, notes: notes, presentTrades: companies), into: "diary_entries", accessToken: context.accessToken)
        guard let created = rows.first?.appDiaryEntry else { throw SupabaseError.requestFailed("Tagebucheintrag konnte nicht angelegt werden") }
        diary.append(created)
        return created
    }

    func updateDefectStatus(_ defect: DefectItem, status: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseStatus(status: status), in: "defects", id: defect.id, accessToken: context.accessToken)
        if let index = defects.firstIndex(where: { $0.id == defect.id }) {
            defects[index].status = status.displayStatus
        }
    }

    /// Bestell-/Lieferdatum beim Statuswechsel: „bestellt“ setzt order_date, „geliefert“ delivery_date_actual – jeweils nur, wenn noch leer (wie im Web).
    nonisolated static func materialStatusDates(_ material: MaterialItem, status: String, today: String) -> (orderDate: String?, deliveryDateActual: String?) {
        (
            status == "bestellt" && (material.orderDate ?? "").isEmpty ? today : nil,
            status == "geliefert" && (material.deliveryDateActual ?? "").isEmpty ? today : nil
        )
    }

    func updateMaterialStatus(_ material: MaterialItem, status: String) async throws {
        let context = try await supabaseContext()
        let today = BaumioDateFormatter.string(from: Date())
        let dates = Self.materialStatusDates(material, status: status, today: today)
        try await supabase.update(
            UpdateSupabaseMaterialStatus(status: status, orderDate: dates.orderDate, deliveryDateActual: dates.deliveryDateActual),
            in: "materials", id: material.id, accessToken: context.accessToken
        )
        if let index = materials.firstIndex(where: { $0.id == material.id }) {
            materials[index].deliveryStatus = status.displayStatus
            if let d = dates.orderDate { materials[index].orderDate = d }
            if let d = dates.deliveryDateActual { materials[index].deliveryDateActual = d }
        }
        await scheduleNotificationsIfEnabled()
    }

    /// Bearbeiten ist erlaubt für Eigentümer und für Mitglieder mit Rolle „Bearbeiter“; ohne bekannte Rolle nur Lesezugriff.
    var canEditSelectedProject: Bool {
        guard let project = selectedProject else { return false }
        if isOwner(of: project) { return true }
        guard let mail = supabaseSession?.user?.email?.lowercased() else { return false }
        return projectMembers.first { $0.invitedEmail.lowercased() == mail }?.role == .editor
    }

    func updateCostStatus(_ cost: CostItem, status: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseStatus(status: status), in: "costs", id: cost.id, accessToken: context.accessToken)
        if let index = costs.firstIndex(where: { $0.id == cost.id }) {
            costs[index].status = status.displayStatus
            costs[index].ordered = CostStatusValue.isOrdered(status) ? costs[index].planned : 0
            costs[index].paid = CostStatusValue.isPaid(status) ? costs[index].planned : 0
        }
        recalcTradeDerived()
    }

    func updateOfferStatus(_ offer: OfferItem, status: String) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseQuoteSelection(isSelected: status == "Angenommen", quoteStatus: status), in: "quotes", id: offer.id, accessToken: context.accessToken)
        if let index = offers.firstIndex(where: { $0.id == offer.id }) {
            offers[index].status = status
        }
    }

    func toggleTask(_ task: TaskItem) async throws {
        let context = try await supabaseContext()
        let newValue = !task.isDone
        try await supabase.update(UpdateSupabaseTodoDone(done: newValue), in: "project_todos", id: task.id, accessToken: context.accessToken)
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index].isDone = newValue
        }
    }

    func updateTrade(_ trade: Trade, name: String, company: String, tradeType: String = "", address: String = "", phone: String = "", email: String = "", budget: Decimal = 0, notes: String) async throws {
        let context = try await supabaseContext()
        let encodedNotes = TradeContactCoder.encode(address: address, phone: phone, email: email, userNotes: notes)
        try await supabase.update(UpdateSupabaseTrade(name: name, company: company.nilIfEmpty, tradeType: tradeType.nilIfEmpty, budget: budget > 0 ? budget : nil, notes: encodedNotes), in: "trades", id: trade.id, accessToken: context.accessToken)
        if let i = trades.firstIndex(where: { $0.id == trade.id }) {
            trades[i].name = name
            trades[i].company = company
            trades[i].tradeType = tradeType
            trades[i].address = address
            trades[i].phone = phone
            trades[i].email = email
            trades[i].budget = budget
            trades[i].notes = notes
        }
    }

    func scanVisitenkarte(imageData: Data, mimeType: String) async throws -> VisitenkarteScanResult {
        guard AIScanConsentService.shared.isGranted else { throw AIScanConsentError.missing }
        let context = try await supabaseContext()
        try await ensureTestScansLeft(accessToken: context.accessToken)
        defer { Task { await refreshTestScanStatus() } }
        return try await supabase.scanVisitenkarte(imageData: imageData, mimeType: mimeType, accessToken: context.accessToken)
    }

    /// Verbleibende Testscans für Nutzer ohne Pro (nil = Pro oder unbekannt).
    var testScansRemaining: Int?

    /// Fragt `mein_testscan_status()` ab. Für Pro-Nutzer ohne Wirkung.
    func refreshTestScanStatus() async {
        guard !isPro, supabase.isConfigured, supabaseSession != nil else { testScansRemaining = nil; return }
        do {
            let token = try await validAccessToken()
            testScansRemaining = try await supabase.fetchTestScansRemaining(accessToken: token)
        } catch {
            ErrorLogger.report(error, context: "scan.testscan_status", level: .warn)
        }
    }

    /// Ohne Pro und ohne Testscans: Premium-Hinweis statt Scan.
    private func ensureTestScansLeft(accessToken: String) async throws {
        guard !isPro else { return }
        if testScansRemaining == nil { await refreshTestScanStatus() }
        if let remaining = testScansRemaining, remaining <= 0 {
            PlanLimitPresenter.present(text: DocumentScanError.noTestScansLeft.localizedDescription)
            throw DocumentScanError.noTestScansLeft
        }
    }

    func updateAppointment(_ item: ScheduleItem, title: String, date: Date, notes: String, startTime: Date? = nil, endTime: Date? = nil, status: String, dependsOn: UUID? = nil, durationDays: Int = 1, location: String = "") async throws {
        let context = try await supabaseContext()
        let oldDate = item.date
        let encodedNotes = AppointmentTimeCoder.encode(startTime: startTime, endTime: endTime, dependsOn: dependsOn, durationDays: durationDays, userNotes: notes)
        try await supabase.update(UpdateSupabaseAppointment(title: title, date: BaumioDateFormatter.string(from: date), notes: encodedNotes, status: status, location: location.nilIfEmpty ?? (item.location.isEmpty ? nil : "")), in: "appointments", id: item.id, accessToken: context.accessToken)
        if let i = schedule.firstIndex(where: { $0.id == item.id }) {
            schedule[i].title = title
            schedule[i].date = date
            schedule[i].notes = notes
            schedule[i].startTime = startTime
            schedule[i].endTime = endTime
            schedule[i].status = WorkStatus(appointmentValue: status)
            schedule[i].dependsOn = dependsOn
            schedule[i].durationDays = durationDays
            schedule[i].location = location
        }
        schedule.sort { $0.date < $1.date }
        let dayDelta = Calendar.current.dateComponents([.day], from: oldDate, to: date).day ?? 0
        if dayDelta != 0 {
            try await shiftDependents(of: item.id, by: dayDelta, accessToken: context.accessToken)
        }
    }

    private func shiftDependents(of rootID: UUID, by days: Int, accessToken: String) async throws {
        var visited = Set<UUID>()
        var queue = [rootID]
        while let currentID = queue.first {
            queue.removeFirst()
            let dependents = schedule.filter { $0.dependsOn == currentID && !visited.contains($0.id) }
            for dep in dependents {
                visited.insert(dep.id)
                guard let newDate = Calendar.current.date(byAdding: .day, value: days, to: dep.date) else { continue }
                let encodedNotes = AppointmentTimeCoder.encode(startTime: dep.startTime, endTime: dep.endTime, dependsOn: dep.dependsOn, durationDays: dep.durationDays, userNotes: dep.notes)
                try await supabase.update(
                    UpdateSupabaseAppointment(title: dep.title, date: BaumioDateFormatter.string(from: newDate), notes: encodedNotes, status: dep.status.appointmentStatusValue),
                    in: "appointments", id: dep.id, accessToken: accessToken
                )
                if let i = schedule.firstIndex(where: { $0.id == dep.id }) {
                    schedule[i].date = newDate
                }
                queue.append(dep.id)
            }
        }
    }

    // MARK: - Projektmitglieder

    func loadProjectMembers() async throws {
        let context = try await supabaseContext()
        projectMembers = try await supabase.fetchProjectMembers(projectID: context.projectID, accessToken: context.accessToken)
    }

    func loadPendingInvites() async throws {
        guard let email = supabaseSession?.user?.email else { return }
        let accessToken = try await validAccessToken()
        pendingInvites = try await supabase.fetchPendingInvites(email: email, accessToken: accessToken)
    }

    func inviteMember(email: String, role: MemberRole) async throws {
        guard isPro else {
            throw AppError.validation("Projektmitglieder einladen ist ab Baumio Pro verfügbar.")
        }
        guard isBusiness || projectMembers.count < maxMembersPerProject else {
            throw AppError.validation("Im Pro-Plan sind max. \(maxMembersPerProject) Mitglieder pro Projekt möglich. Upgrade auf Business für unbegrenzte Mitglieder.")
        }
        guard let userID = supabaseSession?.user?.id else { throw SupabaseError.missingSession }
        let accessToken = try await validAccessToken()
        let normalized = email.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let emailRegex = /^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$/
        guard normalized.wholeMatch(of: emailRegex) != nil else {
            throw AppError.validation("Bitte eine gültige E-Mail-Adresse eingeben.")
        }
        let ownEmail = supabaseSession?.user?.email?.lowercased() ?? ""
        guard normalized != ownEmail else {
            throw AppError.validation("Du kannst dich nicht selbst einladen.")
        }
        guard !projectMembers.contains(where: { $0.invitedEmail == normalized }) else {
            throw AppError.validation("Diese Person ist bereits eingeladen.")
        }
        let context = try await supabaseContext()
        let rows: [SupabaseProjectMember] = try await supabase.insertReturning(
            NewSupabaseProjectMember(projectID: context.projectID, invitedEmail: normalized, role: role.rawValue, invitedBy: userID),
            into: "project_members",
            accessToken: accessToken
        )
        if let created = rows.first { projectMembers.append(created.appMember) }
    }

    func removeMember(_ member: ProjectMember) async throws {
        let accessToken = try await validAccessToken()
        try await supabase.delete(from: "project_members", id: member.id, accessToken: accessToken)
        projectMembers.removeAll { $0.id == member.id }
    }

    func acceptInvite(_ invite: ProjectMember) async throws {
        let accessToken = try await validAccessToken()
        try await supabase.acceptInvite(id: invite.id, accessToken: accessToken)
        pendingInvites.removeAll { $0.id == invite.id }
        // Das geteilte Projekt soll sofort in der Projektliste erscheinen.
        try await refreshProjectList()
    }

    func declineInvite(_ invite: ProjectMember) async throws {
        let accessToken = try await validAccessToken()
        try await supabase.delete(from: "project_members", id: invite.id, accessToken: accessToken)
        pendingInvites.removeAll { $0.id == invite.id }
    }

    func loadAllTeamMembers() async throws {
        guard let userID = supabaseSession?.user?.id else { return }
        let accessToken = try await validAccessToken()
        allTeamMembers = try await supabase.fetchAllMembersInvitedBy(userID: userID, accessToken: accessToken)
    }

    func updateTask(_ task: TaskItem, title: String, priority: String, dueDate: Date?) async throws {
        let context = try await supabaseContext()
        try await supabase.update(UpdateSupabaseTodo(title: title, priority: priority, dueDate: dueDate.map(BaumioDateFormatter.string(from:))), in: "project_todos", id: task.id, accessToken: context.accessToken)
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[i].title = title
            tasks[i].priority = Priority(todoValue: priority)
            if let dueDate { tasks[i].dueDate = dueDate }
        }
    }

    func updateMaterial(_ material: MaterialItem, name: String, quantity: Decimal, unit: String, supplier: String, articleNumber: String, priceEstimated: Decimal?, priceActual: Decimal?, status: String, notes: String, fundingItemID: UUID? = nil, url: String = "", bereich: String = "", imageURL: String = "", tradeID: UUID? = nil, phaseID: UUID? = nil, areaID: UUID? = nil, appointmentID: UUID? = nil, termin: MaterialTerminAngaben = MaterialTerminAngaben()) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, userNotes: notes)
        let termin = termin.begrenzt
        // Ohne Link kein Produktbild.
        let cleanImageURL = url.nilIfEmpty == nil ? nil : imageURL.nilIfEmpty
        let cleanBereich = MaterialSortierung.normalisiert(bereich)
        let dates = Self.materialStatusDates(material, status: status, today: BaumioDateFormatter.string(from: Date()))
        try await supabase.update(
            UpdateSupabaseMaterial(
                name: name,
                quantity: quantity,
                unit: unit.isEmpty ? "Stück" : unit,
                supplier: supplier.nilIfEmpty,
                articleNumber: articleNumber.nilIfEmpty,
                priceEstimated: priceEstimated,
                priceActual: priceActual,
                status: status,
                notes: encodedNotes,
                link: url.nilIfEmpty,
                orderDate: dates.orderDate,
                deliveryDateActual: dates.deliveryDateActual,
                bereich: cleanBereich.nilIfEmpty,
                imageURL: cleanImageURL,
                tradeID: tradeID,
                phaseID: phaseID,
                areaID: areaID,
                appointmentID: appointmentID,
                deliveryDate: termin.deliveryDate,
                leadTimeDays: termin.leadTimeDays,
                neededDate: termin.neededDate,
                bufferDays: termin.bufferDays,
                orderer: termin.orderer,
                orderAfterAppointmentID: termin.orderAfterAppointmentID
            ),
            in: "materials",
            id: material.id,
            accessToken: context.accessToken
        )
        if let i = materials.firstIndex(where: { $0.id == material.id }) {
            materials[i].name = name
            materials[i].quantity = quantity
            materials[i].unit = unit.isEmpty ? "Stück" : unit
            materials[i].supplier = supplier
            materials[i].articleNumber = articleNumber
            materials[i].priceEstimated = priceEstimated
            materials[i].priceActual = priceActual
            if let d = dates.orderDate { materials[i].orderDate = d }
            if let d = dates.deliveryDateActual { materials[i].deliveryDateActual = d }
            materials[i].deliveryStatus = status.displayStatus
            materials[i].notes = notes
            materials[i].fundingItemID = fundingItemID
            materials[i].url = url
            materials[i].imageURL = cleanImageURL ?? ""
            materials[i].bereich = cleanBereich
            materials[i].tradeID = tradeID
            materials[i].phaseID = phaseID
            materials[i].areaID = areaID
            materials[i].appointmentID = appointmentID
            materials[i].deliveryDate = termin.deliveryDate
            materials[i].leadTimeDays = termin.leadTimeDays
            materials[i].neededDate = termin.neededDate
            materials[i].bufferDays = termin.bufferDays
            materials[i].orderer = termin.orderer
            materials[i].orderAfterAppointmentID = termin.orderAfterAppointmentID
        }
        await scheduleNotificationsIfEnabled()
    }

    // MARK: - Material ↔ Bauzeitplan

    /// Berechnete Termine aller Materialien (nie gespeichert, wandern mit dem Bauzeitplan mit).
    var materialPlan: MaterialPlan {
        MaterialPlan(materialien: materials, schedule: schedule)
    }

    /// „Ist bestellt“: Status bestellt, Bestelldatum heute.
    func markiereMaterialBestellt(_ material: MaterialItem) async throws {
        let context = try await supabaseContext()
        let heute = BaumioDateFormatter.string(from: Date())
        try await supabase.update(
            UpdateSupabaseMaterialStatus(status: "bestellt", orderDate: heute),
            in: "materials", id: material.id, accessToken: context.accessToken
        )
        if let i = materials.firstIndex(where: { $0.id == material.id }) {
            materials[i].deliveryStatus = "bestellt".displayStatus
            materials[i].orderDate = heute
        }
        await scheduleNotificationsIfEnabled()
    }

    /// Ordnet ein Material einem Arbeitsschritt zu (nil = Zuordnung lösen). Gewerk und Bauphase werden übernommen, falls leer.
    func ordneMaterialZu(_ material: MaterialItem, schritt: ScheduleItem?) async throws {
        let context = try await supabaseContext()
        let tradeID = material.tradeID == nil ? schritt?.tradeID : nil
        let phaseID = material.phaseID == nil ? schritt?.phaseID : nil
        try await supabase.update(
            UpdateSupabaseMaterialZuordnung(appointmentID: schritt?.id, tradeID: tradeID, phaseID: phaseID),
            in: "materials", id: material.id, accessToken: context.accessToken
        )
        if let i = materials.firstIndex(where: { $0.id == material.id }) {
            materials[i].appointmentID = schritt?.id
            if let tradeID { materials[i].tradeID = tradeID }
            if let phaseID { materials[i].phaseID = phaseID }
        }
    }

    /// Setzt die Materialzuordnung eines Termins: angehakte Materialien werden zugeordnet, abgehakte gelöst.
    func setzeMaterialien(fuer schritt: ScheduleItem, ausgewaehlt: Set<UUID>) async throws {
        for m in materials {
            let istZugeordnet = m.appointmentID == schritt.id
            if ausgewaehlt.contains(m.id), !istZugeordnet {
                try await ordneMaterialZu(m, schritt: schritt)
            } else if !ausgewaehlt.contains(m.id), istZugeordnet {
                try await ordneMaterialZu(m, schritt: nil)
            }
        }
        await scheduleNotificationsIfEnabled()
    }

    func updateCost(
        _ cost: CostItem, title: String, amount: Decimal, category: String, status: String,
        invoiceReference: String = "", notes: String, fundingItemID: UUID? = nil,
        invoiceDate: Date? = nil, dueDate: Date? = nil,
        laborAmount: Decimal = 0, machineAmount: Decimal = 0, travelAmount: Decimal = 0,
        warrantyEnd: Date? = nil, paymentDate: Date? = nil, supplier: String = "",
        tradeID: UUID? = nil
    ) async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, tradeID: tradeID, userNotes: notes)
        try await supabase.update(
            UpdateSupabaseCost(
                description: title, category: category, amount: amount, status: status,
                invoiceNumber: invoiceReference.nilIfEmpty, notes: encodedNotes,
                invoiceDate: invoiceDate.map(BaumioDateFormatter.string(from:)),
                dueDate: dueDate.map(BaumioDateFormatter.string(from:)),
                laborAmount: laborAmount > 0 ? laborAmount : nil,
                machineAmount: machineAmount > 0 ? machineAmount : nil,
                travelAmount: travelAmount > 0 ? travelAmount : nil,
                warrantyEnd: warrantyEnd.map(BaumioDateFormatter.string(from:)),
                paymentDate: paymentDate.map(BaumioDateFormatter.string(from:)),
                supplier: supplier.nilIfEmpty
            ),
            in: "costs", id: cost.id, accessToken: context.accessToken
        )
        if let i = costs.firstIndex(where: { $0.id == cost.id }) {
            costs[i].title = title
            costs[i].planned = amount
            costs[i].category = category.displayStatus
            costs[i].status = status.displayStatus
            costs[i].ordered = CostStatusValue.isOrdered(status) ? amount : 0
            costs[i].paid = CostStatusValue.isPaid(status) ? amount : 0
            costs[i].invoiceReference = invoiceReference
            costs[i].notes = notes
            costs[i].fundingItemID = fundingItemID
            costs[i].invoiceDate = invoiceDate
            costs[i].dueDate = dueDate
            costs[i].laborAmount = laborAmount
            costs[i].machineAmount = machineAmount
            costs[i].travelAmount = travelAmount
            costs[i].warrantyEnd = warrantyEnd
            costs[i].paymentDate = paymentDate
            costs[i].supplier = supplier
            costs[i].tradeID = tradeID
        }
        recalcTradeDerived()
    }

    func updateOffer(_ offer: OfferItem, title: String, company: String, amount: Decimal, validUntil: Date?, notes: String, fundingItemID: UUID? = nil, scope: String = "") async throws {
        let context = try await supabaseContext()
        let encodedNotes = FundingLinkCoder.encode(fundingID: fundingItemID, userNotes: notes)
        try await supabase.update(UpdateSupabaseQuote(title: title, company: company.nilIfEmpty, amount: amount, validUntil: validUntil.map(BaumioDateFormatter.string(from:)), notes: encodedNotes, scope: scope.nilIfEmpty), in: "quotes", id: offer.id, accessToken: context.accessToken)
        if let i = offers.firstIndex(where: { $0.id == offer.id }) {
            offers[i].title = title
            offers[i].provider = company.isEmpty ? title : company
            offers[i].amount = amount
            offers[i].validUntil = validUntil
            offers[i].notes = notes
            offers[i].fundingItemID = fundingItemID
            offers[i].scope = scope
        }
    }

    func acceptOfferAndCreateCost(_ offer: OfferItem) async throws {
        guard canCreateCost else {
            throw SupabaseError.requestFailed("Im kostenlosen Plan sind bis zu \(Self.freeCostLimit) Kostenpositionen möglich. Mit Baumio Pro kannst du unbegrenzt budgetieren.")
        }
        // Cost zuerst anlegen – schlägt das fehl, bleibt der Offer-Status unverändert.
        try await createCost(
            title: offer.title.isEmpty ? offer.provider : offer.title,
            amount: offer.amount,
            category: "sonstiges",
            status: CostStatusValue.commissioned,
            notes: "Angenommenes Angebot von \(offer.provider)"
        )
        try await updateOfferStatus(offer, status: "Angenommen")
        // Die Kosten sind angelegt und das Angebot angenommen – das Ablehnen der Konkurrenzangebote
        // ist nachrangig und darf die Aktion nicht mehr scheitern lassen.
        if !offer.scope.isEmpty {
            for other in offers where other.id != offer.id && other.scope == offer.scope && other.status != "Angenommen" {
                try? await updateOfferStatus(other, status: "Abgelehnt")
            }
        }
    }

    // MARK: - KI-Dokumentenscan

    func scanRechnung(imageData: Data, mimeType: String) async throws -> RechnungScanResult {
        guard AIScanConsentService.shared.isGranted else { throw AIScanConsentError.missing }
        let context = try await supabaseContext()
        try await ensureTestScansLeft(accessToken: context.accessToken)
        defer { Task { await refreshTestScanStatus() } }
        let jws = await store.currentTransactionJWS()
        return try await supabase.scanRechnung(imageData: imageData, mimeType: mimeType, accessToken: context.accessToken, transactionJWS: jws)
    }

    func scanAngebot(imageData: Data, mimeType: String) async throws -> AngebotScanResult {
        guard AIScanConsentService.shared.isGranted else { throw AIScanConsentError.missing }
        let context = try await supabaseContext()
        try await ensureTestScansLeft(accessToken: context.accessToken)
        defer { Task { await refreshTestScanStatus() } }
        let jws = await store.currentTransactionJWS()
        return try await supabase.scanAngebot(imageData: imageData, mimeType: mimeType, accessToken: context.accessToken, transactionJWS: jws)
    }

    // MARK: - KI-Prüfungen

    /// Prüft Pro, Einwilligung und Anmeldung und ruft `ki-pruefung` auf (90 s Timeout im Service).
    private func kiPruefung<Result: Decodable & Sendable>(_ body: [String: Any], as type: Result.Type) async throws -> Result {
        guard isPro else { throw KIPruefungError.proRequired }
        guard KIPruefungConsentService.shared.isGranted else { throw KIPruefungError.consentMissing }
        return try await mitToken { token in
            try await supabase.kiPruefung(body, as: type, accessToken: token)
        }
    }

    /// Dateien für die KI: Bilder auf höchstens 1600 px als JPEG, PDFs bis ca. 3 MB unverändert.
    static func kiDatei(_ data: Data, mimeType: String) throws -> (base64: String, mimeType: String) {
        if mimeType.hasPrefix("image/") {
            guard let jpeg = ImageCompression.compressedJPEG(from: data, maxDimension: KIPruefungDatei.maxBildKante) else {
                throw KIPruefungError.unreadableFile
            }
            return (jpeg.base64EncodedString(), "image/jpeg")
        }
        try KIPruefungDatei.pruefePDF(data)
        return (data.base64EncodedString(), "application/pdf")
    }

    func kiAngebotsvergleich(quoteIDs: [UUID]) async throws -> VergleichErgebnis {
        try await kiPruefung(["aufgabe": "vergleich", "quoteIds": quoteIDs.map(\.uuidString)], as: VergleichErgebnis.self)
    }

    /// Gleicht die Rechnung mit dem Angebot ab und verknüpft sie danach (`costs.quote_id`).
    func kiRechnungAbgleichen(cost: CostItem, quote: OfferItem) async throws -> AbgleichErgebnis {
        let ergebnis = try await kiPruefung(
            ["aufgabe": "abgleich", "costId": cost.id.uuidString, "quoteId": quote.id.uuidString],
            as: AbgleichErgebnis.self
        )
        // Die Verknüpfung ist nachrangig: scheitert sie, bleibt das Ergebnis trotzdem sichtbar.
        do {
            struct Patch: Encodable, Sendable {
                let quoteID: UUID
                enum CodingKeys: String, CodingKey { case quoteID = "quote_id" }
            }
            let context = try await supabaseContext()
            try await supabase.update(Patch(quoteID: quote.id), in: "costs", id: cost.id, accessToken: context.accessToken)
            if let i = costs.firstIndex(where: { $0.id == cost.id }) { costs[i].quoteID = quote.id }
        } catch {
            actionError = "Der Abgleich ist fertig, die Verknüpfung mit dem Angebot konnte aber nicht gespeichert werden: \(error.localizedDescription)"
        }
        return ergebnis
    }

    func kiKfWCheck(data: Data, mimeType: String) async throws -> KfWErgebnis {
        let datei = try Self.kiDatei(data, mimeType: mimeType)
        return try await kiPruefung(["aufgabe": "kfw", "fileBase64": datei.base64, "mimeType": datei.mimeType], as: KfWErgebnis.self)
    }

    /// Namen der Firmen im Projekt – die KI ordnet den Mangel einem davon zu.
    var kiGewerkNamen: [String] {
        trades.map { $0.company.isEmpty ? $0.name : $0.company }.filter { !$0.isEmpty }
    }

    func kiMangelErfassen(text: String, imageData: Data) async throws -> MangelEntwurf {
        let datei = try Self.kiDatei(imageData, mimeType: "image/jpeg")
        return try await kiPruefung([
            "aufgabe": "mangel", "text": text,
            "fileBase64": datei.base64, "mimeType": "image/jpeg",
            "gewerke": kiGewerkNamen
        ], as: MangelEntwurf.self)
    }

    /// Firma zu einem von der KI genannten Namen (Firma oder Name, Groß-/Kleinschreibung egal).
    func trade(named name: String) -> Trade? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !n.isEmpty else { return nil }
        return trades.first { $0.company.lowercased() == n || $0.name.lowercased() == n }
    }

    func updateDefect(_ defect: DefectItem, description: String, trade: String = "", responsible: String = "", deadline: Date = Date(), severity: String, importance: String, status: String, floorPlanID: UUID? = nil, pinX: Double? = nil, pinY: Double? = nil) async throws {
        let context = try await supabaseContext()
        // Pin-Position mit speichern, sonst geht sie beim Bearbeiten verloren.
        let encoded = DefectMetaCoder.encode(trade: trade, responsible: responsible, deadline: deadline, userNotes: description, pinX: pinX, pinY: pinY)
        try await supabase.update(
            UpdateSupabaseDefectFull(description: encoded, severity: severity, importance: importance, status: status, floorPlanID: floorPlanID),
            in: "defects", id: defect.id, accessToken: context.accessToken
        )
        if let i = defects.firstIndex(where: { $0.id == defect.id }) {
            let rawTitle = description.split(separator: "\n", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            defects[i].title = rawTitle.isEmpty ? "Mangel" : (rawTitle.count > 60 ? String(rawTitle.prefix(60)) + "…" : rawTitle)
            defects[i].description = description
            defects[i].trade = trade
            defects[i].responsible = responsible
            defects[i].deadline = deadline
            defects[i].severity = severity
            defects[i].importance = importance
            defects[i].status = status.displayStatus
            defects[i].priority = Priority(defectSeverity: severity)
            defects[i].floorPlanID = floorPlanID
            defects[i].pinX = pinX
            defects[i].pinY = pinY
        }
    }

    func updateDiaryEntry(_ entry: DiaryEntry, date: Date, notes: String, weather: String, temperature: Int?, presentTrades: String) async throws {
        let context = try await supabaseContext()
        let companies = presentTrades.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        try await supabase.update(UpdateSupabaseDiary(date: BaumioDateFormatter.string(from: date), weather: weather.nilIfEmpty ?? "bewölkt", temperature: temperature, notes: notes, presentTrades: companies), in: "diary_entries", id: entry.id, accessToken: context.accessToken)
        if let i = diary.firstIndex(where: { $0.id == entry.id }) {
            diary[i].date = date
            diary[i].notes = notes
            diary[i].completedWork = notes
            diary[i].weather = (weather.nilIfEmpty ?? "bewölkt").displayStatus
            diary[i].companies = companies
        }
    }

    private func supabaseContext() async throws -> (accessToken: String, projectID: UUID) {
        let accessToken = try await validAccessToken()
        guard let projectID = selectedProject?.id else { throw SupabaseError.missingProject }
        return (accessToken, projectID)
    }

    private func reloadSelectedProjectDetails() async throws {
        guard let selectedProject else { throw SupabaseError.missingProject }
        try await loadDetails(for: selectedProject)
    }

    func resetPassword() {
        authError = nil
        authInfo = nil

        guard email.contains("@") else {
            authError = "Bitte gib zuerst deine E-Mail-Adresse ein."
            return
        }

        Task {
            guard supabase.isConfigured else {
                authInfo = "Passwort-Zurücksetzen ist vorbereitet. Für echte E-Mails muss Supabase konfiguriert sein."
                return
            }

            do {
                try await supabase.resetPassword(email: email)
                authInfo = "Wenn ein Konto existiert, wurde eine E-Mail zum Zurücksetzen gesendet."
            } catch {
                authError = error.localizedDescription
            }
        }
    }

    func choosePlan(_ plan: PricingPlan) {
        switch plan.planType {
        case "pro":
            Task { await purchasePro() }
        case "business":
            break  // Wird in PricingView via openURL behandelt
        default:
            selectedSection = .dashboard
        }
    }

    private func clearLocalData() {
        projects = []
        allTeamMembers = []
        pendingInvites = []
        clearProjectScopedData()
        selectedProject = nil
    }

    private func clearProjectScopedData() {
        trades = []
        schedule = []
        diary = []
        tasks = []
        materials = []
        constructionPhases = []
        areas = []
        documents = []
        costs = []
        offers = []
        defects = []
        funding = []
        reviews = []
        timeLogs = []
        handoverItems = []
        projectMembers = []
        abnahmen = []
        floorPlans = []
        defectPhotos = [:]
        diaryPhotos = [:]
        costPhotos = [:]
        taskPhotos = [:]
        defectComments = [:]
    }

    // MARK: - Profil

    func updateDisplayName(_ name: String) {
        displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(displayName, forKey: "baumio.displayName")
    }

    var profileEmail: String {
        supabaseSession?.user?.email ?? (email.isEmpty ? "–" : email)
    }

    // MARK: - DSGVO-Export

    func exportDSGVOData() -> URL? {
        var lines: [String] = [
            "Baumio – DSGVO-Datenexport",
            "Erstellt: \(Date().formatted())",
            "E-Mail: \(profileEmail)",
            "Anzeigename: \(displayName.isEmpty ? "–" : displayName)",
            ""
        ]
        lines.append("PROJEKTE (\(projects.count))")
        for p in projects {
            lines.append("  • \(p.name) | \(p.address) | Budget: \(p.budget)€ | Status: \(p.status.rawValue)")
        }
        lines.append("")
        lines.append("GEWERKE (\(trades.count))")
        for t in trades {
            lines.append("  • \(t.name) | \(t.company) | Kosten: \(t.costs)€ | Budget: \(t.budget)€")
        }
        lines.append("")
        lines.append("TERMINE (\(schedule.count))")
        for s in schedule {
            lines.append("  • \(s.title) | \(s.date.formatted(date: .abbreviated, time: .omitted)) | \(s.durationDays) Tg | \(s.status.rawValue)")
        }
        lines.append("")
        lines.append("AUFGABEN (\(tasks.count))")
        for t in tasks {
            lines.append("  • [\(t.isDone ? "x" : " ")] \(t.title) | Prio: \(t.priority.rawValue) | Fällig: \(t.dueDate.formatted(date: .abbreviated, time: .omitted))")
        }
        lines.append("")
        lines.append("KOSTEN (\(costs.count))")
        for c in costs {
            lines.append("  • \(c.title) | Geplant: \(c.planned)€ | Bezahlt: \(c.paid)€ | Kat: \(c.category)")
        }
        lines.append("")
        lines.append("MATERIALLISTE (\(materials.count))")
        for m in materials {
            lines.append("  • \(m.name) | \(m.quantity) \(m.unit) | \(m.price)€ | \(m.deliveryStatus)")
        }
        lines.append("")
        lines.append("MÄNGEL (\(defects.count))")
        for d in defects {
            lines.append("  • \(d.title) | \(d.status) | Prio: \(d.priority.rawValue) | Frist: \(d.deadline.formatted(date: .abbreviated, time: .omitted))")
        }
        lines.append("")
        lines.append("BAUTAGEBUCH (\(diary.count) Einträge)")
        for d in diary {
            lines.append("  • \(d.date.formatted(date: .abbreviated, time: .omitted)) | \(d.weather) | \(d.completedWork)")
        }
        lines.append("")
        lines.append("DOKUMENTE (\(documents.count))")
        for d in documents {
            lines.append("  • \(d.title) | \(d.category.rawValue) | \(d.uploadDate.formatted(date: .abbreviated, time: .omitted))")
        }
        lines.append("")
        lines.append("ZEITERFASSUNG (\(timeLogs.count) Einträge)")
        for t in timeLogs {
            lines.append("  • \(t.date.formatted(date: .abbreviated, time: .omitted)) | \(t.category.rawValue) | \(t.durationMinutes) min | \(t.title)")
        }
        lines.append("")
        lines.append("ÜBERGABE & ABNAHME (\(handoverItems.count) Punkte)")
        for h in handoverItems {
            lines.append("  • [\(h.isDone ? "x" : " ")] \(h.item) | \(h.room) | \(h.status.rawValue)")
        }
        lines.append("")
        lines.append("FÖRDERUNGEN (\(funding.count))")
        for f in funding {
            lines.append("  • \(f.name) | \(f.provider) | \(f.estimatedRefund.euroString) | \(f.status)")
        }
        lines.append("")
        lines.append("ANGEBOTE (\(offers.count))")
        for o in offers {
            lines.append("  • \(o.title) | \(o.provider) | \(o.amount.euroString) | \(o.status)")
        }
        lines.append("")
        lines.append("BEWERTUNGEN (\(reviews.count))")
        for r in reviews {
            lines.append("  • \(r.company) (\(r.trade)) | \(r.stars)/5 Sterne | \(r.recommended ? "Empfohlen" : "Nicht empfohlen")")
        }
        lines.append("")
        lines.append("ABNAHMEN (\(abnahmen.count))")
        for a in abnahmen {
            lines.append("  • \(a.trade) | \(a.signedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "nicht unterzeichnet")")
        }
        lines.append("")
        lines.append("KOMMENTARE ZU MÄNGELN (\(defectComments.values.reduce(0) { $0 + $1.count }))")
        for d in defects {
            for c in defectComments[d.id] ?? [] {
                lines.append("  • \(d.title) | \(c.author) | \(c.createdAt.formatted(date: .abbreviated, time: .shortened)) | \(c.text)")
            }
        }
        lines.append("")
        lines.append("Hinweis: Fotos, Dokumente und Unterschriften sind in diesem Export nicht enthalten (Dateien). Informationen zur Verarbeitung deiner Daten findest du in der Datenschutzerklärung unter baumio.eu/datenschutz.")
        let text = lines.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Baumio-DSGVO-Export-\(Int(Date().timeIntervalSince1970)).txt")
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { return nil }
        return url
    }

    // MARK: - App-Bewertung

    func requestAppReview() {
        triggerReviewRequest = true
    }

    // MARK: - Lokale Benachrichtigungen

    /// Fragt die Berechtigung an und plant alle Erinnerungen. Die Auswahl wird gemerkt, damit die Erinnerungen
    /// bei jedem Laden der Projektdaten automatisch aktualisiert werden.
    func scheduleLocalNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in
                if !granted {
                    self.notificationPermissionDenied = true
                    UserDefaults.standard.set(false, forKey: "notificationsEnabled")
                    return
                }
                self.notificationPermissionDenied = false
                UserDefaults.standard.set(true, forKey: "notificationsEnabled")
                await self.reScheduleNotifications()
            }
        }
    }

    /// Plant die Erinnerungen neu, sofern der Nutzer sie aktiviert hat und das System sie erlaubt.
    func scheduleNotificationsIfEnabled() async {
        guard UserDefaults.standard.bool(forKey: "notificationsEnabled") else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        await reScheduleNotifications()
    }

    private struct PlannedReminder {
        let identifier: String
        let title: String
        let body: String
        let fireDate: Date
    }

    /// Uhrzeit, zu der Erinnerungen ausgelöst werden.
    private static let reminderHour = 9
    /// iOS erlaubt höchstens 64 geplante lokale Benachrichtigungen.
    private static let maxPendingReminders = 60

    private func reScheduleNotifications() async {
        let cal = Calendar.current
        let now = Date()
        var planned: [PlannedReminder] = []

        /// Erinnerung `daysBefore` Tage vor `date` um 9:00 Uhr – nur wenn der Zeitpunkt noch in der Zukunft liegt.
        func add(_ id: String, _ title: String, _ body: String, date: Date, daysBefore: Int) {
            guard let day = cal.date(byAdding: .day, value: -daysBefore, to: date),
                  let fire = cal.date(bySettingHour: Self.reminderHour, minute: 0, second: 0, of: day),
                  fire > now else { return }
            planned.append(PlannedReminder(identifier: id, title: title, body: body, fireDate: fire))
        }

        for defect in defects where defect.status != "Behoben" {
            add("defect-\(defect.id)", "Mangel-Frist morgen",
                "\"\(defect.title)\" – Frist: \(defect.deadline.formatted(date: .abbreviated, time: .omitted))",
                date: defect.deadline, daysBefore: 1)
        }
        for item in schedule where item.status != .done {
            add("schedule-\(item.id)", "Termin morgen",
                "\(item.title) – \(item.date.formatted(date: .abbreviated, time: .omitted))",
                date: item.date, daysBefore: 1)
        }
        for task in tasks where !task.isDone {
            add("task-\(task.id)", "Aufgabe fällig",
                "\(task.title) – Fällig: \(task.dueDate.formatted(date: .abbreviated, time: .omitted))",
                date: task.dueDate, daysBefore: 0)
        }
        for item in funding where item.status != "Ausgezahlt" {
            guard let deadline = item.documentDeadline ?? item.deadline else { continue }
            add("funding-\(item.id)", "Förderung – Dokumente einreichen",
                "\"\(item.name)\" – Frist: \(deadline.formatted(date: .abbreviated, time: .omitted))",
                date: deadline, daysBefore: 7)
        }
        for offer in offers where offer.status != "Angenommen" {
            guard let expiry = offer.validUntil else { continue }
            add("offer-\(offer.id)", "Angebot läuft ab",
                "\"\(offer.title)\" – Gültig bis: \(expiry.formatted(date: .abbreviated, time: .omitted))",
                date: expiry, daysBefore: 3)
        }

        // Skonto: einen Tag vor Ablauf, solange die Rechnung weder bezahlt noch storniert ist.
        for cost in costs where Skonto.istOffen(status: cost.status) {
            guard let prozent = cost.skontoProzent, prozent > 0, let bis = cost.skontoBis else { continue }
            add("skonto-\(cost.id)", Skonto.erinnerungTitel,
                Skonto.erinnerungText(betrag: cost.planned, prozent: prozent, titel: cost.title, euro: { $0.euroString }),
                date: bis, daysBefore: 1)
        }

        // Material: am Vortag und am Tag des Bestelltermins (Pro).
        if isPro {
            let tagFormat = BaumioDateFormatter.shared
            for e in materialPlan.erinnerungen {
                guard let tag = tagFormat.date(from: e.tag) else { continue }
                add(e.id, e.titel, e.text, date: tag, daysBefore: 0)
            }
        }

        // Die zeitlich nächsten Erinnerungen haben Vorrang, wenn das System-Limit erreicht wird.
        let selected = planned.sorted { $0.fireDate < $1.fireDate }.prefix(Self.maxPendingReminders)

        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        for reminder in selected {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
            try? await center.add(
                UNNotificationRequest(identifier: reminder.identifier, content: content,
                                      trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
