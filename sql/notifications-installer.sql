-- =====================================================================
--  10po / Dispo : notifications push — INSTALLATION
--  Ajoute 1 table, des fonctions, 2 triggers et 1 tâche planifiée.
--  Ne modifie aucune table, fonction ou donnée existante.
--  Relançable sans risque. Retour en arrière : notifications-annuler.sql
-- =====================================================================
begin;

-- 1. Outils Supabase : appels HTTP et tâches planifiées
create extension if not exists pg_net;
create extension if not exists pg_cron;

-- 2. Secret partagé avec la fonction Netlify, créé ici et rangé dans le coffre Supabase
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'dispo_push_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 'dispo_push_secret');
  end if;
end $$;

-- 3. Abonnements : une ligne par compte anonyme (donc par téléphone ou navigateur)
create table if not exists public.abonnements_push (
  user_id       uuid primary key references auth.users on delete cascade,
  endpoint      text not null unique check (char_length(endpoint) <= 1000 and endpoint ~
    '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|([a-z0-9-]+\.)+push\.apple\.com|web\.push\.apple\.com|([a-z0-9-]+\.)+notify\.windows\.com)/'),
  p256dh        text not null check (p256dh ~ '^[A-Za-z0-9_-]{87}$'),
  auth          text not null check (auth ~ '^[A-Za-z0-9_-]{22}$'),
  langue        text not null default 'fr' check (langue in ('fr','en','es','de','it')),
  reponses      boolean not null default false,
  perimetre     boolean not null default false,
  lat           double precision,
  lng           double precision,
  zone_le       timestamptz,
  compter_depuis timestamptz not null default now(),
  notifie_le    timestamptz,
  created_at    timestamptz not null default now(),
  -- pas de zone gardée sans accord pour le périmètre
  check (perimetre or (lat is null and lng is null and zone_le is null))
);
alter table public.abonnements_push enable row level security;
revoke all on public.abonnements_push from public, anon, authenticated;
grant select, delete on public.abonnements_push to authenticated;
drop policy if exists "lire mon abonnement" on public.abonnements_push;
create policy "lire mon abonnement" on public.abonnements_push for select to authenticated using (user_id = auth.uid());
drop policy if exists "supprimer mon abonnement" on public.abonnements_push;
create policy "supprimer mon abonnement" on public.abonnements_push for delete to authenticated using (user_id = auth.uid());

-- 4. Fonctions appelées par l'appli (chacun n'agit que sur sa propre ligne)
create or replace function public.push_enregistrer(p_endpoint text, p_p256dh text, p_auth text, p_langue text,
  p_reponses boolean, p_perimetre boolean, p_lat double precision default null, p_lng double precision default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_zone boolean := coalesce(p_perimetre, false) and p_lat is not null and p_lng is not null;
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  if not (coalesce(p_reponses, false) or coalesce(p_perimetre, false)) then
    delete from abonnements_push where user_id = auth.uid();
    return;
  end if;
  -- même téléphone, nouveau compte anonyme : l'ancien abonnement est remplacé
  delete from abonnements_push where endpoint = p_endpoint and user_id <> auth.uid();
  insert into abonnements_push as a (user_id, endpoint, p256dh, auth, langue, reponses, perimetre, lat, lng, zone_le)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, p_langue, coalesce(p_reponses, false), coalesce(p_perimetre, false),
    case when v_zone then round(p_lat / 0.005) * 0.005 end, case when v_zone then round(p_lng / 0.005) * 0.005 end,
    case when v_zone then now() end)
  on conflict (user_id) do update set endpoint = excluded.endpoint, p256dh = excluded.p256dh, auth = excluded.auth,
    langue = excluded.langue, reponses = excluded.reponses, perimetre = excluded.perimetre,
    -- sans nouvelle position, la zone déjà acceptée est gardée (jusqu'à 24 h) ; sans accord, elle est effacée
    lat = case when not excluded.perimetre then null when excluded.lat is not null then excluded.lat else a.lat end,
    lng = case when not excluded.perimetre then null when excluded.lat is not null then excluded.lng else a.lng end,
    zone_le = case when not excluded.perimetre then null when excluded.lat is not null then excluded.zone_le else a.zone_le end,
    compter_depuis = case when excluded.perimetre and not a.perimetre then now() else a.compter_depuis end;
end $$;

-- Met à jour la zone arrondie ; sans position, l'efface (localisation coupée)
create or replace function public.push_zone(p_lat double precision default null, p_lng double precision default null)
returns void language sql security definer set search_path = public as $$
  update abonnements_push set
    compter_depuis = case when lat is null and p_lat is not null then now() else compter_depuis end,
    lat = case when p_lng is not null then round(p_lat / 0.005) * 0.005 end,
    lng = case when p_lat is not null then round(p_lng / 0.005) * 0.005 end,
    zone_le = case when p_lat is not null and p_lng is not null then now() end
  where user_id = auth.uid() and perimetre;
$$;

-- Appelée par la fonction Netlify quand un téléphone n'existe plus
create or replace function public.push_expirer(p_secret text, p_endpoint text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_secret is null or p_secret is distinct from
     (select decrypted_secret from vault.decrypted_secrets where name = 'dispo_push_secret') then
    raise exception 'Accès refusé';
  end if;
  delete from abonnements_push where endpoint = p_endpoint;
end $$;

-- 5. Fonctions internes
create or replace function public._push_envoyer(p_type text, p_abonnements jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare i int := 0; n int := coalesce(jsonb_array_length(p_abonnements), 0);
begin
  while i < n loop
    perform net.http_post(
      url := 'https://10po.netlify.app/.netlify/functions/notifier',
      body := jsonb_build_object('type', p_type, 'abonnements',
        (select jsonb_agg(e.v) from jsonb_array_elements(p_abonnements) with ordinality e(v, k) where e.k > i and e.k <= i + 50)),
      headers := jsonb_build_object('content-type', 'application/json', 'x-dispo-secret',
        (select decrypted_secret from vault.decrypted_secrets where name = 'dispo_push_secret')),
      timeout_milliseconds := 9000);
    i := i + 50;
  end loop;
end $$;

-- Propositions regroupées : au plus une notification par personne toutes les 30 minutes
create or replace function public._push_perimetre()
returns void language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  with pretes as (
    select * from abonnements_push
    where perimetre and lat is not null and zone_le > now() - interval '24 hours'
      and (notifie_le is null or notifie_le <= now() - interval '30 minutes')
    for update skip locked
  ), comptes as (
    select p.user_id, count(*) as n
    from pretes p join annonces a on a.expires_at > now() and a.user_id <> p.user_id
      and a.created_at > greatest(p.compter_depuis, coalesce(p.notifie_le, p.compter_depuis))
      and abs(a.lat - p.lat) < 0.03
      and 6371 * 2 * asin(sqrt(power(sin(radians(a.lat - p.lat) / 2), 2)
        + cos(radians(p.lat)) * cos(radians(a.lat)) * power(sin(radians(a.lng - p.lng) / 2), 2))) <= 3
      and not public._bloque(p.user_id, a.user_id)
    group by p.user_id
  ), maj as (
    update abonnements_push s set notifie_le = now() from comptes c where s.user_id = c.user_id
    returning s.endpoint, s.p256dh, s.auth, s.langue, c.n
  )
  select jsonb_agg(to_jsonb(maj)) into v from maj;
  perform public._push_envoyer('perimetre', v);
end $$;

-- Toutes les 5 minutes : efface les zones de plus de 24 h, envoie les regroupements en attente
create or replace function public._push_menage()
returns void language plpgsql security definer set search_path = public as $$
begin
  update abonnements_push set lat = null, lng = null, zone_le = null where zone_le <= now() - interval '24 hours';
  perform public._push_perimetre();
end $$;

-- Une panne des notifications n'empêche jamais de publier ni de répondre
create or replace function public._push_sur_annonce()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin perform public._push_perimetre();
  exception when others then raise warning 'notification perimetre : %', sqlerrm; end;
  return null;
end $$;

create or replace function public._push_sur_demande()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  begin
    perform public._push_envoyer('reponse', (select jsonb_agg(jsonb_build_object('endpoint', endpoint, 'p256dh', p256dh, 'auth', auth, 'langue', langue, 'n', 1))
      from abonnements_push where user_id = new.to_user and reponses));
  exception when others then raise warning 'notification reponse : %', sqlerrm; end;
  return null;
end $$;

-- 6. Déclencheurs
drop trigger if exists push_annonce on public.annonces;
create trigger push_annonce after insert on public.annonces for each statement execute function public._push_sur_annonce();
drop trigger if exists push_demande on public.demandes;
create trigger push_demande after insert on public.demandes for each row execute function public._push_sur_demande();

-- 7. Droits : l'appli ne peut appeler que ses fonctions
revoke execute on function public._push_envoyer(text, jsonb), public._push_perimetre(), public._push_menage(),
  public._push_sur_annonce(), public._push_sur_demande() from public, anon, authenticated;
revoke execute on function public.push_enregistrer(text, text, text, text, boolean, boolean, double precision, double precision),
  public.push_zone(double precision, double precision), public.push_expirer(text, text) from public, anon, authenticated;
grant execute on function public.push_enregistrer(text, text, text, text, boolean, boolean, double precision, double precision),
  public.push_zone(double precision, double precision) to authenticated;
grant execute on function public.push_expirer(text, text) to anon;

-- 8. Tâche planifiée (cron.schedule remplace la tâche du même nom)
select cron.schedule('dispo-push', '*/5 * * * *', 'select public._push_menage()');

commit;
