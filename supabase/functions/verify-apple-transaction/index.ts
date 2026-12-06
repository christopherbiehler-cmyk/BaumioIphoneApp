// Supabase Edge Function: verify-apple-transaction
//
// Die iOS-App ruft sie nach Kauf, bei „Käufe wiederherstellen“ und bei Verlängerungen auf (mit Nutzer-JWT):
//   POST { "signedTransaction": "<JWS aus StoreKit 2>" }
// Die Signatur wird gegen Apples Zertifikatskette geprüft, die Transaktion muss per appAccountToken zum
// angemeldeten Konto gehören. Erst dann wird profiles.plan gesetzt.
//
// Deploy:  supabase functions deploy verify-apple-transaction   (mit JWT-Prüfung, Standard)
// Secrets: siehe _shared/apple.ts

import { HttpError, SUPABASE_URL, applyTransaction, verifyTransaction } from "../_shared/apple.ts"

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } })

async function authUserId(req: Request): Promise<string | null> {
  const auth = req.headers.get("Authorization") ?? ""
  if (!auth.toLowerCase().startsWith("bearer ")) return null
  const res = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { Authorization: auth, apikey: Deno.env.get("SUPABASE_ANON_KEY") ?? "" },
  })
  if (!res.ok) return null
  const user = await res.json()
  return typeof user?.id === "string" ? user.id.toLowerCase() : null
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" })
  const userId = await authUserId(req)
  if (!userId) return json(401, { error: "unauthorized" })

  let jws = ""
  try {
    jws = String((await req.json())?.signedTransaction ?? "")
  } catch {
    return json(400, { error: "bad_request" })
  }
  if (jws.split(".").length !== 3 || jws.length > 20_000) return json(400, { error: "bad_transaction" })

  try {
    const tx = await verifyTransaction(jws)
    return json(200, await applyTransaction(tx, userId))
  } catch (e) {
    if (e instanceof HttpError) return json(e.status, { error: e.code })
    console.error("verify-apple-transaction:", (e as Error).message)
    // Ungültige Signatur → 400, Konfigurationsfehler → 500
    return json((e as Error).message.startsWith("Transaktion ungültig") ? 400 : 500, { error: "verification_failed" })
  }
})
