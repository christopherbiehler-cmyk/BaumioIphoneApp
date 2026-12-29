import Foundation
import SwiftUI
import UIKit

/// Erkennt die Gratis-Grenzen des Servers: Die Datenbank bricht mit der Meldung `plan_limit:<tabelle>` ab
/// und liefert den deutschen Text im `hint`.
nonisolated enum PlanLimit {
    static let prefix = "plan_limit:"

    /// Deutscher Hinweistext, wenn der Fehler eine Server-Grenze meldet, sonst `nil`.
    static func text(from error: Error) -> String? {
        if case SupabaseError.planLimit(_, let text) = error { return text }
        return nil
    }

    /// Liest Meldung und Hinweis eines Postgres-/PostgREST-Fehlers.
    /// Gibt `nil` zurück, wenn die Meldung nicht mit `plan_limit:` beginnt.
    static func parse(message: String?, hint: String?) -> (table: String, text: String)? {
        guard let message, let range = message.range(of: prefix) else { return nil }
        let table = message[range.upperBound...]
            .prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        let cleanHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Mängel: immer dieselbe Meldung, egal ob App oder Datenbank die Grenze meldet.
        if table == "defects" { return (String(table), defectsText) }
        let text = cleanHint.isEmpty ? fallbackText : cleanHint
        return (String(table), text)
    }

    static let defectsText = "Im kostenlosen Tarif sind pro Projekt 3 Mängel enthalten. Upgrade auf Baumio Pro für unbegrenzte Mängel."

    static let fallbackText = "Du hast die Grenze des kostenlosen Plans erreicht. Mit Baumio Pro kannst du unbegrenzt weiterarbeiten."
}

/// Zeigt den Premium-Hinweis über allem, was gerade offen ist (auch über Formular-Sheets).
@MainActor
enum PlanLimitPresenter {
    private static var isPresenting = false

    /// `onShowPro` wird nach dem Schließen aufgerufen (z. B. zur Preisseite wechseln).
    static var onShowPro: (() -> Void)?

    /// Zuletzt gezeigter Hinweistext – Fehler-Toasts mit demselben Text werden unterdrückt.
    static private(set) var lastText: String?

    static func present(text: String) {
        lastText = text
        guard !isPresenting, let top = topViewController() else { return }
        isPresenting = true
        let sheet = PlanLimitSheet(
            text: text,
            onShowPro: {
                dismissAll()
                onShowPro?()
            },
            onClose: { top.presentedViewController?.dismiss(animated: true) }
        )
        let host = UIHostingController(rootView: sheet)
        host.modalPresentationStyle = .pageSheet
        if let sheetController = host.sheetPresentationController {
            sheetController.detents = [.medium()]
            sheetController.prefersGrabberVisible = true
        }
        host.presentationController?.delegate = DismissObserver.shared
        top.present(host, animated: true)
    }

    private static func dismissAll() {
        guard let root = rootViewController() else { return }
        root.dismiss(animated: true)
    }

    private static func rootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
    }

    private static func topViewController() -> UIViewController? {
        var top = rootViewController()
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    private final class DismissObserver: NSObject, UIAdaptivePresentationControllerDelegate {
        static let shared = DismissObserver()
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            Task { @MainActor in PlanLimitPresenter.isPresenting = false }
        }
    }

    fileprivate static func didFinish() { isPresenting = false }
}

private struct PlanLimitSheet: View {
    let text: String
    let onShowPro: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles")
                .font(.system(size: 40))
                .foregroundStyle(BaumioTheme.accent)
                .accessibilityHidden(true)
            Text("Grenze des kostenlosen Plans")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                PlanLimitPresenter.didFinish()
                onShowPro()
            } label: {
                Text("Baumio Pro ansehen")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Baumio Pro ansehen")
            Button("Später") {
                PlanLimitPresenter.didFinish()
                onClose()
            }
            .accessibilityLabel("Hinweis schließen")
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
