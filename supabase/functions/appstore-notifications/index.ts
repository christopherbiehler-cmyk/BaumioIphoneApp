// Supabase Edge Function: App Store Server Notifications V2
//
// Apple ruft diese URL bei Abo-Ereignissen (Kauf, Verlängerung, Ablauf, Erstattung …) auf.
// Die signierte Nutzlast wird gegen Apples Zertifikatskette geprüft (gefälschte Aufrufe werden mit 400 abgelehnt).
// Zuordnung über appAccountToken (= Supabase-User-ID). Plan-Logik: ../_shared/apple.ts
//
// Deploy:  supabase functions deploy appstore-notifications --no-verify-jwt
// URL dann in App Store Connect (App-Informationen → App-Store-Server-Benachrichtigungen) als
// „Production Server URL“ und „Sandbox Server URL“ eintragen:
//   https://<projekt>.supabase.co/functions/v1/appstore-notifications

import { applyTransaction, verifyNotification, verifyTransaction } from "../_shared/apple.ts"

const FREE_TYPES = ["REFUND", "REVOKE"]

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return new Response("Method Not Allowed", { status: 405 })

  try {
    const signedPayload: string | undefined = (await req.json())?.signedPayload
    if (!signedPayload) return new Response("Missing signedPayload", { status: 400 })

    const notification = await verifyNotification(signedPayload)
    const signedTransaction = notification.data?.signedTransactionInfo
    // Tests und manche Ereignisse enthalten keine Transaktion – einfach bestätigen.
    if (!signedTransaction) return new Response("OK (keine Transaktion)", { status: 200 })

    const tx = await verifyTransaction(signedTransaction)
    const result = await applyTransaction(tx, null, FREE_TYPES.includes(notification.notificationType ?? ""))
    return new Response(JSON.stringify(result), { status: 200, headers: { "Content-Type": "application/json" } })
  } catch (error) {
    const message = (error as Error).message ?? ""
    console.error("appstore-notifications:", message)
    // Ungültige Signatur → 400 (Apple wiederholt nicht sinnlos), sonst 500, damit Apple erneut zustellt.
    const invalid = message.includes("ungültig")
    return new Response(invalid ? "Bad Request" : "Server Error", { status: invalid ? 400 : 500 })
  }
})
