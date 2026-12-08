// Gemeinsamer Code für verify-apple-transaction (Aufruf aus der App) und appstore-notifications (Apple → Server).
//
// Sicherheit: Jede signierte Nutzlast (JWS) wird mit der offiziellen Bibliothek von Apple gegen die
// Zertifikatskette (Apple Root CA) geprüft. Ungeprüfte Daten setzen nie profiles.plan.
//
// Secrets (supabase secrets set …):
//   APPLE_ROOT_CERTS_B64   Apple-Root-Zertifikate (DER) als Base64, mehrere durch Komma getrennt.
//                          "Apple Root CA - G3" (und optional G2) von https://www.apple.com/certificateauthority/
//   APPLE_BUNDLE_ID        Bundle-ID der iOS-App (Xcode → Target → Signing & Capabilities)
//   APPLE_APP_ID           numerische Apple-ID der App (App Store Connect → App-Informationen); nur für Production nötig
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY   (von Supabase automatisch gesetzt)

import { Environment, SignedDataVerifier } from "npm:@apple/app-store-server-library@1.5.0"
import { Buffer } from "node:buffer"

export const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
export const PRODUCT_ID = Deno.env.get("APPLE_PRODUCT_ID") ?? "de.baumio.pro.monthly.3"
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/** Kulanzfrist nach Ablauf, damit eine verspätete Verlängerung kein Premium kostet. */
const GRACE_MS = 3 * 86_400_000

export interface Tx {
  appAccountToken?: string
  productId?: string
  expiresDate?: number
  revocationDate?: number
  environment?: string
}

function verifiers(): SignedDataVerifier[] {
  const certs = (Deno.env.get("APPLE_ROOT_CERTS_B64") ?? "").split(",").map((c) => c.trim()).filter(Boolean).map((c) => Buffer.from(c, "base64"))
  const bundleId = Deno.env.get("APPLE_BUNDLE_ID") ?? ""
  const appId = Number(Deno.env.get("APPLE_APP_ID") ?? "")
  if (certs.length === 0 || !bundleId) throw new Error("APPLE_ROOT_CERTS_B64 oder APPLE_BUNDLE_ID fehlt")
  const list: SignedDataVerifier[] = []
  if (appId) list.push(new SignedDataVerifier(certs, true, Environment.PRODUCTION, bundleId, appId))
  list.push(new SignedDataVerifier(certs, true, Environment.SANDBOX, bundleId))
  return list
}

/** Prüft und dekodiert eine signierte Transaktion; probiert Production, dann Sandbox (TestFlight/Review). */
export async function verifyTransaction(jws: string): Promise<Tx> {
  let last: unknown
  for (const v of verifiers()) {
    try {
      return (await v.verifyAndDecodeTransaction(jws)) as Tx
    } catch (e) {
      last = e
    }
  }
  throw new Error(`Transaktion ungültig: ${(last as Error)?.message ?? last}`)
}

/** Prüft und dekodiert eine App-Store-Server-Benachrichtigung V2. */
export async function verifyNotification(signedPayload: string): Promise<{ notificationType?: string; subtype?: string; data?: { signedTransactionInfo?: string } }> {
  let last: unknown
  for (const v of verifiers()) {
    try {
      return (await v.verifyAndDecodeNotification(signedPayload)) as never
    } catch (e) {
      last = e
    }
  }
  throw new Error(`Benachrichtigung ungültig: ${(last as Error)?.message ?? last}`)
}

// ── Supabase (Service Role) ──

const dbHeaders = { apikey: SERVICE_ROLE, Authorization: `Bearer ${SERVICE_ROLE}`, "Content-Type": "application/json" }

interface ProfileRow {
  plan?: string | null
  stripe_subscription_id?: string | null
  subscription_status?: string | null
  stripe_lifetime?: boolean | null
  premium_source?: string | null
}

async function currentProfile(userId: string): Promise<ProfileRow | null> {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/profiles?id=eq.${userId}&select=plan,stripe_subscription_id,subscription_status,stripe_lifetime,premium_source`, { headers: dbHeaders })
  if (!res.ok) throw new Error(`profiles lesen: HTTP ${res.status}`)
  return (await res.json())?.[0] ?? null
}

function hasOtherProSource(p: ProfileRow): boolean {
  if (p.stripe_lifetime) return true
  const status = (p.subscription_status ?? "").toLowerCase()
  return !!p.stripe_subscription_id && ["active", "trialing", "past_due"].includes(status)
}

async function patchProfile(userId: string, fields: Record<string, unknown>) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/profiles?id=eq.${userId}`, {
    method: "PATCH",
    headers: { ...dbHeaders, Prefer: "return=minimal" },
    body: JSON.stringify({ ...fields, updated_at: new Date().toISOString() }),
  })
  if (!res.ok) throw new Error(`profiles schreiben: HTTP ${res.status}`)
}

/**
 * Wendet eine geprüfte Transaktion auf das Profil an.
 *  - [expectedUserId] gesetzt (Aufruf aus der App): appAccountToken muss genau diesem Konto entsprechen.
 *  - Ohne appAccountToken ist keine Zuordnung möglich → wird ignoriert (alte Käufe; die App gilt lokal weiter).
 *  - business, Stripe/Lifetime und Geschenke (Pro ohne Store-Quelle) werden nie angefasst.
 *  - Pro: premium_source = 'apple', premium_until = Ablauf + 3 Tage. Entzug nur, wenn das Pro aus Apple stammt.
 *  - [forceFree]: Erstattung/Widerruf laut Benachrichtigung.
 */
export async function applyTransaction(tx: Tx, expectedUserId: string | null, forceFree = false): Promise<Record<string, unknown>> {
  if (tx.productId !== PRODUCT_ID) return { ignored: "other_product" }
  const token = tx.appAccountToken?.toLowerCase()
  if (!token || !UUID_RE.test(token)) return { ignored: "no_account_token" }
  if (expectedUserId && token !== expectedUserId.toLowerCase()) throw new HttpError(403, "wrong_account")

  const profile = await currentProfile(token)
  if (profile === null) return { ignored: "no_profile" }
  const plan = profile.plan ?? "free"
  if (plan === "business") return { ignored: "business" }
  if (hasOtherProSource(profile)) return { ignored: "other_pro_source" }

  const until = tx.expiresDate ? tx.expiresDate + GRACE_MS : null
  const active = !forceFree && !tx.revocationDate && until !== null && until > Date.now()

  if (active) {
    if (plan === "pro" && profile.premium_source !== "apple") return { ignored: "gift", plan } // Geschenk bleibt
    await patchProfile(token, { plan: "pro", premium_source: "apple", premium_until: new Date(until!).toISOString() })
    return { userId: token, plan: "pro" }
  }
  if (plan === "pro" && profile.premium_source === "apple") {
    await patchProfile(token, { plan: "free", premium_source: null, premium_until: null })
    return { userId: token, plan: "free" }
  }
  return { ignored: "not_apple_pro", plan }
}

export class HttpError extends Error {
  constructor(public status: number, public code: string) {
    super(code)
  }
}
