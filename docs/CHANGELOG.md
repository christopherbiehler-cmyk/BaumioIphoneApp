# Changelog

## 2026-12-14 – iOS: Gratis-Grenzen, Testscans, Adresssuche, Heute (Build 2)

Versionshinweis für Nutzer:
- Neu: „Heute“ im Dashboard zeigt Termine, fällige To-dos und Rechnungen, schwere Mängel und auslaufende Gewährleistung.
- Neu: Adressvorschläge beim Tippen (Projekt, Firmen).
- Scans: Anzeige der verbleibenden Testscans und klare Hinweise bei Tageslimit.
- Erreichst du eine Grenze des kostenlosen Plans, erklärt dir die App das jetzt freundlich.
- Anmeldung: verständliche Fehlermeldungen und „Mail erneut senden“.

Technisch: `PlanLimit`, `AuthErrorTranslator`, `AddressSearchService`, `TodayOverview`; `mein_testscan_status`; `signup` mit `redirect_to`.

## 2026-11-25 – Serverseitige Premium-Prüfung für iOS-Käufe

- App meldet signierte StoreKit-2-Transaktionen nach Kauf, Wiederherstellen und Verlängerung an die neue Edge Function `verify-apple-transaction`.
- `verify-apple-transaction` und `appstore-notifications` prüfen die Apple-Signatur (Zertifikatskette) und setzen `profiles.plan` nur für das Konto, das per `appAccountToken` zur Transaktion gehört.
- Neue Spalten `profiles.premium_source` und `profiles.premium_until` (Ablauf + 3 Tage Kulanz); Geschenke, Stripe/Lifetime und Business bleiben unberührt.
- Neue Funktion `expire_store_premium()` für den Ablauf ohne Server-Benachrichtigung.

Nicht getestet: Swift-Build, Deployment der Edge Functions, Test gegen Apple.
Offen: alte Käufe ohne `appAccountToken` werden serverseitig nicht zugeordnet; Rückerstattungen benötigen die eingetragene Server-URL in App Store Connect.
