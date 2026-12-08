# iOS-Status: Serverseitige Premium-Prüfung (Stand 25.11.2026)

## Geändert

- `Baumio./Services/StoreManager.swift`: neuer Callback `onEntitlementChanged`, aufgerufen nach Kauf, Wiederherstellen und Verlängerung (`Transaction.updates`).
- `Baumio./Services/SupabaseService.swift`: neue Methode `verifyAppleTransaction(jws:accessToken:)` (POST an die Edge Function `verify-apple-transaction`).
- `Baumio./ViewModels/BaumioAppViewModel.swift`: `syncEntitlementToServer()` meldet die Transaktion an den Server und lädt danach den Plan neu; Callback im `init()` verdrahtet; `refreshProStatus()` meldet ein lokal aktives Abo nach, wenn der Server noch `free` kennt.
- `supabase/functions/_shared/apple.ts` (neu): Signaturprüfung gegen Apples Zertifikatskette und Plan-Logik.
- `supabase/functions/verify-apple-transaction/index.ts` (neu): Aufruf aus der App, mit Nutzer-JWT.
- `supabase/functions/appstore-notifications/index.ts` (ersetzt): prüft jetzt die Apple-Signatur und nutzt die gemeinsame Plan-Logik.
- `supabase/migrations/20261125_premium_source.sql` (neu): Spalten `premium_source`, `premium_until`, erweiterter Guard-Trigger, `expire_store_premium()`.

## Bewusst nicht geändert

- Mängel-Zähler: zählt bereits „alles außer Behoben“.
- `ErrorLogger`: schreibt bereits korrekt nach `error_logs`.
- Lokale Pro-Logik (`isPro` über StoreKit) bleibt unverändert.

## Offen / nicht getestet

- Swift-Code ist nicht in Xcode gebaut (nur Editor-Diagnose ohne Fehler).
- Edge Functions sind nicht deployt und nicht gegen Apple getestet.
- Das SQL ist noch nicht eingespielt.
- Alte Käufe ohne `appAccountToken` werden serverseitig nicht zugeordnet; die App gilt lokal weiter als Pro.
- Rückerstattungen kommen nur an, wenn die Server-URL in App Store Connect eingetragen ist.
