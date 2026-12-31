-- 10po / Dispo : notifications push — RETOUR EN ARRIÈRE
-- Retire tout ce que l'installation a ajouté, abonnements compris. Le reste n'est pas touché.
-- pg_net et pg_cron restent activés (sans effet), au cas où autre chose les utiliserait.
begin;
select cron.unschedule(jobid) from cron.job where jobname = 'dispo-push';
drop trigger if exists push_annonce on public.annonces;
drop trigger if exists push_demande on public.demandes;
drop function if exists public._push_sur_annonce(), public._push_sur_demande(), public._push_menage(), public._push_perimetre(),
  public._push_envoyer(text, jsonb), public.push_expirer(text, text), public.push_zone(double precision, double precision),
  public.push_enregistrer(text, text, text, text, boolean, boolean, double precision, double precision);
drop table if exists public.abonnements_push;
delete from vault.secrets where name = 'dispo_push_secret';
commit;
