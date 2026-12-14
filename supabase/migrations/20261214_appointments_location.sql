-- Termin-Ort (Adresse im Format "Straße Nr, PLZ Ort"), optional.
alter table public.appointments
  add column if not exists location text;
