-- Alle Spalten von public.materials, die die iOS-App abfragt (idempotent).
-- Bereits vorhandene Spalten bleiben unverändert.
alter table public.materials
  add column if not exists bereich text,
  add column if not exists sort_order integer,
  add column if not exists price_actual numeric,
  add column if not exists link text,
  add column if not exists url text,
  add column if not exists image_url text,
  add column if not exists order_date date,
  add column if not exists delivery_date_actual date,
  add column if not exists trade_id uuid,
  add column if not exists phase_id uuid,
  add column if not exists area_id uuid,
  add column if not exists appointment_id uuid;

-- PostgREST-Schema-Cache neu laden, damit neue Spalten sofort sichtbar sind.
notify pgrst, 'reload schema';
