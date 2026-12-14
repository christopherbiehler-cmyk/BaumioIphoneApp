-- Projekt-/Objektadresse (Format "Straße Nr, PLZ Ort"), optional.
alter table public.projects
  add column if not exists address text;
