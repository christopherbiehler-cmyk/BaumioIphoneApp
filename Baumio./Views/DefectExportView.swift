import SwiftUI
import MessageUI

/// Mehrere Dateien für den Teilen-Dialog (Fallback, wenn Mail nicht eingerichtet ist).
private struct ShareableFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Auswahl und Versand der Premium-Mängelliste.
struct DefectExportSheet: View {
    @Bindable var model: BaumioAppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var exportAll = true
    @State private var selectedTrades: Set<String> = []
    @State private var onlyOpen = false
    @State private var separatePerTrade = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showingPaywall = false

    @State private var mailQueue: [DefectExportFile] = []
    @State private var currentMail: DefectExportFile?
    @State private var shareFiles: ShareableFiles?

    private var options: DefectExportOptions {
        DefectExportOptions(selectedTrades: exportAll ? nil : selectedTrades, onlyOpen: onlyOpen, separatePerTrade: separatePerTrade)
    }

    /// Gewerke mit Mängeln unter dem aktuellen „Nur offene“-Filter (leere Gewerke entfallen).
    private var tradeSummaries: [(name: String, open: Int, total: Int)] {
        let base = onlyOpen ? model.defects.filter(DefectListExportService.isOpen) : model.defects
        return DefectListExportService.tradeSummaries(base)
    }

    private var exportCount: Int {
        DefectListExportService.filter(model.defects, options: options).count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Umfang") {
                    Toggle("Ganze Liste", isOn: $exportAll)
                    if !exportAll {
                        ForEach(tradeSummaries, id: \.name) { summary in
                            Button {
                                if selectedTrades.contains(summary.name) {
                                    selectedTrades.remove(summary.name)
                                } else {
                                    selectedTrades.insert(summary.name)
                                }
                            } label: {
                                HStack {
                                    Text(summary.name).foregroundStyle(.primary)
                                    Spacer()
                                    Text(summary.open == 1 ? "1 offener Mangel" : "\(summary.open) offene Mängel")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Image(systemName: selectedTrades.contains(summary.name) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedTrades.contains(summary.name) ? BaumioTheme.accent : .secondary)
                                }
                            }
                            .accessibilityAddTraits(selectedTrades.contains(summary.name) ? .isSelected : [])
                        }
                    }
                    Toggle("Nur offene Mängel", isOn: $onlyOpen)
                }

                Section {
                    Toggle("An jede Firma separat senden", isOn: $separatePerTrade)
                } footer: {
                    Text("Je Gewerk wird ein eigenes PDF erstellt und nacheinander eine E-Mail an die hinterlegte Firma vorbereitet.")
                }

                Section {
                    if exportCount == 0 {
                        Text("Keine Mängel vorhanden").foregroundStyle(.secondary)
                    } else {
                        Text(exportCount == 1 ? "1 Mangel wird exportiert" : "\(exportCount) Mängel werden exportiert")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        runExport()
                    } label: {
                        HStack {
                            Label("Exportieren", systemImage: "envelope")
                            if isWorking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(exportCount == 0 || isWorking)
                }
            }
            .navigationTitle("Mängelliste exportieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
        .sheet(item: $currentMail, onDismiss: presentNextMail) { file in
            MailComposer(file: file) { result in
                // Abbrechen beendet die Serie, Senden/Sichern/Fehler führt zur nächsten Firma.
                if result == .cancelled { mailQueue.removeAll() }
                currentMail = nil
            }
            .ignoresSafeArea()
        }
        .sheet(item: $shareFiles) { files in
            ShareSheet(items: files.urls)
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(model: model)
        }
        .alert("Export nicht möglich", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Ablauf

    private func runExport() {
        guard model.isPro else {
            showingPaywall = true
            return
        }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let files = try await DefectListExportService.export(model: model, options: options)
                deliver(files)
            } catch DefectExportError.premiumRequired {
                showingPaywall = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func deliver(_ files: [DefectExportFile]) {
        if MFMailComposeViewController.canSendMail() {
            mailQueue = files
            presentNextMail()
        } else {
            // Mail nicht eingerichtet: Teilen-Dialog mit allen PDFs.
            shareFiles = ShareableFiles(urls: files.map(\.url))
        }
    }

    private func presentNextMail() {
        guard currentMail == nil, !mailQueue.isEmpty else { return }
        currentMail = mailQueue.removeFirst()
    }
}

// MARK: - Mail-Composer

private struct MailComposer: UIViewControllerRepresentable {
    let file: DefectExportFile
    let onFinish: (MFMailComposeResult) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = context.coordinator
        composer.setToRecipients(file.recipients)
        composer.setSubject(file.subject)
        composer.setMessageBody(file.body, isHTML: false)
        if let data = try? Data(contentsOf: file.url) {
            composer.addAttachmentData(data, mimeType: "application/pdf", fileName: file.url.lastPathComponent)
        }
        return composer
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (MFMailComposeResult) -> Void
        init(onFinish: @escaping (MFMailComposeResult) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            onFinish(result)
        }
    }
}
