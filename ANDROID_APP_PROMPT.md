# PROMPT: Baumio für Android – native 1:1-Umsetzung der iOS-App auf Basis des bestehenden Supabase-Backends

> Dieses Dokument ist die vollständige Spezifikation. Lies es komplett, bevor du Code schreibst. Alles Beschriebene ist aus dem Quellcode der produktiven iOS-App (SwiftUI) und den Supabase Edge Functions abgeleitet. **Das Backend existiert bereits und darf nicht verändert werden** (außer den in Abschnitt 14 ausdrücklich genannten Ergänzungen). Die Android-App ist ein weiterer Client auf derselben Datenbank wie iOS und die Website baumio.eu. Daten, die auf Android angelegt werden, müssen auf iOS/Web identisch aussehen und umgekehrt.

---

> **RANGFOLGE BEI WIDERSPRÜCHEN:** Die Abschnitte 1–19 sind die Übersicht. **Abschnitt 20 (Querverweise & Seiteneffekte) und der ANHANG A (Screen-Spezifikation, direkt aus dem Quelltext der iOS-App abgeleitet) haben Vorrang.** Wo ein Anhang-Eintrag als „KORREKTUR" markiert ist, gilt ausschließlich die Korrektur. Texte in „…" sind wörtlich zu übernehmen. Alles, was als „iOS-spezifisch" gekennzeichnet ist (Apple Sign-In, StoreKit, MetricKit, EventKit), ist durch das Android-Äquivalent zu ersetzen.

---

## 0. Auftrag und Erwartung

Baue eine **vollständige, lauffähige, native Android-App** (Kotlin + Jetpack Compose), die den Funktionsumfang der iOS-App „Baumio" 1:1 abbildet: Bauprojekt-Management für private Bauherren und Sanierer (Termine, Firmen/Gewerke, Kosten, Material, Bautagebuch, Mängel mit Grundriss-Pins, Übergabe/Abnahme mit Unterschrift, Dokumente, Angebote mit KI-Scan, Förderungen (KfW/BAFA), §35a-Steuerexport, Bewertungen, Projektmitglieder, Pro-Abo).

Anforderungen an das Ergebnis:
- Das Projekt muss mit `./gradlew assembleDebug` ohne Fehler bauen und auf einem Gerät/Emulator (API 26+) laufen.
- Keine Platzhalter, keine `TODO`-Stubs in Kernfunktionen. Wo eine externe Konfiguration nötig ist (Play-Billing-Produkt, Google-Login), baue den Code vollständig und dokumentiere die nötigen Konsolen-Schritte in der README.
- Alle UI-Texte **auf Deutsch** (die Texte in diesem Dokument sind die Quelle der Wahrheit). Zahlen/Datum/Währung nach `de_DE`.
- Arbeite in den Phasen aus Abschnitt 16 und prüfe nach jeder Phase, dass das Projekt baut.

---

## 1. Technischer Stack (verbindlich)

| Bereich | Entscheidung |
|---|---|
| Sprache/UI | Kotlin, Jetpack Compose, Material 3, `minSdk 26`, `targetSdk 35`, Single-Activity |
| Architektur | MVVM + Repository, `StateFlow`, Coroutines/Flow (kein RxJava, kein LiveData) |
| DI | Hilt |
| Navigation | Navigation Compose (typsicher) |
| Netzwerk | **Ktor Client (OkHttp-Engine) + kotlinx.serialization**, eigener schlanker REST-Client, der die Supabase-REST-Endpunkte direkt anspricht (PostgREST, GoTrue, Storage, Edge Functions). Kein `supabase-kt`, damit das Verhalten 1:1 dem iOS-`SupabaseService` entspricht und alle Header/Fehlerfälle kontrollierbar sind. |
| Geldbeträge | `java.math.BigDecimal` (niemals Double/Float) |
| Datum | `java.time` (`LocalDate` für `yyyy-MM-dd`-Felder, `Instant`/`OffsetDateTime` für Timestamps) |
| Sitzung | `EncryptedSharedPreferences` (Jetpack Security) bzw. Android Keystore |
| Lokale Einstellungen | Jetpack DataStore (Preferences) |
| Bilder | Coil 3 (mit authentifizierten signierten URLs), Kamera über `ActivityResultContracts.TakePicture` (FileProvider) oder CameraX |
| Datei-Auswahl | Storage Access Framework (`OpenDocument`) |
| PDF | `android.graphics.pdf.PdfDocument` (Canvas) – kein WebView-Hack |
| Zeichnen/Unterschrift | Compose `Canvas` + `pointerInput` |
| Benachrichtigungen | `AlarmManager`/`WorkManager` + `NotificationManager` (Android 13+: `POST_NOTIFICATIONS`) |
| Abo | Google Play Billing Library 7+ (siehe Abschnitt 12) |
| Wetter | Open-Meteo (kein Key) + `FusedLocationProviderClient` (nur grobe Position) |
| Tests | JUnit5/Kotest für Coder/Berechnungen (Pflicht, siehe Abschnitt 17), Compose UI Tests für Kernflüsse |

Paketname: `eu.baumio.app`. App-Name „Baumio". Konfiguration über `local.properties` → `BuildConfig`:
```
SUPABASE_URL=https://quegfqfchlfwvhvlixto.supabase.co
SUPABASE_ANON_KEY=<anon key – aus der iOS-Info.plist (Schlüssel SUPABASE_ANON_KEY) übernehmen>
```
Der anon key ist öffentlich/client-seitig vorgesehen, gehört aber nicht fest in den Code-Commit → `local.properties` + `buildConfigField`, `local.properties` in `.gitignore`.

---

## 2. Backend-Zugriff (exakt wie iOS)

Basis-URL = `SUPABASE_URL`. Alle Requests senden Header `apikey: <anonKey>`.

### 2.1 Auth (GoTrue) – Header `Authorization: Bearer <anonKey>`, `Content-Type: application/json`

| Aktion | Request |
|---|---|
| Login | `POST /auth/v1/token?grant_type=password` Body `{"email","password"}` |
| Registrierung | `POST /auth/v1/signup` Body `{"email","password","data":{"signup_source":"android"}}` |
| Passwort-Reset | `POST /auth/v1/recover` Body `{"email"}` |
| Token erneuern | `POST /auth/v1/token?grant_type=refresh_token` Body `{"refresh_token"}` |
| Social Login (optional, Ersatz für „Sign in with Apple") | `POST /auth/v1/token?grant_type=id_token` Body `{"provider":"google","id_token","nonce"}` – Google-Sign-In via Credential Manager; Provider muss im Supabase-Dashboard aktiviert sein. Wenn nicht konfiguriert, Button ausblenden. |

Antwort: `{ access_token, refresh_token, expires_in, user:{ id (UUID), email } }`.

Sonderfall Registrierung: Liefert Supabase HTTP 200 mit einem `user`-Objekt **ohne** `access_token`, ist E-Mail-Bestätigung nötig → Meldung „Bitte bestätige deine E-Mail-Adresse und melde dich danach an." (kein Login, Passwortfeld leeren).

### 2.2 Sitzung
- Sitzung (access/refresh token, expires_in, user) verschlüsselt speichern. Beim App-Start: existiert ein Refresh-Token → Ladebildschirm (Logo + Spinner, **kein** Onboarding-Flackern), Sitzung erneuern, Projekte laden.
- `validAccessToken()`: erneuert das Token proaktiv kurz vor Ablauf (Ablaufzeit = Zeitpunkt der Antwort + `expires_in`, Puffer ~60 s). **Parallele Refresh-Aufrufe müssen sich eine einzige Anfrage teilen** (Refresh-Tokens rotieren – sonst wird die Sitzung ungültig). Implementiere das mit einem `Mutex`/geteilten `Deferred`.
- HTTP 401 auf REST → Token einmal erneuern und wiederholen; schlägt das fehl → „Deine Sitzung ist abgelaufen. Bitte logge dich erneut ein." und Logout.
- Logout: Sitzung löschen, lokale Daten leeren, Registrierungs-Throttle zurücksetzen.

### 2.3 REST (PostgREST)
Header: `Authorization: Bearer <accessToken>`, `Accept: application/json`; bei Body `Content-Type: application/json`.
- Lesen: `GET /rest/v1/<table>?select=<cols>&project_id=eq.<uuid>`
- Einfügen: `POST /rest/v1/<table>` mit `Prefer: return=representation` (Zeile zurück, wird lokal eingefügt) oder `return=minimal`
- Ändern: `PATCH /rest/v1/<table>?id=eq.<uuid>` mit `Prefer: return=minimal`
- Löschen: `DELETE /rest/v1/<table>?id=eq.<uuid>`
- RPC: `POST /rest/v1/rpc/<name>`
- Foto-Abfragen: `select=id,storage_path,parent:<parentColumn>` und `<parentColumn>=in.(<uuid,uuid,…>)` in **Blöcken à 40 IDs**.
- Antworten: Leere Body bei 2xx ist erfolgreich (minimal). Fehlerantwort-JSON kann `message`, `error_description` oder `error` enthalten (in dieser Reihenfolge nehmen).

### 2.4 Fehlerbehandlung / Meldungen (Deutsch)
Mappe Fehlertexte (lowercase-Contains):
- `invalid login credentials` / `invalid_credentials` → „E-Mail oder Passwort ist falsch."
- `email not confirmed` → „Bitte bestätige zuerst deine E-Mail-Adresse."
- `user not found` → „Kein Konto mit dieser E-Mail gefunden."
- `too many requests` / `rate limit` → „Zu viele Versuche. Bitte warte kurz und versuche es erneut."
- sonst die Server-Meldung oder „Supabase-Fehler: HTTP <code>".
Aktionsfehler (Löschen, Status ändern …) werden als **Toast/Snackbar** oben/unten angezeigt (`actionError`), nicht als Crash.

### 2.5 Edge Functions
- `POST /functions/v1/process-document` (KI-Scan) – siehe Abschnitt 9.8
- `POST /functions/v1/delete-account` existiert, **die iOS-App nutzt aber** `POST https://baumio.eu/api/account/delete` (Bearer = Access Token, Body `{}`, Timeout 120 s, Erfolg = HTTP 200; löscht Storage-Dateien, kündigt ggf. Stripe-Abo, entfernt Account). Nutze denselben Web-Endpunkt. Fehlertext: „Das Löschen hat nicht geklappt. Bitte versuche es später erneut oder schreibe uns."
- `appstore-notifications` ist nur Apple-seitig (setzt `profiles.plan`), siehe Abschnitt 12/14 für Google.

### 2.6 RPC `register_device`
Body `{"p_device_id","p_platform","p_label"}` → Antwort `{ active_devices, limit, over_limit }`. Android sendet `p_platform: "android"`, `p_label` z. B. „Pixel 8 · Android 15" (ohne personenbezogene Daten), `p_device_id` = zufällige UUID (lowercase), einmal erzeugt und im verschlüsselten Speicher gehalten (nicht gesichert/nicht synchronisiert). Aufruf: nach Login/Registrierung (`force=true`) und bei jedem Wechsel in den Vordergrund, aber höchstens alle 6 Stunden. Fehler **nie** dem Nutzer zeigen. Bei `over_limit == true` nur loggen.

---

## 3. Datenmodell (Tabellen, Spalten, Mapping)

Alle IDs sind UUIDs (serverseitig generiert, bei `return=representation` zurückgelesen). `date`-Felder = String `yyyy-MM-dd` (Gregorian, POSIX-Locale). Timestamps (`created_at`, `signed_at`, `handover_signed_at`) = ISO-8601; **parse robust** (mit und ohne Nachkommasekunden, `Z` oder Offset).

Alle projektbezogenen Tabellen haben `project_id`. Beim Laden eines Projekts werden diese 15 Abfragen **parallel** ausgeführt (`async`/`awaitAll`). Fehlschlagen dürfen die vier „Zusatztabellen" `subsidies`, `trade_ratings`, `floor_plans`, `abnahmen` → dann leer statt Gesamtfehler. Fehler in den übrigen Tabellen brechen das Laden ab.

### 3.1 `projects`
Select (voll): `id,user_id,name,status,budget,start_date,end_date,description,progress_by_costs,eigenkapital,kredit,floor_plan_path,handover_signed_at,handover_sig1_path,handover_sig2_path`
Fallback bei Serverfehler: Select ohne `floor_plan_path,handover_*` (alte Schema-Version), sonst identisch. Sortierung `order=created_at.desc`. **Kein** `project_id`-Filter: RLS liefert eigene **und** geteilte (als Mitglied akzeptierte) Projekte.
- `user_id` = Besitzer. `isOwner = (user_id == aktueller Nutzer)`.
- Insert: `{user_id,name,status,budget,start_date,end_date,description}`
- Update: `{name,status,budget,start_date,end_date,description,eigenkapital,kredit}`
- Weitere Patches: `{floor_plan_path}` (Legacy-Einzelgrundriss), `{handover_signed_at,handover_sig1_path,handover_sig2_path}`
- `address` existiert **nicht** in der DB (immer leer).
- Status-Mapping DB ↔ UI: `planung`↔Geplant, `aktiv`↔Aktiv, `abgeschlossen`↔Abgeschlossen, `pausiert`↔Pausiert (unbekannt → Geplant).
- `progress_by_costs` (Int, %) wird vom Backend berechnet (bezahlt/geplant) – nur lesen.

### 3.2 `trades` (Firmen/Gewerke)
Select: `id,name,company,trade_type,status,notes,budget,progress`
Insert: `{project_id,name,company?,trade_type?,status:"angefragt",budget?,notes?}`; Update: `{name,company,trade_type,budget,notes}`; Fortschritt-Patch `{progress}` (0–100, Schritte à 10).
Status DB→UI: `beauftragt`→Aktiv, `abgeschlossen`→Erledigt, `angefragt`/sonst→Geplant.
**Kontaktdaten sind im `notes`-Feld kodiert** (siehe Abschnitt 4.1 – `#CONTACT`). Es gibt keine Spalten für Adresse/Telefon/E-Mail.
Gewerk-Auswahl (Dropdown): leer, Elektriker, Sanitär, Maler, Zimmermann, Dachdecker, Fliesenleger, Heizung, Statiker, Architekt, Sonstiges.
Abgeleitet (lokal, `recalcTradeDerived`): `costs` = Summe `planned` aller nicht stornierten Kosten mit `tradeID == trade.id`; `rating` = gerundeter Mittelwert der `stars` aller Bewertungen dieser Firma (0 wenn keine). Jede Kostenposition bekommt `trade` = Firmenname (`company` falls nicht leer, sonst `name`).
Sortierung der Liste: alphabetisch (case-insensitive) nach `company`, sonst `name`.

### 3.3 `appointments` (Termine)
Select: `id,title,date,status,notes`. Insert/Update: `{title,date,notes,status}` (+`project_id` beim Insert).
Status DB↔UI: `geplant`↔Geplant, `bestaetigt`↔Aktiv, `abgeschlossen`↔Erledigt, `abgesagt`↔Blockiert.
Start-/Endzeit, Abhängigkeit, Dauer sind im `notes`-Feld kodiert (`#TIME`, Abschnitt 4.2). Sortierung nach `date` aufsteigend.

### 3.4 `project_todos` (Aufgaben)
Select: `id,title,priority,due_date,done`. Insert: `{project_id,user_id,title,priority,due_date}`; Update `{title,priority,due_date}`; Toggle `{done}`.
Priorität DB↔UI: `low`↔Niedrig, `medium`↔Mittel (Default), `high`↔Hoch.

### 3.5 `materials`
Select: `id,name,quantity,unit,supplier,article_number,price_estimated,price_actual,status,notes` (die iOS-Abfrage liest `url` nicht mit, schreibt es aber; lies `url` auf Android zusätzlich mit, die Spalte existiert).
Insert: `{project_id,name,quantity,unit,supplier?,article_number?,price_estimated?,status,order_date?,delivery_date?,notes?,url?}`; Update: `{name,quantity,unit,supplier,article_number,price_estimated,status,notes,url}`; Status-Patch `{status}`.
Status DB↔UI (über `displayStatus`): `geplant`→Geplant, `bestellt`→Bestellt, `geliefert`→Geliefert, `verbaut`→Verbaut, `retour`→Retour. Filter-Chips: Alle, Geplant, Bestellt, Geliefert, Verbaut, Retour.
Preis in der UI = `price_actual ?? price_estimated ?? 0` (**Einzelpreis**). Default-Einheit „Stück". Förderungs-Verknüpfung im `notes` (`#FUND`, 4.3).
Sortierung nach Name.

### 3.6 `costs` (Kostenpositionen)
Select: `id,description,category,amount,planned_amount,status,invoice_number,notes,invoice_date,due_date,labor_amount,machine_amount,travel_amount,warranty_end,payment_date,supplier`
Insert: `{project_id,description,category,cost_type,amount,status,invoice_number?,notes?,invoice_date?,due_date?,labor_amount?,machine_amount?,travel_amount?,warranty_end?,payment_date?,supplier?}`; Update: gleiche Felder ohne `project_id`/`cost_type`; Status-Patch `{status}`.
Status DB: `offen`, `beauftragt`, `bezahlt`, `abgelehnt`, `storniert` (UI: Offen, Beauftragt, Bezahlt, Abgelehnt, Storniert).
Kategorien (DB-Rohwert → Anzeige): `lohn`→Lohn, `material`→Material, `nebenkosten`→Nebenkosten, `planung`→Planung, `foerderung`→Förderung, `sonstiges`→Sonstiges.
**Ableitung beim Lesen:**
- `planned = planned_amount ?? amount`
- `ordered = amount` falls Status ∈ {beauftragt, bezahlt}, sonst 0
- `paid = amount` falls Status == bezahlt, sonst 0
- `materialAmount = planned − (labor+machine+travel)` (min 0), falls explizite Anteile > 0, sonst `planned`
- `taxRelevantAmount` (§35a) = `labor+machine+travel` falls > 0; sonst `planned` wenn Kategorie (lowercase) == "lohn"; sonst 0
- `isInvoice` = `invoice_date != null` oder einer der drei Anteile > 0
- Firma (`tradeID`) und Förderung (`fundingItemID`) stecken im `notes` (`#FUND`).

### 3.7 `quotes` (Angebote)
Select: `id,title,company,amount,valid_until,notes,is_selected,scope,quote_status`
Insert: `{project_id,title,company?,amount?,valid_until?,notes?,scope?}`; Update dieselben Felder; Auswahl-Patch `{is_selected, quote_status}`.
UI-Status: `quote_status` oder (`is_selected == true` → „Angenommen", sonst „Erhalten"). Statuswerte u. a. „Erhalten", „Angenommen" (beim Annehmen: `is_selected = true`).
`provider` (Anbieter) = `company ?? title`. Förderungs-Verknüpfung im `notes`. Sortierung nach Anbieter.

### 3.8 `defects` (Mängel)
Select: `id,description,status,severity,importance,floor_plan_id`
Insert: `{project_id,description,severity?,importance?,status,floor_plan_id?}`; Update voll: `{description,severity,importance,status,floor_plan_id}` – **`floor_plan_id` muss auch als `null` gesendet werden** (Zuordnung entfernen); Teil-Patches: `{status}`, `{description}`, `{floor_plan_id}`.
Status (displayStatus): `offen`→Offen, `gemeldet`→Gemeldet, `in_bearbeitung`→In Bearbeitung, `behoben`→Behoben. „Offene Mängel" = Status ≠ „Behoben".
`severity` ∈ {`geringfügig`, `mäßig`, `deutlich`, `sehr stark`} (Default `mäßig`); `importance` ∈ {`unwichtig`?, `wichtig`, …} – Default `wichtig` (übernimm die Auswahlmöglichkeiten genau aus der Web/iOS-Oberfläche: Berliner-Standard-Matrix Schwere × Wichtigkeit).
Priorität (UI) aus Schwere: `sehr stark`/`deutlich`→Hoch, `geringfügig`→Niedrig, sonst Mittel.
Gewerk, Verantwortlicher, Frist und Pin-Koordinaten sind im `description` kodiert (`#DEF`, 4.4). Titel = erste Zeile der Beschreibung (max. 60 Zeichen, sonst `…`; leer → „Mangel").

### 3.9 `floor_plans`
Select: `id,project_id,label,storage_path,sort_order`; Insert `{project_id,label,storage_path,sort_order}`; Umbenennen `{label}`. Sortierung `sort_order`.
Löschen: Storage-Datei (Bucket `floor-plans`) **und** Zeile löschen; danach bei allen lokalen Mängeln mit dieser `floor_plan_id` die Zuordnung auf `null` setzen.

### 3.10 `diary_entries` (Bautagebuch)
Select: `id,date,weather,notes,present_trades`; Insert `{project_id,date,weather?,temperature?,notes,present_trades[]}`; Update ohne `project_id`. `present_trades` = Text-Array der anwesenden Firmen. Wetterwerte: `sonnig, bewölkt, leicht bewölkt, regnerisch, schnee, sturm, nebelig` (Default `bewölkt`). Sortierung nach Datum absteigend. UI-Feld „Erledigte Arbeiten" = `notes`.

### 3.11 `documents`
Select: `id,name,doc_type,storage_path,file_size,created_at`; Insert `{project_id,name,doc_type,storage_path,file_size}`.
`doc_type` DB→Kategorie: `angebot`→Angebote, `rechnung`→Rechnungen, `plan`→Pläne, `vertrag`→Verträge, `genehmigung`/`protokoll`/sonst→Nachweise. Kategorien in UI: Angebote, Rechnungen, Pläne, Verträge, Fotos, Nachweise. Beim Upload Rohwerte: `angebot`, `rechnung`, `plan`, `vertrag`, `foto`, `nachweis` (prüfe gegen die Web-Werte: unbekannte Werte werden als „Nachweise" gelesen).

### 3.12 `time_logs` (Zeiterfassung)
Select: `id,title,category,log_date,duration_minutes,description`; Insert/Update `{title,category,log_date,duration_minutes,description?}`.
Kategorien DB↔UI: `planung`↔Planung, `software`↔Software, `termin`↔Vor-Ort-Termin, `behoerde`↔Behörde, `handwerk`↔Handwerk, `sonstiges`↔Sonstiges. Summe: „X h Y min" (nur min wenn < 1 h; nur h wenn Rest 0). Sortierung Datum absteigend.

### 3.13 `handover_items` (Übergabe-Prüfpunkte)
Select: `id,item,room,trade_type,status,is_done,notes,signature_url`; Insert `{project_id,item,room?,trade_type?,status,notes?}`; Status-Patch `{status,is_done}`; Text-Update `{item,room,trade_type,notes,signature_url}`.
Status DB↔UI: `offen`↔Offen, `akzeptiert`↔Akzeptiert, `vorbehalt`↔Unter Vorbehalt, `abgelehnt`↔Abgelehnt.

### 3.14 `abnahmen` (Mehrfach-Abnahmen je Gewerk)
Select: `id,project_id,user_id,trade,signed_at,sig1_path,sig2_path,notes,created_at`; Insert `{project_id,user_id,trade}` (return=representation); Update `{signed_at,sig1_path,sig2_path}`. `isSigned = signed_at != null` → gesperrt.

### 3.15 `subsidies` (Förderungen)
Select: `id,name,provider,amount,status,deadline,reference_number,notes`; Insert `{project_id,name,provider?,amount?,status,deadline?,notes?}`; Update ohne `project_id`.
Status (displayStatus): `geplant`, `beantragt`, `bewilligt`, `ausgezahlt`, `abgelehnt` (Default `geplant`). KfW-Metadaten stecken im `notes` (`#KFW`, 4.5).

### 3.16 `trade_ratings`
Select: `id,trade_id,quality,punctuality,communication,price_performance,would_recommend,notes`; Insert `{project_id,trade_id,quality,punctuality,communication,price_performance,would_recommend,notes?}`; Update ohne IDs.
Sterne (Gesamt) = gerundeter Mittelwert der vier nicht-null Werte (1–5). Firmenname der Bewertung = `trade.company` (falls nicht leer) sonst `trade.name`, sonst „Gewerk". Defaults beim Lesen null → 3, `would_recommend` null → true.

### 3.17 `defect_comments`
Select: `id,defect_id,text,author,created_at`, `defect_id=in.(…)` (40er-Blöcke), `order=created_at.asc`; Insert `{defect_id,text,author?}`; Delete per id.

### 3.18 Foto-Tabellen (je `id,storage_path,file_size` + Elternspalte)
| Tabelle | Elternspalte | Bucket |
|---|---|---|
| `defect_photos` | `defect_id` | `defect-photos` |
| `diary_photos` | `diary_entry_id` | `diary-photos` |
| `cost_photos` | `cost_id` | `cost-photos` |
| `task_photos` | `task_id` | `task-photos` |
Insert-Body: `{<elternspalte>, storage_path, file_size}` (return=representation).

### 3.19 `project_members` (Projektmitglieder)
Spalten: `id,project_id,invited_email,role,status,invited_by,created_at` (+ Embed `projects(name)`).
- `role`: `viewer` („Leserecht") | `editor` („Vollzugriff")
- `status`: `pending` | `accepted`
- Mitglieder eines Projekts: `select=*&project_id=eq.<id>`
- Offene Einladungen für mich: `select=*,projects(name)&invited_email=eq.<meine-email-lowercase>&status=eq.pending`
- Alle von mir Eingeladenen (Business-Teamübersicht): `select=*,projects(name)&invited_by=eq.<meine-id>&order=created_at.desc`
- Annehmen: `PATCH id=eq.<id>` Body `{"status":"accepted"}`; Ablehnen/Entfernen: `DELETE`.
- Einladen (nur Pro/Business): Insert `{project_id,invited_email (lowercase, getrimmt),role,invited_by}`. Validierung: E-Mail-Regex `^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$` („Bitte eine gültige E-Mail-Adresse eingeben."), nicht die eigene E-Mail („Du kannst dich nicht selbst einladen."), nicht doppelt („Diese Person ist bereits eingeladen."), Limit Pro 2 pro Projekt („Im Pro-Plan sind max. 2 Mitglieder pro Projekt möglich. Upgrade auf Business für unbegrenzte Mitglieder."), Free: „Projektmitglieder einladen ist ab Baumio Pro verfügbar."
- Offene Einladungen werden auf dem Dashboard als Banner angezeigt („N offene Projekteinladung(en) – Tippe, um sie unter Projektmitglieder anzunehmen oder abzulehnen").

### 3.20 `profiles`
`GET /rest/v1/profiles?select=plan&id=eq.<userId>` → `plan` ∈ `free|pro|business` (Default `free`). Wird nach Login, bei Vordergrund-Wechsel und nach Kauf neu gelesen. **Die App schreibt `plan` nie** (Server setzt es). Edge Function nutzt zusätzlich `receipt_scan_count`.

### 3.21 View `storage_usage_per_user`
`GET /rest/v1/storage_usage_per_user?select=total_bytes&user_id=eq.<id>` → belegter Speicher in Bytes (nach jedem Laden der Projektdetails und nach Upload/Delete aktualisieren).

---

## 4. Im Text-Feld kodierte Metadaten („Coder") – **bit-genau kompatibel zu iOS/Web**

Diese Formate sind kritisch: iOS und Web lesen dieselben Datensätze. Implementiere jeden Coder als reine Kotlin-Funktionen mit **Unit-Tests** (Round-Trip + Parsing von iOS-Beispielen). Allgemeines Muster: erste Zeile = Header mit Präfix, ab der zweiten Zeile (nach dem **ersten** `\n`) die Nutzernotiz. Erkennt der Decoder das Präfix nicht, ist der komplette Text die Nutzernotiz. Der Header ist `key=value` getrennt durch `,`. Zerlege Key/Value am **ersten** `=`. Unbekannte Keys ignorieren. Nutzernotiz vor dem Encodieren trimmen; ist sie leer, nur den Header speichern.

### 4.1 `#CONTACT:` – Firma (`trades.notes`)
`#CONTACT:addr=<urlenc>,phone=<urlenc>,email=<urlenc>` (nur nicht-leere Teile; Werte per Prozent-Kodierung wie `URLQueryAllowed`, Dekodierung per `removingPercentEncoding`). Sind alle drei leer: nur die getrimmte Nutzernotiz (oder `null` wenn leer).

### 4.2 `#TIME:` – Termin (`appointments.notes`)
`#TIME:start=09:00,end=10:30,dep=<UUID>,days=3` – alle Teile optional. `start/end` Format `HH:mm`; `dep` = UUID des Vorgängertermins (Abhängigkeit); `days` nur schreiben wenn > 1 (Dauer in Tagen, Minimum 1, Default 1). Gibt es weder Zeit noch Abhängigkeit noch Dauer > 1: nur Nutzernotiz (oder `null`).

### 4.3 `#FUND:` – Verknüpfung (`costs.notes`, `materials.notes`, `quotes.notes`)
`#FUND:id=<UUID Förderung>,trade=<UUID Firma>` – beide optional (`trade` nur bei Kosten relevant). Ohne beide: nur Nutzernotiz.

### 4.4 `#DEF:` – Mangel-Metadaten (`defects.description`)
`#DEF:trade=<text>,resp=<text>,dead=yyyy-MM-dd,px=0.4500,py=0.6200` – Kommas in `trade`/`resp` werden beim Schreiben durch `;` ersetzt und beim Lesen zurück. `px/py` = relative Pin-Position (0–1) auf dem Grundriss, 4 Nachkommastellen (`%.4f`, Punkt als Dezimaltrenner → `Locale.ROOT`!). Wird nur geschrieben wenn mind. trade/resp/dead/px gesetzt sind; sonst reine Beschreibung.

### 4.5 `#KFW:` – Förderung (`subsidies.notes`)
`#KFW:prog=beg_em,max=50000.00,rate=70,dd=2025-12-31,g=1,k=0,e=1,f=0`
- `prog` nur wenn ≠ „sonstige"; Werte `beg_em`, `kfw_261`, `kfw_455`
- `max` = maximal förderfähige Kosten (Dezimal, Punkt)
- `rate` = manueller Fördersatz in % (nur bei 261/455/Sonstige)
- `dd` = Frist für Dokumenteneinreichung
- `g,k,e,f` = Boni-Flags 0/1 (Grundförderung, Klimabonus, Einkommensbonus-Bit 1, Einkommensbonus-Bit 2)
Header wird nur geschrieben, wenn irgendetwas gesetzt ist (max>0, ein Flag, prog≠sonstige oder rate≠null).

---

## 5. Geschäftslogik und Berechnungen

### 5.1 Pläne und Limits
- `isPro = (Play-Abo aktiv) || profilePlan ∈ {pro, business}`; `isBusiness = profilePlan == business` (Business wird **nur manuell** in Supabase vergeben).
- **Free:** 1 eigenes Projekt (geteilte Projekte zählen nicht), 5 Firmen, 10 Kostenpositionen, 500 MB Speicher, 0 Mitglieder.
- **Pro:** unbegrenzt Projekte/Firmen/Kosten, 5 GB, 2 Mitglieder pro Projekt.
- **Business:** wie Pro, unbegrenzt Mitglieder, Team-Übersicht.
- Speicher: Free 524 288 000 B, Pro/Business 5 368 709 120 B. `canUpload(size) = used + size <= limit`.
- Fehlertexte: „Im kostenlosen Plan sind bis zu 10 Kostenpositionen möglich. Mit Baumio Pro kannst du unbegrenzt budgetieren." / „Speicherlimit erreicht (500 MB). Upgrade auf Baumio Pro für 5 GB." / Foto > 10 MB: „Das Foto ist zu groß (X MB). Maximal 10 MB pro Bild." / Dokument > 100 MB: „Das Dokument ist zu groß (X MB). Maximal 100 MB pro Datei." / Grundriss > 10 MB analog. Free-Limit-Prüfungen passieren **vor** dem Server-Aufruf.
- **Pro-Bereiche** (Paywall statt Inhalt, Schloss-Icon in Navigation für Nicht-Pro): Mängel, Fördertracker, §35a-Export, Bewertungen, Angebote, Zeiterfassung, Übergabe.

### 5.2 Projektfortschritt (Dashboard) – Mittel aus 4 Dimensionen
- `progressTasks` = erledigte/alle Aufgaben × 100 (gerundet, 0 wenn leer)
- `progressCosts` = `projects.progress_by_costs`
- `progressMaterials` = Anteil Material mit Status ∈ {Bestellt, Geliefert, Verbaut}
- `progressTimeline` = Anteil Termine mit Status Erledigt
- `overall = round((a+b+c+d)/4)`

### 5.3 Kostensummen
- Stornierte Positionen zählen nirgends mit.
- Material fließt als **zusätzliche Zeile/Summe** ein: `total = price × quantity`; `planned = total`; `ordered = total` wenn Status ∈ {Bestellt, Geliefert, Verbaut}; `paid = total` wenn Status == Verbaut.
- `plannedCosts / orderedCosts / paidCosts` = Summe der aktiven Kosten + Materialsummen.
- Dashboard „Kostenübersicht" zeigt `orderedCosts` „von <Budget> Budget", rot wenn Budget > 0 und ordered > Budget.
- „Fällig & überfällig" (`dueTodayCount`) = Aufgaben (offen, due < morgen 00:00) + Mängel (≠ Behoben, Frist < morgen) + Rechnungen (`due_date < morgen`, Status nicht bezahlt/storniert).
- Finanzierung (`FinanzierungsCard`): Eigenkapital + Kredit vs. Budget (separate Felder des Projekts).

### 5.4 Förderung (KfW/BAFA)
Programme (`prog`): `beg_em` „Heizungsförderung BEG EM" (Kurz „BEG EM", Anbieter „BAFA / KfW", max. Zuschuss 28 000 €, Default-Satz 30 %), `kfw_261` „KfW Kredit 261" (150 000 €, Tilgungszuschuss 45 %), `kfw_455` „KfW Zuschuss 455" (20 %), `sonstige` „Sonstige / Eigene". Beschreibungstexte:
- BEG EM: „Klimafreundliche Heizungen (Wärmepumpe, Biomasse, Wärmenetz) – ab 21.07.2026: Grundförderung 30 %, Klimabonus +16 %, Einkommensbonus +10–40 %, max. 28.000 € Zuschuss (BAFA/KfW)"
- 261: „Sanierung zum KfW-Effizienzhaus – Kredit bis 150.000 €, Tilgungszuschuss bis 45 % (max. 67.500 €)"
- 455: „Energetische Einzelmaßnahmen (Fenster, Fassade, Dach, Heizung) – Zuschuss bis 20 % der förderfähigen Kosten"
- Sonstige: „Eigenes Förderprogramm oder Zuschuss frei eintragen"

Fördersatz (`kfwFoerdersatz`): wenn `manualGrantRate > 0` → `min(rate, 100)`; sonst `pct = 0; +30 wenn g; +16 wenn k; Einkommensbonus aus (e,f): (false,false)=0, (false,true)=+10 (≤ 50 000 €), (true,false)=+30 (≤ 40 000 €), (true,true)=+40 (≤ 30 000 €)`. Kein 70-%-Deckel. `estimatedRefund = max × satz/100` wenn `max > 0 && satz > 0`, sonst `amount`. Die BEG-Boni-Toggles gibt es nur bei `beg_em`. Der berechnete Betrag wird als `amount` gespeichert. Erinnerung 7 Tage vor `documentDeadline ?? deadline`.

### 5.5 §35a-Export (Pro)
Liste aller Kosten mit `taxRelevantAmount > 0`; Summe „Arbeitskosten §35a-relevant"; separat Materialkosten. PDF „35a-Steuerexport.pdf" (Projektname, Exportdatum, Positionen mit Rechnungsnummer/Datum/Firma, Summen). Hinweistext unverändert übernehmen: „Hinweis: Baumio bietet keine Steuerberatung. Nach §35a EStG sind i. d. R. Arbeits-, Fahrt- und Maschinenkosten (nicht Material) begünstigt. Bitte mit dem Steuerberater abstimmen."

### 5.6 Sonstiges
- Währungsformat: `NumberFormat.getCurrencyInstance(Locale.GERMANY)` (z. B. „1.234,50 €").
- Angebotsvergleich (`OfferComparisonCard`): Angebote desselben Gewerks/Leistung gegenüberstellen, günstigstes hervorheben; Differenz zum günstigsten in € und %.
- Favoriten-Firmen (`FavoriteFirm`: name, company, tradeType, phone, email, address) – **nur lokal** (DataStore/JSON), nicht in Supabase; „Aus Favoriten hinzufügen"-Sheet in der Firmenliste und „Als Favorit speichern".
- Kontakte-Import: `ContactsContract` (Berechtigung `READ_CONTACTS` nur on-demand) → Name, Firma, Telefon, E-Mail, Adresse in die Firmenmaske übernehmen.

---

## 6. Storage (Supabase Storage, private Buckets)

Buckets: `documents`, `floor-plans`, `signatures`, `defect-photos`, `diary-photos`, `cost-photos`, `task-photos`. Alle privat; **Pfad muss mit der User-ID (lowercase) beginnen** (Storage-RLS).

| Zweck | Pfad | Content-Type |
|---|---|---|
| Dokument | `<uid>/<projectId>/<epochSec>-<6 hex>_<sanitizedName>.<ext>` (Name: alles außer `[a-zA-Z0-9._-]` → `_`, leer → `dokument`) | je Datei |
| Foto (Mangel/Tagebuch/Kosten/Aufgabe) | `<uid>/<parentId>/<epochSec>-<6 hex>.jpg` | `image/jpeg` |
| Grundriss (mehrere) | `<uid>/floorplans/<projectId>-<uuid>.jpg` | `image/jpeg` |
| Grundriss (legacy) | `<uid>/floorplans/<projectId>.jpg` | `image/jpeg` |
| Prüfpunkt-Unterschrift | `<uid>/handover/<itemId>.png` | `image/png` |
| Übergabeprotokoll (Projekt) | `<uid>/handover-protocol/<projectId>-bauherr.png` und `…-handwerker.png` | `image/png` |
| Abnahme je Gewerk | `<uid>/abnahmen/<projectId>-<epochSec>-bauherr.png` und `…-handwerker.png` | `image/png` |

- Upload: `POST /storage/v1/object/<bucket>/<path>` Body = Rohdaten, Header `Content-Type`, `x-upsert: false`, `apikey`, `Authorization`.
- Signierte URL: `POST /storage/v1/object/sign/<bucket>/<path>` Body `{"expiresIn":3600}` → Antwort `{ "signedURL": "/object/sign/..." }` (relativ!) → vollständige URL = `<SUPABASE_URL>/storage/v1` + `signedURL` (ggf. führenden `/` beachten). Cache die URLs bis kurz vor Ablauf.
- Löschen: `DELETE /storage/v1/object/<bucket>/<path>`.
- Reihenfolge beim Upload mit DB-Eintrag: erst Datei hochladen, dann Zeile einfügen; schlägt der Insert fehl → Datei best-effort wieder löschen. Beim Löschen eines Elternobjekts (Aufgabe, Kosten, Mangel, Tagebuch, Projekt …) zugehörige Storage-Dateien best-effort mitlöschen.
- Bildkompression vor Upload: längste Kante max ~2048 px, JPEG-Qualität ~0.7–0.8; Ziel < 10 MB (`ImageCompression`). Kamera-Fotos nach EXIF-Rotation normalisieren.
- Projekt löschen: `DELETE projects?id=eq.<id>` (Cascade serverseitig) + Storage-Dateien best-effort.

---

## 7. Navigation und App-Rahmen

Reihenfolge der Root-Entscheidung (`ContentView`):
1. Sitzung wird wiederhergestellt → Ladebildschirm
2. Onboarding nicht abgeschlossen → `OnboardingView`
3. Nicht angemeldet → `AuthView`
4. Angemeldet → Hauptnavigation (Handy: Bottom Navigation; Tablet/Breite ≥ 600 dp: Navigation Rail bzw. permanenter Drawer mit Gruppen)

**18 Bereiche** (Name, Icon-Idee, Pro?): Dashboard, Projekte, Firmen, Termine, Bautagebuch, Aufgaben, Materialliste, Zeiterfassung (Pro), Übergabe (Pro), Dokumente, Kosten, Angebote (Pro), Mängel (Pro), Fördertracker (Pro), §35a Export (Pro), Bewertungen (Pro), Abo, Einstellungen.

**Handy:** Bottom Navigation mit 4 frei wählbaren Bereichen + „Mehr". Default: Dashboard, Projekte, Termine, Dokumente. Die Auswahl ist in den Einstellungen konfigurierbar („Tab-Leiste anpassen", gespeichert als kommaseparierte Namen, z. B. `Dashboard,Projekte,Termine,Dokumente`; ungültig/leer → Default). „Mehr" listet alle übrigen Bereiche alphabetisch (de-Collation), mit Schloss für gesperrte Pro-Bereiche.
**Tablet:** Seitenleiste mit Gruppen: (ohne Titel) Dashboard, Projekte · „Planung": Termine, Bautagebuch, Aufgaben, Materialliste, Zeiterfassung, Übergabe, Dokumente · „Kosten & Verträge": Kosten, Angebote, Fördertracker, §35a Export · „Firmen & Qualität": Firmen, Mängel, Bewertungen · „App": Abo, Einstellungen. Detailbereich daneben. Layout muss bei Größenänderung (Faltbare/Multi-Window) **Zustand erhalten** (Dialoge/Tour/Assistent nicht schließen) – nutze `WindowSizeClass`.

Gemeinsame Bausteine: `ScreenScaffold` (Titel, Untertitel = aktuelles Projekt, Pull-to-Refresh → `reload()`), `ListScreen`, `AdaptiveGrid`, `BaumioCard`, `PrimaryButton`/`SecondaryButton`, `StatusBadge`, `EmptyStateView`, `LoadingView`, `ErrorView`, `SectionHeader`, `DashboardMetricCard`, `FeatureRow`, `ItemLine`, `StarRating`, `BrandHeader` (Logo + „Baumio"), Fehler-Toast, Lösch-Bestätigung (Alert „Abbrechen"/„Löschen").
`QuickAdd`-Dialog (FAB/„+"): Typen Firma, Termin, Bautagebuch-Eintrag, Aufgabe, Material, Kosten, Angebot, Mangel, Zeit, Prüfpunkt, Förderung – mit den Titeln „Firma anlegen", „Termin anlegen", „Bautagebuch-Eintrag", „Aufgabe anlegen", „Material anlegen", „Kosten erfassen", „Angebot anlegen", „Mangel erfassen", „Zeit erfassen", „Prüfpunkt anlegen", „Förderung anlegen".
Aktionen, die serverseitig scheitern, laufen über einen zentralen `handle { … }`, der Fehler in den Toast leitet.

---

## 8. Design (Material-3-Theme „Baumio")

Eigene Farbpalette (Light / Dark), Standard-Darstellung **Dunkel**; Einstellung „Darstellung": Dunkel / Hell / System.

| Token | Light | Dark |
|---|---|---|
| background | `#F3F5F9` | `#0F1117` |
| surface | `#FFFFFF` | `#171B24` |
| elevatedSurface | `#E9EDF4` | `#1D2330` |
| border | `#D3D9E4` | `#252D3D` |
| accent (primary) | `#B45309` | `#F59E0B` |
| accentSecondary | `#C2410C` | `#FF6B35` |
| success | `#15803D` | `#22C55E` |
| warning | `#B45309` | `#F59E0B` |
| danger | `#DC2626` | `#EF4444` |
| info | `#2563EB` | `#3B82F6` |
| primaryText | `#0F172A` | `#F8FAFC` |
| secondaryText | `#55637A` | `#94A3B8` |

Ecken: Karten/Controls Radius 8 dp. Keine dynamischen Material-You-Farben (Markenfarben haben Vorrang). Mindest-Touch-Target 48 dp, TalkBack-Labels für alle Icons (z. B. „Pro erforderlich" am Schloss), Schriftskalierung unterstützen, Kontrast WCAG AA.

---

## 9. Screens im Detail

### 9.1 Onboarding, Tour, Wizard
- **Onboarding:** Marken-Header, Kurztext zum Produkt, Buttons „Kostenlos starten" (→ Auth) und „Anmelden". Datenschutzhinweis: „Personenbezogene Daten werden erst verarbeitet, wenn du dich aktiv anmeldest. Details findest du in der Datenschutzerklärung unter baumio.eu/datenschutz." Flag `hasCompletedOnboarding`.
- **App-Tour** (Vollbild, Slides mit Icon, Titel, Untertitel, Bullet-Liste) wird nach dem ersten Login einmal gezeigt (`hasSeenAppTour`), danach – falls keine Projekte existieren und der Wizard noch nie lief (`projectWizardShown`) – der **Projekt-Assistent**.
- **Projekt-Assistent** (3 Schritte, Fortschrittsbalken): Schritt 1 Projektname/Budget/Beschreibung, Schritt 2 Zeitraum/Status, Schritt 3 Zusammenfassung → legt das Projekt an. Zurück/Weiter-Navigation.

### 9.2 Auth
- Felder E-Mail, Passwort; Umschalter Anmelden/Registrieren; „Passwort vergessen" (Recover-Mail, Info-Banner „Wir haben dir eine E-Mail …"). Fehler/Info-Zeilen (`authError`, `authInfo`). E-Mail wird getrimmt. Optional Google-Sign-In-Button (siehe 2.1). Nach Erfolg: lokale Demo-Daten leeren, Projekte laden, `refreshProStatus`, `register_device(force)`, Passwort im State leeren.
- **Demo-Modus:** Ist Supabase nicht konfiguriert (leerer Key), läuft die App mit lokalen Demodaten und Hinweis „Demo-Modus: Supabase ist vorbereitet, aber noch nicht konfiguriert." Baue das als Fallback (Demodaten-Objekt) ein.

### 9.3 Dashboard
Kopf: „Aktuelles Projekt" + Projektname + Status-Badge + „N % abgeschlossen"; Banner für offene Einladungen; `ProjectProgressCard` (4 Fortschrittsbalken: Aufgaben, Kosten, Material, Zeitplan); `BudgetChartCard` (Budget/Geplant/Beauftragt/Bezahlt als Balken); Kennzahlen-Kacheln (Projektfortschritt „Aufgaben, Kosten, Material, Zeitplan", Kostenübersicht, Nächste Termine = künftige Termine ab heute, Offene Aufgaben, Mängel, Fällig & überfällig, Dokumente); „Zuletzt hochgeladene Dokumente" (Top 3); `QuickDefectCard` (Schnell-Mangel erfassen); Button „Baubericht exportieren" (PDF). Leerzustand: „Noch kein Projekt angelegt" mit Button zum Anlegen.

### 9.4 Projekte
Liste (Cover-Bild aus Grundriss falls vorhanden, Name, Status-Badge, Budget, Zeitraum, Fortschritt). Auswahl setzt `selectedProject` → Details laden (alle Bereiche leeren/neu laden; veraltete Antworten bei Projektwechsel **verwerfen** – Race-Condition-Schutz!). Anlegen/Bearbeiten (`ProjectEditorView`: Name, Budget, Status, Beschreibung, Start, Ende, Eigenkapital, Kredit), Löschen mit Bestätigung. Eigene vs. geteilte Projekte kennzeichnen (Badge „Geteilt"). `MembersView`: Mitglieder/Einladungen verwalten (Einladen mit E-Mail + Rolle, Entfernen, Offene Einladungen annehmen/ablehnen). `TeamOverviewView` (Business): alle von mir eingeladenen Personen projektübergreifend. Teilen-Text (Einladung): enthält „Lade Baumio kostenlos im Play Store: https://baumio.eu/download" (Android-Store-Link analog anpassen, sobald vorhanden).

### 9.5 Firmen
Liste mit Suche, Chips nach Gewerk/Status, Karte pro Firma: Firma/Name, Gewerk, Status-Badge, Budget vs. Ist-Kosten, Sterne, Fortschritts-Slider (0–100 %, Schritt 10, speichert `progress`), Anruf-/Mail-/Karten-Intent (Telefon, E-Mail, Adresse). Anlegen/Bearbeiten: Ansprechpartner (`name`), Firma, Gewerk-Dropdown, Adresse, Telefon, E-Mail, Budget, Notizen. Limit Free 5 (Paywall-Hinweis). Zusatz: Visitenkarten-Scan (9.8), Kontakte-Import, Favoriten-Sheet.

### 9.6 Termine
Kalender-/Listenansicht + **Gantt-Zeitstrahl** (`GanttChartView`: Balken je Termin ab `date` über `days` Tage, Abhängigkeiten `dep` als Pfeil/Versatz, Farbe nach Status; tippbar mit Info-Popup; horizontal scrollbar) + PDF-Export „Bauzeitenplan" (`GanttPDFExporter`, A4 quer, mit Header). Termin anlegen/bearbeiten: Titel, Datum, Dauer (Tage), optional Start-/Endzeit, optional „Abhängig von" (anderer Termin; beim Verschieben des Vorgängers werden abhängige Termine mit **gleichem Versatz** nachgezogen – siehe `appointments`-Update-Schleife im iOS-ViewModel), Status, Notizen. Löschen mit Bestätigung. Erinnerung 1 Tag vorher 09:00.

### 9.7 Weitere Standard-Bereiche
- **Bautagebuch:** Einträge nach Datum; Anlegen mit Datum, Wetter (Auto-Vorbelegung via Open-Meteo `https://api.open-meteo.com/v1/forecast?latitude=…&longitude=…&current_weather=true`, WMO-Code → `sonnig/bewölkt/leicht bewölkt/regnerisch/schnee/sturm/nebelig`, plus Temperatur Int; nur nach Standort-Erlaubnis, Fehler still ignorieren), anwesende Firmen (Mehrfachauswahl aus Firmen), „Erledigte Arbeiten", Fotos (`PhotoSection`: Kamera/Galerie, Thumbnails, Vollbild-`PhotoViewerSheet` mit Zoom/Löschen).
- **Aufgaben:** Liste mit Checkbox (optimistisches Toggle + Rollback bei Fehler), Priorität-Badge, Fälligkeit (überfällig rot), Fotos; Filter offen/erledigt. Erinnerung am Fälligkeitstag 09:00.
- **Materialliste:** Filter-Chips (Status), Suche, Zeile: Name, Menge+Einheit, Lieferant, Artikelnr., Einzelpreis, Summe, Status-Menü (Quick-Wechsel), Link (`url` → Browser-Intent), optionale Förderungs-Verknüpfung. Einheiten (Dropdown): Stück, m, m², m³, kg, l, Pack u. ä. (übernimm die Liste aus Web/iOS: Default „Stück").
- **Zeiterfassung (Pro):** Einträge mit Titel, Kategorie, Datum, Dauer (Stunden/Minuten-Picker), Notizen; Summenkopf „Gesamt: X h Y min"; Gruppierung nach Kategorie optional.
- **Dokumente:** Kategorie-Filter (Alle + 6), Suche, Speicherbalken („X MB von 500 MB / 5 GB", Farbe gelb ab 80 %, rot ab 95 %), Upload über „Datei wählen" (SAF), „Foto aufnehmen", „Aus Galerie"; Dokument-Zeile: Titel, Kategorie, Datum, Größe, Dateityp-Icon; Tippen → signierte URL → Teilen/Öffnen per Intent (PDF/Bilder in System-Viewer oder `Intent.ACTION_VIEW`), Löschen (Storage + Zeile). Max. 100 MB je Datei.
- **Kosten:** Zusammenfassungs-Kacheln (Geplant/Beauftragt/Bezahlt vs. Budget), Monats-Balkendiagramm „bezahlt pro Monat" (`MonthlyPaidEntry`, nach `payment_date`), Liste gruppiert/filterbar nach Status/Kategorie/Firma, Materialzeile (Summe aus Materialliste, nicht editierbar). Zeile: Titel, Betrag, Status-Badge, Firma, Rechnungsnr., Fälligkeit; Aktionen-Menü: „Beauftragt", „Bezahlt" (nur Status-Patch, `payment_date` wird dabei nicht gesetzt), „Offen", „Abgelehnt", „Storniert", Bearbeiten, Löschen. Editor: Beschreibung, Kategorie, Gesamtbetrag (`amount`; `planned_amount` wird vom Backend/Web verwaltet – beim Schreiben nur `amount` setzen), Status, Firma (→ `#FUND trade=`), Förderung (→ `#FUND id=`), Lieferant, Rechnungsnr., Rechnungsdatum, Fälligkeit, Zahlungsdatum, Gewährleistungsende, **Aufteilung** Arbeit/Maschine/Fahrt (§35a), Notizen, Fotos (`cost_photos`), Beleg-Scan (9.8). Limit Free 10 Positionen. `cost_type` beim Insert ist **immer** der feste Wert `"rechnung"` (verifiziert in iOS `createCost`).
- **Angebote (Pro):** Karten pro Angebot (Anbieter, Titel, Betrag, gültig bis, Leistungsumfang `scope`, Status-Badge), Aktion „Annehmen" = Ablauf aus Abschnitt 20.4 (`acceptOfferAndCreateCost`: legt zuerst eine Kostenposition an, setzt dann das Angebot auf „Angenommen" und lehnt Konkurrenzangebote mit gleichem `scope` ab), `OfferComparisonCard`, Scan per KI (9.8), Verknüpfung mit Förderung. Erinnerung 3 Tage vor `valid_until` 09:00 (nicht für „Angenommen").
- **Mängel (Pro):** **Mängel-Matrix** (Berliner Standard) Schwere × Wichtigkeit, Liste mit Status-Wechsel (Gemeldet → Offen → In Bearbeitung → Behoben), Filter, Details mit Fotos (`defect_photos`), Kommentaren (`CommentSection`: Autor = Anzeigename/E-Mail, Zeitstempel), Frist, Gewerk, Verantwortlicher; **Grundriss-Ansicht (`FloorPlanView`)**: Grundrisse (mehrere, Tabs/Chips mit Label, hinzufügen/umbenennen/löschen), Bild mit Pinch-Zoom/Pan, Pins als nummerierte Marker (`PinMarker`) an `(px,py)`, Tippen auf freie Fläche → neuen Mangel mit Pin anlegen, Pin per Long-Press verschieben, Tippen auf Pin → Mangeldetail. PDF „Mängelprotokoll" (`DefectsPDFPage`, mit Grundriss + Pins, optionale Unterschriftszeile).
- **Übergabe (Pro):** Prüfpunkte gruppiert nach Raum, Fortschritt „x/y erledigt"; Status je Punkt (Offen/Akzeptiert/Unter Vorbehalt/Abgelehnt, `is_done = (Status == akzeptiert)`); Vorlagen (`HandoverTemplateSheet`): integrierte Vorlagen **„Wohnungsübergabe"**, **„Neubau-Abnahme"**, **„Sanierung"** (jeweils Liste aus `(Prüfpunkt, Raum, Gewerk)` – übernimm Inhalte aus dem iOS-Quelltext `handoverTemplates` in `BaumioScreens.swift` ab Zeile ~2264, z. B. „Haustür / Klingel funktioniert" – Eingang) und **JSON-Import** (Felder `item`, `room`, `tradeType`); Unterschrift je Punkt optional (`signature_url`); **Abnahmeprotokoll-Unterschrift** (`HandoverProtocolSignatureView`, 2 Schritte: Unterschrift 1 + Name, Unterschrift 2 + Name, automatisches Datum) → speichert PNGs in `signatures`, setzt `handover_signed_at` + Pfade → Protokoll ist danach **gesperrt** (keine Änderungen an Punkten). **Mehrfach-Abnahmen je Gewerk** über `abnahmen` (Gewerk wählen, eigene Unterschriften). PDF „Übergabeprotokoll" (`HandoverPDFPage`, mit Unterschriftenbild, Datum, Namen). Unterschriftsfeld: eigenes Compose-Canvas (Finger-/Stift-Zeichnen, Löschen-Button, Export als transparentes PNG, Mindest-Strichlänge-Prüfung).
- **Fördertracker (Pro):** Liste mit Programm-Badge, Status, Fördersumme, Frist (rot wenn nah), Fortschritt Einreichung; Editor (`FundingEditorView`): Programm-Auswahl (4 Programme mit Beschreibung), Name, Anbieter (Default je Programm), Aktenzeichen, max. förderfähige Kosten, BEG-Boni-Schalter (nur `beg_em`: Grundförderung, Klimabonus, Einkommensbonus-Stufe 0/≤50k/≤40k/≤30k) bzw. manueller Fördersatz % (261/455/Sonstige), Antragsfrist, Dokumenten-Frist, Status, Notizen; Live-Berechnung „Geschätzte Förderung". Verknüpfte Kosten/Material/Angebote anzeigen.
- **Bewertungen (Pro):** Liste je Firma; Editor (`ReviewEditorView`): Firma wählen, vier Sterne-Kriterien (Qualität, Pünktlichkeit, Kommunikation, Preis-Leistung), „Würde ich empfehlen", Notizen. Eine Bewertung pro Firma sinnvoll (Firma wird aus der Liste gewählt).
- **Abo:** `PricingView` mit 3 Plänen: **Kostenlos** (0 €: 1 Projekt, bis zu 5 Firmen, Termine & Zeitstrahl, Bautagebuch & Materialliste, Dokumente hochladen; ausgegraut: Mängel-Matrix, KfW Fördertracker, §35a EStG Export), **Pro** (Preis dynamisch aus Play Billing, Fallback „8,99 € / Monat", „14 Tage kostenlos testen, danach monatlich kündbar über Google Play", Features: §35a bis 1.200 € sparen, KfW 261/455 & BAFA BEG EM bis 28.000 €, Baumängel-Matrix + PDF, Bauzeitenplan als PDF, Angebots-Vergleich, Handwerker bewerten & Übergabeprotokoll, 2 Projektmitglieder, Unbegrenzte Projekte & Gewerke · 5 GB), **Business** (24,99 € / Monat, nur Anzeige – Vergabe manuell/über Web; Features: Alles aus Pro, Unbegrenzte Projektmitglieder, Team-Übersicht, Architekten/Bauleiter/Partner einladen, Prioritäts-Support). Buttons: „Kostenlos testen" (Kauf), „Käufe wiederherstellen", Links AGB/Datenschutz (`https://www.baumio.eu/agb`, `https://www.baumio.eu/datenschutz`). `PaywallView(lockedSection)` ersetzt gesperrte Bereiche (Titel „<Bereich> ist Pro", Nutzenliste, Kaufbutton).
- **Einstellungen:** Profil (Anzeigename lokal gespeichert `baumio.displayName`), Darstellung (Dunkel/Hell/System), Benachrichtigungen (Schalter → Berechtigung → plant Erinnerungen; bei Ablehnung Hinweis „in den Systemeinstellungen aktivieren"), Tab-Leiste anpassen, Speicherverbrauch, Hilfe (`HelpView` – FAQ-Texte), Rechtliches (Datenschutz `https://www.baumio.eu/datenschutz`, AGB `https://www.baumio.eu/agb`, Impressum `https://www.baumio.eu/impressum`), Abo verwalten (Play-Store-Abos-Deeplink), App-Tour erneut anzeigen, Abmelden, **Konto löschen** (`DeleteAccountSheet`: Warntext, Bestätigung durch Tippen/Eingabe, ruft den Web-Endpunkt, danach lokale Daten + Geräte-ID wipe + Logout).
  Zusätzlich Export „Baubericht" (`BauberichtPDFExporter`, `BauberichtPDFPage`: Titelseite, Projektdaten, Fortschritt, Kostenübersicht, Termine, Mängel, Aufgaben, Material, Fotos-Auswahl).

### 9.8 KI-Scan (Edge Function `process-document`)
Drei Scanner: **Rechnung** (`DocumentScannerSheet(.rechnung)`), **Angebot** (`.angebot`), **Visitenkarte** (`VisitenkarteScannerSheet`). Flow: Einwilligungsschritt (Datenschutz-Hinweis, dass das Bild zur Auswertung an einen KI-Dienst gesendet wird – Pflicht, Zustimmung merken) → Kamera/Galerie/PDF → Bild verkleinern (JPEG, Base64 ≤ ca. 4 MB, sonst Fehler) → Request → Ergebnis-Bestätigungsformular (alle Felder editierbar) → Übernehmen (legt Kosten/Angebot/Firma an und lädt optional das Original in `documents` hoch, `doc_type` `rechnung`/`angebot`).

Request: `POST /functions/v1/process-document`, Header `apikey`, `Authorization: Bearer <accessToken>`, `Content-Type: application/json`, Body:
```json
{ "imageBase64": "...", "mimeType": "image/jpeg|image/png|image/webp|application/pdf",
  "documentType": "rechnung|angebot|visitenkarte", "transactionJWS": "<optional, siehe unten>" }
```
Antwort 200: `{ "result": { ... } }`. Felder:
- rechnung: `betrag, datum(YYYY-MM-DD), faellig_am, firma, rechnungsnummer, gewerk, arbeitskosten, materialkosten, fahrkosten`
- angebot: `betrag, gueltig_bis, firma, angebotsnummer, leistung, gewerk`
- visitenkarte: `name, company, trade_type, address, phone, email`
Fehler: 403 → „Rechnungsscan ist eine Pro-Funktion. Starte deinen kostenlosen Testzeitraum." · 413 → „Das Bild ist zu groß. Bitte ein kleineres Foto verwenden (max. 4 MB)." · 422 → „Das Bild konnte nicht als Rechnung oder Angebot erkannt werden. Bitte ein klares Foto verwenden." · 429 → „Du hast deinen Gratis-Scan im Testzeitraum verwendet. Upgrade auf Baumio Pro für unbegrenzte Scans." · sonst „Verbindungsfehler (HTTP <code>). Bitte erneut versuchen." Server verlangt Plan `pro|business` (Visitenkarte inklusive). **Trial-Erkennung:** Die Funktion liest `offerType == 1` aus dem mitgesendeten Apple-`transactionJWS`; für Google existiert das noch nicht → siehe Abschnitt 14 (Android sendet zunächst kein `transactionJWS`).
Mapping Rechnung → Kosten: `betrag`→`amount`, `datum`→`invoice_date`, `faellig_am`→`due_date`, `firma`→Lieferant/Firma-Zuordnung, `rechnungsnummer`→`invoice_number`, `arbeitskosten/materialkosten/fahrkosten` → `labor_amount`/(Material = Rest)/`travel_amount`; Kategorie `lohn` wenn Arbeits- oder Fahrtkosten > 0, sonst `sonstiges`.

### 9.9 PDF-Exporte (alle über `PdfDocument`, A4, Teilen via `ACTION_SEND` + FileProvider)
Bauzeitenplan (Gantt), Mängelprotokoll, Übergabeprotokoll (+Abnahme je Gewerk), §35a-Export, Baubericht, Grundriss-PDF mit Pins. Gemeinsamer Kopf (`PDFHeader`: Marke, Titel, Projekt, Datum), Banner, Unterschriftenblock (`PDFSignatureSection`). Dateinamen: `35a-Steuerexport.pdf`, `Bauzeitenplan.pdf`, `Maengelprotokoll.pdf`, `Uebergabeprotokoll.pdf`, `Baubericht.pdf`. Mehrseitig bei langen Listen (manueller Seitenumbruch).

---

## 10. Lokale Erinnerungen (Benachrichtigungen)

Nur wenn Schalter „Benachrichtigungen" aktiv **und** System-Berechtigung vorhanden. Alle Zeiten **09:00 Uhr Ortszeit**; nur Zeitpunkte in der Zukunft. Bei jedem Laden der Projektdaten und bei App-Vordergrund **alle alten Erinnerungen löschen und neu planen**. Maximal 60 (zeitlich nächste zuerst).

| Quelle | Vorlauf | Titel | Text |
|---|---|---|---|
| Mangel (Status ≠ Behoben) | 1 Tag vor Frist | „Mangel-Frist morgen" | `"<Titel>" – Frist: <Datum>` |
| Termin (≠ Erledigt) | 1 Tag vor | „Termin morgen" | `<Titel> – <Datum>` |
| Aufgabe (offen) | am Fälligkeitstag | „Aufgabe fällig" | `<Titel> – Fällig: <Datum>` |
| Förderung (≠ Ausgezahlt) | 7 Tage vor `documentDeadline ?? deadline` | „Förderung – Dokumente einreichen" | `"<Name>" – Frist: <Datum>` |
| Angebot (≠ Angenommen, mit `valid_until`) | 3 Tage vor | „Angebot läuft ab" | `"<Titel>" – Gültig bis: <Datum>` |

Ab Android 12 Exact Alarms vermeiden: nutze `setAndAllowWhileIdle`/WorkManager (kein `SCHEDULE_EXACT_ALARM` nötig). Nach Reboot neu planen (`BOOT_COMPLETED`-Receiver bzw. beim nächsten App-Start).

---

## 11. Rollen/Teilen
- Eingeladene (`accepted`) sehen das Projekt via RLS. `viewer` = nur lesen, `editor` = bearbeiten. **Setze Leserechte in der UI durch** (Bearbeiten/Löschen/FAB ausblenden), die Datenbank-RLS bleibt die maßgebliche Instanz – fange 403/RLS-Fehler als verständliche Meldung ab („Dazu hast du keine Berechtigung."). *(Im iOS-Code ist die UI-Durchsetzung nicht verifiziert – das Backend entscheidet; teste mit zwei Konten.)*
- Besitzer-Aktionen (Projekt löschen, Mitglieder verwalten) nur für `isOwner`.
- Projektlimit zählt nur eigene Projekte.

---

## 12. Abo & Abrechnung (Google Play Billing)

- Produkt: Abo `de.baumio.pro.monthly.3` (Play-Console-Basisplan monatlich mit 14-Tage-Gratis-Angebot) – ID in `BuildConfig`/Konstante, in der Console identisch anlegen.
- `purchasePro()`: `BillingClient.launchBillingFlow` mit `setObfuscatedAccountId(<Supabase-User-UUID>)` – entspricht dem iOS-`appAccountToken` und ermöglicht serverseitige Zuordnung.
- Status: `queryPurchasesAsync(SUBS)`; `isSubscribed = Purchase im Zustand PURCHASED für diese Produkt-ID` (bei Abo-Käufen eines anderen Kontos `obfuscatedAccountId != aktuelle UID` ignorieren; Käufe ohne Account-ID zählen für alle Konten). Käufe **bestätigen** (`acknowledgePurchase`) innerhalb von 3 Tagen. `PurchasesUpdatedListener` aktualisiert den Status live. „Käufe wiederherstellen" = erneute Abfrage + Meldungen „Dein Abo wurde wiederhergestellt." / „Es wurden keine aktiven Käufe für dieses Konto gefunden." / Pending: „Der Kauf wartet noch auf Genehmigung (z. B. Familienfreigabe). Pro wird nach der Freigabe automatisch aktiviert."
- Anzeigepreis und Testdauer dynamisch aus `ProductDetails` (`pricingPhases`; Gratisphase → „N Tage kostenlos testen"/„N Tage gratis", Fallback „Kostenlos testen"/„Gratis testen"/„8,99 €").
- `isPro = lokales Abo aktiv || profiles.plan ∈ {pro,business}`. Bei Konto-Logout `reset()`.
- Wichtig: Der Play-Kauf allein setzt `profiles.plan` **nicht** – das erledigt der serverseitige Webhook aus Abschnitt 14. Bis dahin wirkt das lokale Abo (Pro-UI), aber die Edge-Function-Scans (benötigen `plan=pro`) schlagen mit 403 fehl.

---

## 13. Berechtigungen (AndroidManifest)
`INTERNET`, `ACCESS_NETWORK_STATE`, `CAMERA` (on-demand), `POST_NOTIFICATIONS`, `READ_CONTACTS` (on-demand), `ACCESS_COARSE_LOCATION` (on-demand, nur Wetter), `RECEIVE_BOOT_COMPLETED`, `com.android.vending.BILLING`. Keine breiten Speicherrechte (nutze SAF/MediaStore/FileProvider). `android:usesCleartextTraffic="false"`, Backup-Regeln: Sitzung/Geräte-ID **vom Backup ausschließen** (`dataExtractionRules`/`fullBackupContent`). Datenschutz-Angaben (Data-Safety-Formular) vorbereiten: E-Mail, Fotos/Dokumente, optional Standort (grob), Kaufhistorie.
`FileProvider` für Kamera-/PDF-Dateien. Edge-to-edge + Predictive Back unterstützen. Deutsche Strings in `strings.xml` (Default `de`; keine Hardcoded-Texte im Code).

---

## 14. Backend-Ergänzungen, die nötig/empfohlen sind (einzige erlaubte Backend-Änderungen)

1. **Google-Play-Webhook** (neue Edge Function `play-notifications`, analog zu `appstore-notifications`): Empfängt Google Real-Time Developer Notifications (Pub/Sub-Push), validiert die Purchase-Token über die Google Play Developer API (`purchases.subscriptionsv2.get`), liest `obfuscatedExternalAccountId` (= Supabase-User-UUID) und setzt `profiles.plan = "pro"` bei aktivem Abo (`SUBSCRIPTION_STATE_ACTIVE`/`IN_GRACE_PERIOD`), sonst `"free"` (Abgelaufen/Widerrufen/Erstattet) + `updated_at`. Mit Service-Role-Key patchen wie die Apple-Variante. Liefere diese Funktion als Datei `supabase/functions/play-notifications/index.ts` mit Deploy-Hinweis.
2. **`process-document`**: Trial-Limit kennt nur Apple-JWS. Ergänzung (optional): zusätzlicher Body-Parameter `"platform":"android","isTrialing":true|false` (vom Client aus `ProductDetails`/Purchase-Status ermittelt, serverseitig per Play-API verifizieren, wenn möglich), damit Gratis-Testnutzer auf 1 Scan begrenzt bleiben (`receipt_scan_count`). Ohne diese Ergänzung ist das Android-Trial-Limit nicht durchsetzbar – dokumentiere das klar.
3. **`register_device`**: akzeptiert bereits beliebige `p_platform`-Strings (prüfen); falls das Enum/Check-Constraint nur `ios|web` erlaubt, SQL-Migration liefern.
4. **Kontolöschung:** nutzt den bestehenden Web-Endpunkt; keine Änderung.
5. **Push-Benachrichtigungen:** nicht Teil dieser Version (nur lokale Erinnerungen).

Alles Weitere (Schema, RLS, Buckets, Policies) ist unverändert zu lassen.

---

## 15. Nicht-funktionale Anforderungen

- **Robustheit:** Jede Netzwerk-Aktion mit Ladezustand, Fehler-Toast und Retry/Pull-to-Refresh. Kein Absturz bei fehlenden/NULL-Feldern (alle optionalen DB-Felder nullable dekodieren; `ignoreUnknownKeys = true`, `explicitNulls = false` nur dort, wo null **nicht** gesendet werden darf – `floor_plan_id` muss als `null` geschrieben werden können).
- **Race Conditions:** Beim Projektwechsel laufende Detail-Ladevorgänge abbrechen und veraltete Ergebnisse verwerfen. Refresh-Token-Rotation synchronisieren (2.2). Foto-/Kommentarladen darf Teilfehler haben (Meldung „Fotos oder Kommentare konnten nicht vollständig geladen werden. Ziehe zum Aktualisieren nach unten.", vorhandene Werte behalten).
- **Performance:** Lazy-Listen mit stabilen `key`s (IDs), Bilder skaliert laden, kein Voll-Reload nach jedem Insert (Zeile lokal einfügen aus `return=representation`; nur nach Bulk-Änderungen `reload()`).
- **Logging:** Zentraler `ErrorLogger` (Konsole/Timber + optional Crashlytics, kein PII, URLs ohne Query/Tokens). Auth-Fehler 400/422/429 sind **keine** App-Fehler.
- **Sicherheit:** Tokens nie loggen; Zertifikatsprüfung Standard; Screenshots erlaubt; keine Secrets im Repo.
- **Barrierefreiheit & Lokalisierung:** siehe Abschnitte 8/13.
- **Tablet/Faltbar/Landscape:** Layouts müssen ohne Datenverlust umschalten (`rememberSaveable`, ViewModel-Scope).

---

## 16. Vorgehen in Phasen (nach jeder Phase bauen & kurz testen)

1. **Gerüst:** Gradle-Projekt, Hilt, Theme (Abschnitt 8), Navigation-Skelett, `BuildConfig` aus `local.properties`.
2. **Netzwerk & Auth:** REST-Client, Session-Store, Refresh-Mutex, Login/Registrierung/Reset/Logout, Onboarding, Sitzungswiederherstellung, `profiles.plan`, `register_device`.
3. **Domänenmodelle & Coder:** alle Datenklassen, Enum-Mapper, alle Coder (Abschnitt 4) **mit Unit-Tests**, Berechnungen (Abschnitt 5) **mit Unit-Tests**.
4. **Projekte & Dashboard:** Laden/Anlegen/Bearbeiten/Löschen, Detail-Parallel-Laden, Dashboard-Kacheln/Charts.
5. **Kernbereiche:** Firmen, Termine (+Gantt, Abhängigkeiten), Aufgaben, Material, Kosten, Bautagebuch.
6. **Storage:** Upload/Signed-URL/Löschen, Fotos (4 Typen), Dokumente, Speicherlimits.
7. **Pro-Bereiche:** Mängel (+Grundriss/Pins/Kommentare), Übergabe/Abnahme/Unterschrift, Angebote(+Vergleich), Förderungen, §35a, Bewertungen, Zeiterfassung.
8. **KI-Scan** (Rechnung/Angebot/Visitenkarte), Kontakte-Import, Favoriten.
9. **PDF-Exporte** (alle 6) + Teilen.
10. **Mitglieder/Teilen**, Einladungs-Banner, Business-Team-Übersicht.
11. **Abo:** Play Billing, Paywall, Pricing, Wiederherstellen, Server-Webhook-Funktion (Abschnitt 14).
12. **Erinnerungen, Einstellungen, Hilfe, Konto löschen, Tour/Wizard, Tab-Anpassung, Tablet-Layout.**
13. **Politur:** Fehlerzustände, Leerzustände, Barrierefreiheit, ProGuard/R8-Regeln (kotlinx.serialization-Keep-Rules), Release-Build, README.

---

## 17. Abnahmekriterien (Definition of Done)

1. Registrierung → (ggf. E-Mail-Bestätigung) → Login → Projekt-Assistent → Dashboard funktioniert gegen das echte Supabase-Backend.
2. **Interop-Test mit iOS/Web:** Auf Android angelegte Firma (mit Telefon/Adresse), Termin (mit Zeit, Dauer 3 Tage, Abhängigkeit), Mangel (mit Gewerk, Frist, Pin), Förderung (BEG EM mit Boni), Kosten (mit Firma/Förderungs-Link, §35a-Anteilen) werden in der iOS-App/Web **identisch** dargestellt – und umgekehrt (ein von iOS angelegter Datensatz erscheint auf Android korrekt dekodiert).
3. Unit-Tests der Coder (`#CONTACT, #TIME, #FUND, #DEF, #KFW`) und Berechnungen (Fortschritt, Kostensummen, Fördersatz, §35a) laufen grün; enthalten Beispiele mit Sonderzeichen (Komma, Umlaute, Prozentzeichen), leere Nutzernotizen und mehrzeilige Notizen.
4. Foto-/Dokument-Upload, Signed-URL-Anzeige, Löschen inkl. Storage; Speicherbalken stimmt mit `storage_usage_per_user`; Limits greifen.
5. Free-Limits (1 Projekt, 5 Firmen, 10 Kosten) und Pro-Sperren (Paywall) funktionieren; Kauf im Play-Testmodus schaltet Pro frei.
6. Alle 6 PDFs lassen sich erzeugen und teilen und sehen sauber aus (Umlaute, Seitenumbruch).
7. Erinnerungen werden geplant (Prüfung per `adb shell dumpsys alarm`/Test-Hook) und nach Neustart wiederhergestellt.
8. Konto löschen entfernt Daten und führt zum Onboarding.
9. Kein Crash bei NULL-Feldern, Offline-Modus (sauberer Fehler-Toast), Token-Ablauf mitten in einer Aktion (automatisches Refresh + Wiederholung).
10. `./gradlew assembleDebug testDebugUnitTest` grün; Release-Build mit R8 startet fehlerfrei.

---

## 18. Unklarheiten – bitte **vor** der Umsetzung prüfen/mit dem Auftraggeber klären (und im Zweifel konservativ/kompatibel entscheiden)

1. **Das Datenbank-Schema (SQL, RLS-Policies, Constraints) liegt nicht im Repository vor.** Alle Spalten oben sind aus den iOS-Queries abgeleitet. Bitte vom Auftraggeber einen Export anfordern (`supabase db dump --schema-only`) und mit Abschnitt 3 abgleichen; Abweichungen im Zweifel zugunsten des Dumps lösen.
2. Wertebereiche, die in den Quellen nur teilweise sichtbar waren (Mangel-`importance`-Optionen, genaue `doc_type`-Rohwerte für „Fotos"/„Nachweise", Einheitenliste im Materialformular): vor dem Implementieren im iOS-Quelltext nachschlagen (`BaumioScreens.swift`, `BaumioAppViewModel.swift`; Funktionen `createDefect`, `uploadDocument`) bzw. beim Auftraggeber erfragen.
3. Ob Leserechte (`viewer`) in der iOS-UI explizit gesperrt werden oder nur per RLS – im Zweifel beides.
4. Google-Login: erfordert Aktivierung des Google-Providers im Supabase-Dashboard und eine OAuth-Client-ID (Web + Android SHA-1). Falls nicht verfügbar → Button weglassen (kein Apple-Login auf Android).
5. Play-Store-Link/`baumio.eu/download` für Einladungstexte, App-Icon/Branding-Assets (aus `Assets.xcassets` der iOS-App übernehmen oder neu liefern lassen).
6. Business-Plan: Nur Anzeige in der App, Vergabe manuell – keine Kauflogik.

---

## 19. Lieferumfang

- Vollständiges Android-Studio-Projekt (Gradle Kotlin DSL, Version Catalog), saubere Paketstruktur: `data/{remote,repo,coder}`, `domain/{model,calc}`, `ui/{theme,components,screens/<bereich>}`, `billing`, `notifications`, `pdf`, `di`.
- `README.md` mit: Setup (`local.properties`), Build/Run, Supabase-Konfiguration, Play-Console-Schritte (Produkt, Testkäufe, RTDN/Pub-Sub), Deploy-Anleitung der neuen Edge Function, bekannte Einschränkungen.
- `supabase/functions/play-notifications/index.ts` (+ optionale `process-document`-Änderung als Diff).
- Unit-Tests wie in Abschnitt 17.

**Vor Phase 4 unbedingt Abschnitt 20 (Querverweise & Seiteneffekte) lesen und umsetzen – er hat Vorrang vor allgemeineren Aussagen.**

Beginne mit Phase 1 und melde nach jeder Phase kurz den Stand (Was ist fertig, was baut/läuft, offene Fragen aus Abschnitt 18).

---

## 20. Querverweise, Abhängigkeiten und Seiteneffekte (verifiziert im iOS-ViewModel)

Dieser Abschnitt hat Vorrang vor allgemeinen Aussagen weiter oben. Er beschreibt, **welche Daten aufeinander verweisen und was bei Anlegen/Ändern/Löschen zusätzlich passiert**. Zentrale Regel: Nach jeder Änderung wird der lokale Zustand sofort angepasst (kein Voll-Reload) und danach `recalcTradeDerived()` aufgerufen, wenn Kosten, Firmen oder Bewertungen betroffen sind.

### 19.1 Verweis-Landkarte

| Von | Verweis auf | Wie gespeichert | Wirkung |
|---|---|---|---|
| Kosten | Firma | `#FUND:trade=<tradeId>` in `costs.notes` | Firma zeigt Ist-Kosten; Kostenzeile zeigt Firmenname |
| Kosten / Material / Angebot | Förderung | `#FUND:id=<fundingId>` in `notes` | `eligibleTotal` der Förderung |
| Termin | Vorgänger-Termin | `#TIME:dep=<id>` | Verschiebe-Kaskade (19.3), Gantt-Pfeile |
| Mangel | Grundriss | Spalte `defects.floor_plan_id` | Pins auf Grundriss |
| Mangel | Pin-Position | `#DEF:px/py` in `defects.description` | Marker-Position |
| Bewertung | Firma | Spalte `trade_ratings.trade_id` | Sterne in der Firma, Firmenname in der Bewertung |
| Foto | Aufgabe/Kosten/Mangel/Tagebuch | `*_photos`-Tabellen mit Elternspalte | Fotos je Eintrag |
| Kommentar | Mangel | `defect_comments.defect_id` | Verlauf je Mangel |
| Abnahme | Gewerk | Freitext `abnahmen.trade` (kein FK) | Abnahme je Gewerk |
| Projekt | Besitzer | `projects.user_id` | `isOwner`, Limits |
| Mitglied | Projekt / Einladender | `project_members.project_id / invited_by` | Sichtbarkeit via RLS |
| Tagebuch | Firmen | `present_trades` = **Namen als Text** (kein FK) | reine Anzeige |
| Mangel | Gewerk/Verantwortlicher | Freitext in `#DEF` | reine Anzeige |

**Wichtig:** Es gibt auf dem Client **keine Kaskaden-Bereinigung** bei Verweisen: Wird eine Firma gelöscht, behalten Kosten ihre `tradeID` (zeigen dann leeren Firmennamen). Wird eine Förderung gelöscht, behalten Kosten/Material/Angebote die `fundingItemID` (zeigen dann keine Förderung, der Link ist „tot"). UI muss mit nicht auflösbaren IDs umgehen (nichts anzeigen, nicht abstürzen). Die einzigen client-seitigen Bereinigungen sind unten aufgeführt.

### 19.2 Abgeleitete Werte (immer neu berechnen, nie speichern)
`recalcTradeDerived()` – wird nach **jeder** dieser Aktionen aufgerufen: Firma löschen, Kosten anlegen/ändern/Status ändern/löschen, Bewertung anlegen/ändern/löschen, Projektdetails laden:
- `trade.costs` = Summe `planned` der Kosten mit `tradeID == trade.id` und Status ≠ storniert
- `trade.rating` = gerundeter Mittelwert der `stars` aller Bewertungen mit `tradeID == trade.id` (0 ohne Bewertung)
- `cost.trade` (Anzeigename) = Firma-`company` (falls nicht leer) sonst Firma-`name`; ohne passende Firma leer
- Status-Änderung einer Kostenposition setzt lokal `ordered = isOrdered(status) ? planned : 0` und `paid = isPaid(status) ? planned : 0`.
- Bei Kosten-**Update** wird lokal `planned = amount` gesetzt (die App schreibt nur `amount`, nie `planned_amount`).
- Material-Update schreibt nur `price_estimated` (`price_actual` ist read-only/Web).
- Bewertungs-Sterne lokal = gerundeter Mittelwert der vier Kriterien (`(q+p+c+pp)/4`).
- Förderung: bei Anlegen/Ändern wird `amount` = `max × satz/100` gespeichert (Satz = manuell oder Boni-Summe); ist der Satz 0, dann `amount = max`; ist das Ergebnis ≤ 0 → `amount = null`. `eligibleTotal(fundingId)` = Σ `planned` der verknüpften Kosten + Σ `price×quantity` der verknüpften Materialien + Σ `amount` der verknüpften Angebote; `eligibleItemCount` = Anzahl dieser drei Gruppen.
- Übergabe-Fortschritt (`handoverProgress`) = Anteil Prüfpunkte mit **Status akzeptiert** (nicht `is_done`-Zählung anderer Art), gerundet. `is_done` wird bei Statuswechsel immer auf `status == akzeptiert` gesetzt.

### 19.3 Termine: Abhängigkeits-Kaskade
`updateAppointment`: Termin speichern (Titel, Datum, Notes mit `#TIME`, Status) → lokal aktualisieren → nach Datum sortieren → `dayDelta = Tage zwischen altem und neuem Datum`. Ist `dayDelta != 0`: **breitenweise (BFS) alle direkten und indirekten Nachfolger** (`dependsOn == aktueller Termin`) um denselben `dayDelta` verschieben. Pro Nachfolger: `PATCH appointments` mit neuem `date`, **unveränderten** Start-/Endzeit/Dauer/`dep` (neu kodiertes `#TIME`), Titel, Notizen und Status (`appointmentStatusValue`). Ein `visited`-Set verhindert Endlosschleifen bei zyklischen Abhängigkeiten. Fehler bei einem Nachfolger bricht die Aktion mit Fehlermeldung ab. Beim Anlegen/Bearbeiten darf ein Termin nicht von sich selbst abhängen (Auswahl filtern).
Löschen eines Vorgängers: kein automatisches Auflösen von `dep` bei den Nachfolgern (Verweis ins Leere → Nachfolger wird als unabhängig behandelt).

### 19.4 Angebot annehmen (`acceptOfferAndCreateCost`) – exakte Reihenfolge
1. Prüfen `canCreateCost` (Free-Limit 10) → sonst Fehlermeldung, nichts ändert sich.
2. **Zuerst** Kostenposition anlegen: Titel = Angebotstitel (leer → Anbieter), `amount = offer.amount`, Kategorie `sonstiges`, Status `beauftragt`, Notiz `"Angenommenes Angebot von <Anbieter>"`, **ohne** Firma/Förderung.
3. Dann Angebot per `PATCH quotes` auf `{is_selected:true, quote_status:"Angenommen"}`.
4. Danach – **fehlertolerant** (`try?`): alle anderen Angebote mit **gleichem, nicht leerem `scope`** und Status ≠ Angenommen auf `{is_selected:false, quote_status:"Abgelehnt"}` setzen.
Schlägt Schritt 2 fehl, bleibt das Angebot unverändert. Beim **Anlegen** eines Angebots wird der gewählte Status nicht mitgeschickt (nur Insert) – direkt nach dem Insert per Status-Patch nachziehen, falls der Status vom Server-Default abweicht. Normale Statusänderung (`updateOfferStatus`) setzt `is_selected = (status == "Angenommen")`.

### 19.5 Löschen: Reihenfolge und mitzulöschende Dateien
- **Aufgabe/Kosten/Mangel/Tagebuch:** Storage-Dateien der zugehörigen Fotos (Buckets `task-photos`/`cost-photos`/`defect-photos`/`diary-photos`) best-effort löschen, dann die Zeile löschen (Foto-Zeilen entfernt der Server per Cascade). Mangel-Kommentare löscht der Server per Cascade.
- **Foto einzeln löschen:** Datei im Bucket löschen (best-effort), Foto-Zeile löschen, lokal aus `…Photos[parentId]` entfernen.
- **Grundriss löschen:** Datei (`floor-plans`) best-effort, Zeile in `floor_plans` löschen, **lokal** bei allen Mängeln mit dieser `floor_plan_id` die Zuordnung auf `nil` setzen (Pins dieser Mängel bleiben in `#DEF` erhalten).
- **Dokument löschen:** Storage-Datei best-effort, dann Zeile; danach Speicherverbrauch aktualisieren.
- **Abnahme löschen:** beide Signatur-Dateien (`signatures`) best-effort, dann Zeile.
- **Prüfpunkt-Unterschrift löschen:** Datei best-effort, `signature_url` auf `null` (Update über `UpdateSupabaseHandoverItem` mit allen Feldern).
- **Projekt löschen:** nur `DELETE projects` (alles andere per DB-Cascade); wenn es das ausgewählte Projekt war → erstes verbleibendes Projekt wählen, projektbezogene Daten leeren, dessen Details laden (Fehler dabei ignorieren).
- **Firma, Förderung, Termin, Material, Angebot, Zeiteintrag, Prüfpunkt, Bewertung:** nur Zeile löschen und lokal entfernen (siehe 19.1 „keine Kaskade"); bei Firma/Bewertung zusätzlich `recalcTradeDerived()`.
- **Konto löschen:** Web-Endpunkt (Abschnitt 2.5), danach lokale Daten, Sitzung, Geräte-ID wipe, Logout.

### 19.6 Projekt wählen / wechseln / laden
- `selectProject`: laufenden Ladevorgang **abbrechen**, `selectedProject` setzen, **alle** projektbezogenen Listen und Foto-/Kommentar-Maps sofort leeren, dann Details laden. Antworten eines inzwischen gewechselten Projekts **verwerfen** (Prüfung `selectedProject.id == geladenes Projekt`, auch vor dem Setzen der Foto-Maps).
- `loadDetails`-Reihenfolge: 15 Abfragen parallel → Listen setzen → `recalcTradeDerived` → Speicherverbrauch laden → Fotos/Kommentare parallel laden → Erinnerungen neu planen. Foto-/Kommentar-Teilfehler: vorhandene Werte behalten + Hinweis-Toast.
- `loadProjects` (nach Login): Projekte laden → offene Einladungen laden (Fehler ignorieren) → erstes Projekt wählen → Details laden.
- `refreshProjectList` (nach Einladung annehmen): Projekte neu holen; war das gewählte Projekt nicht mehr dabei → erstes wählen und Daten neu laden; war keines gewählt → erstes wählen.
- `createProject`: Limit-Prüfung (Free: „Im kostenlosen Plan ist 1 Projekt möglich. Mit Baumio Pro legst du unbegrenzt viele Projekte an.") → Insert → Projekt vorn einfügen → **sofort als aktives Projekt wählen** → projektbezogene Daten leeren (neues Projekt ist leer).
- `updateProject`: Update, danach sowohl in `projects` als auch in `selectedProject` die Felder spiegeln.
- `reload()` (Pull-to-Refresh): ohne geladene Projekte → komplette `loadProjects` + `refreshProStatus`; sonst nur Details des gewählten Projekts.
- `handle {}`: 401 → Token erneuern → Aktion **einmal** wiederholen; schlägt es wieder mit 401 fehl → `logout()`.

### 19.7 Plan-/Pro-Abhängigkeiten
- `isPro` ändert sich dynamisch (Kauf, Server-Plan nach Vordergrund-Wechsel) → Navigation-Schlösser, Paywall und Limit-Prüfungen müssen **reaktiv** darauf reagieren (`StateFlow`).
- Limit-Prüfungen (`canCreateProject/Trade/Cost`) gelten für das **aktuell geladene** Projekt (Firmen/Kosten = Anzahl im gewählten Projekt, nicht kontoweit); Projektlimit zählt nur eigene Projekte.
- Kosten-Limit gilt auch beim KI-Scan-Übernehmen und bei „Angebot annehmen".
- Mitglieder-Limit: `maxMembersPerProject` (Free 0, Pro 2, Business unbegrenzt); Prüfung gegen die geladene Mitgliederliste des Projekts.
- Speichergrenze (`canUpload`) wird vor **jedem** Upload geprüft (Fotos, Dokumente, Grundrisse); `storageUsedBytes` nach Details-Laden und nach Upload/Löschen neu holen.
- Logout/Konto-Wechsel: StoreManager zurücksetzen, `profilePlan = "free"`, Pro-Status nicht vom vorherigen Konto behalten; Abos zählen nur für das Konto, das sie gekauft hat (Obfuscated-Account-ID).

### 19.8 Weitere Details aus dem Code
- Tagebuch-Update: „Anwesende Firmen" kommen als kommagetrennter String aus der UI → trimmen, leere Teile entfernen → `present_trades[]`; `completedWork` wird lokal aus `notes` gespiegelt; leeres Wetter → `bewölkt`.
- Mangel-Update schreibt die **gesamte** `#DEF`-Kodierung neu (inkl. Pin, sonst geht er verloren). Pin setzen/verschieben/entfernen (`updateDefectPin`/`clearDefectPin`) ändert nur `description`, nichts sonst. Mangel-Anlegen: Frist-Default = heute; `severity`/`importance` werden mitgeschrieben.
- Mangel-Status-Wechsel ist ein reiner Status-Patch; „offene Mängel" = Status ≠ „Behoben".
- Übergabe-Abschluss (`finalizeHandover`): beide PNGs hochladen (Pfade siehe Abschnitt 6) → `PATCH projects {handover_signed_at (ISO-8601), handover_sig1_path, handover_sig2_path}` → lokal `selectedProject` aktualisieren. **Entsperren** (`resetHandoverSignature`): drei Felder auf `null` setzen (Dateien bleiben liegen). Abnahme je Gewerk (`finalizeAbnahme`): beide PNGs hochladen → `abnahmen` insert (`project_id,user_id,trade`) → Update (`signed_at,sig1_path,sig2_path`) → bei Fehler **beide Dateien wieder löschen** (Rollback).
- Bewertung anlegen: Antwortzeile mit echter Server-ID lokal einfügen (sonst Bearbeiten/Löschen nicht möglich); Firmenname = Firma-`company` oder `name` der gewählten Firma.
- Aufgabe anlegen liefert das erzeugte Objekt zurück (für Foto-Upload direkt danach).
- Firma anlegen: Status immer `angefragt`, `budget` nur senden wenn > 0; Firma-Update setzt `status` nicht.
- Material/Kosten/Angebot-Anlegen: leere Strings → `null` (`nilIfEmpty`), Einheit leer → „Stück".
- Mitglied einladen/entfernen verändert nur `projectMembers`; **Annehmen einer Einladung** → Einladung aus `pendingInvites` entfernen → `refreshProjectList()`.
- `reminders`: werden nach jedem Details-Laden neu geplant (siehe Abschnitt 10), nicht nach jeder Einzeländerung.
- DSGVO-Export (Einstellungen): Textdatei mit E-Mail, Anzeigename und allen geladenen Projektdaten, per Teilen-Dialog.

---

# ANHANG A – Vollständige Screen-Spezifikation (aus `BaumioScreens.swift`, Zeile für Zeile ausgelesen)

Dieser Anhang ersetzt die knapperen Beschreibungen aus Abschnitt 9, wo er konkreter ist. Texte in „…" sind **wörtlich zu übernehmen**. Android-Entsprechungen für iOS-Elemente: `Form/Section` → Compose-Liste mit Abschnittsüberschriften, `Picker` → Dropdown/Segmented, `DatePicker` → Material-DatePicker, `.sheet` → ModalBottomSheet/Dialog-Fullscreen, `Alert` → AlertDialog, `.toolbar` Abbrechen/Speichern → TopAppBar-Aktionen.

## A.0 Globale Hilfsfunktionen
- **CSV-Export** (`csvURL`): Zeilen als `;`-getrennt, Datei beginnt mit Zeile `sep=;`, Zellen mit `;`, `"` oder Zeilenumbruch werden in `"…"` gesetzt, `"` wird zu `""`, UTF-8, Datei im Cache-Verzeichnis, danach Teilen. (Wird von Listen-Exporten genutzt, siehe jeweilige Bereiche.)
- **Wetter** (`fetchCurrentWeather`): Standort mit Genauigkeit „Kilometer" (grob), nur einmalig. Berechtigung verweigert/eingeschränkt → `null` (kein Fehler). Abruf `https://api.open-meteo.com/v1/forecast?latitude=<lat>&longitude=<lon>&current_weather=true` → `current_weather.weathercode` (Int) und `.temperature` (Double, gerundet auf Int, als Text). WMO-Mapping exakt: `0,1`→`sonnig` · `2,3`→`bewölkt` · `45,48`→`bewölkt` · `51–67`→`regnerisch` · `80–82`→`regnerisch` · `71–77`→`schnee` · `85,86`→`schnee` · `95–99`→`sturm` · sonst `bewölkt`. (Hinweis: „leicht bewölkt" und „nebelig" werden **nicht** automatisch gesetzt, sind aber manuell wählbar.)
- **Datumsfelder** sind überall native Datumsauswahl; Währungsfelder `decimalPad` (Android: `KeyboardType.Decimal`), Eingabe mit Komma **und** Punkt akzeptieren (`replace(",", ".")`).

## A.1 Kontakt-Import-Sheet (`ContactImportSheet`) – Titel „Kontakt importieren"
- Abschnitt oben: Button „Kontakt aus Adressbuch wählen" (Icon Person+) → System-Kontaktauswahl (Android: `ContactsContract`-Picker, `Intent.ACTION_PICK`).
- Abschnitt „Firmendetails": Textfeld „Ansprechpartner", Textfeld „Firma / Unternehmen", Dropdown „Gewerk" (Optionen: leer = Anzeige „Kein Gewerk", Elektriker, Sanitär, Maler, Zimmermann, Dachdecker, Fliesenleger, Heizung, Statiker, Architekt, Sonstiges).
- Abschnitt „Importierte Kontaktdaten" (nur sichtbar, wenn Telefon/E-Mail/Adresse vorhanden): drei Zeilen mit Icons (Telefon, Umschlag, Pin), nur Anzeige.
- Beim Wählen eines Kontakts: `name` = Vorname + Nachname (nicht-leere Teile, mit Leerzeichen verbunden); `company` = Organisation; `phone` = **erste** Telefonnummer; `email` = **erste** E-Mail; `address` = Straße + PLZ + Ort (nicht-leere Teile mit Leerzeichen; erste Postadresse).
- Toolbar: „Abbrechen"; „Speichern" (deaktiviert wenn `name` **und** `company` leer) → `createTrade(name: name.isEmpty ? company : name, company, tradeType, address, phone, email, notes: "")`, Sheet schließt sofort (ohne auf Ergebnis zu warten; Fehler → Toast; Free-Limit greift).

## A.2 Projekt-Assistent (`ProjectSetupWizardView`) – Titel „Projekt einrichten"
Seitenweise (Pager, Wischen erlaubt), Fortschrittsbalken 1/3–3/3 oben. Toolbar links: „Überspringen" (schließt). Auf Tablets maximal 640 pt Breite.
- **Schritt 1** – Icon Gebäude, Titel „Wie heißt dein Bauprojekt?", Text „Gib deinem Projekt einen Namen — z. B. "Dachgeschossausbau" oder "Sanierung EG".". Karte „Projektname" (Platzhalter „z. B. Umbau Erdgeschoss"), Karte „Adresse (optional)" (Platzhalter „Musterstraße 1, 12345 Stadt"). Button „Weiter" (deaktiviert bei leerem/nur-Leerzeichen-Namen).
- **Schritt 2** – Titel „Budget & Zeitrahmen", Text „Wie viel planst du auszugeben, und wann soll es fertig sein?". Karten: „Geplantes Budget (€)" (Platzhalter „z. B. 50000", Dezimaltastatur), „Startdatum" (Default heute), „Geplantes Ende" (Default heute + 2 Jahre; Auswahl nur ab Startdatum). Buttons „Zurück", „Weiter".
- **Schritt 3** – Titel „Alles bereit!", Text „Hier eine Übersicht deines neuen Projekts.". Zusammenfassungs-Karte mit Zeilen: Projekt, Adresse (nur wenn ausgefüllt), Budget (nur wenn parsebar; Komma→Punkt; Währungsformat EUR), Start, „Geplantes Ende" (Datum abgekürzt). Fehlertext (Warnfarbe) bei Fehlschlag. Buttons „Zurück", „Projekt erstellen" (während Arbeit „Erstelle …", deaktiviert).
- Aktion: `createProject(name: getrimmt, budget: geparst oder 0, status: AKTIV, description: Adresse oder null, startDate, endDate)`. **Wichtig: Die Adresse wird in `projects.description` gespeichert** (es gibt keine Adress-Spalte). Bei Erfolg Assistent schließen; bei Fehler (z. B. Free-Limit) Fehlertext im Assistenten anzeigen, Assistent **bleibt offen**.
- Der Assistent wird von der Wurzel-Ansicht gezeigt (siehe 9.1) – nach der Tour (`onDismiss`) **oder** direkt nach Login, sobald angemeldet, `projects.isEmpty` und `projectWizardShown == false`; dabei sofort `projectWizardShown = true` setzen (nur **einmal pro Installation**, auch wenn übersprungen).

## A.3 App-Tour (`AppTourView`) – Vollbild, 3 Slides
Oben rechts „Überspringen"; Pager mit Punkt-Indikator; unten Button „Weiter" (Slides 1–2) bzw. „Los geht's!" (letzte Slide) – beides setzt am Ende `hasSeenAppTour = true` und schließt. Slide-Aufbau: großes Icon (72), Titel (rund, fett, zentriert), Untertitel, Karte mit Häkchen-Liste.
1. Icon Gebäude-Kreis (accent) · „Willkommen bei Baumio" · „Dein digitaler Bauhelfer – von der ersten Planung bis zur Abnahme." · „Projekte, Kosten und Termine zentral verwalten" · „Bautagebuch und Dokumente immer dabei" · „Auf Deutsch und datenschutzfreundlich – ohne Werbe-Tracking"
2. Icon Checkliste (info/blau) · „So startest du" · „In drei Schritten bist du startklar:" · „1. Projekt anlegen – unter ‹Projekte› oben rechts" · „2. Gewerke und Termine eintragen" · „3. Kosten, Rechnungen und Dokumente erfassen"
3. Icon Stern (orange) · „Pro-Features" · „Mit Baumio Pro holst du noch mehr raus:" · „KfW & BAFA Fördertracker – bis 28.000 €" · „§35a Export – bis 1.200 € Steuern sparen" · „Mängelverwaltung & Übergabeprotokoll" · „Angebotsvergleich & Bauleiter einladen"
Die Tour kann aus Einstellungen erneut gestartet werden (siehe A.37 Einstellungen – Hinweis: ein „Tour erneut anzeigen"-Eintrag existiert in den Einstellungen **nicht**; die Tour läuft nur einmalig nach dem ersten Login).

## A.4 Onboarding (`OnboardingView`)
Scrollbar, max. 720 pt Breite. Inhalt: `BrandHeader`, Titel „Willkommen bei Baumio" (groß, Header-Rolle), „Dein digitaler Bauhelfer für Projekte, Kosten, Termine und Dokumente.", Karte mit 3 `FeatureRow`: „Alle Bauprojekte strukturiert verwalten" · „Dokumente, Kosten und Mängel an einem Ort" · „Deutsch, datenschutzfreundlich und ohne Werbe-Tracking". Buttons: **„Kostenlos starten"** (`startFree()`: Onboarding abgeschlossen; ist Supabase konfiguriert → Auth-Screen mit Info „Bitte registriere dich oder logge dich ein, damit Baumio deine Supabase-Daten lädt."; sonst direkt im Demo-Modus eingeloggt), **„Einloggen"** (`showLogin()`: Onboarding abgeschlossen, Auth-Screen), plus Social-Login-Button (Apple → auf Android Google, siehe 2.1). Fußnote: „Personenbezogene Daten werden erst verarbeitet, wenn du dich aktiv anmeldest. Details findest du in der Datenschutzerklärung unter baumio.eu/datenschutz."
- **Social-Login-Verhalten:** Name aus dem Provider (nur beim ersten Login geliefert) wird als Anzeigename übernommen, falls noch keiner gesetzt. Abbruch durch den Nutzer = **kein** Fehler; sonstiger Fehler → `authError` „<Provider>-Anmeldung fehlgeschlagen: <Meldung>"; fehlendes Token → „…: Es wurde kein gültiges Token empfangen.". Nonce: zufällig erzeugen, SHA-256 an den Provider, Rohwert an Supabase (`id_token`-Grant).

## A.5 Auth-Screen (`AuthView`)
Titel „Baumio" (Navigationsleiste), max. 520 pt breit. `BrandHeader`; Abschnittskopf: Titel „Einloggen" bzw. „Registrierung", Untertitel „Melde dich an, um deine Projektdaten zu laden." (bzw. im Demo-Modus „Supabase Auth ist vorbereitet. Aktuell nutzt Baumio lokale Demo-Daten."). Segmentierte Auswahl **„Einloggen" / „Registrieren"** (Wechsel löscht `authError` und `authInfo`). Karte: Feld „E-Mail" (E-Mail-Tastatur, keine Großschreibung, keine Autokorrektur, Autofill-Hint E-Mail), Feld „Passwort" (Passwortfeld; Autofill: Login = Passwort, Registrieren = neues Passwort), `authError` (Warnfarbe, klein), `authInfo` (Sekundärfarbe, klein), Primärbutton (Beschriftung = Modus; während Laden „Bitte warten …", 60 % Deckkraft, deaktiviert), Textbutton „Passwort vergessen". Darunter „oder" + Social-Login-Button.

## A.6 Auth-Logik (ViewModel) – Validierung, Sitzung, Logout, Konto löschen
- **Login:** E-Mail trimmen. Validierung: `email.contains("@")` **und** Passwort ≥ 6 Zeichen, sonst `authError` „Bitte gib eine gültige E-Mail-Adresse und ein Passwort mit mindestens 6 Zeichen ein.". Ohne konfiguriertes Supabase: `authInfo` „Demo-Modus aktiv. Trage SUPABASE_URL und SUPABASE_ANON_KEY ein, um echte Anmeldung zu nutzen." und Demo-Login. Sonst: `signIn` → Sitzung setzen + persistieren → **lokale Daten leeren** → `loadProjects()` → `refreshProStatus()` → `registerDevice(force)` → Passwort leeren → `isAuthenticated = true`. Fehler → `authError = Meldung` (Passwort bleibt stehen).
- **Registrieren:** gleiche Prüfung, Fehlertext „Die Registrierung benötigt eine gültige E-Mail-Adresse und ein sicheres Passwort."; Demo-Modus-Info „Registrierung ist vorbereitet. Im Demo-Modus wird ohne Supabase fortgefahren." (dann eingeloggt). Mit Supabase: `signUp`; liefert sie eine Sitzung → wie Login; liefert sie `null` (E-Mail-Bestätigung) → Passwort leeren, `authInfo` „Bitte bestätige deine E-Mail-Adresse und melde dich danach an.", **kein** Login.
- **Passwort vergessen:** E-Mail muss `@` enthalten, sonst `authError` „Bitte gib zuerst deine E-Mail-Adresse ein."; Erfolg → `authInfo` „Wenn ein Konto existiert, wurde eine E-Mail zum Zurücksetzen gesendet." (immer gleiche Meldung, kein User-Enumeration-Leak); Demo: „Passwort-Zurücksetzen ist vorbereitet. Für echte E-Mails muss Supabase konfiguriert sein.".
- **Social-Login im Demo-Modus:** Info „Sign in with Apple ist vorbereitet. Im Demo-Modus ohne Supabase wird fortgefahren." + Login.
- **Sitzung wiederherstellen (App-Start):** nur wenn keine Sitzung im Speicher, Supabase konfiguriert und ein gespeicherter Refresh-Token existiert. Erfolgsfall: refresh → Sitzung setzen/persistieren → `hasCompletedOnboarding = true` → Projekte laden → Pro-Status → `registerDevice()` → eingeloggt. **Kein Netz** (`IOException`/`UnknownHostException`): gespeicherte Sitzung **behalten**, Ablaufzeit = „längst abgelaufen" (erzwingt Refresh beim ersten Request), App trotzdem öffnen, Toast „Keine Internetverbindung. Ziehe zum Aktualisieren nach unten, sobald du wieder online bist.". Anderer Fehler (Token widerrufen/abgelaufen): gespeicherte Sitzung löschen → Onboarding/Login. Der Ladebildschirm endet in jedem Fall (`isRestoringSession=false`).
- **Token-Handling:** Ablaufzeit = Zeitpunkt des Empfangs + `expires_in`. `validAccessToken()` erneuert, wenn **< 120 Sekunden** Restlaufzeit. `ensureFreshToken()` teilt sich einen laufenden Refresh (Mutex/Deferred). Fehlt der Refresh-Token → `missingSession` („Du bist nicht angemeldet. Bitte logge dich erneut ein.").
- **Logout:** laufendes Laden abbrechen; Sitzung löschen; Fehler-Logger-Sitzung leeren; Geräte-Throttle zurücksetzen; Store-Zustand zurücksetzen; lokal löschen: Favoriten-Firmen, Anzeigename, Benachrichtigungs-Flag, Kalender-Export-Merker; **alle geplanten Erinnerungen entfernen**; Anzeigename/Plan(`free`)/E-Mail/Passwort leeren; Daten leeren; Dashboard-Tab selektieren.
- **Konto löschen:** gültiges Token → Web-Endpunkt (2.5). Erfolg → `logout()` (ohne Server-Logout), Geräte-ID wipe, **gesamte lokale App-Daten löschen** (Preferences, HTTP-Cache, Cache-/Temp-/Files-Verzeichnis), `hasCompletedOnboarding = true`, `authInfo` „Dein Konto wurde gelöscht." (Auth-Screen zeigt diese Info). Fehler: „Das Löschen hat nicht geklappt. Bitte versuche es später erneut oder schreibe uns."

## A.7 Dashboard – ergänzende Details (zusätzlich zu 9.3)
- Oberste Karte (nur wenn Projekte existieren): Projektauswahl als Dropdown „Projekt" (Label für Screenreader „Projekt auswählen"); Wechsel → `selectProject`.
- Einladungs-Banner (akzentfarbener 1,5-dp-Rahmen, klickbar): Text „N offene Projekteinladung" / „…en" (Singular nur bei N = 1), Unterzeile „Tippe, um sie unter Projektmitglieder anzunehmen oder abzulehnen", Klick = zum Bereich **Einstellungen** wechseln (dort liegt der Einladungs-Abschnitt, siehe A.42).
- Projektkarte: „Aktuelles Projekt", Projektname (groß), darunter `project.address` (auf iOS stets leer – **Android: stattdessen `description` NICHT doppelt anzeigen; Zeile weglassen**), Status-Badge (immer Erfolgsfarbe, Text = Status), Fortschrittsbalken + „N % abgeschlossen".
- `ProjectProgressCard`: Titel „Projektfortschritt" + Gesamtprozent rechts; vier Balken mit Farben **Aufgaben = info(blau), Kosten = success(grün), Material = accent(amber), Zeitplan = `#A855F7`**; darunter Zeile „Zeit-Erfassung" mit `totalTrackedTimeText` in Akzentfarbe.
- `BudgetChartCard` (nur wenn `costs` nicht leer): Balkendiagramm mit **vier** Balken in dieser Reihenfolge/Beschriftung: „Budget" (Sekundärfarbe 60 %), „Geplant" (info), „Bestellt" (accent), „Bezahlt" (success); Y-Achse in Euro (Währungsformat), Höhe 160 dp.
- Kachel-Grid (adaptiv, Mindestbreite 170 dp): wie 9.3; Texte exakt: „Projektfortschritt"/„Aufgaben, Kosten, Material, Zeitplan"; „Kostenübersicht" = `orderedCosts` / „von <Budget> Budget" (danger-Tönung bei Überschreitung, sonst info); „Nächste Termine" (Anzahl Termine mit Datum ≥ heute 00:00)/„heute und in der Zukunft"; „Offene Aufgaben"/„aus deinen Daten"; „Mängel" (= offene Mängel)/„aus deinen Daten"; „Fällig & überfällig"/(„alles erledigt" bei 0, sonst „Aufgaben, Mängel & Rechnungen"; Icon Häkchen/Glocke; success bzw. danger); „Dokumente"/„aus deinen Daten".
- Leerzustand (kein Projekt): „Noch kein Projekt angelegt" / „Erstelle dein erstes Bauprojekt unter "Projekte" – dann erscheinen hier alle Kennzahlen auf einen Blick."
- „Zuletzt hochgeladene Dokumente": die **ersten 3** der Dokumentliste (Reihenfolge wie vom Server); Zeile = Dokument-Icon, Titel, „<Kategorie> · <Datum abgekürzt>".
- **Schnell-Mangel-Karte** (nur mit Projekt): Titel „Schnell-Mangel" (Warnfarbe, Dreieck-Icon); Eingabezeile „Kurzbeschreibung …" mit Senden-Button (Papierflieger; deaktiviert bei leerem Text; Enter sendet); Senden = `createDefect(description: Text, severity: "mäßig", importance: "wichtig", status: "offen")`, danach Feld leeren/Fokus lösen; Textlink „Detaillierter Mangel …" öffnet den vollen Mangel-Editor (QuickAdd `.defect`). Hinweis: Mängel sind ein Pro-Bereich, die Karte ist aber auch für Free sichtbar → Server-/UI-Limits prüfen (iOS legt auch dann an; Android identisch übernehmen).
- Button „Baubericht exportieren" (nur mit Projekt) → PDF → Teilen. Toolbar rechts: Logo-Mark (dekorativ, für Screenreader versteckt).

## A.8 Projekte – ergänzende Details
- Kopfbereich: ist `canCreateProject == false` → Banner (Krone, „Unbegrenzte Projekte mit Baumio Pro", „Free-Plan: 1 Projekt · <ProPreis>/Monat", Chevron) → Klick = Bereich „Abo"; sonst Primärbutton „Projekt anlegen".
- Leer: „Keine Projekte vorhanden" / „Für diesen Supabase-Account wurden noch keine Projekte geladen." (mit Supabase) bzw. „Lege dein erstes Projekt an." (Demo).
- Karte je Projekt: `ProjectCoverImage` (lokales Titelbild, siehe A.24/A.41), Name, Badges: „Geteilt" (info, nur wenn nicht Besitzer), „Ausgewählt" (accent), Status (success wenn Aktiv, sonst Sekundärfarbe); **Menü (…) nur für Besitzer**: „Bearbeiten", „Löschen" (destruktiv). Darunter Adresse (leer), Beschreibung, Zeile „Budget" + Betrag. **Ganze Karte antippen = Projekt auswählen.** (Accessibility-Aktion „Projekt <Name> auswählen".)
- Lösch-Dialog „Projekt löschen?": „Das Projekt "<Name>" und alle zugehörigen Daten werden unwiderruflich gelöscht." [Abbrechen] [Löschen].

## A.9 Firmen (`TradesView`) – vollständig
- Titel „Firmen", Untertitel „Handwerksbetriebe, Kontaktdaten und Kosten". Suchleiste „Firma suchen …" (filtert **case-insensitive** über Firma, Ansprechpartner, Gewerk, Notizen). Suchtreffer leer → Standard-„Keine Ergebnisse".
- Kopf: wenn `!canCreateTrade` → Pro-Banner („Unbegrenzte Firmen mit Baumio Pro" / „Free-Plan: 5 Firmen · <Preis>/Monat" → Abo). Sonst Zeile mit Buttons: **„Firma anlegen"** (primär), **„Kontakte"** (Kontakt-Import-Sheet A.1), **„Favoriten"** (nur wenn Favoriten existieren; öffnet A.9b), **„Visitenkarte"** (nur Pro; Scanner, siehe A.21). Free mit freiem Kontingent sieht zusätzlich eine Werbekarte „Visitenkarte mit KI scannen" / „Pro · Kontaktdaten automatisch erfassen" (→ Abo).
- Leerzustand: „Noch keine Firmen" / „Lege Handwerksbetriebe an, um Kosten, Bewertungen und Kontaktdaten zuzuordnen."
- **Firmenkarte:** (1) Gewerk-Badge (info) falls vorhanden; Titel = Firma, sonst Ansprechpartner; Untertitel = Ansprechpartner (nur wenn Firma **und** Name gesetzt). (2) Menü (…): „Bearbeiten"; „Als Favorit speichern" bzw. „Aus Favoriten entfernen" (Favorit = gleiche Kombination `company`+`name`); „Löschen". (3) Status-Badge (Geplant/Aktiv/Erledigt/Blockiert – für Firmen praktisch Geplant/Aktiv/Erledigt; Farbe nach Status, siehe A.44 `statusColor`). (4) Kontaktzeilen mit Icons (Telefon, E-Mail, Adresse) wenn vorhanden. (5) **Budget-Block** falls `budget > 0`: Zeile „Soll" + Betrag (Sekundärfarbe), Zeile „Ist" + Betrag (**rot wenn Ist > Soll, sonst grün**), Fortschrittsbalken `min(Ist/Soll, 1)` in derselben Farbe, darunter Sterne. Ohne Budget: Zeile `Ist-Kosten` links + Sterne rechts (fett). (6) Notizen (klein). (7) **Leistungs-Zeile** „Leistung" (Icon Messgerät) + „N %" (grün ab 100 %) + **Stepper 0–100 in 10er-Schritten** (jede Änderung sofort `updateTradeProgress`), Balken (grün ab 100 %, sonst accent).
- Lösch-Dialog „Firma löschen?": „<Firma oder Name> wird unwiderruflich gelöscht." (Fallback „diese Firma").
- **A.9b Favoriten-Sheet** (Titel „Favoriten", Toolbar „Fertig"): Liste (Firma/Name fett, Gewerk, Telefon, E-Mail klein). Leer: „Keine Favoriten" / „Speichere Firmen aus einem Projekt als Favorit, um sie in anderen Projekten wiederzuverwenden." Gesten: nach rechts wischen = **Hinzufügen** (grün; Android: Button/Swipe) → `createTrade(name, company, tradeType, address, phone, email, budget 0, notes "")`; bei Erfolg Sheet schließen; vorher Prüfung `canCreateTrade` sonst Dialogfehler „Free-Plan: maximal 5 Firmen. Upgrade auf Baumio Pro für unbegrenzte Firmen."; nach links wischen = Löschen (nur Favorit entfernen). Während Import Ladeoverlay; Fehler als Dialog „Fehler" [OK]. Doppeltippen verhindern (`isImporting`).
- **Favoriten-Speicher:** lokal als JSON-Array von `{id, name, company, tradeType, phone, email, address}` unter Schlüssel `favoriteFirmsData`; **Duplikat-Schutz** über `company`+`name`; beim Logout gelöscht.
- **Gewerk-Optionen im Firmenformular (QuickAdd/Edit)** sind die **lange Liste** (nicht die kurze aus dem Kontakt-Import): „Elektriker", „Sanitär / Klempner", „Heizung (HKS)", „Dachdecker", „Zimmerer", „Maurer", „Maler & Lackierer", „Fliesenleger", „Schreiner / Tischler", „Gerüstbauer", „Tiefbau / Erdarbeiten", „Trockenbau", „Bodenleger", „Fenster & Türen", „Abbruch & Entsorgung", „Architekt / Planer", „Statik & Gutachter", „Sonstiges". (Der Kontakt-Import nutzt die kurze Liste aus A.1 – beide Listen so übernehmen; als Freitext dürfen auch ältere Werte vorkommen.)

## A.10 Termine (`ScheduleView`) – vollständig
- Titel „Termine & Zeitstrahl", Untertitel „Terminliste und Bauzeitenplan (Gantt)". Primärbutton „Termin anlegen". Segment „Ansicht": **„Liste" | „Zeitstrahl"**. Suchleiste „Termin suchen …" (Titel, Gewerk, Notizen).
- **Zeitstrahl-Modus:** Karte mit `GanttChartView(items: alle Termine)`; darunter Pro: Button „Bauzeitenplan als PDF exportieren" (deaktiviert wenn keine Termine); Free: gesperrte Zeile (Schloss/Krone) „PDF exportieren – Baumio Pro" / „Für Architekten, Handwerker und Behörden teilen" → Bereich Abo.
- **Listen-Modus:** (wenn Termine existieren) Button „In Kalender exportieren"; Leerzustand „Keine Termine" / „Lege deinen ersten Termin an."; Karte je Termin: Icon Kalender, Titel, Untertitel = `[<Gewerk> · ]<Datum abgekürzt>[ · <Start>[–<Ende>]]` (Uhrzeit kurz, lokalisiert), Menü „Bearbeiten"/„Löschen"; darunter Status-Badge, „<N> Tag(e)", Notizen.
- Lösch-Dialog „Termin löschen?": „<Titel> wird unwiderruflich gelöscht."
- **Kalender-Export** (Android: `CalendarContract` mit `WRITE_CALENDAR`, Standardkalender): Export der **gefilterten** Liste; **Duplikatschutz** über lokales Dictionary `terminId → Signatur` mit Signatur `"<yyyy-MM-dd>|<Titel>|<Dauer>"` (gleiche Signatur = überspringen); ohne Startzeit = **ganztägig**, Ende = Start-Tag + max(Dauer,1) Tage; mit Startzeit: Start = Datum + Uhrzeit, Ende = Datum + Endzeit, sonst Start + 1 Stunde; Notizen als Beschreibung. Ergebnis-Dialog „Kalender-Export": „N Termin(e) in den Kalender exportiert." [+ „ M waren bereits exportiert."]; Berechtigung verweigert: „Bitte erlaube Baumio den Zugriff auf deinen Kalender in den Einstellungen."; Fehler „Fehler: <Meldung>". Merker beim Logout löschen.

## A.11 Bautagebuch (`DiaryView`)
Titel „Bautagebuch", Untertitel „Tägliche Einträge, Wetter, Firmen, Fotos und Notizen". Button „Eintrag anlegen". Leer: „Noch keine Einträge" / „Halte täglich fest, was auf der Baustelle passiert ist – mit Wetter, Firmen und Fotos.". Karte je Eintrag: Icon, Titel = Datum **lang** („1. November 2026"), Untertitel = Wetter (`displayStatus`), Menü Bearbeiten/Löschen, Text „erledigte Arbeiten", falls Firmen: „Firmen: A, B", dann `PhotoSection` (Bucket `diary-photos`). Wetter-Abfrage erst beim Öffnen des **Anlege**-Formulars (nicht beim Anzeigen der Liste). Lösch-Dialog „Eintrag löschen?": „Der Tagebucheintrag vom <Datum lang> wird unwiderruflich gelöscht."

## A.12 Aufgaben (`TasksView`)
Titel „Aufgaben", Untertitel „Prioritäten, Fälligkeiten und Filter". Button „Aufgabe anlegen". Suche „Aufgabe suchen …" (Titel/Gewerk). **Sortierung:** offene vor erledigten, innerhalb nach `dueDate` aufsteigend. Leer: „Keine Aufgaben" / „Lege Aufgaben mit Priorität und Fälligkeit an, damit auf der Baustelle nichts untergeht.". Karte: großer Kreis-Button (44 dp) toggelt `done` (A11y-Label „Aufgabe als erledigt markieren" / „… als offen markieren"), Titel (fett), Zeile „`<trade> · fällig am <Datum abgekürzt>`" (**rot, wenn offen und `dueDate < jetzt`**), Prioritäts-Badge (Farbe siehe A.44 `priorityColor`), Menü Bearbeiten/Löschen, `PhotoSection` (`task-photos`). Lösch-Dialog „Aufgabe löschen?": „<Titel> wird unwiderruflich gelöscht." (`trade` ist in der DB nicht gespeichert → der Teil „`<trade> · `" entfällt de facto; Android: nur anzeigen wenn nicht leer.)

> **KORREKTUR zu Abschnitt 9.7/20.8 (Übergabe):** Die iOS-UI nutzt **ausschließlich Abnahmen je Gewerk** (Tabelle `abnahmen`). Die projektweiten Spalten `projects.handover_signed_at/handover_sig1_path/handover_sig2_path` und die ViewModel-Funktionen `finalizeHandover`/`resetHandoverSignature` werden von keinem Screen aufgerufen (Legacy). Android: Spalten **lesen** (für Kompatibilität/PDF-Legacy), aber **nicht** schreiben und keinen UI-Pfad dafür bauen. Maßgeblich ist A.15.

## A.13 Materialliste (`MaterialsView`)
- Titel „Materialliste", Untertitel „Mengen, Einheiten, Preise und Lieferstatus". Button „Material anlegen". Leer: „Keine Materialien" / „Erfasse Material mit Menge, Preis und Lieferstatus – die Summen fließen in die Kostenübersicht ein."
- Filterkarte: Suchfeld „Material, Händler oder Artikelnummer suchen" (keine Großschreibung/Autokorrektur; sucht case-insensitive in Name, Händler, Artikelnummer, Notizen), Dropdown „Status" (**Alle, Geplant, Bestellt, Geliefert, Verbaut, Retour**; Vergleich gegen den angezeigten Status), Dropdown „Händler" (**Alle** + alphabetisch sortierte, getrimmte, eindeutige Händlernamen).
- Karte: Icon, Titel = Name, Untertitel `"<Menge> <Einheit> · <Händler | "Kein Händler">"` (Menge lokalisiert formatiert); Menü Bearbeiten/Löschen; Zeile Preis (`price` = Einzelpreis, fett) + Status-Badge als **Menü zum Direktwechsel** (Geplant, Bestellt, Geliefert, Verbaut, Retour → Status-Patch mit Rohwerten `geplant|bestellt|geliefert|verbaut|retour`; Badge-Farbe success bei Geliefert/Verbaut, sonst warning); „Artikelnummer: …" (nur wenn gesetzt); Link „Produktlink öffnen" (nur wenn `url` eine gültige URL ist; öffnet im Browser); Notizen.
- Toolbar-Aktion „Als CSV exportieren" (deaktiviert ohne Material): Spalten `Name;Menge;Einheit;Preis (€);Lieferant;Artikelnummer;Status`, Datei `Baumio_Material.csv`. Lösch-Dialog „Material löschen?": „<Name> wird unwiderruflich gelöscht."

## A.14 Zeiterfassung (`TimeLogsView`, Pro)
- Titel „Zeiterfassung", Untertitel „Arbeitszeiten erfassen und auswerten". Button „Zeit erfassen".
- **Stoppuhr-Karte:** Icon Timer (accent; rot wenn läuft), „Stoppuhr", Unterzeile „Starten → automatisch als Zeiteintrag erfassen" bzw. „Läuft seit <Uhrzeit kurz>", bei laufender Uhr rechts Anzeige `mm:ss` (ab 1 h `h:mm:ss`, Ziffern monospaced, rot). Button „Timer starten" (grün, Play) / „Stopp & Zeiteintrag anlegen" (rot, Stop). **Startzeit wird persistent gespeichert** (`baumioTimerStart` = Epoch-Sekunden, 0 = aus) → Timer läuft über App-Neustart weiter (Android: DataStore; beim Öffnen neu berechnen; Ticker 1 s). Stopp: `minuten = max(1, Sekunden/60)`, Timer zurücksetzen, **Zeit-Editor öffnet vorbelegt** mit Stunden = `min/60`, Minuten = `min%60`.
- Karte „Gesamt erfasst" (Uhr-Icon) + `totalTrackedTimeText` (accent). Leer: „Noch keine Zeiten erfasst" / „Erfasse Planungs-, Termin- oder Handwerkszeiten, um deinen Aufwand auszuwerten."
- Zeile: Icon, Titel, Untertitel „<Kategorie> · <Datum abgekürzt>", rechts Dauer (`"<m> min"` | `"<h> h"` | `"<h> h <m> min"`), Menü Bearbeiten/Löschen, Notizen. Reihenfolge = Datum absteigend (vom Server-Mapping).
- CSV-Export „Als CSV exportieren": `Titel;Kategorie;Datum;Dauer (min);Notizen` (Datum `yyyy-MM-dd`, Kategorie = Anzeigename), Datei `Baumio_Zeiten.csv`. Lösch-Dialog „Zeiteintrag löschen?": „<Titel> wird unwiderruflich gelöscht."

## A.15 Übergabe & Abnahme (`HandoverView`, Pro) – maßgebliche Logik
- Titel „Übergabe & Abnahme", Untertitel „Prüfpunkte je Gewerk abhaken und einzeln unterzeichnen". Buttons: „Prüfpunkt anlegen", „Vorlage laden / importieren". **Pro:** „Protokoll als PDF exportieren" (während Arbeit „Wird erstellt …"; deaktiviert ohne Prüfpunkte) und „Checkliste als JSON exportieren" (deaktiviert ohne Prüfpunkte). **Nicht-Pro** (Bereich ist zwar paywall-gesperrt, die Zeile existiert dennoch im Code): Karte „Abnahmeprotokoll als PDF" / „Für Architekten und Behörden – nur in Baumio Pro" → Abo.
- Leer: „Noch keine Prüfpunkte" / „Lege Prüfpunkte für die Bauabnahme an. Jedes Gewerk wird separat abgenommen."
- **Gruppierung:** nach `trade_type`; leer ⇒ Gruppe **„Allgemein"**. Gruppen alphabetisch (einfacher String-Vergleich), Punkte innerhalb nach `item` alphabetisch. **Abnahme-Zuordnung:** `abnahmen` mit `trade.lowercased() == gruppenname.lowercased()` (erste Übereinstimmung). `isLocked = abnahme.signedAt != null`.
- **Gruppenkopf:** Icon Hammer (bei gesperrt: Siegel-Häkchen, grün) + Gruppenname; rechts `"<progress> %"` (grün bei 100) mit Balken (grün bei 100, sonst accent). **Gruppen-Fortschritt = Anteil `is_done`-Punkte, abgerundet (`Int(x*100)`, nicht gerundet!)**. (Der globale `handoverProgress` aus 20.2 zählt dagegen Status „akzeptiert" – beide Berechnungen so beibehalten.)
- **Abgenommen-Banner** (grün hinterlegt 10 %): Siegel, „Abgenommen", Datum **lang + Uhrzeit kurz**, Button „Zurücksetzen" (Icon Rückpfeil) → Dialog „Abnahme zurücksetzen?": „Die Unterschriften der Abnahme „<Gewerk>“ werden gelöscht und die Prüfpunkte wieder freigegeben." [Abbrechen][Löschen] → `deleteAbnahme`.
- **Prüfpunkt-Zeile:** Kreis-Button (toggelt: `isDone ? offen : akzeptiert`; bei gesperrt wirkungslos/deaktiviert), Text `item`, darunter `room` und `notes` (klein, falls vorhanden), rechts Status-Badge (Farben: Offen = warning, Akzeptiert = success, Unter Vorbehalt = info, Abgelehnt = danger) und – **nur wenn nicht gesperrt** – Menü: „Bearbeiten", Trenner, die vier Status (Offen/Akzeptiert/Unter Vorbehalt/Abgelehnt), Trenner, „Einzelunterschrift" (öffnet `SignatureCaptureView`, A.25), Trenner, „Löschen" (Dialog „Prüfpunkt löschen?": „<item> wird unwiderruflich gelöscht.").
- **Abnahme-Button** am Gruppenende (nur nicht gesperrt): „Abnahme für <Gewerk> unterzeichnen". Vorher Zählung `offen = Punkte mit !isDone && status != vorbehalt`; wenn > 0 → Dialog „Offene Prüfpunkte": „Bei „<Gewerk>“ sind noch N Prüfpunkt(e) offen. Nach der Unterschrift sind alle Punkte dieses Gewerks gesperrt." [Abbrechen][Trotzdem unterzeichnen]; sonst direkt Unterschrift-Flow.
- **Abnahme-Unterschrift-Flow** (`HandoverProtocolSignatureView`, Titel „Abnahmeprotokoll unterzeichnen", **nicht per Wischen wegschließbar**, Fortschrittsbalken 1/2–2/2): Schritt 1 Icon Person, „Bauherr unterschreiben", „Bitte mit dem Finger oder Apple Pencil unterschreiben – das Datum wird automatisch ergänzt" (Android: „…mit dem Finger oder Stift…"), Namensfeld „Name Bauherr", Unterschriftsfeld (Höhe 200 dp, Tablet 340 dp, 8-dp-Ecken, accent-Rand 40 %), Buttons „Löschen" (Radiergummi; leert Feld) und „Weiter →" (**deaktiviert solange keine Striche**). Schritt 2 Icon Hammer, „Handwerker / Bauleiter unterschreiben", „Zweite Partei bestätigt die Abnahme", Feld „Name Handwerker / Bauleiter", Button „Abnahme abschließen" (während Speichern „Wird gespeichert …"). Toolbar links: Schritt 1 „Abbrechen" (schließt), Schritt 2 „Zurück". Abschluss: beide Unterschriften werden mit **gleichem Zeitstempel (jetzt)** als PNG gerendert – **schwarze Tinte auf weißem Grund, unabhängig vom Dark Mode, inkl. Name und Datum** (`signaturePNG(from:name:date:)`, Details A.25) → `finalizeAbnahme(trade, sig1, sig2)` (Rollback-Verhalten siehe 20.8) → bei Erfolg schließen; Fehler → Toast; Render-Fehler „Die Unterschrift konnte nicht gespeichert werden."
- **PDF-Export** „Abnahmeprotokoll.pdf": für **jede unterzeichnete Abnahme** werden beide Signatur-PNGs aus Bucket `signatures` per signierter URL geladen (Fehler ⇒ Bild fehlt, kein Abbruch), dann `HandoverPDFPage(items, projectName, exportDate, project, signatures:[{trade, signedAt, sig1, sig2}])`; Fehlschlag: Toast „Das PDF konnte nicht erstellt werden."
- **JSON-Export** „Checkliste": Datei `Baumio_Checkliste_<epochSec>.json`, pretty printed: `{ "name": <Projektname | "Meine Checkliste">, "exportDate": <ISO-8601>, "items": [ { "item", "room", "tradeType", "notes", "status": <Rohwert offen|akzeptiert|vorbehalt|abgelehnt>, "isDone": "true"|"false" } ] }` – **alle Werte als Strings** (auch `isDone`).

## A.16 Vorlagen-Sheet (`HandoverTemplateSheet`, Titel „Vorlage laden", Toolbar „Fertig")
- Hinweis „Wähle eine Vorlage oder importiere eine eigene JSON-Datei." Abschnitt „Eigene Vorlage": Button „JSON-Datei importieren" (Spinner während Laden), Fehlertext (rot), Erfolgszeile (grün) und Format-Hinweis „Format: JSON-Datei aus Baumio-Export oder mit Feldern "item", "room", "tradeType".". Abschnitt „Integrierte Vorlagen": je Vorlage Name + „N Prüfpunkte", Häkchen wenn geladen.
- **Integrierte Vorlagen – vollständiger Inhalt** (Tupel = Prüfpunkt, Raum, Gewerk; leer = Gewerk „Allgemein"):
  - **Wohnungsübergabe (16):** Haustür / Klingel funktioniert, Eingang, – · Briefkasten vorhanden & beschriftet, Eingang, – · Schlüsselübergabe vollständig, Eingang, – · Wände / Decke ohne Schäden, Wohnzimmer, – · Böden ohne Kratzer / Beschädigungen, Wohnzimmer, – · Fenster dicht, Griffe funktionieren, Wohnzimmer, Fensterbau · Heizkörper heizt gleichmäßig, Wohnzimmer, Heizung · Küche sauber & vollständig, Küche, – · Wasserhahn / Spüle ohne Leckage, Küche, Sanitär · Dunstabzug funktioniert, Küche, Elektro · Fliesen ohne Risse, Bad / WC, Fliesenleger · Dusche / Badewanne dicht, Bad / WC, Sanitär · WC spült einwandfrei, Bad / WC, Sanitär · Lüftung / Fenster vorhanden, Bad / WC, – · Stromzählerstand notiert, Zähler, Elektro · Wasserzählerstand notiert, Zähler, Sanitär
  - **Neubau-Abnahme (12):** Zählerschrank / Sicherungen beschriftet, Elektro, Elektro · Alle Steckdosen & Schalter geprüft, Elektro, Elektro · Beleuchtung vollständig funktionsfähig, Elektro, Elektro · Wasserdruck ausreichend (mind. 2 bar), Sanitär, Sanitär · Abflüsse funktionieren, kein Rückstau, Sanitär, Sanitär · Heizung heizt alle Räume, Heizung, Heizung · Thermostate / Regelung funktioniert, Heizung, Heizung · Heizkörper entlüftet, Heizung, Heizung · Fenster & Türen dicht & schließen korrekt, Fenster & Türen, Fensterbau · Rollläden / Jalousien funktionieren, Fenster & Türen, Fensterbau · Außenanlage / Gelände abgeschlossen, Außenanlage, – · Pflasterung / Bodenbelag fertig, Außenanlage, Pflasterung
  - **Sanierung (9):** Schutt vollständig entfernt, Abbruch, – · Leitungen ordnungsgemäß gesichert, Abbruch, – · Mauerwerk / Decke ohne neue Risse, Rohbau, Maurer · Innenputz fertig & trocken, Ausbau, Putzer · Trockenbau abgehängt & verspachtelt, Ausbau, Trockenbau · Böden verlegt & verklebt, Ausbau, Fußbodenleger · Elektroinstallation abgenommen, Technik, Elektro · Sanitär installiert & dicht, Technik, Sanitär · Heizungsanlage geprüft, Technik, Heizung
  - Laden = Punkte **nacheinander** per `createHandoverItem(item, room, tradeType)` (Status `offen`); Fehler → Toast, Abbruch. **Kein** Duplikat-Check (zweimaliges Laden dupliziert).
- **JSON-Import (nur Pro):** sonst Fehler „JSON-Import ist ab Baumio Pro verfügbar.". Datei öffnen (SAF, `application/json`); Fehler „Datei konnte nicht geöffnet werden."; Parsing: Wurzel-Objekt mit `items`-Array von `[String:String]`, sonst „Ungültiges Format. Erwartet: Baumio-JSON mit "items"-Array." **Maximal 200 Einträge**; Einträge ohne nicht-leeres `item` verwerfen; `status` Default „offen"; keine gültigen → „Keine gültigen Prüfpunkte gefunden.". Anlegen nacheinander; ist `status != "offen"`, danach `updateHandoverStatus(zuletzt angelegter Punkt, HandoverStatus(supabaseValue: status))` (Fehler ignorieren). Abschluss: Fehler → „<N> von <M> Punkten importiert. Fehler: <erster Fehler>"; abgeschnitten → „<N> Punkte geladen (Datei hatte <X> Einträge, max. 200)"; sonst „Import (<N> Punkte geladen)".

## A.18 Dokumente (`DocumentsView`) – vollständig
- Titel „Dokumente", Untertitel „Dateien und Fotos sicher im privaten Speicher". **Keine** Suche und **keine** Filter-Chips (Abweichung zu 9.7: Dokumente sind nach Kategorie in Karten **gruppiert**, Reihenfolge = `DocumentCategory`-Reihenfolge Angebote, Rechnungen, Pläne, Verträge, Fotos, Nachweise; leere Kategorien ausblenden).
- **Speicherkarte:** „Speicher" + `"<belegt> / <Limit>"` (ByteCountFormatter, Dateistil: Android `Formatter.formatFileSize`), Balken (**rot ab > 90 %**, sonst accent), Free zusätzlich „Free-Plan: 500 MB · mit Baumio Pro 5 GB".
- **Upload-Karte:** Dropdown „Kategorie" mit Werten (Beschriftung → Rohwert): Vertrag→`vertrag`, Angebot→`angebot`, Rechnung→`rechnung`, Genehmigung→`genehmigung`, Plan→`plan`, Protokoll→`protokoll`, **Sonstiges→`sonstiges`** (Default). Buttons „Kamera" (nur wenn Kamera verfügbar), „Bibliothek" (Fotoauswahl), „PDF/Datei" (alle Typen); alle deaktiviert bei Upload oder ohne Projekt. Während Upload „Wird hochgeladen …" + Spinner. Statusmeldung unter der Karte: „Foto hochgeladen." / „Datei hochgeladen." (grün) bzw. Fehlertext (Warnfarbe).
- **Rohwert → Kategorie beim Lesen:** `angebot`→Angebote, `rechnung`→Rechnungen, `plan`→Pläne, `vertrag`→Verträge, `genehmigung`/`protokoll`/**alles andere (inkl. `sonstiges`)**→Nachweise. Die Kategorie „Fotos" wird nie vergeben (nur Anzeige-Enum). Fotos laufen mit der gewählten Kategorie und Namen `"Foto <Datum abgekürzt>"`.
- **Dateiname bei Dateien:** Name ohne Endung; Endung klein; Content-Type aus Endung (Fallback `application/octet-stream`); **Bilder werden zu JPEG komprimiert** (`ImageCompression`: längste Kante **max 1600 px**, Qualität **0.7**, Fallback Originaldaten), Content-Type dann `image/jpeg`. Datei lesen **abseits des UI-Threads**.
- **Zeile:** Icon, Titel, Untertitel = Dateigröße (formatiert) sonst `fileType`; Tippen = signierte URL erzeugen und im System öffnen/teilen; rechts Papierkorb-Button (44 dp) → Dialog „Dokument löschen?": „<Titel> wird unwiderruflich gelöscht." Leer: „Noch keine Dokumente" / „Lade dein erstes Dokument oder Foto hoch – es wird komprimiert und privat gespeichert."
- Bild-Komprimierung gilt **überall** (Fotos aller Bereiche, Grundrisse); Limits siehe 5.1.

## A.19 Kosten (`CostsView`) – vollständig (Ergänzung/Korrektur zu 9.7)
- Titel „Kosten", Untertitel „Budgetvergleich und Rechnungen". Kopf: wenn `canCreateCost` → „Kosten erfassen" (+ **nur Pro** „Rechnung scannen" → Scanner); sonst Sperrkarte „Limit erreicht (10 Positionen)" / „Mit Pro: unbegrenzte Kostenpositionen, vollständige Budget-Übersicht" → Abo.
- Leer (keine Kosten **und** kein Material): „Keine Kosten vorhanden" / „Für diesen Supabase-Account wurden noch keine Kosten geladen." (bzw. Demo: „Erfasse die ersten Kosten für dein Projekt.").
- Kachel-Grid (Mindestbreite 170 dp): „Budget" = Projektbudget / „<verfügbar> verfügbar" (**verfügbar = Budget − geplante Kosten**), „Geplant" (info) / „inkl. Materialliste", „Bestellt" / „aktuelle Aufträge", „Bezahlt" (success) / „Rechnungen bezahlt".
- **Finanzierungskarte** (`FinanzierungsCard`) sichtbar, wenn Eigenkapital > 0 oder Kredit > 0 oder Förderungen existieren; Eingaben: Eigenkapital, Kredit, `foerderungSumme = Σ funding.maxAmount`, `geplanteSumme = plannedCosts` (Details A.43 `FinanzierungsCard`).
- **Budget-Ampel** (nur wenn Firmen mit Budget > 0 existieren): je Firma Punkt (10 dp) + Label (**Gewerk, sonst Firmenname**) + Ist-Kosten (gefärbt) + „/ <Budget>" + Balken `min(Ist/Soll,1)`. **Ampel:** Budget ≤ 0 → grün; Verhältnis ≥ 1,0 → rot; ≥ 0,8 → gelb (warning); sonst grün.
- **„Ausgaben pro Monat"** (nur wenn Daten): Balkendiagramm, Gruppierung nach Monat von `paymentDate ?? invoiceDate`, nur Kosten mit `paid > 0`, Summe `paid`, aufsteigend; X-Achse Monatsabkürzung; Höhe 160 dp.
- **Sortierung der Liste:** überfällige zuerst (`dueDate < jetzt` und Status nicht bezahlt/storniert), dann nach `dueDate` aufsteigend, Positionen **ohne** Fälligkeit zuletzt. Suche „Kosten suchen …" in Titel, Kategorie, Firma, Lieferant, Rechnungsnummer (case-insensitive).
- **Kostenkarte:** Icon (rot bei „überschritten"), Titel, Untertitel `"<Kategorie> · <Firma>"` (leere Teile weglassen), Badges „Überfällig" (danger) und „Überschritten" (danger; Bedingung `paid > planned && planned > 0`), Menü Bearbeiten/Löschen; Zeile „Geplant: …" / „Bestellt: …"; Zeile „Bezahlt: …" (rot bei überschritten) + **Status-Menü** (Offen, Beauftragt, Bezahlt, Storniert → Rohwerte `offen|beauftragt|bezahlt|storniert`; **„Abgelehnt" fehlt im Schnellmenü**, ist nur im Editor wählbar; Badge grün bei „bezahlt", sonst info); „Rechnung: <Nr.>"; „Fällig: <Datum>" (Icon Kalender-Ausrufezeichen, rot wenn überfällig); wenn `isInvoice`: grüne Chips „Arbeit: …" (Person), „Maschine: …" (Schraubenschlüssel), „Fahrt: …" (Auto) für Anteile > 0; `PhotoSection` (`cost-photos`); **3-dp-Randbalken links** (Warnfarbe wenn nur überfällig, sonst Rot) bei überfällig oder überschritten.
- **Materialzeile am Ende** (wenn Material existiert): „Materialliste" / „N Positionen · Summe", Badge „aus Materialliste", „Geplant: … / Bestellt: …", „Bezahlt: …" (nicht editierbar).
- Toolbar „Als CSV exportieren" (deaktiviert ohne Kosten): `Titel;Geplant (€);Bezahlt (€);Kategorie;Status;Lieferant;Rechnungsnummer`, Datei `Baumio_Kosten.csv`. Lösch-Dialog „Kostenposition löschen?": „<Titel> wird unwiderruflich gelöscht."

## A.20 Angebote (`OffersView`, Pro) – Gruppierung und Karten
- Titel „Angebote", Untertitel „Angebotsvergleich nach Anbieter, Betrag und Gewerk". Buttons „Angebot anlegen" und (nur Pro) „Angebot scannen". Leer: „Keine Angebote vorhanden" / „Erfasse Angebote von verschiedenen Firmen. Mit einer Ausschreibungsbezeichnung werden sie automatisch verglichen."
- **Gruppierungs-Algorithmus (exakt):** (1) Alle Angebote mit **nicht-leerem `scope`** nach `scope` gruppieren; Gruppen alphabetisch nach Schlüssel; nur Gruppen mit **≥ 2** Angeboten werden zu Vergleichen; innerhalb **aufsteigend nach `amount`**. (2) Verbleibende Angebote mit nicht-leerem `trade` nach `trade` gruppieren (gleiche Regeln; hinweis: `trade` ist bei Angeboten in der DB nicht gespeichert und bleibt leer → Schritt 2 greift praktisch nie, trotzdem implementieren). (3) Rest = Einzelangebote.
- Anzeige: Überschrift „Angebotsvergleiche" + je Gruppe eine `OfferComparisonCard` (A.23); Überschrift „Einzelangebote" (wenn es auch Vergleiche gibt) bzw. „Angebote" (sonst) + Einzelkarten.
- **Einzelkarte:** Icon, Titel = Anbieter, Untertitel = `"<Titel> · <Betrag>"` oder nur Betrag wenn Titel leer; Menü Bearbeiten/Löschen; **Status-Menü** (Badge: Angenommen = success, Abgelehnt = danger, sonst Sekundärfarbe) mit Einträgen **Erhalten / Angenommen / Abgelehnt** → hier **nur** `updateOfferStatus` (kein Kosten-Anlegen!); „Gültig bis: <Datum>" (rot wenn in der Vergangenheit). Lösch-Dialog „Angebot löschen?": „Das Angebot von <Anbieter> wird unwiderruflich gelöscht."

## A.21 Visitenkarten-Scanner (`VisitenkarteScannerSheet`, Pro) – Titel „Visitenkarte scannen"
Vier Schritte: **consent → picking → scanning → confirming**. Toolbar „Abbrechen"; im Bestätigungsschritt zusätzlich „Speichern" („Speichert …" während Arbeit; **deaktiviert wenn Firma und Name beide leer/nur Leerzeichen**).
- **Einwilligung** (`ocrConsentGiven`, einmalig dauerhaft gemerkt; ist sie gesetzt, wird der Schritt übersprungen): Icon Visitenkarte, Titel „KI-Visitenkartenscan", Text: „Das Bild wird zur Texterkennung einmalig an **Google Gemini** (USA) übertragen. Google verarbeitet das Bild und gibt die erkannten Felder zurück. Das Bild wird von Google nach der Verarbeitung nicht gespeichert.\n\nRechtsgrundlage: Vertragserfüllung (Art. 6 Abs. 1 lit. b DSGVO)." Button „Verstanden & fortfahren". (Beide Scanner teilen dieselbe Einwilligung.)
- **Auswahl:** „Visitenkarte fotografieren oder aus der Mediathek wählen", Buttons „Kamera" (nur wenn verfügbar; akzentfarben, schwarzer Text) und „Foto aus Bibliothek"; Fehlertext rot darunter.
- **Scanning:** großer Spinner + „KI liest Visitenkarte …". Bild wird vor dem Senden auf JPEG ≤ 1600 px/0.7 komprimiert (`mimeType` immer `image/jpeg`). Fehler → zurück zur Auswahl mit Meldung (z. B. „Bild konnte nicht geladen werden.").
- **Bestätigung** (Formular, Abschnitt „Erkannte Felder – bitte prüfen"): „Name" (Platzhalter „Ansprechpartner"), „Firma" („Firmenname"), Dropdown „Gewerksart" (Eintrag „Bitte wählen" = leer + die **lange** Gewerk-Liste aus A.9), „Adresse", „Telefon" (Telefon-Tastatur), „E-Mail" (E-Mail-Tastatur, keine Autokorrektur), Feld „Budget (€)" (nur Dezimalzeichen), „Notizen" (mehrzeilig 2–4). Vorbelegt aus Scan: name, company, trade_type, address, phone, email.
- **Speichern:** `createTrade(name: Firma.isEmpty ? Name : Firma, company: Firma, tradeType, address, phone, email, budget: geparst (Komma→Punkt) oder 0, notes)`; Erfolg → schließen; Fehler (z. B. Free-Limit) → Fehlertext oben im Formular, Sheet bleibt offen. Server-Fehler siehe 9.8. (Hinweis: der Server verlangt Plan pro/business; der Aufruf läuft über `scanVisitenkarte` ohne `transactionJWS`.)

## A.22 Dokumenten-Scanner (`DocumentScannerSheet`: Rechnung / Angebot) – Titel „Rechnung scannen" / „Angebot scannen"
Gleiche vier Schritte und gleiche Einwilligung (`ocrConsentGiven`), Einwilligungstext hier mit Zusatz: „…\n\nRechtsgrundlage: Vertragserfüllung (Art. 6 Abs. 1 lit. b DSGVO). Drittlandübertragung über EU-Standardvertragsklauseln.\n\nWeitere Infos in unserer Datenschutzerklärung." Titel „KI-Dokumentenscan".
- **Auswahl:** Text „Rechnung fotografieren oder aus der Mediathek wählen" bzw. „Angebot fotografieren oder aus der Mediathek wählen"; Buttons „Kamera", „Foto aus Bibliothek", **„PDF aus Dateien wählen"** (nur PDFs). PDF-Lesefehler: „PDF konnte nicht gelesen werden."
- **Vorverarbeitung:** Bilder → JPEG (≤ 1600 px, Q 0.7), PDFs unverändert. **Größenlimit clientseitig: > 3 000 000 Bytes ⇒ Fehler „Die Datei ist zu groß (max. ca. 3 MB). Bitte ein kleineres Foto oder PDF wählen." (zurück zur Auswahl).** Scanning-Text „KI analysiert das Dokument …". Fehler → zurück zur Auswahl.
- **Bestätigungsformular Rechnung:** Schalter „Scan als Dokument speichern" (Default **an**); Abschnitt „Erkannte Felder – bitte prüfen": „Firma" („Firma / Aussteller"), „Betrag (€)" („0,00"), „Rechnungsnummer" („–"), „Rechnungsdatum" (Datum), „Fällig am" (Datum), „Gewerk" („optional"); Abschnitt „Kostenaufteilung §35a (optional)": „Arbeitskosten (€)", „Fahrtkosten (€)"; Abschnitt „Status": Offen / Beauftragt / Bezahlt (Default offen); Abschnitt „Notizen" (optional). Vorbelegung: Firma, Betrag (nur wenn > 0), Nummer, Gewerk, Arbeit (>0), Fahrt (>0), Datum, Fällig. **Materialkosten aus dem Scan werden nicht übernommen.**
- **Speichern Rechnung (exakt):** `betrag/labor/fahrt` parsen (Komma→Punkt, sonst 0); `hasInvoice = betrag > 0`; `createCost(title: Firma.isEmpty ? "Rechnung" : Firma, amount: betrag, category: (labor>0 || fahrt>0) ? "lohn" : "sonstiges", status: gewählt, invoiceReference: Nummer, notes, invoiceDate: hasInvoice ? Rechnungsdatum : nil, dueDate: hasInvoice ? Fällig : nil, laborAmount: labor, travelAmount: fahrt)` – **keine Firmen-/Lieferant-Zuordnung, Gewerk wird verworfen** (nur die Kostenposition, Titel = Firmenname). Danach, wenn Schalter an: Original als Dokument `uploadDocument(name: Firma.isEmpty ? "Rechnung" : "Rechnung <Firma>", docType: "rechnung", Dateiendung pdf|jpg)`; schlägt der Upload fehl → Toast „Die Rechnung wurde gespeichert, der Scan konnte aber nicht abgelegt werden: <Fehler>" (Kosten bleiben). Dialog schließt bei Erfolg der Kosten. Free-Limit-Fehler → Fehlertext im Formular.
- **Bestätigungsformular Angebot:** Schalter „Scan als Dokument speichern"; „Firma" („Firma / Anbieter"), „Betrag (€)", „Leistung / Titel", „Angebotsnummer", „Gewerk" („optional"), „Gültig bis" (Datum); Abschnitt „Vergleichsgruppe": Feld „Ausschreibung (optional)" + Hinweis „Gleiche Bezeichnung bei mehreren Firmen → automatischer Preisvergleich."; „Notizen". Vorbelegung: Firma, Betrag, Nummer, Leistung, Gewerk, GültigBis.
- **Speichern Angebot:** `createOffer(title: Leistung.isEmpty ? Firma : Leistung, company: Firma, amount: betrag, validUntil: GültigBis, status: "Erhalten", notes, scope: Ausschreibung)` (Angebotsnummer und Gewerk werden **nicht** gespeichert); optional Dokument `docType: "angebot"`, Name `"Angebot <Firma>"` bzw. „Angebot"; Fehlertext analog („Das Angebot wurde gespeichert, …").
- Trial-Hinweis: `scanRechnung`/`scanAngebot` senden `transactionJWS` des aktuellen Abos (Apple); für Android siehe Abschnitt 14.

## A.23 Angebotsvergleich-Karte (`OfferComparisonCard`) – exakt
- Kopf: Icon (Kreispfeile) + Gruppenname (`scope`), rechts „N Angebote".
- **Preisbalken** (nur wenn der **höchste** Betrag > 0): je Angebot eine Zeile: Anbieter (80 dp breit, 1 Zeile, links), Balken (Höhe 20 dp, 4-dp-Ecken, Breite = `max(4 dp, Gesamtbreite × amount/maxAmount)`; **günstigstes = success-grün, alle anderen = warning 70 %**), Betrag (80 dp, rechtsbündig, fett; grün beim günstigsten), Häkchen-Icon beim günstigsten (nur wenn > 1 Angebot).
- Trenner, dann je Angebot: Anbieter (fett) + Icon (Häkchen grün bei „Angenommen", X-Kreis grau bei „Abgelehnt"); darunter „bis <Datum>" (rot wenn abgelaufen); rechts Betrag (grün beim günstigsten) und darunter **„+<Differenz in €>"** (warning) für alle Nicht-Günstigsten (nur wenn der günstigste Betrag > 0) bzw. „günstigstes" (grün, nur bei > 1 Angebot) beim günstigsten (Differenz **absolut in €, keine Prozent**; Abschnitt 5.6 entsprechend präzisiert); Menü je Angebot: „Bearbeiten", „Erhalten", „Annehmen", „Ablehnen" (diese drei = reines `updateOfferStatus`), „Löschen" (Dialog wie A.20).
- **Fußaktion** (nur wenn **kein** Angebot der Gruppe „Angenommen" ist): Trenner + Button „Günstigstes annehmen & als Kosten erfassen" (grün) → `acceptOfferAndCreateCost(günstigstes)` (Ablauf 20.4). „Günstigstes" = erstes Minimum nach `amount`.

## A.24 Foto-Bausteine
- **`RemoteThumbnail`:** 64×64 dp, 8-dp-Ecken, `scaledToFill`; lädt über signierte URL (`createSignedURL`, 3600 s gültig). **URL-Cache im Speicher je Pfad für 50 Minuten** (nicht bei jedem Erscheinen neu anfordern). Zustände: Laden = flache `elevatedSurface`, Fehler = Icon „photo.slash"/kaputtes Bild auf `elevatedSurface`.
- **`PhotoSection`** (unter Aufgaben-, Kosten-, Mangel-, Tagebuch-Karten): horizontale Thumbnail-Leiste (nur wenn Fotos vorhanden; Tippen öffnet Viewer, A11y „Foto öffnen") + Zeile mit Textbuttons „Kamera" (nur wenn Kamera vorhanden) und „Bibliothek". **Jedes gewählte Bild wird vor dem Callback auf JPEG ≤ 1600 px/Q 0.7 komprimiert**; Upload-Funktion ruft der Aufrufer (`addTaskPhoto` usw. via `handle`).
- **`PhotoViewerSheet`** (Titel „Foto"): Vollbild `scaledToFit` (Android: zusätzlich Pinch-Zoom empfehlenswert), Toolbar „Fertig" und Papierkorb (deaktiviert während Löschen, A11y „Foto löschen") → Dialog „Foto löschen?": „Das Foto wird unwiderruflich gelöscht." [Abbrechen][Löschen]; Fehler → Toast, Viewer bleibt offen. Fehlzustände: „Foto nicht verfügbar" / „Laden fehlgeschlagen".
- **`ProjectCoverImage`:** lädt `project_cover_<projectId>.jpg` aus dem **lokalen Dokumenten-Ordner** (Höhe 140 dp, 8-dp-Ecken). **Im iOS-Code wird diese Datei nirgends erzeugt** (reiner Platzhalter) → Android: Komponente weglassen oder mit dem ersten Grundriss des Projekts befüllen (optional).

## A.25 Unterschriftenfeld und PNG-Rendering (kritisch für Interoperabilität)
- **Eingabe:** weißes Feld (immer hell, unabhängig vom Theme), Linien **schwarz, 2,5 dp, runde Enden/Ecken**; ein Strich = Liste von Punkten; Touch-Down beginnt neuen Strich, Bewegung hängt Punkte an, Touch-Up beendet; **ein Einzelpunkt** wird als winziger Strich (0,1 dp) gezeichnet. Platzhalter unten links „Hier unterschreiben" (grau 60 %, verschwindet bei erstem Strich). `bounds` = umschließendes Rechteck aller Punkte. „Löschen" setzt alle Striche zurück. Speichern nur mit mindestens einem Strich.
- **PNG** (`signaturePNG`): leer → `null`. `ink = bounds` mit **12 dp Rand allseitig**; `ink.width/height > 0` sonst `null`. Beschriftung unter der Unterschrift: Datum **`dd.MM.yyyy, HH:mm 'Uhr'`** (Locale de_DE, z. B. „01.11.2026, 14:05 Uhr"); mit Name: `"<Name> · <Datum>"`, sonst nur Datum (Name getrimmt). Schrift 11 sp, **medium**, Farbe dunkelgrau, Höhe = Textgröße + 8. Bildgröße: Breite = `max(ink.width, Textbreite + 16)`, Höhe = `ink.height + Beschriftungshöhe`; Tinte horizontal zentriert, oben bündig; Text zentriert bei `y = ink.height + 2`. **Hintergrund weiß, Tinte schwarz (2,5), Skalierung 2×**; Ausgabe PNG.
- **Einzelunterschrift je Prüfpunkt** (`SignatureCaptureView`, Titel „Digitale Unterschrift"): Text „Zeichne deine Unterschrift mit dem Finger im weißen Feld. Das Datum wird automatisch ergänzt.", Feld „Name des Unterzeichners", Zeichenfeld (200 dp hoch, 12-dp-Ecken), roter Textbutton „Löschen", Toolbar „Abbrechen"/„Speichern" (deaktiviert ohne Striche; während Speichern Spinner); **nicht per Wischen schließbar, solange gezeichnet wurde**. Speichern → PNG (mit Name) → `saveHandoverSignature(item, png)` (Pfad `<uid>/handover/<itemId>.png`, **`x-upsert: false`** ⇒ zweites Speichern derselben ID scheitert auf dem Server mit „Duplicate"; Android: vorher bestehende Datei best-effort löschen, dann hochladen – siehe 20.8), danach `signature_url` am Prüfpunkt setzen, Sheet schließt sofort.

## A.26 Mangel-Kommentare (`CommentSection`, unter jedem Mangel)
Einklappbar: Kopfzeile (Sprechblase) „Kommentar hinzufügen" bzw. „N Kommentar" / „N Kommentare", Chevron. Aufgeklappt: je Kommentar eine Karte (leichter Hintergrund 6 %, 8-dp-Ecken): Autor (fett, falls vorhanden), Text, **relative Zeit** („vor 2 Stunden"), Papierkorb (A11y „Kommentar löschen"; Dialog „Kommentar löschen?" / „Der Kommentar wird unwiderruflich gelöscht."); Eingabezeile „Neuer Kommentar …" (1–3 Zeilen) mit Senden-Button (deaktiviert bei leerem Text) → `addDefectComment(defect, text: getrimmt)`, Feld leeren. Autor = (Anzeigename, sonst E-Mail – im ViewModel `addDefectComment` gesetzt; Android: Anzeigename falls vorhanden, sonst E-Mail).

## A.27 Mängel (`DefectsView`, Pro) – vollständig
- Titel **„Mängel-Matrix"**, Untertitel „Fristen, Verantwortliche, Prioritäten und PDF-Export". Buttons: „Mangel erfassen"; „Mängelliste als PDF" (deaktiviert ohne Mängel; Datei `Maengelliste.pdf`); „PDF mit Grundriss & Legende" (**nur sichtbar, wenn mindestens ein Grundriss existiert und mindestens ein Mangel einen Pin hat**; während Arbeit „Wird erstellt …"; Datei `Maengelliste_Grundriss.pdf`); „Grundriss" (öffnet Grundriss-Vollbild A.28).
- Leer: „Keine Mängel erfasst" / „Dokumentiere Mängel mit Foto, Frist und Verantwortlichem – optional direkt auf dem Grundriss." Suchleiste „Mangel suchen …" (Titel, Beschreibung, Verantwortlicher; case-insensitive).
- Filterkarte (nur wenn Mängel existieren): Dropdown „Gewerk" (**Alle** + sortierte eindeutige nicht-leere `trade`-Werte der Mängel), Dropdown „Status" (**Alle, Offen, Gemeldet, In Bearbeitung, Behoben**; Vergleich gegen Anzeigestatus).
- **Sortierung:** nicht behobene zuerst, innerhalb nach `deadline` aufsteigend.
- **Mangelkarte:** Titel (fett), Menü Bearbeiten/Löschen, Prioritäts-Badge (aus Schwere), Beschreibung (Sekundärfarbe; **volle bereinigte Beschreibung ohne `#DEF`-Header**), Zeile „`<Gewerk> · Verantwortlich: <Name>`", **Status-Menü** (Offen, Gemeldet, In Bearbeitung, Behoben → Rohwerte `offen|gemeldet|in_bearbeitung|behoben`; Badge: Behoben = success, Offen = warning, sonst info), „Frist: <Datum>" (fett; **rot, wenn nicht behoben und Frist < jetzt**), rechts Schnell-Button (Kreis-Häkchen): toggelt `behoben` ⇄ `offen` (A11y „Als behoben markieren"/„Als offen markieren"), `PhotoSection` (`defect-photos`), `CommentSection` (A.26). Lösch-Dialog „Mangel löschen?": „<Titel> wird unwiderruflich gelöscht."
- **PDF mit Grundriss:** globale Nummerierung `1…n` in Reihenfolge von `model.defects` (Server-Reihenfolge, **nicht** der Sortierung der Liste); je Grundriss nur Mängel mit `floorPlanID == fp.id` **und** beiden Pin-Koordinaten; Grundrisse ohne Pins werden übersprungen; Bild per signierter URL laden (Fehler ⇒ Grundriss überspringen); je Pin `(Nummer, x, y, Titel, Gewerk, Status)`; Seitenaufbau siehe A.35.

## A.28 Grundrisse (`FloorPlanView`, Vollbild, Titel „Grundrisse")
- Toolbar: „Fertig", „+" (Stockwerk hinzufügen), Overflow (nur wenn ein Grundriss aktiv): „Umbenennen" (Dialog „Stockwerk umbenennen" mit Feld „Bezeichnung", [Speichern][Abbrechen]; leere Bezeichnung wird ignoriert) und „Stockwerk löschen" (Dialog „Stockwerk löschen?": „„<Label>“ wird gelöscht. Die Grundriss-Pins der zugeordneten Mängel gehen verloren." – **Hinweis:** tatsächlich bleibt der Pin in `#DEF` erhalten, nur die Zuordnung `floor_plan_id` wird `null`; Text trotzdem übernehmen).
- **Leerzustand:** „Noch keine Grundrisse" / „Lade Grundrisse für jedes Stockwerk hoch, um Mängel direkt auf dem Plan zu verorten." + Button „Ersten Grundriss hochladen".
- **Stockwerk-Auswahl:** bei > 1 Grundriss horizontale Chips (aktiv = accent-Hintergrund + schwarzer Text, sonst surface + primaryText, Kapselform); bei genau 1 nur die Bezeichnung als Überschrift. Aktiver Grundriss = gewählter oder erster; ändert sich die Liste und der gewählte existiert nicht mehr, wird der erste gewählt. Bild wird per signierter URL (`floor-plans`) für den aktiven Grundriss geladen.
- **Leinwand (Karte):** Hinweis „Tippe auf einen Mangel unten, um ihn zu pinnen" (nur wenn keine Pins und kein Platzieren-Modus); Bildfläche Höhe **280 dp (Tablet 500 dp)**, Bild `scaledToFill` (**gefüllt, nicht letterboxed → die relativen Pin-Koordinaten beziehen sich auf die sichtbare Fläche**; PDF-Rendering muss dieselbe Interpretation nutzen); Ladefehler „Laden fehlgeschlagen" (Warnfarbe). **Pins:** für Mängel mit Pin **und** `floorPlanID == aktiv`: Marker an `(x·Breite, y·Höhe)`: Pin-Icon in Prioritätsfarbe + Label (erste **12** Zeichen des Titels) weiß auf schwarzer Kapsel 60 %; **Tippen auf einen Marker entfernt den Pin** (`clearDefectPin`; A11y „Pin entfernen: <Titel>"; **kein** Bestätigungsdialog, kein Verschieben per Long-Press – Abweichung zur früheren Skizze).
- **Pin-Steuerung:** Überschrift „Mängel ohne Pin:" (im Platzieren-Modus „Tippe auf den Grundriss …" in Akzentfarbe + roter „Abbrechen"). Liste = Mängel **ohne Pin oder mit Pin auf einem anderen Grundriss** (`pinX == nil || floorPlanID != aktiv`); leer ⇒ „Alle Mängel sind gepinnt."; Tippen auf einen Eintrag setzt ihn in den Platzieren-Modus; **Tippen auf die Leinwand** → `x,y` auf 0…1 geklemmt → `updateDefectPin` und dann `setDefectFloorPlan(aktiver Grundriss)`; Modus endet.
- Tablet (breit): zweispaltig (Leinwand links, Pin-Liste rechts 240–320 dp); Phone: untereinander; immer scrollbar (auch niedrige Displays).
- **`AddFloorPlanSheet`** (Titel „Stockwerk hinzufügen"): Abschnitt „Bezeichnung" (Feld, Platzhalter „z. B. Erdgeschoss, 1. OG, Keller", **Default „Erdgeschoss"**), Abschnitt „Grundriss-Bild" (Auswahl „Bild auswählen" → „Bild gewählt ✓"), Toolbar „Abbrechen"/„Hochladen" („Lädt …"; deaktiviert ohne Bild, leere Bezeichnung oder während Upload). Upload: Bild auf JPEG ≤ 1600 px komprimieren → `addFloorPlan` (Limits: **> 10 MB ⇒ „Der Grundriss ist zu groß (X MB). Maximal 10 MB."**, Speicherlimit-Prüfung, Pfad `<uid>/floorplans/<projectId>-<uuid>.jpg`, `sort_order = Anzahl vorhandener`). Sheet schließt erst bei Erfolg.

## A.29 Fördertracker-Ansicht (`FundingView`, Pro)
- Titel „Fördertracker", Untertitel „KfW 261 / 455, BAFA BEG EM, Fristen und Beträge". Button „Förderung anlegen". Hinweiskarte (Warnfarbe): „Kein Rechts- oder Steuerrat. Förderbedingungen immer mit zugelassenem Energie-Effizienz-Experten abstimmen." Leer: „Keine Förderungen erfasst" / „Lege KfW 458 oder BAFA BEG an und berechne deinen voraussichtlichen Förderbetrag."
- **Karte:** Icon Blatt (success), Titel = Name, Untertitel = Anbieter oder „Förderung"; Status-Badge (Bewilligt/Ausgezahlt = success, Abgelehnt = danger, sonst info); Menü Bearbeiten/Löschen.
  - Wenn `hasKfWData` (max > 0 oder ein Boni-Flag oder manueller Satz): Trenner; links „Voraussichtliche Förderung" + `estimatedRefund` (groß, success); rechts (nur wenn Satz > 0) „Fördersatz" + „N %" (**warning-Farbe bei genau 70 %, sonst accent**); darunter „Förderfähige Kosten (Max.): <Betrag>" (nur wenn max > 0); bei Programm BEG EM: aktive Boni als Zeile (grün, durch „ · " getrennt): „Grundförderung +30 %", „Klimabonus +16 %", Einkommensbonus je nach Tier „+40 %" (beide Bits) / „+30 %" (nur Bit 1 = `e`) / „+10 %" (nur Bit 2 = `f`).
  - Sonst wenn `amount > 0`: nur Betrag (Headline).
  - **Verknüpfte Kosten** (wenn `eligibleItemCount > 0`): Trenner; „Verknüpfte Kosten" + Summe (`eligibleTotal`) links, „N Position(en)" rechts.
  - „Dokumente bis: <Datum>" (Icon Dokument-Uhr; **rot wenn vergangen, sonst warning**), „Antragsfrist: <Datum>", Notizen.
- Lösch-Dialog „Förderung löschen?": „<Name> wird unwiderruflich gelöscht."

## A.30 Förder-Editor (`FundingEditorView`) – Titel „Förderung anlegen" / „Förderung bearbeiten"
Toolbar „Abbrechen"/„Speichern" („Speichert …"; deaktiviert wenn Name leer/Leerzeichen, während Speichern oder ohne Projekt). Beim Bearbeiten zusätzlich Abschnitt mit Button „Förderung löschen" (Dialog „Förderung löschen?": „<Name> wird unwiderruflich gelöscht."; bei Erfolg schließen, Fehler als Text).
1. Abschnitt „Förderprogramm auswählen": Dropdown „Programm" (Heizungsförderung BEG EM, KfW Kredit 261, KfW Zuschuss 455, Sonstige / Eigene) + Beschreibungstext (außer „Sonstige"). **Beim Anlegen** (nicht beim Bearbeiten) setzt ein Programmwechsel Vorgaben: Anbieter = Programm-Default (falls nicht leer), „Förderfähige Kosten" = Default-Max (BEG 28000, 261: 150000; 455/Sonstige: nicht ändern), manueller Satz = Default-Satz (BEG **30**, 261 **45**, 455 **20**) — gilt auch für BEG, wird dort aber ignoriert —, und Name = Programm-Anzeigename, **wenn Name noch leer**.
2. Abschnitt „Details": „Name", „Anbieter (KfW, BAFA …)", Dropdown „Status" (**Geplant, Beantragt, Bewilligt, Ausgezahlt, Abgelehnt** → Rohwerte klein).
3. Abschnitt „Betrag & Fristen": Zeile mit Label „Kreditbetrag (€)" (nur KfW 261) sonst „Förderfähige Kosten (€)" + Eingabe (Platzhalter „z. B. 30000", rechtsbündig, nur Dezimal); **nur für Nicht-BEG**: „Tilgungszuschuss (%)" (261) bzw. „Fördersatz (%)" mit Ganzzahl-Eingabe (Platzhalter „z. B. 45"); „Antragsfrist" (Datum, **Default heute + 90 Tage**; wird immer gespeichert); Schalter „Dokumentenfrist eintragen" → bei an Datum „Alle Dokumente bis" (**Default heute + 60 Tage**).
4. **Nur BEG EM** – Abschnitt „BEG EM Boni – neu ab 21.07.2026 (kombinierbar)": Schalter „Grundförderung +30 %" (Untertitel „Neueinbau klimafreundliche Heizung (Wärmepumpe, Biomasse, Wärmenetz)"), Schalter „Klimageschwindigkeitsbonus +16 %" (Untertitel „Ersatz Öl-/Kohle-/Gas- oder alter Heizung. Sinkt ab 01.02.2027 alle 6 Monate um 4 %."), Auswahl „Einkommensbonus": „Kein Einkommensbonus" (0) / „+10 % — Einkommen ≤ 50.000 €" (1) / „+30 % — Einkommen ≤ 40.000 €" (2) / „+40 % — Einkommen ≤ 30.000 €" (3), Hinweis „Familien mit mind. 1 minderjährigem Kind: anzusetzendes Einkommen −10.000 €.", Fußnote „Förderhöchstbetrag: 28.000 € / erste Wohneinheit (sinkt ab 01.02.2027 halbjährlich um 750 €). Effizienz- und Emissionsbonus entfallen."
   **Tier ↔ Bits:** Tier 1 ⇒ `e=false,f=true`; Tier 2 ⇒ `e=true,f=false`; Tier 3 ⇒ `e=true,f=true`. Rückweg beim Bearbeiten: `e&&f`→3, `e`→2, `f`→1, sonst 0.
5. Abschnitt „Berechnung" (nur wenn Satz > 0 oder Erstattung > 0): „Gesamt-Fördersatz" (bei KfW 261: „Tilgungszuschuss") + „N %"; wenn Erstattung > 0: „Voraussichtliche Förderung" (261: „Max. Tilgungszuschuss") + Betrag; bei BEG zusätzlich „Förderhöchstbetrag beachten: max. 28.000 € / erste WE." **Live-Berechnung im Editor:** `satz = manueller Satz (min 100)` wenn gesetzt (nur Nicht-BEG, > 0) sonst `30·g + 16·k + Tier(0/10/30/40)`; `erstattung = max > 0 && satz > 0 ? max × satz / 100 : 0`. (Hinweis: Im **Editor** ist der Betrag bei Satz 0 = 0; **beim Speichern** gilt dagegen die ViewModel-Regel aus 20.2: Satz 0 ⇒ `amount = max`.)
6. Programmabhängige Info-Abschnitte: **BEG EM** „Pflichtdokumente BEG EM": „Grundbuchauszug oder Eigentümernachweis", „Meldebescheinigung (Selbstnutzer)", „Bestätigung Energieeffizienz-Experte (BEG)", „Kostenvoranschläge / Schlussrechnungen". **KfW 261** „Hinweis KfW 261": „Der Tilgungszuschuss richtet sich nach der Effizienzhaus-Stufe (EH 40, 55, 70, 85). Ab 21.07.2026: Tilgungszuschüsse pauschal um 10 % reduziert. Förderhöchstbetrag: 150.000 € / WE. Energieberater (BEG) ist Pflicht." **KfW 455** „Förderfähige Maßnahmen KfW 455": „Wärmedämmung Fassade / Dach / Keller", „Neue Fenster und Außentüren", „Heizungsoptimierung", „Sommerlicher Wärmeschutz".
7. Abschnitt „Notizen" (3–6 Zeilen). Fehlertext (danger) unten.
- **Speichern:** `provider.isEmpty ? Programm-Default : provider`; `createFunding/updateFunding(name, provider, maxAmount, status, deadline, documentDeadline (nur wenn Schalter an), g, k, e, f, notes, programType, manualGrantRate)`. `manualGrantRate` ist `null` für BEG, sonst die Ganzzahl > 0. Regeln/Kodierung/Beträge: 4.5, 20.2.
- **Vorbelegung beim Bearbeiten:** Anbieter leer ⇒ Programm-Default; `maxAmountStr` nur wenn > 0; Status = `item.status.lowercased()` (Anzeigewert → Rohwert); Frist nur wenn vorhanden (sonst Default); Dokumentenfrist ⇒ Schalter an.
- Gewerk-/Programm-Anzeige Beachte: Bei `programType == sonstige` keine Info-Abschnitte und kein Boni-Block, nur manueller Satz.

## A.31 §35a-Steuerexport (`TaxesView`, Pro)
Titel „§35a EStG Steuerexport", Untertitel „Handwerkerleistungen für die Steuererklärung". Kacheln: „Arbeitskosten" (Σ `taxRelevantAmount`, success, „§35a-relevant"), „Positionen" (Anzahl, „inkl. Rechnungsaufteilung"). Button „Als PDF exportieren" (deaktiviert ohne Positionen; Datei `35a-Steuerexport.pdf`). **Filter:** relevante Kosten = `taxRelevantAmount > 0`; **Materialkosten für das PDF = Kosten mit Kategorie `material`** (lowercase-Vergleich auf die Anzeige-Kategorie). Leer: „Keine Arbeitskosten erfasst" / „Erfasse Kosten mit Kategorie Lohn oder erfasse Handwerkerrechnungen mit Arbeits-/Fahrt-/Maschinenkosten." Zeile: Icon, Titel, Untertitel = Firma oder „Arbeitskosten", Betrag rechts (= `taxRelevantAmount`). Hinweiskarte (Warnfarbe) mit dem Hinweistext aus 5.5.

## A.32 Bewertungen (`ReviewsView`, `ReviewEditorView`, Pro)
- Titel „Bewertungen", Untertitel „Handwerker bewerten und Weiterempfehlung festhalten". Button „Bewertung anlegen". Leer: „Noch keine Bewertungen" / (ohne Firmen) „Lege zuerst eine Firma an, um sie bewerten zu können." / (mit Firmen) „Bewerte deine Handwerker nach Qualität, Pünktlichkeit, Kommunikation und Preis-Leistung." Karte: Icon Stern, Titel = Firma, Untertitel = Gewerk (Firmen-`name`), `StarRating(stars)`, Menü Bearbeiten/Löschen, Notizen, Badge „Weiterempfehlung" (success) / „Keine Empfehlung" (warning). Lösch-Dialog „Bewertung löschen?": „Die Bewertung von <Firma> wird unwiderruflich gelöscht."
- **Editor** (Titel „Bewertung" / „Bewertung bearbeiten"): Neu: Abschnitt „Gewerk" mit Dropdown „Handwerker" (Einträge `"<name> · <company>"` bzw. nur `name` wenn Firma leer; **Default = erste Firma**); ohne Firmen nur Warntext „Bitte lege zuerst eine Firma an." Bearbeiten: Abschnitt „Gewerk" zeigt nur den Namen (nicht änderbar). Abschnitt „Bewertung (1–5)": vier Stepper „Qualität: N", „Pünktlichkeit: N", „Kommunikation: N", „Preis-Leistung: N" (Default **5**, Bereich 1–5), Schalter „Weiterempfehlung" (Default an); Abschnitt „Notizen" (3–6 Zeilen). Bearbeiten-Vorbelegung: Einzelwert `> 0 ? Wert : stars`. „Speichern" deaktiviert ohne gewählte Firma (nur Neu) oder während Speichern. Mehrere Bewertungen pro Firma sind **erlaubt** (keine Eindeutigkeit).
- `StarRating`: 5 Sterne (gefüllt = Wert, Rest Kontur), nur Anzeige.

## A.33 Abo-Seite (`PricingView`) und Paywall (`PaywallView`) – Korrekturen zu 9.7
- **PricingView** („Abo", Untertitel dynamisch: „Baumio Business ist aktiv" / „Baumio Pro ist aktiv" / „<Testtitel>, danach <Preis>/Monat"): oben Status-Karte (Business: „Baumio Business ist aktiv" + Badge „Business"; Pro: „Baumio Pro ist aktiv" + Badge „Pro"); **Pläne im Grid (Mindestbreite 280 dp) – der Business-Plan wird NICHT angezeigt** (nur Kostenlos + Pro; Business ist nur manuell vergeben, Abschnitt 9.7 entsprechend korrigieren); Pro-Karte mit dynamischem Preis „<Preis> / Monat", Untertitel „<Testtitel>, danach monatlich kündbar über Google Play." (Apple-Text ersetzen), Buttontitel = Testtitel; Antippen = Kauf (Plan „pro") bzw. zum Dashboard wechseln (Plan „free"). Darunter Store-Meldungen (Fehler warning/Info success), Buttons „Käufe wiederherstellen" und „Abo verwalten" (Play-Abo-Deeplink `https://play.google.com/store/account/subscriptions?sku=<productId>&package=<pkg>`), `LegalLinksRow` („Nutzungsbedingungen" → `https://www.baumio.eu/agb`, „Datenschutz" → `https://www.baumio.eu/datenschutz`) und Hinweiskarte (iOS: „Apple-Hinweis" – Android: **„Google-Play-Hinweis"**: „Abos werden in der Android-App ausschließlich über Google Play Billing abgeschlossen. Die Abrechnung läuft über dein Google-Konto, das Abo verlängert sich automatisch und ist jederzeit in den Google-Play-Abo-Einstellungen kündbar.").
- **PaywallView** (ersetzt gesperrte Bereiche; Titel = Bereichsname bzw. „Baumio Pro", Untertitel „Diese Funktion ist Teil von Baumio Pro"): Info-Karte mit Schloss: „<Bereich> ist in Baumio Pro enthalten" / „<Testtitel> – dann <Preis>/Monat"; Hauptkarte: „Baumio Pro" + Badge (Testbadge „N Tage gratis" / „Gratis testen"), Preis (groß, accent; Spinner während Produkte laden) + „pro Monat · monatlich kündbar"; Feature-Liste (exakt): „§35a: Bis zu 1.200 € Steuern sparen – mit einem Klick" · „KfW 261 / 455 & BAFA BEG EM: Förderungen bis 28.000 € nicht verpassen" · „Baumängel-Matrix (Berliner Standard) + PDF" · „Bauzeitenplan als PDF – für Architekten & Ämter" · „Angebots-Vergleich – günstigsten Handwerker finden" · „Handwerker bewerten & Übergabeprotokoll" · „KI-gestützte Rechnungs- & Angebotserkennung" · „Unbegrenzte Projekte & Gewerke · 5 GB Speicher"; Button = Testtitel („Wird verarbeitet …" bei Kauf, „Laden …" beim Produktladen; deaktiviert + 60 % Deckkraft), „Käufe wiederherstellen", Info-Text (success), `LegalLinksRow`, Fußtext „Abrechnung über dein Google-Konto. Das Abo verlängert sich automatisch, sofern es nicht vor Ablauf gekündigt wird. Verwaltung und Kündigung in den Google-Play-Abo-Einstellungen." Kauffehler → Dialog „Kauf nicht möglich" mit Fehlertext [OK]. Produkte werden beim Erscheinen geladen, falls leer.

## A.34 Tab-Leiste anpassen (`TabCustomizationView`)
- Wählbar sind **16 Bereiche** (Reihenfolge): Dashboard, Projekte, Firmen, Termine, Bautagebuch, Aufgaben, Materialliste, Zeiterfassung, Übergabe, Dokumente, Kosten, Angebote, Mängel, Fördertracker, §35a Export, Bewertungen (**„Abo" und „Einstellungen" sind nie pinnbar**). Abschnitt „In der Tab-Leiste (N/4)" (Umsortieren per Long-Press-Drag; Hinweis „Halten zum Sortieren"), Fußtext „Tippe auf einen Bereich, um ihn hinzuzufügen oder zu entfernen. "Mehr" ist immer der 5. Tab.", Abschnitt „Verfügbar". Speicherformat: kommaseparierte Anzeigenamen in `customTabSections` (Default `Dashboard,Projekte,Termine,Dokumente`). Details der Zeilen-Logik (Max. 4, Mindestanzahl) folgen aus dem Quelltext unten (A.35).

## A.35 Tab-Leiste anpassen – Logik (Ergänzung zu A.34)
Zeilen: Icon (accent wenn gepinnt, sonst sekundär), Name, Schloss-Icon (wenn Pro-Bereich und kein Pro), rechts Häkchen-Kreis (gepinnt) bzw. Plus-Kreis. Tippen togglet. **Regeln:** maximal **4** gepinnte Bereiche (Plus-Zeilen bei 4 gepinnt: deaktiviert, 40 % Deckkraft); **mindestens 1** muss bleiben (Entfernen des letzten wird ignoriert). Hinzufügen hängt **ans Ende** an. Reihenfolge per Drag änderbar. Jede Änderung wird **sofort** gespeichert. Titel „Tab-Leiste anpassen", Toolbar „Fertig". Die Einstellung ist **nur im Handy-Layout (compact)** erreichbar; im Tablet-Layout fehlt die Zeile in den Einstellungen.

## A.36 Hilfe & Handbuch (`HelpView`, Titel „Hilfe & Handbuch", Toolbar „Fertig") – **vollständiger Text**
Karten je Abschnitt (Abschnittstitel klein/fett/sekundär); Zeile = Icon (accent) + Titel (fett) + Text (klein, sekundär); max. 720 dp breit.
- **Erste Schritte:** „Dashboard" – „Auf einen Blick: Fortschritt, Kostenübersicht, nächste Termine, offene Aufgaben und Mängel deines Bauprojekts." · „Projekt anlegen" – „Beim ersten Start führt dich der Einrichtungs-Assistent durch Name, Adresse, Budget und Zeitraum – in drei kurzen Schritten." · „Projektwechsel" – „Oben im Dashboard zwischen mehreren Projekten wechseln. Neue Projekte legst du unter „Projekte“ an."
- **Baustelle & Planung:** „Termine" – „Plane und verwalte alle Bau-Termine. Termine können mit Gewerken verknüpft werden." · „Aufgaben" – „To-Do-Liste für die Baustelle. Aufgaben erhalten eine Priorität und ein Fälligkeitsdatum." · „Bautagebuch" – „Tägliche Einträge mit Wetter, Temperatur, Fotos und Notizen. Das Wetter wird automatisch vom aktuellen Standort abgerufen." · „Materialien" – „Verwalte Bestellungen, Lieferungen und Lagerbestand deiner Baumaterialien." · „Zeiterfassung" – „Erfasse Arbeitszeiten mit Kategorie, Datum und Dauer – oder per Stoppuhr."
- **Finanzen & Kosten:** „Kosten & Budget" – „Buche Ausgaben, ordne sie einer Firma zu und verfolge dein Budget. Die Budget-Ampel unter „Kosten“ zeigt sofort, ob du im grünen Bereich bist." · „Angebote" – „Speichere und vergleiche Angebote von Handwerkern. Akzeptierte Angebote fließen automatisch in die Kosten ein." · „Förderungen" – „Behalte den Überblick über beantragte Förderungen und deren Status (KfW, BAFA u. a.)." · „Steuern" – „Exportiere §35a-relevante Arbeitskosten als PDF für die Steuererklärung."
- **Qualität & Abnahme:** „Mängel" – „Dokumentiere Baumängel mit Fotos, Gewerk, Verantwortlichem und Fristdatum. Mit dem Quick-Complete-Button schnell als 'Behoben' markieren." · „Grundriss-Pin" – „Lade einen Grundriss hoch und verorte Mängel direkt als Pin auf dem Plan. Tippe im Mängel-Bereich auf 'Grundriss', dann auf einen Mangel." · „Übergabe & Abnahme" – „Erstelle eine strukturierte Abnahme-Checkliste. Wenn alle Punkte abgehakt sind, unterschreiben beide Parteien digital – das Protokoll wird gesperrt und erhält einen Zeitstempel." · „Beidseitige Unterschrift" – „Beim Finalisieren unterschreibt zuerst der Bauherr, dann der Handwerker. Danach ist das Protokoll unveränderlich." · „Bewertungen" – „Bewerte Handwerker nach Abschluss der Arbeiten – hilfreich für künftige Projekte."
- **Gewerke & Dokumente:** „Gewerke & Firmen" – „Verwalte alle beteiligten Firmen und Kontakte. Kontakte können direkt aus dem **Android-Adressbuch** importiert werden." (iOS: iPhone-Adressbuch) · „Dokumente" – „Lade Pläne, Verträge und Bescheide hoch. Dokumente werden nach Kategorie sortiert und privat gespeichert."
- **App anpassen:** „Tab-Leiste anpassen" – „Wähle frei, welche 4 Bereiche unten in der Tab-Leiste erscheinen. Alle anderen sind über 'Mehr' erreichbar." · „Baumio Pro" – „Schaltet PDF-Export, Förderungs-Tracker, Steuer-Übersicht, Mängel, Angebotsvergleich und mehr frei. Monatliches Abo, jederzeit über die **Google-Play-Abo-Einstellungen** kündbar."

## A.37 Einstellungen (`SettingsView`) – exakte Struktur/Reihenfolge
Titel „Einstellungen", Untertitel „Profil, Datenschutz, Sprache und Account". Zeilen/Karten in dieser Reihenfolge:
1. **Profil** (Person-Icon): Untertitel = `<Anzeigename> · <E-Mail>` oder nur E-Mail; öffnet Profil-Editor (A.38). E-Mail-Quelle: Sitzungs-E-Mail, sonst eingegebene E-Mail, sonst „–".
2. **Sprache** – Untertitel „Deutsch" (nur Anzeige, keine Aktion).
3. **Darstellung** (Mond-Icon, „Dunkel, hell oder wie das Gerät") mit Segmentauswahl **Dunkel | Hell | System** (Default Dunkel; Schlüssel `appearanceMode`).
4. **Tab-Leiste anpassen** („Wähle, welche Bereiche unten erscheinen") – **nur im Handy-Layout**.
5. **Projektmitglieder:** Untertitel „Personen zum Projekt einladen" oder „N Mitglied"/„N Mitglieder"; **beim Öffnen werden die Mitglieder geladen**; roter Zähler-Badge mit Anzahl offener Einladungen (wenn > 0) → `MembersView` (A.42).
6. **Team-Übersicht** („Alle Mitglieder aller Projekte", `person.3`) – **nur Business**, lädt `loadAllTeamMembers` → `TeamOverviewView` (A.42).
7. **Hilfe & Handbuch** („Alle Funktionen auf einen Blick erklärt").
8. Abschnittstitel **Rechtliches**: „Datenschutzerklärung" (`baumio.eu/datenschutz`), „AGB" (`baumio.eu/agb`), „Impressum" (`baumio.eu/impressum`) – öffnen `https://www.baumio.eu/datenschutz|agb|impressum` im Browser (Zeile mit „extern öffnen"-Icon; A11y-Hinweis „Öffnet <Subtitle> im Browser").
9. Abschnittstitel **Daten & Benachrichtigungen**: „DSGVO-Export" („Alle deine Daten als Textdatei exportieren") → Teilen-Dialog (`exportDSGVOData`); „Benachrichtigungen aktivieren" („Erinnerungen für Termine, Mängel, Förderungen & Angebote") – **kein Schalter, sondern Button**: fordert die Berechtigung an, bei Ablehnung `notificationPermissionDenied = true` (+Flag `notificationsEnabled=false`) und es erscheint eine Karte „Benachrichtigungen blockiert" / „In den Systemeinstellungen für Baumio aktivieren" mit Button „Öffnen" (App-Einstellungen); bei Zusage `notificationsEnabled=true` und Erinnerungen werden geplant. **Ein Deaktivieren gibt es in der App nicht.** „Baumio bewerten" („Hilf uns mit einer App Store-Bewertung" → Android: „…mit einer Play-Store-Bewertung", In-App-Review-API `ReviewManager`).
10. Abschnittstitel **Konto**: „Abmelden" („Von diesem Gerät abmelden"; **ohne Rückfrage**); rote Karte „Konto löschen" („Konto und alle Daten unwiderruflich löschen") → `DeleteAccountSheet`.
- **In-App-Bewertungsanfrage:** `triggerReviewRequest`-Flag im ViewModel; die Review-API wird zusätzlich manuell über die Einstellungszeile ausgelöst.

## A.38 Profil-Editor und Konto-Löschen-Sheet
- **Profil bearbeiten** (Titel „Profil bearbeiten"): Abschnitt „Anzeigename" (Feld „Dein Name"), Abschnitt „E-Mail" (nur Anzeige), Hinweis „Der Anzeigename wird nur auf diesem Gerät gespeichert. Die E-Mail-Adresse kannst du über die Web-App ändern." „Speichern" trimmt und speichert unter `baumio.displayName` (lokal; **wird nicht in Supabase gespeichert**).
- **Konto löschen** (Titel „Konto löschen", nicht wegwischbar während Löschen): Warn-Icon, „Konto endgültig löschen?", „Alle Projekte, Kosten, Mängel, Fotos, Dokumente und dein Profil werden unwiderruflich gelöscht. Das kann nicht rückgängig gemacht werden.", „Ein laufendes Abo musst du separat kündigen, falls es nicht über Stripe/Web läuft (z. B. in den **Google-Play-Einstellungen unter „Abos“**).", Link-Button „**Google-Play-Abos verwalten**", Feld mit Beschriftung „Tippe zur Bestätigung LÖSCHEN ein" (Platzhalter „LÖSCHEN", Großschreibung, keine Autokorrektur; **Vergleich getrimmt + uppercased == „LÖSCHEN"**), Fehlertext (warning), roter Button „Konto endgültig löschen" („Wird gelöscht …" + Spinner; deaktiviert bis bestätigt/während Löschen), „Abbrechen". Erfolg: `deleteAccount()` (A.6) → App fällt zurück auf Onboarding/Auth mit Info „Dein Konto wurde gelöscht.".

## A.39 Layout-Bausteine (`ScreenScaffold`, `ListScreen`, `AdaptiveGrid`, `BrandHeader`, …)
- **`ScreenScaffold`:** vertikal scrollbarer Inhalt, Abstand 18 dp zwischen Blöcken, Innenabstand 20 dp; erster Block = `SectionHeader(title, subtitle)`; optional Pull-to-Refresh (nur Dashboard übergibt `onRefresh` – andere Listen haben **kein** Pull-to-Refresh; Android: überall erlauben ist unschädlich, Pflicht nur Dashboard). `ListScreen` = Scaffold mit Pflicht-Untertitel. `AdaptiveGrid(minimum)`: adaptives Raster, Zellenbreite ≥ `minimum`, 14 dp Abstand.
- **`BrandHeader`:** kompakt = Logo-Mark (48 dp, 8-dp-Ecken) + „Baumio" (titel2 fett) + „KOORDINATOR" (caption fett, sekundär); nicht kompakt = breites Logo (`BaumioLogoWide`, max. 420 dp). A11y-Label „Baumio, regelt deine Baustelle". **Assets** `BaumioLogoMark`, `BaumioLogoWide`, App-Icon: aus `Baumio./Assets.xcassets` in Android-Ressourcen übernehmen (Adaptive Icon).
- **`ItemLine`:** Icon (28 dp, getönt) + Titel (headline) + Untertitel (footnote, sekundär); kombinierte A11y. **`EditIconButton`:** Stift-Icon 44 dp. **`SettingsRow`:** Karte mit `ItemLine`. **`StarRating`:** A.32.

> **KORREKTUR zu 3.4 (Aufgaben-Priorität):** Die App **schreibt** `project_todos.priority` als **`high` | `normal` | `low`** (UI Hoch/Normal/Niedrig). Beim Lesen gilt: `high`→Hoch, `low`→Niedrig, **alles andere (inkl. `normal` und `medium`)**→Mittel/Normal. Android schreibt `normal`, liest tolerant.

## A.40 Universelles Erfassungs-/Bearbeitungsformular (`QuickAddView`) – alle Felder je Typ
Ein Formular-Sheet für 10 Typen (Neu: Titel = `kind.title`; Bearbeiten: Titel **„Bearbeiten"**). Abschnitt oben trägt den Typ-Titel, dann Felder, dann Abschnitt **„Projekt"** (Name des gewählten Projekts) bzw. Warntext „Bitte zuerst ein Projekt anlegen oder auswählen.", dann Fehlerabschnitt (Warnfarbe). Toolbar „Abbrechen"/„Speichern" (Beschriftung „Speichert" während Arbeit; **deaktiviert wenn Pflichttext leer, während Speichern oder ohne Projekt**). **Pflichttext** = Haupttextfeld getrimmt nicht leer; **nur bei Firma** genügt alternativ „Firmenname". Nach Erfolg schließt das Sheet; bei Fehler bleibt es offen, Fehlertext im Formular. Das Haupttextfeld hat je Typ den Platzhalter: Firma „Ansprechpartner (optional)", Termin „Termintitel", Bautagebuch „Erledigte Arbeiten", Aufgabe „Aufgabentitel", Material „Materialname", Kosten „Kostenposition", Angebot „Angebotstitel", Mangel „Beschreibung des Mangels", Zeit „Tätigkeit", Prüfpunkt „Prüfpunkt (z. B. Fenster dicht)", Förderung „Förderprogramm (z. B. KfW 261)". **Notizfeld** („Notizen", 3–6 Zeilen) erscheint bei allen Typen **außer** Aufgabe, Mangel, Bautagebuch.

**Firma** (`trade`): Haupttext = Ansprechpartner (`name`); Dropdown „Gewerksart" (Eintrag „Gewerksart wählen …" = leer + lange Liste A.9), „Firmenname", „Adresse", „Telefon" (Telefon-Tastatur), „E-Mail" (E-Mail-Tastatur, keine Autokorrektur/Großschreibung), „Budget (€)" (Dezimal). Speichern: `name = Ansprechpartner.isEmpty ? Firmenname : Ansprechpartner`, `company = Firmenname`, Gewerk, Adresse, Telefon, E-Mail, Budget (Komma→Punkt, sonst 0), Notizen → `createTrade/updateTrade` (Kontakte → `#CONTACT`).

**Termin** (`appointment`): „Datum" (Default heute), Stepper „Dauer: N Tag/Tage" (**1–365**), Schalter „Ganztägig" (Default an; bei Bearbeiten = `startTime == nil`), bei aus: „Startzeit" (Default **09:00**), „Endzeit" (Default **10:00**); Dropdown „Status": **Geplant, Bestätigt, Abgeschlossen, Abgesagt** (Rohwerte `geplant|bestaetigt|abgeschlossen|abgesagt`; Default `geplant`); Dropdown „Abhängt von" (nur sichtbar wenn Termine existieren; „Keine Abhängigkeit" + alle Termine **außer dem bearbeiteten**). **Validierung:** nicht ganztägig und `Endzeit <= Startzeit` ⇒ Fehler „Die Endzeit muss nach der Startzeit liegen." (kein Speichern). Speichern: `createAppointment/updateAppointment(title, date, notes, startTime|nil, endTime|nil, status, dependsOn, durationDays)`; Update mit Kaskade (20.3).

**Bautagebuch** (`diary`): Haupttext = „Erledigte Arbeiten" (→ `notes`), „Datum", Dropdown „Wetter" mit **genau 5 Optionen**: Sonnig, Bewölkt, Regnerisch, Schnee, Sturm (Rohwerte klein); „Temperatur (°C)" (Dezimaltastatur, **geparst als Int**: „12,5" ⇒ `null`), „Anwesende Handwerker, kommagetrennt" (Freitext, wird beim Speichern an Kommas getrennt/getrimmt). **Foto** (Kamera/„Foto wählen", Vorschau max. 180 dp hoch, Papierkorb zum Verwerfen) – wird **nach** dem Anlegen hochgeladen. **Wetter-Autofill** (nur Neu, nur wenn Wetter leer): beim Öffnen Standort+Open-Meteo (A.0), setzt Wetter und – falls leer – Temperatur. Beim **Bearbeiten**: Wetter-Dropdown mit Rohwert des Eintrags (bei „leicht bewölkt"/„nebelig" bleibt der Wert erhalten, ist aber kein Dropdown-Eintrag – Android: aktuellen Wert zusätzlich als Option anzeigen). Beim Bearbeiten wird `temperature` **nicht** vorbelegt (leer ⇒ `null` überschreibt! Android: Vorbelegung nicht möglich, da die DB-Spalte beim Laden nicht gelesen wird – **`temperature` zusätzlich mitlesen und vorbelegen**, sonst geht der Wert beim Bearbeiten verloren). Speichern: Default Wetter `bewölkt`.

**Aufgabe** (`task`): Haupttext = Titel; Dropdown „Priorität" (**Hoch=`high`, Normal=`normal` (Default), Niedrig=`low`**); „Fällig am" (Default heute); Foto (wie oben, nur Neu).

**Material** (`material`): „Menge" (Dezimal; leer ⇒ **1**), „Einheit" (leer ⇒ „Stück"), „Lieferant", „Artikelnummer", „Preis/Einheit (€)" (→ `price_estimated`), „Produktlink (optional)" (URL-Tastatur), Dropdown „Status" (Geplant|Bestellt|Geliefert|Verbaut|Retour; Default `geplant`), „Bestellt am" (Default heute), „Lieferung erwartet" (Default heute). **`order_date`/`delivery_date` werden nur beim Anlegen und nur gesendet, wenn Status ≠ `geplant`**; beim Bearbeiten werden Daten **nicht** geschrieben. Förder-Verknüpfung (s. u.).

**Kosten** (`cost`): „Betrag brutto (€)" (→ `amount`), Dropdown „Kategorie" (Lohn|Material|Nebenkosten|Planung|Förderung|Sonstiges → `lohn|material|nebenkosten|planung|foerderung|sonstiges`; Default `sonstiges`), Dropdown „Status" (**Offen, Beauftragt, Bezahlt, Storniert** – kein „Abgelehnt"; Default `offen`; ein Altwert `geplant` wird zu `offen`), „Rechnungsnummer (optional)", bei Kategorie **Material** zusätzlich „Lieferant (optional)" (nur dann sichtbar, wird aber immer mitgesendet), Dropdown „Firma (optional)" (nur wenn Firmen existieren; „Keine Zuordnung" + Firma bzw. Firmenname → `#FUND trade=`), Schalter **„Als Handwerkerrechnung erfassen"**. Nur bei **an**: „Rechnungsdatum", „Fällig am", „Arbeitskosten (€)", „Maschinenkosten (€)", „Fahrtkosten (€)", Live-Hinweis „Materialanteil (nicht §35a): <max(Betrag − Arbeit − Maschine − Fahrt, 0)>" (nur wenn Betrag > 0), „Gewährleistung bis", „Bezahlt am" (Datumsfelder Default heute). **Bei aus werden `invoice_date`, `due_date`, `warranty_end`, `payment_date` auf `null` und die drei Anteile auf `null` gesetzt (überschreibt beim Bearbeiten!).** Foto (nur Neu). Speichern: `createCost/updateCost(...)` (Limit-Prüfung nur beim Anlegen).

**Angebot** (`offer`): „Ausschreibung / Vergleichsgruppe (optional)" + Tipp „Tipp: Gleiche Ausschreibungsbezeichnung bei mehreren Firmen → automatischer Preisvergleich in der Übersicht.", „Anbieter" (→ `company`), „Betrag (€)", „Gültig bis" (**Default heute + 30 Tage**, nur Neu; beim Bearbeiten = vorhandener Wert oder heute), Dropdown „Status": **Geplant, Angefragt, Erhalten, Angenommen, Abgelehnt** (Rohwerte = Anzeigewerte, **Default „Erhalten"**). Haupttext = Angebotstitel. Speichern: `createOffer(title, company: Anbieter, amount, validUntil, status, notes, funding, scope)` bzw. `updateOffer(...)` und danach, **falls der Status vom ursprünglichen abweicht**, `updateOfferStatus`. (Beim Bearbeiten wird `title` mit Anbieter vorbelegt, wenn Titel leer.)

**Mangel** (`defect`): Haupttext = Beschreibung (`title` im Formular = **gesamte** Beschreibung inkl. Zeilenumbrüche); **Foto** (Kamera/wählen; Vorschau; nur Neu); Dropdown „Schadensgrad": **Geringfügig, Mäßig (Default), Deutlich, Sehr stark** (Rohwerte `geringfügig|mäßig|deutlich|sehr stark`); Dropdown „Wichtigkeit": **Unwichtig, Eher unwichtig, Wichtig (Default), Sehr wichtig** (`unwichtig|eher unwichtig|wichtig|sehr wichtig`); Dropdown „Status": Offen, Gemeldet (**Default im Formular „gemeldet"**; Schnell-Mangel-Karte nutzt `offen`), In Bearbeitung, Behoben; „Gewerk" = Dropdown „Kein Gewerk" + **Firmennamen** (`trade.name`, nicht Firma/Gewerksart!) wenn Firmen existieren, sonst Freitext „Gewerk (z. B. Elektriker)"; „Verantwortlicher" (Freitext); „Frist" (Default heute). **Grundriss-Positionswahl** (nur wenn Grundrisse existieren): Beschriftung „Position auf Grundriss (optional)", bei gesetztem Pin Button „Entfernen" (löscht `pinX/pinY`); bei > 1 Grundriss Dropdown „Stockwerk" („Bitte wählen" + Labels); Bild-Fläche (Höhe 160 dp, Tablet 260 dp, `scaledToFill`), Hinweis „Antippen um Position zu markieren" (bis ein Pin gesetzt ist); **Antippen setzt Pin** (x,y auf 0…1 geklemmt) als roter Kreis (18 dp, Schatten); ist noch kein Stockwerk gewählt, wird der **erste** Grundriss gesetzt. Beim Öffnen ohne Auswahl wird automatisch der erste Grundriss gewählt und dessen Bild geladen.

**Zeit** (`timeLog`): Haupttext = „Tätigkeit"; Dropdown „Kategorie" (Planung, Software, Vor-Ort-Termin, Behörde, Handwerk, Sonstiges; Default **Planung**); „Datum"; Auswahl **Stunden 0–24 („N Std")** und **Minuten 0–59 („N Min")**; Validierung: Gesamtminuten = 0 ⇒ Fehler „Bitte gib eine Dauer größer als 0 an." (auch beim Bearbeiten). Vorbelegung durch Stoppuhr (A.14).

**Prüfpunkt** (`handover`): Haupttext = Prüfpunkt, „Raum (optional)" (→ `room`), „Gewerk (optional)" (Freitext → `trade_type`; bestimmt die **Gruppe** in A.15), „Notizen". Neu: Status `offen`.

**Förderung** (`funding`) existiert im Enum als Typ, wird in der UI aber über den Förder-Editor (A.30) bedient; der QuickAdd-Zweig (Haupttext = Name, `secondary` = Anbieter, Betrag, Datum = Antragsfrist) ist nur ein Fallback und kann in Android entfallen.

**Förder-Verknüpfung (Kosten, Material, Angebot):** nur sichtbar, wenn Förderungen existieren: Schalter **„Förderfähige Kosten"** (an ⇒ erste Förderung vorausgewählt) + Dropdown „Förderprogramm" (Förder-Namen).
**Fotos bei Neuanlage (Mangel, Bautagebuch, Kosten, Aufgabe):** Der Eintrag wird zuerst gespeichert, dann das Foto hochgeladen (JPEG ≤ 1600 px). Schlägt der Upload fehl: Toast „Der Eintrag wurde gespeichert, das Foto aber nicht: <Fehler>"; das Formular schließt trotzdem.
**Vorbelegung beim Bearbeiten:** Firma: `title=name, secondary=company, category=tradeType, unit=address, supplier=phone, articleNumber=email`; Material: Menge `quantity.formatted()`, Preis = Einzelpreis; Kosten: `amount = planned`; Mangel: `title = description`; Tagebuch: `title = notes`, `supplier = Firmen kommagetrennt`, Wetter = Rohwert; Prüfpunkt: `unit = tradeType`.
**Dezimaleingaben:** Feld akzeptiert nur Ziffern, Komma, Punkt (`decimalOnly`); Ganzzahlfelder nur Ziffern (`integerOnly`). Komma wird vor dem Parsen zu Punkt.

## A.41 Projekt-Editor (`ProjectEditorView`) – Titel „Projekt anlegen" / „Projekt bearbeiten"
- Abschnitt „Titelbild": Vorschau (160 dp, 8-dp-Ecken, `scaledToFill`) + Buttons „Kamera"/„Foto wählen"/Papierkorb. **Das Titelbild wird ausschließlich lokal gespeichert** (`<Dokumente>/project_cover_<projectId>.jpg`, JPEG ≤ 1600 px/Q 0.7) – **nicht** in Supabase, nicht geräteübergreifend. Speichern schreibt die Datei (bzw. löscht sie, wenn das Bild entfernt wurde). Neu: nach `createProject` wird das Bild für das **neu ausgewählte Projekt** gespeichert. (Korrektur zu A.24: `ProjectCoverImage` in der Projektliste zeigt dieses lokale Bild; ohne Datei nichts.)
- Abschnitt „Projekt": „Projektname", „Budget (€)", Dropdown „Status" (**Geplant, Aktiv, Abgeschlossen, Pausiert**; Default Geplant), „Startdatum" (Default heute), „Geplantes Ende" (Default heute + 180 Tage), „Beschreibung" (3–6 Zeilen).
- Abschnitt „Finanzierung": „Eigenkapital (€)", „Baudarlehen / Kredit (€)".
- Neu-Modus: Hinweis „Adresse und Objekt werden in der Web-App über die Tabelle objects verwaltet." (die Tabelle `objects` existiert im Web-Backend; Android ignoriert sie). Bearbeiten-Modus: roter Button „Projekt löschen" (Dialog „Projekt löschen?": „Das Projekt "<Name>" und alle zugehörigen Daten (Kosten, Mängel, Fotos, Dokumente) werden unwiderruflich gelöscht.").
- Speichern deaktiviert bei leerem Namen. **Anlegen-Besonderheit:** `createProject` sendet **kein** Eigenkapital/Kredit (Insert-Payload kennt die Felder nicht) – Eigenkapital/Kredit gehen beim **Neuanlegen** verloren, erst Bearbeiten speichert sie. Android: nach dem Anlegen automatisch `updateProject` mit Eigenkapital/Kredit nachschieben (bessere Variante, bleibt kompatibel). Beschreibung wird beim Update getrimmt gesendet; leer ⇒ `null`.
- Bearbeiten ist nur für Besitzer erreichbar (A.8).

## A.42 Projektmitglieder (`MembersView`) und Team-Übersicht
- **`MembersView`** (Titel „Projektmitglieder", Toolbar „Fertig"; lädt beim Öffnen `loadPendingInvites`): 
  1. Abschnitt **„Offene Einladungen für dich"** (nur wenn vorhanden): je Einladung Projektname (leer ⇒ „Projekt-Einladung"), Rolle (Anzeigename), Buttons **„Annehmen"** (grün → `acceptInvite`) und **„Ablehnen"** (rot/umrandet → `declineInvite`).
  2. Abschnitt **„Mitglieder einladen"**: Business-Zeile „Unbegrenzte Mitglieder (Business)" (Icon Gebäude, accent); Pro-Zeile „`<benutzt> von <max> Mitglieder genutzt (Pro)`" (rot/warning wenn voll) + „Limit erreicht". Ist das Pro-Limit erreicht: Block „Pro-Limit erreicht" / „Mit Business kannst du unbegrenzt Architekten, Bauleiter und Partner einladen." + Link „Auf Business upgraden" (→ Abo-Bereich). Sonst Formular: „E-Mail-Adresse" (E-Mail-Tastatur), Dropdown „Rolle" (**Leserecht** | **Vollzugriff**; Default Leserecht), Fehlertext (danger, klein), Button „Einladen" („Einladen …"; deaktiviert bei leerer E-Mail oder während Arbeit). (Für Nicht-Pro erscheint das Formular ebenfalls; Server-/ViewModel-Prüfung liefert dann „Projektmitglieder einladen ist ab Baumio Pro verfügbar.")
  3. Abschnitt **„Aktuell eingeladen"** (nur wenn Mitglieder): Zeile E-Mail + „<Rolle> · <Akzeptiert|Ausstehend>" (grün/warning) + Icon (Häkchen/Uhr); Wisch-Aktion **„Entfernen"** → `removeMember` (ohne Rückfrage).
  4. Hinweiskarte: „Eingeladene Personen erhalten Zugriff auf alle Daten des aktuell gewählten Projekts. Pro-Abo erforderlich."
  - Nach erfolgreicher Einladung: E-Mail leeren und **Teilen-Sheet** mit Text (Android: `ACTION_SEND`, `text/plain`): „Du wurdest zu „<Projektname>" auf Baumio eingeladen!\n\nSo startest du:\n1. Lade Baumio kostenlos im <Play Store>: https://baumio.eu/download\n2. Erstelle ein Konto mit genau dieser E-Mail: <E-Mail>\n3. Öffne Einstellungen → Projektmitglieder → Einladung annehmen\n\nFertig – du siehst dann das Projekt direkt in deiner Projektliste." (Projektname-Fallback „Baumio-Projekt"). Hinweis: Es wird **keine** E-Mail serverseitig versendet – der Einladende teilt den Text selbst.
  - Alle Mitglieder-Operationen laufen gegen `project_members` (3.19); Rollen-Anzeigenamen: `viewer`→„Leserecht", `editor`→„Vollzugriff".
- **`TeamOverviewView`** (Business, Titel „Team-Übersicht", „Fertig"): leer ⇒ „Noch keine Mitglieder" / „Lade Mitglieder in deine Projekte ein und sie erscheinen hier."; sonst je Projekt ein Abschnitt (Projektname aus dem Embed, sonst Projektliste, sonst „Projekt"; Abschnitte alphabetisch), Zeilen: E-Mail, Rolle, Badge **„Aktiv"** (accepted, grün) / **„Ausstehend"** (warning). Daten: `fetchAllMembersInvitedBy(userID)`.

## A.43 Finanzierungsübersicht (`FinanzierungsCard`, in Kosten)
Karte „Finanzierungsübersicht" (Icon Bank): bis zu drei gleich breite Kacheln (nur wenn Wert > 0): **„Eigenkapital"** (success), **„Baudarlehen"** (info), **„Förderungen"** (accent; = Σ `maxAmount` aller Förderungen – **Σ der förderfähigen Kosten, nicht der Förderbeträge**); Betrag oben (fett, einzeilig, skalierbar), Label klein darunter. Trenner; Zeilen: **„Gesamtfinanzierung"** (fett) = Eigenkapital + Kredit + Σ `maxAmount`; **„Geplante Kosten"** (= `plannedCosts` inkl. Material); dritte Zeile: Differenz = Gesamtfinanzierung − geplante Kosten; Label **„Finanzierungslücke"** (danger, Betrag als Absolutwert) wenn < 0, sonst **„Puffer"** (success). Sichtbar, wenn Eigenkapital > 0 oder Kredit > 0 oder mindestens eine Förderung existiert.

## A.44 Farb-/Format-Helfer
- `statusColor(WorkStatus)`: Geplant = secondaryText, Aktiv = accent, Erledigt = success, Blockiert = danger. `priorityColor(Priority)`: Niedrig = secondaryText, Mittel = warning, Hoch = danger (auch für Pin-Marker/Mangel-Badges).
- **Euro-Format** `euroString`: Locale `de_DE`, Währung EUR, **immer genau 2 Nachkommastellen** (z. B. „1.234,50 €"); Fallback „0,00 €". Durchgängig für alle Geldanzeigen verwenden.

> **KORREKTUR zu A.26:** Der Kommentar-Autor ist **immer die E-Mail** der Sitzung (`user.email`), **nicht** der Anzeigename; leer ⇒ `author = null`.

## A.45 UI-Komponenten (`BaumioComponents.swift`) – exakte Maße/Verhalten
- **`BaumioCard`:** Innenabstand 18 dp, volle Breite, Hintergrund `surface`, Radius 8 dp, **1-dp-Rand `border`**.
- **`PrimaryButton`:** volle Breite, Mindesthöhe 44 dp, Hintergrund `accent`, **Text/Icon immer schwarz**, Radius 8, Schrift „headline"; Icon Default „Pfeil nach rechts". **`SecondaryButton`:** wie oben, Hintergrund `elevatedSurface`, Text `primaryText`, 1-dp-Rand `border`; Icon Default „Chevron".
- **`FeatureRow`:** Icon (Häkchen-Kreis grün = enthalten; Minus-Kreis grau = nicht enthalten) + Text (primär bzw. sekundär) 15 sp; A11y „<Titel>, enthalten|nicht enthalten".
- **`PricingCard`:** Karte mit Titel (22 sp fett), Untertitel, Badge „Empfohlen" (wenn hervorgehoben), Preis (34 sp, rund, fett; accent wenn hervorgehoben, auf 80 % schrumpfbar), Feature-Liste, Button (hervorgehoben: Primär mit Krone, sonst Sekundär); Rahmen hervorgehoben **2 dp accent**, sonst 1 dp border.
- **`DashboardMetricCard`:** Kopfzeile Icon (getönt) + **Titel in GROSSBUCHSTABEN** (caption fett, sekundär), Wert (22 sp fett, getönt, auf 75 % schrumpfbar), Untertitel (footnote, sekundär).
- **`StatusBadge`:** Kapsel, Text caption fett in `color`, Hintergrund `color` 14 %, Rand `color` 35 % (1 dp), Padding 10/5 dp.
- **`EmptyStateView`:** zentriert: Icon (groß, accent), Titel (headline), Text (subheadline, zentriert, sekundär), Padding 24 dp. **`LoadingView`:** Spinner (accent) + Titel (Default „Wird geladen"), Mindesthöhe 180 dp. **`ErrorView`:** Karte mit Warn-Icon + Titel (danger), Meldung, Sekundärbutton „Erneut versuchen". **`SectionHeader`:** Titel (title2 fett) + optional Untertitel (subheadline, sekundär).
- **Fehler-Toast** (`errorToast`, an der Wurzel für `actionError`): unten, 24 dp Abstand, 20 dp seitlich, Kapsel-Rechteck Radius 14, Hintergrund **schwarz 88 %**, Rand **orange 35 %**, Warn-Icon orange, Text weiß (subheadline), „X"-Button; **Antippen schließt**, **automatisch nach 5 s**; Einblend-Animation von unten. Erscheint auch für Hinweis-„Fehler" wie Foto-Upload-Probleme.
- **Eingabefilter:** `decimalOnly` = nur Ziffern + **ein** Trenner (`,` oder `.`), Dezimaltastatur; `integerOnly` = nur Ziffern (Zifferntastatur). Beim Einfügen ungültiger Zeichen werden diese sofort entfernt.
- **App-Start:** Die App registriert zusätzlich einen MetricKit-Subscriber (iOS-spezifisch; Android: optional Crash-/ANR-Reporting über Play Console / `ApplicationExitInfo`).

## A.46 DSGVO-Export (Einstellungen → „DSGVO-Export") – exakter Aufbau
Textdatei (UTF-8), Zeilen in dieser Reihenfolge; Datumsformat jeweils lokal „abgekürzt" (`Date.formatted(.abbreviated)` → Android: `DateFormat.MEDIUM`), Beträge als Zahl + „€":
`Baumio – DSGVO-Datenexport` · `Erstellt: <jetzt>` · `E-Mail: <E-Mail>` · `Anzeigename: <Name oder –>` · Leerzeile; dann je Abschnitt Überschrift mit Anzahl und Zeilen mit `  • ` (zwei Leerzeichen + Aufzählungspunkt):
`PROJEKTE (n)`: `Name | Adresse | Budget: <x>€ | Status: <Status>` · `GEWERKE (n)`: `Name | Firma | Kosten: <x>€ | Budget: <x>€` · `TERMINE (n)`: `Titel | Datum | <N> Tg | Status` · `AUFGABEN (n)`: `[x| ] Titel | Prio: <Prio> | Fällig: <Datum>` · `KOSTEN (n)`: `Titel | Geplant: <x>€ | Bezahlt: <x>€ | Kat: <Kategorie>` · `MATERIALLISTE (n)`: `Name | <Menge> <Einheit> | <Preis>€ | <Status>` · `MÄNGEL (n)`: `Titel | Status | Prio: <Prio> | Frist: <Datum>` · `BAUTAGEBUCH (n Einträge)`: `Datum | Wetter | Erledigte Arbeiten` · `DOKUMENTE (n)`: `Titel | Kategorie | Datum` · `ZEITERFASSUNG (n Einträge)`: `Datum | Kategorie | <min> min | Titel` · `ÜBERGABE & ABNAHME (n Punkte)`: `[x| ] Punkt | Raum | Status` (weitere Abschnitte analog, falls im Quelltext nach der Übergabe folgend – Android: zusätzlich Angebote, Förderungen, Bewertungen ergänzen, da DSGVO-Auskunft Vollständigkeit verlangt). Dateiname z. B. `Baumio_DSGVO_<Datum>.txt`; Teilen per `ACTION_SEND`.

> **Ergänzung zu A.46 (verifiziert):** Nach „ÜBERGABE & ABNAHME" folgen exakt: `FÖRDERUNGEN (n)`: `Name | Anbieter | <geschätzte Erstattung als Euro> | Status` · `ANGEBOTE (n)`: `Titel | Anbieter | <Betrag Euro> | Status` · `BEWERTUNGEN (n)`: `Firma (Gewerk) | N/5 Sterne | Empfohlen|Nicht empfohlen` · `ABNAHMEN (n)`: `Gewerk | <Datum+Uhrzeit kurz> | „nicht unterzeichnet"` · `KOMMENTARE ZU MÄNGELN (n)`: `Mangeltitel | Autor | Datum+Uhrzeit | Text` (je Kommentar eine Zeile, Reihenfolge der Mängel) · Leerzeile · Schlusssatz: „Hinweis: Fotos, Dokumente und Unterschriften sind in diesem Export nicht enthalten (Dateien). Informationen zur Verarbeitung deiner Daten findest du in der Datenschutzerklärung unter baumio.eu/datenschutz." Abschnitte sind durch Leerzeilen getrennt; Dateiname `Baumio-DSGVO-Export-<epochSec>.txt`.

## A.47 Gantt-Zeitstrahl (`GanttChartView`) – exakte Zeichenlogik
- Leer: Text „Keine Termine für den Zeitstrahl vorhanden." (footnote, sekundär).
- **Sortierung:** nach `date` aufsteigend. `earliest` = kleinstes `date`; `latest` = größtes **Enddatum**, Enddatum = `date + max(durationDays,1)` Tage; `totalDays = max(1, Tage(earliest → latest))` (Tagesdifferenz auf Tagesbeginn).
- **Kopfzeile:** links `earliest` (abgekürzt), rechts `latest` (abgekürzt), caption fett, sekundär.
- **Zeile je Termin** (Abstand 12 dp): Titelzeile: Titel (subheadline fett, 1 Zeile) · Spacer · bei Abhängigkeit „→" (Pfeil, Farbe `arrowColor`) + Titel des Vorgängers (caption2, 1 Zeile, `arrowColor`) · „`<Datum abgekürzt> · <Dauer> Tg`" (caption2, sekundär). Darunter Balkenspur **18 dp hoch**: Hintergrund-Spur `elevatedSurface` (Druck: `#E5E7EB`), Radius 4; Balken: `x = offsetTage × unit`, `w = max(dauer × unit, 8 dp)`, `unit = Spurbreite / totalDays`, `offsetTage = Tage(earliest → date)`, Füllung = `statusColor(status)` (Geplant grau, Aktiv accent, Erledigt grün, Blockiert rot).
- **Abhängigkeitspfeile** (Overlay über allen Zeilen): für jeden Termin mit `dependsOn`, dessen Vorgänger **und** Termin gemessene Balkenrahmen haben: Linie von **rechter Kante der Vorgängerbalkenmitte** `(from.maxX, from.midY)` → 4 dp nach rechts → senkrecht zu `to.midY` → zur **linken Kante** `(to.minX, to.midY)`; Strichstärke 1,5 dp, Farbe `arrowColor` (App: `warning`; Druck: `#F59E0B`); Pfeilspitze: zwei 5×4-dp-Striche am Ziel (`(x−5, y−4) → (x, y) → (x−5, y+4)`). Android: Positionen per `onGloballyPositioned` relativ zum Container sammeln und in `Canvas` zeichnen.
- Druckvariante (`light=true`): Text schwarz/`#555555`, Spur `#E5E7EB`, Pfeil `#F59E0B`.
- **Bauzeitenplan-PDF** (`GanttPDFPage`): weiß, Innenrand 32, Breite **794** (A4 bei 96 dpi); Kopf: „Bauzeitenplan" (24 fett), Projektname (15, `#555555`), „Erstellt am <Datum lang> · Baumio" (11, `#888888`); Trenner; Gantt (Druckvariante). Datei `Bauzeitenplan.pdf`.

## A.48 PDF-Erzeugung und gemeinsame PDF-Bausteine
- **Seitenmodell (`PDFExporter`):** Inhalt wird in **794 pt Breite** gerendert (A4 bei 96 dpi), **Seitenhöhe 1123 pt**; ist der Inhalt höher als 1123, wird er in gleich hohe Scheiben zu je 1123 pt geschnitten (reiner Hartschnitt **ohne** Umbruchlogik, ohne Kopf-/Fußzeilen; Elemente können mitten durch geschnitten werden); ist er niedriger, ist die Seite so hoch wie der Inhalt (Einzelseite). Android: gesamten Inhalt in ein Bitmap/`Picture` rendern (Compose `GraphicsLayer`/`drawIntoCanvas`) und per `PdfDocument` in 1123-Scheiben schneiden – **oder** bessere Alternative: Zeilen/Blöcke seitenweise messen und vor einem Block umbrechen (keine abgeschnittenen Zeilen) – beides ist akzeptiert, Seitenmaß A4 (595×842 pt) wahlweise statt 794×1123.
- **`PDFHeader`:** Titel (24 fett), Projektname (15, `#555555`), „Erstellt am <Datum lang> · Baumio" (11, `#888888`).
- **`PDFBanner`:** Streifen `#1C3557`, Radius 6, Innenabstand 16×12: links Titel (20 heavy, weiß) + Untertitel (11, weiß 75 %), rechts Datum lang (11 semibold, weiß) + „Baumio App" (9, weiß 60 %).
- **`PDFSignatureSection`:** Überschrift „UNTERSCHRIFTEN" (10 fett, `#888888`); zwei gleich breite Boxen (Abstand 40): 52 dp Leerraum, 1-dp-Linie `#222222`, Label (10 semibold, `#333333`; Default **„Auftraggeber"** und **„Auftragnehmer / Bauleiter"**), „Ort, Datum, Unterschrift" (9, `#999999`).
- **Grundriss mit Pins (`FloorPlanPinOverlay`):** Inhaltsbreite **722**; Überschrift = Grundriss-Label in GROSSBUCHSTABEN (10 fett, `#888888`); Bild in voller Breite, **Höhe proportional** (`722 × h/w`; hier **ohne Beschnitt**, d. h. das PDF zeigt das Bild vollständig – die App-Leinwand füllt mit `scaledToFill`; relative Pin-Koordinaten werden im PDF auf das **ganze** Bild bezogen → bei nicht seitengleichen Leinwänden weicht die Pin-Position zwischen App und PDF ab; für Android: in der App-Leinwand ebenfalls `ContentScale.FillBounds`/Bildverhältnis der Leinwand setzen, damit beides deckungsgleich ist); **Pins:** roter Kreis `#E53935`, Ø 22, weißer 1,5-Rand, Nummer weiß 10 fett, zentriert auf `(x·722, y·Höhe)`; Rahmen `#DDDDDD` 1 dp, Radius 4. **Legende:** Tabelle mit Kopf (Hintergrund `#1C3557`, weiße 9-pt-Fettschrift) Spalten „Nr." (28), „Mangel" (336), „Gewerk" (150), „Status" (160); Zeilen 9 pt, abwechselnd `#F5F7FA`/weiß (gerade Nummern grau), einzeilig mit Auslassung, „–" bei leerem Gewerk/Status; Radius 4, Rand `#DDDDDD`.
- **`DefectsPDFPage` (Mängelprotokoll):** Rand 36; Banner „MÄNGELPROTOKOLL" / „Dokumentation festgestellter Mängel"; Projektinfozeile (Hintergrund `#F5F7FA`, Radius 6; Zellen „Projekt", ggf. „Anschrift" – **wird nie angezeigt, da keine Adresse gespeichert**, „Erstellt am"); Überschrift „FESTGESTELLTE MÄNGEL — N Pos." (10 fett, `#888888`) oder „Keine Mängel erfasst." ; **Mangelkarten** (Nr. = Position in der **ungefilterten Liste**, 1-basiert): Kopf (`#F0F4F8`) „Nr. <n>  ·  <Titel>" (11 semibold) + Prioritäts-Tag (**HOCH** `#EF4444`, **MITTEL** `#F59E0B`, **NIEDRIG** `#22C55E`; 9 fett, Hintergrund 15 %) + Status-Tag (grün wenn „Behoben", sonst rot); zwei Spalten mit Zeilen „Label: Wert" (9 pt): links Gewerk (– wenn leer), Schwere, Priorität; rechts Verantwortlich (–), „Frist bis" (abgekürzt), Wichtigkeit; Beschreibung (10 pt, `#333333`, bereinigt); zwei **leere Checkbox-Labels** „Fotodokumentation beigefügt" und „Kostenvoranschlag / Rechnung erhalten"; Rahmen `#DDDDDD`, Radius 6, 8 Abstand. Danach (falls vorhanden) „GRUNDRISSE MIT MARKIERUNGEN" + je Grundriss das Overlay (20 Abstand); dann **Notizfeld „ABSCHLIESSENDE BEMERKUNGEN"** (leere Linien/Box zum Handschreiben; Details `noteField` siehe A.49), Linie `#1C3557` und `PDFSignatureSection()`.
- **`HandoverPDFSignature`:** `{trade, signedAt, sig1: Bild?, sig2: Bild?}`.

## A.49 Weitere PDFs – exakter Aufbau
- **Übergabe-/Abnahmeprotokoll (`HandoverPDFPage`, Datei `Abnahmeprotokoll.pdf`)** – Rand 36, Breite 794, weiß:
  1. Banner „ABNAHMEPROTOKOLL" / „Übergabe & Abnahme".
  2. Projektinfozeile (`#F5F7FA`): „Projekt", (Anschrift – nie vorhanden), „Gepl. Fertigstellung" (= `plannedEndDate` abgekürzt, nur wenn Projekt übergeben).
  3. „VERTRAGSPARTNER" (10 fett, `#888888`): zwei **leere Ausfüllfelder** nebeneinander „Auftraggeber (Name / Firma)" und „Auftragnehmer / Bauleiter (Name / Firma)" (Label 9 fett `#555555`, 18 dp Leerraum, Linie `#CCCCCC` 0,5 dp, darunter „Name / Firma" 8 pt `#BBBBBB`); darunter zwei Ausfüllzeilen „Abnahmedatum" und „Ort der Abnahme" (14 dp Leerraum + Linie).
  4. **Statistik-Chips** (Wert 14 fett farbig + Label 9 pt `#555555`): „Prüfpunkte gesamt" (`#555555`), „Akzeptiert" (`#22C55E`), „Unter Vorbehalt" (`#3B82F6`), „Offen / Abgelehnt" (`#EF4444`; = gesamt − akzeptiert − vorbehalt). Danach 2-dp-Linie `#1C3557`.
  5. „PRÜFPUNKTE": **gruppiert nach RAUM** (nicht nach Gewerk!): Räume in Reihenfolge des ersten Auftretens, dann „Allgemein" für Punkte ohne Raum; Raumüberschrift GROSSBUCHSTABEN (10 fett, `#1C3557`); Zeile: Symbol „✓" grün `#22C55E` (wenn `isDone`) bzw. „○" `#BBBBBB`, Text (11 semibold) + Status-Chip rechts (Akzeptiert `#22C55E`, Unter Vorbehalt `#3B82F6`, Abgelehnt `#EF4444`, Offen `#F59E0B`; 9 pt, Hintergrund 15 %), Untertitel `"<Gewerk> · <Notizen>"` (9 pt, `#888888`), Trennlinie `#EEEEEE` 0,5 dp.
  6. Notizfeld „PROTOKOLLNOTIZEN" (Box `#F9F9F9`, Höhe 52, Rand `#DDDDDD` 0,5, Radius 4) und drei **leere Checkbox-Labels** (12×12-Kästchen `#AAAAAA`): „Keine Mängel festgestellt", „Mängel festgestellt (siehe Mängelprotokoll)", „Abnahme unter Vorbehalt".
  7. „DIGITALE ABNAHMEN" (nur wenn Signaturen vorhanden): je Abnahme Block (`#F9F9F9`, Rand `#DDDDDD` 0,5, Radius 4): Gewerk (11 semibold) + rechts „Unterzeichnet am <Datum lang + Uhrzeit kurz>" (9 pt, `#555555`); zwei Spalten (Abstand 40) mit Signaturbild (Höhe 52, `scaledToFit`) + Linie `#222222` + Label „Auftraggeber" / „Auftragnehmer / Bauleiter" (9 semibold). Danach 1-dp-Linie `#1C3557`. **Ist keine Signatur vorhanden**, erscheint stattdessen der leere `PDFSignatureSection`-Block.
- **§35a-PDF (`TaxPDFPage`, `35a-Steuerexport.pdf`)** – Rand 32, Breite 794: `PDFHeader` mit Titel **„§35a EStG – Handwerkerleistungen"**; Trenner; „Arbeitskosten (steuerlich absetzbar)" (14 fett); je Kostenposition Zeile Titel (12) ↔ `taxRelevantAmount` (12); Zeile „Summe Arbeitskosten" (13 semibold) ↔ Σ; Trenner; „Materialkosten (nicht §35a-relevant)" (13 fett, `#555555`); „Summe Materialkosten" ↔ Σ `planned` der Kosten mit Kategorie Material; Hinweis (10 pt, `#888888`): „Hinweis: Keine Steuerberatung. Nach §35a EStG sind i. d. R. Arbeits-, Fahrt- und Maschinenkosten (nicht Material) begünstigt. Bitte mit dem Steuerberater abstimmen."
- **Baubericht (`BauberichtPDFPage`, Datei `Baubericht_<Projektname mit _>_<Datum lang mit "." → "-">.pdf`)** – Rand 36, Breite 794:
  1. Banner „BAUBERICHT" / „Statusbericht · <Projektname>".
  2. Projektinfozeile: „Projekt", („Adresse" – nie), „Status", „Gepl. Fertigstellung".
  3. „KENNZAHLEN": Kacheln (`#F5F7FA`, Radius 6): „Fortschritt gesamt" (`overallProgress` %, `#1C3557`), „Aufgaben erledigt" (`progressTasks` %, `#22C55E`), „Budget verplant" (`min(Int(orderedCosts/Budget×100), 999)` %, **rot `#EF4444` wenn > 90**, sonst `#F59E0B`; 0 % wenn Budget ≤ 0), „Offene Mängel" (Anzahl, grün wenn 0 sonst rot), „Zeiterfassung" (`totalTrackedTimeText`, `#3B82F6`; immer vorhanden, da nie leer).
  4. „KOSTENÜBERSICHT": Tabelle mit Kopf (`#1C3557`, weiß 9 fett) „Kostenart | Geplant | Beauftragt | Bezahlt" (Zahlenspalten je 110 breit, rechtsbündig); **die ersten 10 Kostenpositionen** der Liste (Reihenfolge wie `model.costs`, **nicht** gefiltert; Zebra weiß/`#F5F7FA`, 10 pt); **Summenzeile „GESAMT"** (`#EEF2F7`, fett) mit Σ über **aktive** (nicht stornierte) Positionen; wenn Budget > 0: Zeile „Budget: <Budget>" links und rechts „Puffer: <Differenz>" (grün) bzw. „Überzug: <Betrag>" (rot) mit Differenz = Budget − Σ beauftragt. **Materialien fließen in dieser Tabelle nicht ein.**
  5. „OFFENE MÄNGEL (N)" (nur wenn vorhanden): **max. 8** Zeilen: Prioritätspunkt (rot/gelb/grün 8 dp), Titel (10 semibold), „`<Gewerk> · <Status>`" (9 pt), rechts „Frist: <Datum>"; Hintergrund `#FFF9F9`, Rand `#FFDDDD`.
  6. „OFFENE AUFGABEN (N)": **max. 8**: „○", Titel, Fälligkeit; Hintergrund `#F9F9F9`.
  7. „BAUTAGEBUCH – LETZTE EINTRÄGE": **max. 6** Einträge in Listenreihenfolge (neueste zuerst): Datum (9 semibold, `#1C3557`, 68 breit), Untertitel „Wetter · Firmen" (8 pt), Text = Arbeiten (max. 2 Zeilen), „N Foto(s)" (nur wenn `photosCount > 0` – im Client stets 0).
  8. Fuß: 1-dp-Linie `#1C3557`, links „Erstellt mit Baumio · baumio.eu", rechts „Stand: <Datum lang>" (9 pt, `#999999`). **Keine** Fotos, keine Termine/Gantt im Bericht.

## A.50 Teilen und Kamera
- **Teilen** (`ShareSheet`): System-Share-Dialog mit Datei-URL bzw. Text (Android: `Intent.ACTION_SEND` + `FileProvider`-URI mit `FLAG_GRANT_READ_URI_PERMISSION`, MIME `application/pdf`, `text/csv`, `application/json`, `text/plain`). `ShareableURL`/`ShareableText` sind nur Wrapper für Sheet-Präsentation.
- **Kamera** (`CameraCapturePicker`): Systemkamera, Originalbild als JPEG mit Qualität **0.85** an den Aufrufer (der danach wie überall auf ≤ 1600 px/Q 0.7 komprimiert); nur anbieten, wenn eine Kamera existiert (`PackageManager.FEATURE_CAMERA_ANY`); Abbruch schließt ohne Callback. EXIF-Rotation beachten.
- **Fotoauswahl:** Systemgalerie (`PickVisualMedia`, nur Bilder).

## A.51 Fehler-Logging nach Supabase (`error_logs`) und Demo-Modus
- **Tabelle `public.error_logs`** (Insert-only, auch anonym erlaubt): Felder `level` (`error|warn|info`), `context` (≤ 200), `message` (≤ 2000), `details` (≤ 10 000, optional), `user_id` (UUID oder null), `platform`, `app_version` (≤ 50, z. B. „1.4 (23)"), `url` (≤ 2000). **Android sendet `platform = "android"`**, `app_version = "<versionName> (<versionCode>)"`. `POST /rest/v1/error_logs`, Header `apikey`, `Authorization: Bearer <accessToken oder anonKey>`, `Prefer: return=minimal`.
- **Regeln:** fire-and-forget, wirft nie; **Deduplizierung** identischer `context|message` innerhalb 60 s; **Ratenlimit 20 Einträge/Minute** (Rest wartet, `retry` nach Ablauf); **Puffer max. 50** Einträge, bei Offline erneut versuchen sobald Netz zurück (Network-Callback), bei Server-Ablehnung verwerfen; `user_id` nur senden, wenn er zur aktuellen Sitzung passt (sonst `null`); schlägt der Insert mit Token fehl, **anonym mit anonKey wiederholen**.
- **Bereinigung** (`clean`) vor dem Senden mit diesen Regex-Ersetzungen in dieser Reihenfolge: E-Mail → `[email]`; `Bearer <token>` → `Bearer [token]`; JWT `eyJ…` → `[token]`; `(password|passwort|passwd|token|apikey|api_key|secret)<Trenner><Wert>` → Wert `[redacted]`; jede Zeichenfolge aus ≥ 40 Zeichen `[A-Za-z0-9_+/=-]` → `[token]`; anschließend trimmen und auf Limit kürzen. **URL-Bereinigung:** nur `https://<host>/<pfad>` ohne Query, UUIDs → `:id`, Storage-Pfade auf die ersten 4 Segmente gekürzt.
- **Was geloggt wird:** jeder Fehler des Service-Layers (HTTP-Fehler als `error`, Decode-Fehler, Netzfehler als `warn`), `device.over_limit` (info), Konto-Löschfehler, MetricKit-Crashes/Hangs. **Nicht** loggen: Abbrüche (`CancellationException`), Offline-/Verbindungsfehler (UnknownHost etc.), `unauthorized`, `missingSession`, `missingProject`, `emailConfirmationRequired`, `notConfigured`; Auth-Fehler 400/422/429 an `/auth/*` sind keine App-Fehler. Kontext-Schema: `rest.<tabelle>.<methode>`, `rpc.<name>`, `storage.<upload|read|delete>.<bucket>`, `auth.<…>`, `account.delete`.
- **Demo-Modus** (kein Supabase-Key): alle Datenlisten **leer** (Demodaten sind in der Praxis leere Listen), kein Netzwerkzugriff; Login/Registrierung/Social-Login lassen sofort ein; Löschen/Anlegen findet nur im Speicher statt bzw. scheitert an `canUpload`/Supabase-Fehlern („Supabase ist noch nicht konfiguriert."). Die Preis-Konstanten stammen aus `DemoData.pricingPlans`: Plan **„Starter"** (0 €, „Für den Einstieg mit einem Projekt.", Button „Kostenlos starten"), **„Pro"** (Preis/Texte aus Billing, `planType = pro`, hervorgehoben, Button „14 Tage kostenlos testen"), **„Business"** (24,99 € / Monat, „Für Vermieter & Gewerbetreibende mit Teams und mehreren Objekten.", Button „Kontakt aufnehmen" mit Umschlag-Icon, Aktion = Web-Link zur Kontaktseite `baumio.eu`; wird in der App-Preisseite **nicht** angezeigt, Korrektur zu 9.7: Free-Plan heißt **„Starter"**, nicht „Kostenlos"). Anzeige-Details der Starter-Features: 1 Projekt · Bis zu 5 Firmen · Termine & Zeitstrahl · Bautagebuch & Materialliste · Dokumente hochladen · (nicht enthalten) Mängel-Matrix · KfW Fördertracker · §35a EStG Export.
