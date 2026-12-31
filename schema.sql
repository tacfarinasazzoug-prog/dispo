-- =====================================================================
--  Dispo — schéma Supabase
--  À coller dans l'éditeur SQL de votre projet Supabase, puis « Run ».
--  Principes : positions floutées (~500 m), annonces éphémères,
--  accès aux données uniquement via des fonctions contrôlées.
-- =====================================================================

-- ---------- Tables ----------
create table if not exists public.annonces (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users on delete cascade,
  pseudo      text not null check (char_length(pseudo) between 2 and 24),
  activite    text not null,
  message     text check (char_length(message) <= 140),
  lat         double precision not null,
  lng         double precision not null,
  expires_at  timestamptz not null,
  created_at  timestamptz not null default now()
);
-- Liste des activités (modifiable : relancez ce bloc après changement)
alter table public.annonces drop constraint if exists annonces_activite_check;
alter table public.annonces add constraint annonces_activite_check check (activite in
  ('course','balade','bricolage','coupmain','cafe','papote','verre','fete','danse','manif','shopping','resto','visite','roller','muscu','dessin','musique','autre'));
create index if not exists annonces_actives on public.annonces (expires_at);
create index if not exists annonces_user on public.annonces (user_id);

create table if not exists public.demandes (
  id          uuid primary key default gen_random_uuid(),
  annonce_id  uuid not null references public.annonces on delete cascade,
  from_user   uuid not null references auth.users on delete cascade,
  to_user     uuid not null references auth.users on delete cascade,
  pseudo      text not null check (char_length(pseudo) between 2 and 24),
  message     text check (char_length(message) <= 140),
  statut      text not null default 'en_attente' check (statut in ('en_attente','acceptee','refusee')),
  created_at  timestamptz not null default now(),
  unique (annonce_id, from_user)
);

create table if not exists public.messages (
  id          bigint generated always as identity primary key,
  demande_id  uuid not null references public.demandes on delete cascade,
  user_id     uuid not null default auth.uid() references auth.users on delete cascade,
  contenu     text not null check (char_length(contenu) between 1 and 1000),
  created_at  timestamptz not null default now()
);
create index if not exists messages_demande on public.messages (demande_id, created_at);

create table if not exists public.blocages (
  bloqueur  uuid not null references auth.users on delete cascade,
  bloque    uuid not null references auth.users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (bloqueur, bloque)
);

create table if not exists public.signalements (
  id          bigint generated always as identity primary key,
  auteur      uuid references auth.users on delete set null,
  cible       uuid references auth.users on delete set null,
  annonce_id  uuid,
  demande_id  uuid,
  raison      text,
  created_at  timestamptz not null default now()
);

-- ---------- Sécurité au niveau des lignes (RLS) ----------
alter table public.annonces     enable row level security;
alter table public.demandes     enable row level security;
alter table public.messages     enable row level security;
alter table public.blocages     enable row level security;  -- aucune règle : accès via fonctions uniquement
alter table public.signalements enable row level security;  -- idem : visibles seulement dans le tableau de bord

drop policy if exists "mes annonces" on public.annonces;
create policy "mes annonces" on public.annonces for select to authenticated
  using (user_id = auth.uid());

drop policy if exists "mes demandes" on public.demandes;
create policy "mes demandes" on public.demandes for select to authenticated
  using (auth.uid() in (from_user, to_user));

drop policy if exists "lire messages" on public.messages;
create policy "lire messages" on public.messages for select to authenticated
  using (exists (select 1 from public.demandes d
                 where d.id = demande_id and auth.uid() in (d.from_user, d.to_user)));

drop policy if exists "ecrire messages" on public.messages;
create policy "ecrire messages" on public.messages for insert to authenticated
  with check (user_id = auth.uid() and exists (
    select 1 from public.demandes d
    where d.id = demande_id and d.statut = 'acceptee' and auth.uid() in (d.from_user, d.to_user)));

-- ---------- Fonctions ----------
create or replace function public._bloque(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from blocages
                 where (bloqueur = a and bloque = b) or (bloqueur = b and bloque = a));
$$;

create or replace function public._cible(p_annonce uuid, p_demande uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select user_id from annonces where id = p_annonce),
    (select case when from_user = auth.uid() then to_user else from_user end
       from demandes where id = p_demande and auth.uid() in (from_user, to_user)));
$$;

-- Annonces actives dans un rayon (max 3 km). Ne renvoie jamais de coordonnées :
-- seulement une distance arrondie au 0,5 km et une direction (N, NE, E…).
create or replace function public.annonces_proches(p_lat double precision, p_lng double precision, p_rayon_km double precision default 3)
returns table (id uuid, pseudo text, activite text, message text, expires_at timestamptz, distance_km numeric, direction text)
language sql stable security definer set search_path = public as $$
  with moi as (
    select round(p_lat / 0.005) * 0.005 as mlat, round(p_lng / 0.005) * 0.005 as mlng
  ), calc as (
    select a.id, a.pseudo, a.activite, a.message, a.expires_at,
      6371 * 2 * asin(sqrt(power(sin(radians(a.lat - moi.mlat) / 2), 2)
        + cos(radians(moi.mlat)) * cos(radians(a.lat)) * power(sin(radians(a.lng - moi.mlng) / 2), 2))) as d,
      degrees(atan2(sin(radians(a.lng - moi.mlng)) * cos(radians(a.lat)),
        cos(radians(moi.mlat)) * sin(radians(a.lat)) - sin(radians(moi.mlat)) * cos(radians(a.lat)) * cos(radians(a.lng - moi.mlng)))) as cap
    from annonces a, moi
    where a.expires_at > now()
      and a.user_id <> auth.uid()
      and not public._bloque(auth.uid(), a.user_id)
  )
  select id, pseudo, activite, message, expires_at,
    greatest(0.5, round((d * 2)::numeric) / 2) as distance_km,
    (array['N','NE','E','SE','S','SO','O','NO'])[floor(((cap::numeric + 360 + 22.5) % 360) / 45)::int + 1] as direction
  from calc
  where d <= least(coalesce(p_rayon_km, 3), 3)
  order by d
  limit 100;
$$;

create or replace function public.publier_annonce(p_pseudo text, p_activite text, p_message text, p_duree_min int, p_lat double precision, p_lng double precision)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  if p_duree_min < 15 or p_duree_min > 240 then raise exception 'Durée invalide'; end if;
  -- ménage : les annonces finies depuis plus de 2 h disparaissent (avec leurs chats)
  delete from annonces where expires_at < now() - interval '2 hours';
  -- une seule annonce active par personne
  update annonces set expires_at = now() where user_id = auth.uid() and expires_at > now();
  insert into annonces (user_id, pseudo, activite, message, lat, lng, expires_at)
  values (auth.uid(), trim(p_pseudo), p_activite, nullif(trim(p_message), ''),
          round(p_lat / 0.005) * 0.005, round(p_lng / 0.005) * 0.005,
          now() + make_interval(mins => p_duree_min))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.retirer_annonce() returns void
language sql security definer set search_path = public as $$
  update annonces set expires_at = now() where user_id = auth.uid() and expires_at > now();
$$;

create or replace function public.envoyer_demande(p_annonce uuid, p_pseudo text, p_message text)
returns uuid language plpgsql security definer set search_path = public as $$
declare a annonces; v_id uuid;
begin
  select * into a from annonces where id = p_annonce and expires_at > now();
  if not found then raise exception 'Cette annonce n''est plus active'; end if;
  if a.user_id = auth.uid() then raise exception 'C''est votre propre annonce'; end if;
  if public._bloque(auth.uid(), a.user_id) then raise exception 'Annonce indisponible'; end if;
  if (select count(*) from demandes where from_user = auth.uid() and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'Trop de demandes, réessayez plus tard';
  end if;
  insert into demandes (annonce_id, from_user, to_user, pseudo, message)
  values (p_annonce, auth.uid(), a.user_id, trim(p_pseudo), nullif(trim(p_message), ''))
  on conflict (annonce_id, from_user) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from demandes where annonce_id = p_annonce and from_user = auth.uid();
  end if;
  return v_id;
end $$;

create or replace function public.repondre_demande(p_demande uuid, p_accepter boolean) returns void
language sql security definer set search_path = public as $$
  update demandes set statut = case when p_accepter then 'acceptee' else 'refusee' end
  where id = p_demande and to_user = auth.uid() and statut = 'en_attente';
$$;

create or replace function public.mes_conversations()
returns table (id uuid, annonce_id uuid, sens text, statut text, pseudo_autre text, activite text, message text, created_at timestamptz, annonce_active boolean)
language sql stable security definer set search_path = public as $$
  select d.id, d.annonce_id,
    case when d.to_user = auth.uid() then 'recue' else 'envoyee' end,
    d.statut,
    case when d.to_user = auth.uid() then d.pseudo else a.pseudo end,
    a.activite, d.message, d.created_at, a.expires_at > now()
  from demandes d join annonces a on a.id = d.annonce_id
  where auth.uid() in (d.from_user, d.to_user)
    and not public._bloque(d.from_user, d.to_user)
  order by d.created_at desc
  limit 100;
$$;

create or replace function public.bloquer(p_annonce uuid default null, p_demande uuid default null) returns void
language plpgsql security definer set search_path = public as $$
declare v uuid := public._cible(p_annonce, p_demande);
begin
  if v is null or v = auth.uid() then return; end if;
  insert into blocages (bloqueur, bloque) values (auth.uid(), v) on conflict do nothing;
  update demandes set statut = 'refusee'
  where (from_user = auth.uid() and to_user = v) or (from_user = v and to_user = auth.uid());
end $$;

create or replace function public.signaler(p_annonce uuid default null, p_demande uuid default null, p_raison text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into signalements (auteur, cible, annonce_id, demande_id, raison)
  values (auth.uid(), public._cible(p_annonce, p_demande), p_annonce, p_demande, left(p_raison, 200));
  perform public.bloquer(p_annonce, p_demande);
end $$;

-- Les fonctions internes ne sont pas appelables depuis l'appli
revoke execute on function public._bloque(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._cible(uuid, uuid) from public, anon, authenticated;

-- ---------- Temps réel (demandes et messages) ----------
do $$ begin
  alter publication supabase_realtime add table public.demandes, public.messages;
exception when duplicate_object then null; end $$;


-- =====================================================================
--  Avis libres sur l'appli + compteur d'utilisateurs
-- =====================================================================
create table if not exists public.commentaires (
  id          bigint generated always as identity primary key,
  user_id     uuid not null default auth.uid() references auth.users on delete cascade,
  pseudo      text not null check (char_length(pseudo) between 2 and 24),
  texte       text not null check (char_length(texte) between 3 and 500),
  masque      boolean not null default false,
  created_at  timestamptz not null default now()
);
alter table public.commentaires enable row level security;

drop policy if exists "lire avis" on public.commentaires;
create policy "lire avis" on public.commentaires for select to authenticated
  using (not masque or user_id = auth.uid());

drop policy if exists "supprimer mon avis" on public.commentaires;
create policy "supprimer mon avis" on public.commentaires for delete to authenticated
  using (user_id = auth.uid());

alter table public.signalements add column if not exists commentaire_id bigint;

create or replace function public.publier_commentaire(p_pseudo text, p_texte text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v bigint;
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  if (select count(*) from commentaires where user_id = auth.uid() and created_at > now() - interval '1 hour') >= 3 then
    raise exception 'Trop d''avis en peu de temps, réessayez plus tard';
  end if;
  insert into commentaires (user_id, pseudo, texte) values (auth.uid(), trim(p_pseudo), trim(p_texte)) returning id into v;
  return v;
end $$;

-- 3 signalements de personnes différentes = avis masqué automatiquement
create or replace function public.signaler_commentaire(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from signalements where commentaire_id = p_id and auteur = auth.uid()) then
    insert into signalements (auteur, cible, commentaire_id, raison)
    select auth.uid(), user_id, id, 'avis' from commentaires where id = p_id;
  end if;
  update commentaires set masque = true
  where id = p_id and (select count(distinct auteur) from signalements where commentaire_id = p_id) >= 3;
end $$;

-- Nombre de personnes (appareils) ayant déjà ouvert l'appli
create or replace function public.nb_utilisateurs() returns bigint
language sql stable security definer set search_path = public, auth as $$
  select count(*) from auth.users;
$$;
grant execute on function public.nb_utilisateurs() to anon, authenticated;

-- ---------- Droits d'accès explicites (projets où l'accès automatique aux nouvelles tables est désactivé) ----------
grant usage on schema public to anon, authenticated;
grant select on public.annonces, public.demandes, public.messages, public.commentaires to authenticated;
grant insert on public.messages to authenticated;
grant delete on public.commentaires to authenticated;
grant execute on function public.annonces_proches(double precision, double precision, double precision),
  public.publier_annonce(text, text, text, int, double precision, double precision),
  public.retirer_annonce(), public.envoyer_demande(uuid, text, text), public.repondre_demande(uuid, boolean),
  public.mes_conversations(), public.bloquer(uuid, uuid), public.signaler(uuid, uuid, text),
  public.publier_commentaire(text, text), public.signaler_commentaire(bigint) to authenticated;
