import Foundation

/// Übersetzt Fehler der Supabase-Anmeldung anhand des `error_code` in verständliche deutsche Texte.
/// Nie nur „HTTP 400“.
nonisolated enum AuthErrorTranslator {
    static let emailNotConfirmedText = "E-Mail noch nicht bestätigt. Mail erneut senden?"

    /// - Parameters:
    ///   - errorCode: `error_code` der Auth-Antwort (z. B. `invalid_credentials`)
    ///   - message: Klartext der Antwort (Fallback, wenn kein Code vorhanden ist)
    ///   - status: HTTP-Status
    static func message(errorCode: String?, message: String?, status: Int) -> String {
        let code = (errorCode ?? "").lowercased()
        let text = (message ?? "").lowercased()
        func matches(_ needles: String...) -> Bool {
            needles.contains { code == $0 || text.contains($0) }
        }

        if matches("invalid_credentials", "invalid login credentials") { return "E-Mail oder Passwort falsch." }
        if matches("email_not_confirmed", "email not confirmed") { return emailNotConfirmedText }
        if matches("over_request_rate_limit", "over_email_send_rate_limit", "too many requests", "rate limit") || status == 429 {
            return "Zu viele Versuche, bitte kurz warten."
        }
        if matches("weak_password", "password should", "password is too") {
            return "Das Passwort ist zu schwach. Bitte wähle mindestens 6 Zeichen, am besten mit Groß-/Kleinbuchstaben, Zahlen und Sonderzeichen."
        }
        if matches("user_already_exists", "already registered", "already been registered") {
            return "Diese E-Mail-Adresse ist bereits registriert. Bitte melde dich an."
        }
        if matches("user_not_found", "user not found") { return "Kein Konto mit dieser E-Mail gefunden." }
        if matches("signup_disabled") { return "Die Registrierung ist im Moment nicht möglich." }
        if matches("validation_failed", "email_address_invalid") { return "Bitte prüfe deine E-Mail-Adresse." }

        switch status {
        case 400, 422: return "Die Anmeldung hat nicht geklappt. Bitte prüfe deine Eingaben."
        case 500...599: return "Der Server ist gerade nicht erreichbar. Bitte versuche es später erneut."
        default: return message?.isEmpty == false ? message! : "Die Anmeldung hat nicht geklappt. Bitte versuche es erneut."
        }
    }
}
