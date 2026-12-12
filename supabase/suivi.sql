-- Suivi des inters, règlement et paie des sous-traitants.
-- Accès sans compte : un code partagé, vérifié côté base. Les tables ne sont
-- jamais lisibles directement par la clé publique, tout passe par les fonctions.
-- Le code lui-même n'est pas dans ce dépôt : seule son empreinte est en base.

create extension if not exists pgcrypto with schema extensions;
create schema if not exists private;

create table if not exists private.suivi_config (
  id int primary key default 1 check (id = 1),
  code_hash text not null
);

create table if not exists public.suivi_inters (
  id uuid primary key default gen_random_uuid(),
  client text not null,
  date date,
  prestation text not null default '',
  prix numeric(10,2),
  statut text not null default 'a_planifier'
    check (statut in ('a_planifier','planifie','terminee','annulee')),
  reglement text not null default 'facture'
    check (reglement in ('facture','especes')),
  facture_faite boolean not null default false,
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.suivi_paies (
  id uuid primary key default gen_random_uuid(),
  inter_id uuid not null references public.suivi_inters(id) on delete cascade,
  intervenant text not null,
  montant numeric(10,2) not null default 0,
  vire boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists suivi_paies_inter_idx on public.suivi_paies(inter_id);

alter table public.suivi_inters enable row level security;
alter table public.suivi_paies enable row level security;
revoke all on public.suivi_inters, public.suivi_paies from anon, authenticated;

create or replace function private.suivi_ok(p_code text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.suivi_config
                 where code_hash = extensions.crypt(upper(p_code), code_hash));
$$;

create or replace function public.suivi_liste(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.suivi_ok(p_code) then raise exception 'code invalide' using errcode = '28000'; end if;
  return jsonb_build_object(
    'inters', coalesce((select jsonb_agg(to_jsonb(i) order by i.date nulls last, i.created_at)
                        from public.suivi_inters i), '[]'::jsonb),
    'paies',  coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                        from public.suivi_paies p), '[]'::jsonb));
end $$;

create or replace function public.suivi_inter_save(p_code text, p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id','')::uuid;
begin
  if not private.suivi_ok(p_code) then raise exception 'code invalide' using errcode = '28000'; end if;
  if v_id is null then
    insert into public.suivi_inters (client, date, prestation, prix, statut, reglement, facture_faite, notes)
    values (p->>'client', nullif(p->>'date','')::date, coalesce(p->>'prestation',''),
            nullif(p->>'prix','')::numeric, coalesce(p->>'statut','a_planifier'),
            coalesce(p->>'reglement','facture'), coalesce((p->>'facture_faite')::boolean,false),
            coalesce(p->>'notes',''))
    returning id into v_id;
  else
    update public.suivi_inters set
      client = p->>'client', date = nullif(p->>'date','')::date,
      prestation = coalesce(p->>'prestation',''), prix = nullif(p->>'prix','')::numeric,
      statut = coalesce(p->>'statut','a_planifier'), reglement = coalesce(p->>'reglement','facture'),
      facture_faite = coalesce((p->>'facture_faite')::boolean,false),
      notes = coalesce(p->>'notes',''), updated_at = now()
    where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function public.suivi_inter_delete(p_code text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.suivi_ok(p_code) then raise exception 'code invalide' using errcode = '28000'; end if;
  delete from public.suivi_inters where id = p_id;
end $$;

create or replace function public.suivi_paie_save(p_code text, p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id','')::uuid;
begin
  if not private.suivi_ok(p_code) then raise exception 'code invalide' using errcode = '28000'; end if;
  if v_id is null then
    insert into public.suivi_paies (inter_id, intervenant, montant, vire)
    values ((p->>'inter_id')::uuid, p->>'intervenant', coalesce(nullif(p->>'montant','')::numeric,0),
            coalesce((p->>'vire')::boolean,false))
    returning id into v_id;
  else
    update public.suivi_paies set intervenant = p->>'intervenant',
      montant = coalesce(nullif(p->>'montant','')::numeric,0), vire = coalesce((p->>'vire')::boolean,false)
    where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function public.suivi_paie_delete(p_code text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.suivi_ok(p_code) then raise exception 'code invalide' using errcode = '28000'; end if;
  delete from public.suivi_paies where id = p_id;
end $$;

revoke all on function private.suivi_ok(text) from public, anon, authenticated;
revoke all on function public.suivi_liste(text), public.suivi_inter_save(text,jsonb),
  public.suivi_inter_delete(text,uuid), public.suivi_paie_save(text,jsonb),
  public.suivi_paie_delete(text,uuid) from public;
grant execute on function public.suivi_liste(text), public.suivi_inter_save(text,jsonb),
  public.suivi_inter_delete(text,uuid), public.suivi_paie_save(text,jsonb),
  public.suivi_paie_delete(text,uuid) to anon, authenticated;

-- Migration appliquée le 11/12/2026 (suivi_inters).
-- Code d'accès (à exécuter à part, hors dépôt) :
-- insert into private.suivi_config (id, code_hash)
-- values (1, extensions.crypt('LE_CODE', extensions.gen_salt('bf')))
-- on conflict (id) do update set code_hash = excluded.code_hash;

-- Espace To do (migration suivi_todos, 11/12/2026) : table public.suivi_todos
-- (titre, fait, fait_at), fonctions suivi_todo_save et suivi_todo_delete,
-- et suivi_liste renvoie aussi les tâches ouvertes et celles faites depuis 30 jours.

-- Vue techniciens (migration suivi_tech, 12/12/2026) : colonne private.suivi_config.tech_hash
-- (code technicien distinct), private.suivi_tech_ok et public.suivi_tech_liste, qui ne renvoie
-- que client, date, prestation, statut, notes et noms de l'équipe. Aucun prix, règlement,
-- facture ni montant. Le code technicien n'ouvre pas l'app de gestion.

-- Codes par technicien (migration suivi_tech_codes, 12/12/2026) : table private.suivi_techs
-- (nom, code), le code commun technicien est désactivé. suivi_tech_liste renvoie {moi, inters}.
-- Gestion depuis l'app de suivi : suivi_techs_liste, suivi_tech_code (création ou nouveau code),
-- suivi_tech_suppr. Ces trois fonctions exigent le code de gestion.

-- Migration suivi_tech_mes_inters (12/12/2026) : avec un code technicien, suivi_tech_liste ne
-- renvoie que les inters où ce technicien est affecté (nom comparé sans accents ni casse).
