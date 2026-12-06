-- Baumio: Quelle und Ablauf des Store-Premiums (nur additiv, nichts Zerstörendes)
-- Einspielen im Supabase SQL-Editor. Reihenfolge: ERST diese Datei, DANN die Edge Functions deployen,
-- DANN die Apps/Web ausliefern.

-- 1) Neue Spalten. NULL = Pro aus Stripe, Lifetime oder manuell geschenkt (wird von Store-Ereignissen nie angefasst).
alter table public.profiles add column if not exists premium_source text;
alter table public.profiles add column if not exists premium_until timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'profiles_premium_source_check') then
    alter table public.profiles
      add constraint profiles_premium_source_check check (premium_source is null or premium_source in ('apple', 'play'));
  end if;
end $$;

-- 2) Clients dürfen Quelle und Ablauf nicht selbst setzen (wie plan und die Stripe-Spalten).
create or replace function public.guard_profiles_billing()
returns trigger
language plpgsql
set search_path to ''
as $function$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      new.plan := 'free';
      new.stripe_customer_id := null;
      new.stripe_subscription_id := null;
      new.subscription_status := 'inactive';
      new.trial_ends_at := null;
      new.stripe_lifetime := false;
      new.premium_source := null;
      new.premium_until := null;
    else
      new.plan := old.plan;
      new.stripe_customer_id := old.stripe_customer_id;
      new.stripe_subscription_id := old.stripe_subscription_id;
      new.subscription_status := old.subscription_status;
      new.trial_ends_at := old.trial_ends_at;
      new.stripe_lifetime := old.stripe_lifetime;
      new.premium_source := old.premium_source;
      new.premium_until := old.premium_until;
    end if;
  end if;
  return new;
end;
$function$;

-- 3) Ablauf ohne Server-Benachrichtigungen: Store-Premium endet nach premium_until (Ablauf + 3 Tage Kulanz).
--    Geschenke (premium_source is null) und Stripe bleiben unberührt.
create or replace function public.expire_store_premium()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare n integer;
begin
  update public.profiles
     set plan = 'free', premium_source = null, premium_until = null, updated_at = now()
   where premium_source in ('apple', 'play')
     and premium_until is not null
     and premium_until < now()
     and plan = 'pro'
     and coalesce(stripe_lifetime, false) = false;
  get diagnostics n = row_count;
  return n;
end;
$function$;

revoke all on function public.expire_store_premium() from public, anon, authenticated;

-- 4) Täglicher Lauf (nur wenn die Erweiterung pg_cron aktiv ist; sonst Zeile weglassen oder manuell ausführen):
-- select cron.schedule('expire-store-premium', '17 3 * * *', $$select public.expire_store_premium()$$);
