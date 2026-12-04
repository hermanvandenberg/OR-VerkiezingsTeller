-- =====================================================================
-- OR-VerkiezingsTeller · update 008: meerdere organisaties (OR'en)
-- Eenmalig uitvoeren in de SQL Editor van Supabase (Run).
--
-- Wat dit doet:
--  1. Nieuwe tabel organisaties (naam, logo, thema, websiteadres, status).
--     De huidige huisstijl wordt de eerste organisatie; alle bestaande
--     verkiezingen, kandidaten, kiezers, stemmen, meldingen, het logboek en
--     de kiescommissie horen daarna bij die organisatie. Er gaat niets verloren.
--  2. Elke gebruiker ziet alleen de gegevens van de eigen organisatie. Dat
--     wordt in de database afgedwongen, niet alleen in de schermen.
--  3. De beheerder(s) die er nu al zijn worden ook platformbeheerder: die
--     kunnen nieuwe organisaties aanmaken en zien een overzicht van alle
--     organisaties (naam, status, beheerder, aantal verkiezingen), maar nooit
--     de kiezers, stemmen of het logboek van een andere organisatie.
--  4. Stemmen blijven 100% anoniem: aan de tabel stemmen verandert niets.
--
-- Een e-mailadres hoort bij precies één organisatie.
-- De oude tabel app_instellingen blijft als reservekopie bewaard in het
-- privé schema (private.app_instellingen_oud).
-- Na deze update ook de edge functions "commissie-uitnodigen" en
-- "mail-verwerken" opnieuw deployen (zie README).
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Organisaties
-- ---------------------------------------------------------------------

create table if not exists public.organisaties (
  id              uuid primary key default gen_random_uuid(),
  naam            text not null default 'Ondernemingsraad',
  slug            text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,40}$'),
  logo_url        text,
  site_url        text,
  thema           jsonb,
  bedrijf_website text,
  status          text not null default 'actief' check (status in ('demo', 'actief', 'verlopen')),
  aangemaakt_at   timestamptz not null default now()
);

-- Platformbeheerders (de leverancier). Alleen via functies bereikbaar.
create table if not exists private.platformbeheerders (
  email text primary key check (email = lower(email))
);

-- De huidige huisstijl wordt de eerste organisatie.
do $do$
declare
  a record;
  v_org uuid;
  v_slug text;
begin
  if exists (select 1 from public.organisaties) then
    return;  -- al eerder uitgevoerd
  end if;
  select * into a from public.app_instellingen where id = 1;
  v_slug := trim(both '-' from regexp_replace(lower(coalesce(a.organisatie, 'or')), '[^a-z0-9]+', '-', 'g'));
  if v_slug !~ '^[a-z0-9][a-z0-9-]{1,40}$' then
    v_slug := 'or';
  end if;
  insert into public.organisaties (naam, slug, logo_url, site_url, thema, bedrijf_website)
  values (coalesce(a.organisatie, 'Ondernemingsraad'), left(v_slug, 41), a.logo_url, a.site_url, a.thema, a.bedrijf_website)
  returning id into v_org;
  perform set_config('or.eerste_organisatie', v_org::text, true);
end $do$;

alter table public.toegang      add column if not exists organisatie_id uuid references public.organisaties (id);
alter table public.verkiezingen add column if not exists organisatie_id uuid references public.organisaties (id);
alter table public.meldingen    add column if not exists organisatie_id uuid references public.organisaties (id) on delete cascade;
alter table public.logboek      add column if not exists organisatie_id uuid references public.organisaties (id) on delete cascade;

-- Alles wat er al is, hoort bij de eerste organisatie.
do $do$
declare
  v_org uuid := (select id from public.organisaties order by aangemaakt_at limit 1);
begin
  alter table public.verkiezingen disable trigger verkiezing_bewaken;
  update public.verkiezingen set organisatie_id = v_org where organisatie_id is null;
  alter table public.verkiezingen enable trigger verkiezing_bewaken;
  update public.toegang   set organisatie_id = v_org where organisatie_id is null;
  update public.meldingen set organisatie_id = v_org where organisatie_id is null and verkiezing_id is not null;
  update public.logboek   set organisatie_id = v_org where organisatie_id is null;
  -- De bestaande beheerder(s) worden platformbeheerder.
  insert into private.platformbeheerders (email)
  select email from public.toegang where rol = 'beheerder'
  on conflict do nothing;
end $do$;

alter table public.toegang      alter column organisatie_id set not null;
alter table public.verkiezingen alter column organisatie_id set not null;
create index if not exists verkiezingen_organisatie on public.verkiezingen (organisatie_id);
create index if not exists toegang_organisatie on public.toegang (organisatie_id);
create index if not exists logboek_organisatie on public.logboek (organisatie_id);
create index if not exists meldingen_organisatie on public.meldingen (organisatie_id);
create index if not exists toegang_user on public.toegang (user_id);

-- De oude huisstijltabel als reservekopie naar het privé schema.
do $do$
begin
  if to_regclass('public.app_instellingen') is not null then
    drop trigger if exists instellingen_loggen on public.app_instellingen;
    alter table public.app_instellingen set schema private;
    alter table private.app_instellingen rename to app_instellingen_oud;
  end if;
end $do$;
drop function if exists private.instellingen_loggen();

-- ---------------------------------------------------------------------
-- 2. Hulpfuncties
-- ---------------------------------------------------------------------

-- De organisatie van de ingelogde gebruiker.
create or replace function public.mijn_organisatie() returns uuid
language sql stable security definer set search_path = '' as $$
  select t.organisatie_id from public.toegang t where t.user_id = auth.uid()
$$;

create or replace function public.is_platformbeheerder() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2' and exists (
    select 1 from public.toegang t join private.platformbeheerders p on p.email = t.email
    where t.user_id = auth.uid())
$$;

-- Hoort deze verkiezing bij mijn organisatie? (voor de beveiligingsregels)
create or replace function public.mag_verkiezing(p_verkiezing uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.verkiezingen v
                 where v.id = p_verkiezing and v.organisatie_id = public.mijn_organisatie())
$$;

-- Stopt met "Geen toegang" als de verkiezing niet van mijn organisatie is.
create or replace function private.eigen_verkiezing(p_verkiezing uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.mag_verkiezing(p_verkiezing) then
    raise exception 'Geen toegang';
  end if;
end $$;

-- Nieuwe verkiezingen komen vanzelf bij de eigen organisatie.
alter table public.verkiezingen alter column organisatie_id set default public.mijn_organisatie();

create or replace function public.mijn_account() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('naam', t.naam, 'email', t.email, 'rol', t.rol,
                            'organisatie_id', t.organisatie_id, 'organisatie', o.naam,
                            'organisatie_status', o.status,
                            'platformbeheerder', exists (select 1 from private.platformbeheerders p where p.email = t.email))
  from public.toegang t
  join public.organisaties o on o.id = t.organisatie_id
  where t.user_id = auth.uid()
$$;

-- Huisstijl van de eigen organisatie (ook vóór de tweede inlogstap, voor de kleuren).
create or replace function public.mijn_huisstijl() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', o.id, 'organisatie', o.naam, 'slug', o.slug, 'logo_url', o.logo_url,
                            'site_url', o.site_url, 'thema', o.thema, 'bedrijf_website', o.bedrijf_website,
                            'status', o.status)
  from public.toegang t
  join public.organisaties o on o.id = t.organisatie_id
  where t.user_id = auth.uid()
$$;

-- Logboek en meldingen krijgen vanzelf de juiste organisatie.
create or replace function private.log(p_actie text, p_details jsonb, p_verkiezing uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.logboek (wie, actie, details, verkiezing_id, organisatie_id)
  values (private.mijn_naam(), p_actie, p_details, p_verkiezing,
          coalesce((select organisatie_id from public.verkiezingen where id = p_verkiezing),
                   public.mijn_organisatie()))
$$;

create or replace function private.organisatie_invullen() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.organisatie_id is null and new.verkiezing_id is not null then
    new.organisatie_id := (select organisatie_id from public.verkiezingen where id = new.verkiezing_id);
  end if;
  return new;
end $$;

drop trigger if exists organisatie_invullen on public.logboek;
create trigger organisatie_invullen before insert on public.logboek
  for each row execute function private.organisatie_invullen();
drop trigger if exists organisatie_invullen on public.meldingen;
create trigger organisatie_invullen before insert on public.meldingen
  for each row execute function private.organisatie_invullen();

-- Wijzigingen in de huisstijl loggen.
create or replace function private.organisatie_loggen() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.logboek (wie, actie, details, organisatie_id)
  values (private.mijn_naam(), 'huisstijl gewijzigd',
          jsonb_build_object('organisatie', new.naam, 'thema', new.thema), new.id);
  return new;
end $$;

drop trigger if exists organisatie_loggen on public.organisaties;
create trigger organisatie_loggen after update on public.organisaties
  for each row execute function private.organisatie_loggen();

-- Een verkiezing kan niet naar een andere organisatie verhuizen.
create or replace function private.organisatie_vast() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.organisatie_id is distinct from old.organisatie_id then
    raise exception 'Een verkiezing kan niet naar een andere organisatie';
  end if;
  return new;
end $$;

drop trigger if exists organisatie_vast on public.verkiezingen;
create trigger organisatie_vast before update on public.verkiezingen
  for each row execute function private.organisatie_vast();

-- ---------------------------------------------------------------------
-- 3. Stempagina: huisstijl van de organisatie van de verkiezing
-- ---------------------------------------------------------------------

create or replace function public.stembiljet(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_kiezer uuid;
  k public.kiezers;
  v public.verkiezingen;
  o public.organisaties;
begin
  v_kiezer := private.kiezer_bij_token(p_token);
  if v_kiezer is null then
    perform private.ongeldige_poging();
    return jsonb_build_object('fout', 'ongeldig');
  end if;
  select * into k from public.kiezers where id = v_kiezer;
  select * into v from public.verkiezingen where id = k.verkiezing_id;
  select * into o from public.organisaties where id = v.organisatie_id;
  return jsonb_build_object(
    'titel', v.titel,
    'toelichting', v.toelichting,
    'start_at', v.start_at,
    'eind_at', v.eind_at,
    'status', private.status_van(v),
    'al_gestemd', k.gestemd,
    'organisatie', o.naam,
    'logo_url', o.logo_url,
    'thema', o.thema,
    'kandidaten', coalesce((
      select jsonb_agg(jsonb_build_object('id', c.id, 'naam', c.naam, 'functie', c.functie,
                                          'tekst', c.tekst, 'foto_url', c.foto_url)
                       order by c.volgorde, c.naam)
      from public.kandidaten c where c.verkiezing_id = v.id), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- 4. Kiescommissie
-- ---------------------------------------------------------------------

create or replace function public.dashboard(p_verkiezing uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v public.verkiezingen;
  v_status text;
  v_zichtbaar boolean;
begin
  if not public.is_commissie() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  select * into v from public.verkiezingen where id = p_verkiezing;
  if not found then
    raise exception 'Verkiezing niet gevonden';
  end if;
  v_status := private.status_van(v);
  v_zichtbaar := v_status = 'gesloten' or v.uitslag_zichtbaar = 'live';

  if v.vernietigd_at is not null then
    return coalesce(v.uitslag_archief, '{}'::jsonb) || jsonb_build_object(
      'titel', v.titel,
      'status', v_status,
      'start_at', v.start_at,
      'eind_at', v.eind_at,
      'uitslag_zichtbaar', v.uitslag_zichtbaar,
      'open_meldingen', 0,
      'vernietigen_op', v.vernietigen_op,
      'vernietigd_at', v.vernietigd_at);
  end if;

  return jsonb_build_object(
    'titel', v.titel,
    'status', v_status,
    'start_at', v.start_at,
    'eind_at', v.eind_at,
    'uitslag_zichtbaar', v.uitslag_zichtbaar,
    'vernietigen_op', v.vernietigen_op,
    'vernietigd_at', null,
    'kiezers', (select count(*) from public.kiezers where verkiezing_id = v.id),
    'gestemd', (select count(*) from public.kiezers where verkiezing_id = v.id and gestemd),
    'apart', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'apart'),
    'afgekeurd', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'afgekeurd'),
    'open_meldingen', (select count(*) from public.meldingen m
                       where (m.verkiezing_id = v.id
                              or (m.verkiezing_id is null and m.organisatie_id = v.organisatie_id))
                         and m.status = 'open'),
    'uitslag', case when v_zichtbaar then private.uitslag_tellen(v.id) else null end
  );
end $$;

-- Meldingen zonder organisatie (bijvoorbeeld "veel ongeldige links": een geraden
-- link hoort bij geen enkele organisatie) ziet alleen de platformbeheerder.
create or replace function public.meldingen_lijst(p_verkiezing uuid)
returns table (id bigint, soort text, omschrijving text, kiezer_naam text, kiezer_email text,
               ingevulde_naam text, ingevulde_email text, aantal int, status text,
               afgehandeld_door text, afgehandeld_at timestamptz, aangemaakt_at timestamptz,
               heeft_stem boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_org uuid := public.mijn_organisatie();
  v_platform boolean := public.is_platformbeheerder();
begin
  if not public.is_commissie() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  return query
    select m.id, m.soort, m.omschrijving, k.naam, k.email, m.ingevulde_naam, m.ingevulde_email,
           m.aantal, m.status, m.afgehandeld_door, m.afgehandeld_at, m.aangemaakt_at,
           m.stem_id is not null
    from public.meldingen m
    left join public.kiezers k on k.id = m.kiezer_id
    where m.verkiezing_id = p_verkiezing
       or (m.verkiezing_id is null and m.organisatie_id = v_org)
       or (m.verkiezing_id is null and m.organisatie_id is null and v_platform)
    order by (m.status = 'open') desc, m.id desc
    limit 200;
end $$;

create or replace function public.melding_afhandelen(p_id bigint, p_besluit text) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  m public.meldingen;
begin
  if not public.is_commissie() then
    raise exception 'Geen toegang';
  end if;
  select * into m from public.meldingen where id = p_id for update;
  if not found or m.status <> 'open' then
    raise exception 'Deze melding is al afgehandeld';
  end if;
  if m.organisatie_id is distinct from public.mijn_organisatie()
     and not (m.organisatie_id is null and public.is_platformbeheerder()) then
    raise exception 'Geen toegang';
  end if;
  if p_besluit in ('goedgekeurd', 'afgekeurd') then
    if m.stem_id is null then
      raise exception 'Deze melding heeft geen stem om goed of af te keuren';
    end if;
    update public.stemmen
       set status = case when p_besluit = 'goedgekeurd' then 'geldig' else 'afgekeurd' end
     where id = m.stem_id and status = 'apart';
    if p_besluit = 'afgekeurd' and m.kiezer_id is not null then
      update public.kiezers set gestemd = false, token_versie = token_versie + 1
       where id = m.kiezer_id;
    end if;
  elsif p_besluit <> 'gezien' then
    raise exception 'Onbekend besluit';
  end if;

  update public.meldingen
     set status = p_besluit, afgehandeld_door = private.mijn_naam(),
         afgehandeld_at = now(), stem_id = null
   where id = p_id;

  perform private.log('melding ' || p_besluit,
                      jsonb_build_object('melding', p_id, 'soort', m.soort), m.verkiezing_id);
end $$;

-- ---------------------------------------------------------------------
-- 5. Beheer: elke functie controleert eerst de organisatie
-- ---------------------------------------------------------------------

create or replace function public.kiezers_toevoegen(p_verkiezing uuid, p_lijst jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  r jsonb;
  v_email text;
  v_nieuw int := 0;
  v_dubbel int := 0;
  v_ongeldig int := 0;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  if (select eind_at from public.verkiezingen where id = p_verkiezing) <= now() then
    raise exception 'Deze verkiezing is al gesloten';
  end if;
  for r in select * from jsonb_array_elements(p_lijst) loop
    v_email := lower(trim(coalesce(r ->> 'email', '')));
    if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      v_ongeldig := v_ongeldig + 1;
      continue;
    end if;
    insert into public.kiezers (verkiezing_id, naam, email)
    values (p_verkiezing, left(trim(coalesce(r ->> 'naam', '')), 200), v_email)
    on conflict (verkiezing_id, email) do nothing;
    if found then
      v_nieuw := v_nieuw + 1;
    else
      v_dubbel := v_dubbel + 1;
      update public.kiezers set naam = left(trim(r ->> 'naam'), 200)
       where verkiezing_id = p_verkiezing and email = v_email and naam = ''
         and trim(coalesce(r ->> 'naam', '')) <> '';
    end if;
  end loop;
  perform private.log('kiezers toegevoegd',
                      jsonb_build_object('nieuw', v_nieuw, 'dubbel', v_dubbel, 'ongeldig', v_ongeldig),
                      p_verkiezing);
  return jsonb_build_object('nieuw', v_nieuw, 'dubbel', v_dubbel, 'ongeldig', v_ongeldig);
end $$;

create or replace function public.kiezer_verwijderen(p_kiezer uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  k public.kiezers;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  select * into k from public.kiezers where id = p_kiezer for update;
  if not found then
    raise exception 'Kiezer niet gevonden';
  end if;
  perform private.eigen_verkiezing(k.verkiezing_id);
  if k.gestemd then
    raise exception 'Deze collega heeft al gestemd en kan niet meer verwijderd worden';
  end if;
  delete from public.kiezers where id = p_kiezer;
  perform private.log('kiezer verwijderd', jsonb_build_object('email', k.email), k.verkiezing_id);
end $$;

create or replace function public.kiezers_leegmaken(p_verkiezing uuid) returns integer
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_aantal integer;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  perform 1 from public.verkiezingen where id = p_verkiezing for update;
  if not found then
    raise exception 'Verkiezing niet gevonden';
  end if;
  if (select eind_at from public.verkiezingen where id = p_verkiezing) <= now() then
    raise exception 'Deze verkiezing is al gesloten';
  end if;
  if exists (select 1 from public.kiezers
              where verkiezing_id = p_verkiezing and (uitgenodigd_at is not null or gestemd))
     or exists (select 1 from public.mail_wachtrij where verkiezing_id = p_verkiezing)
     or exists (select 1 from public.stemmen where verkiezing_id = p_verkiezing) then
    raise exception 'De stemlinks zijn al (deels) verstuurd of er is al gestemd. De hele lijst kan daarom niet meer worden verwijderd; haal kiezers dan een voor een weg.';
  end if;
  delete from public.kiezers where verkiezing_id = p_verkiezing;
  get diagnostics v_aantal = row_count;
  perform private.log('kiezerslijst geleegd', jsonb_build_object('kiezers', v_aantal), p_verkiezing);
  return v_aantal;
end $$;

create or replace function public.samenvoeglijst(p_verkiezing uuid, p_soort text)
returns table (naam text, email text, link text)
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_site text;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  v_site := (select rtrim(coalesce(o.site_url, ''), '/')
               from public.verkiezingen v join public.organisaties o on o.id = v.organisatie_id
              where v.id = p_verkiezing);
  if coalesce(v_site, '') = '' then
    raise exception 'Vul eerst het websiteadres in bij Huisstijl';
  end if;
  if p_soort not in ('uitnodiging', 'herinnering') then
    raise exception 'Onbekende soort';
  end if;
  if p_soort = 'uitnodiging' then
    update public.kiezers set uitgenodigd_at = coalesce(uitgenodigd_at, now())
     where verkiezing_id = p_verkiezing;
  end if;
  perform private.log('samenvoeglijst gemaakt', jsonb_build_object('soort', p_soort), p_verkiezing);
  return query
    select k.naam, k.email, v_site || '/stem.html#' || private.token_voor(k.id, k.token_versie)
    from public.kiezers k
    where k.verkiezing_id = p_verkiezing
      and (p_soort = 'uitnodiging' or not k.gestemd)
    order by k.naam, k.email;
end $$;

create or replace function public.mail_inplannen(p_verkiezing uuid, p_soort text) returns int
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_aantal int;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  if (select verzendwijze from public.verkiezingen where id = p_verkiezing) <> 'outlook_automatisch' then
    raise exception 'Zet de verzendwijze eerst op "Outlook automatisch"';
  end if;
  v_aantal := private.mail_inplannen(p_verkiezing, p_soort);
  perform private.log(p_soort || ' ingepland', jsonb_build_object('aantal', v_aantal), p_verkiezing);
  return v_aantal;
end $$;

create or replace function public.stemmen_vernietigen(p_verkiezing uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  perform private.stemmen_vernietigen(p_verkiezing);
end $$;

create or replace function public.verkiezing_verwijderen(p_verkiezing uuid, p_titel text) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  v public.verkiezingen;
  v_stemmen int;
  v_kiezers int;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  select * into v from public.verkiezingen where id = p_verkiezing for update;
  if not found then
    raise exception 'Verkiezing niet gevonden';
  end if;
  if btrim(coalesce(p_titel, '')) <> btrim(v.titel) then
    raise exception 'De naam klopt niet. Typ de naam van de verkiezing precies over.';
  end if;

  select count(*) into v_stemmen from public.stemmen where verkiezing_id = v.id;
  select count(*) into v_kiezers from public.kiezers where verkiezing_id = v.id;

  update public.logboek set details = details - 'email'
   where verkiezing_id = v.id and details ? 'email';
  delete from public.meldingen where verkiezing_id = v.id;
  delete from public.stemmen where verkiezing_id = v.id;

  perform set_config('or.verwijderen', 'aan', true);
  delete from public.verkiezingen where id = v.id;
  perform set_config('or.verwijderen', '', true);

  perform private.log('verkiezing verwijderd',
                      jsonb_build_object('titel', v.titel, 'status', private.status_van(v),
                                         'stemmen', v_stemmen, 'kiezers', v_kiezers),
                      null);
end $$;

-- ---------------------------------------------------------------------
-- 6. Kiescommissie beheren, per organisatie
-- ---------------------------------------------------------------------

create or replace function public.commissie_uitnodigen(p_naam text, p_email text) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_email text := lower(trim(p_email));
  v_org uuid := public.mijn_organisatie();
  v_bestaand uuid;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or trim(coalesce(p_naam, '')) = '' then
    raise exception 'Vul een naam en een geldig e-mailadres in';
  end if;
  select organisatie_id into v_bestaand from public.toegang where email = v_email;
  if found and v_bestaand = v_org then
    raise exception 'Dit e-mailadres staat al in de lijst.';
  elsif found then
    raise exception 'Dit e-mailadres hoort al bij een andere organisatie en kan daarom niet worden uitgenodigd.';
  end if;
  if (select count(*) from public.toegang where rol = 'commissie' and organisatie_id = v_org) >= 5 then
    raise exception 'De kiescommissie heeft al 5 leden';
  end if;
  insert into public.toegang (email, naam, rol, user_id, organisatie_id)
  values (v_email, trim(p_naam), 'commissie',
          (select id from auth.users where lower(email) = v_email limit 1), v_org);
  perform private.log('commissielid uitgenodigd', jsonb_build_object('email', v_email), null);
end $$;

create or replace function public.commissie_lijst()
returns table (email text, naam text, rol text, uitgenodigd_at timestamptz, actief boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  return query
    select t.email, t.naam, t.rol, t.uitgenodigd_at,
           coalesce(u.email_confirmed_at is not null and coalesce(u.encrypted_password, '') <> '', false)
    from public.toegang t
    left join auth.users u on u.id = t.user_id
    where t.organisatie_id = public.mijn_organisatie()
    order by t.rol, t.naam;
end $$;

create or replace function public.commissie_verwijderen(p_email text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  delete from public.toegang
   where email = lower(p_email) and rol = 'commissie' and organisatie_id = public.mijn_organisatie();
  if not found then
    raise exception 'Commissielid niet gevonden';
  end if;
  perform private.log('commissielid verwijderd', jsonb_build_object('email', lower(p_email)), null);
end $$;

create or replace function public.naam_wijzigen(p_email text, p_naam text) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_naam text := btrim(coalesce(p_naam, ''));
  v_oud text;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  if v_naam = '' or length(v_naam) > 100 then
    raise exception 'Vul een naam in van maximaal 100 tekens.';
  end if;
  select naam into v_oud from public.toegang
   where email = lower(btrim(p_email)) and organisatie_id = public.mijn_organisatie() for update;
  if not found then
    raise exception 'Niet gevonden in de kiescommissie';
  end if;
  if v_oud = v_naam then
    return;
  end if;
  update public.toegang set naam = v_naam where email = lower(btrim(p_email));
  perform private.log('naam gewijzigd', jsonb_build_object('oud', v_oud, 'nieuw', v_naam), null);
end $$;

-- Logboek van de eigen organisatie leegmaken na het testen.
create or replace function public.logboek_leegmaken() returns integer
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_aantal integer;
  v_org uuid := public.mijn_organisatie();
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  lock table public.verkiezingen, public.stemmen in share mode;
  if exists (select 1 from public.verkiezingen v
              where v.organisatie_id = v_org and private.status_van(v) <> 'nog_niet_open')
     or exists (select 1 from public.stemmen s join public.verkiezingen v on v.id = s.verkiezing_id
                 where v.organisatie_id = v_org) then
    raise exception 'Er staat nog een verkiezing die open is of al gesloten is. Verwijder eerst je testverkiezingen; het logboek van een echte verkiezing blijft bewaard.';
  end if;
  delete from public.logboek where organisatie_id = v_org;
  get diagnostics v_aantal = row_count;
  perform private.log('logboek geleegd', jsonb_build_object('regels', v_aantal), null);
  return v_aantal;
end $$;

-- ---------------------------------------------------------------------
-- 7. Platformbeheer: organisaties aanmaken en overzien
-- ---------------------------------------------------------------------

-- Overzicht zonder kiezers, stemmen of logboek van andere organisaties.
create or replace function public.organisaties_overzicht()
returns table (id uuid, naam text, slug text, status text, aangemaakt_at timestamptz,
               beheerders text, commissieleden int, verkiezingen int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_platformbeheerder() then
    raise exception 'Geen toegang';
  end if;
  return query
    select o.id, o.naam, o.slug, o.status, o.aangemaakt_at,
           (select string_agg(t.naam || ' <' || t.email || '>', ', ' order by t.naam)
              from public.toegang t where t.organisatie_id = o.id and t.rol = 'beheerder'),
           (select count(*)::int from public.toegang t where t.organisatie_id = o.id and t.rol = 'commissie'),
           (select count(*)::int from public.verkiezingen v where v.organisatie_id = o.id)
    from public.organisaties o
    order by o.naam;
end $$;

create or replace function public.organisatie_aanmaken(p_naam text, p_slug text,
                                                       p_beheerder_naam text, p_beheerder_email text)
returns uuid
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_naam text := btrim(coalesce(p_naam, ''));
  v_slug text := lower(btrim(coalesce(p_slug, '')));
  v_email text := lower(btrim(coalesce(p_beheerder_email, '')));
  v_id uuid;
begin
  if not public.is_platformbeheerder() then
    raise exception 'Geen toegang';
  end if;
  if v_naam = '' or length(v_naam) > 120 then
    raise exception 'Vul de naam van de organisatie in (maximaal 120 tekens).';
  end if;
  if v_slug !~ '^[a-z0-9][a-z0-9-]{1,40}$' then
    raise exception 'De korte naam mag alleen kleine letters, cijfers en streepjes bevatten (2 tot 41 tekens).';
  end if;
  if exists (select 1 from public.organisaties where slug = v_slug) then
    raise exception 'Deze korte naam is al in gebruik.';
  end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or btrim(coalesce(p_beheerder_naam, '')) = '' then
    raise exception 'Vul de naam en een geldig e-mailadres van de beheerder in.';
  end if;
  if exists (select 1 from public.toegang where email = v_email) then
    raise exception 'Dit e-mailadres hoort al bij een organisatie.';
  end if;
  -- Zelfde websiteadres als de organisatie van de platformbeheerder.
  insert into public.organisaties (naam, slug, site_url)
  values (v_naam, v_slug, (select site_url from public.organisaties where id = public.mijn_organisatie()))
  returning id into v_id;
  insert into public.toegang (email, naam, rol, user_id, organisatie_id)
  values (v_email, btrim(p_beheerder_naam), 'beheerder',
          (select id from auth.users where lower(email) = v_email limit 1), v_id);
  perform private.log('organisatie aangemaakt',
                      jsonb_build_object('naam', v_naam, 'slug', v_slug, 'beheerder', v_email), null);
  return v_id;
end $$;

create or replace function public.organisatie_status(p_id uuid, p_status text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not public.is_platformbeheerder() then
    raise exception 'Geen toegang';
  end if;
  if p_status not in ('demo', 'actief', 'verlopen') then
    raise exception 'Onbekende status';
  end if;
  update public.organisaties set status = p_status where id = p_id;
  if not found then
    raise exception 'Organisatie niet gevonden';
  end if;
  perform private.log('status organisatie gewijzigd',
                      jsonb_build_object('organisatie', p_id, 'status', p_status), null);
end $$;

-- Voor de functie commissie-uitnodigen (service role): is dit adres platformbeheerder?
create or replace function public.is_platformbeheerder_email(p_email text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.platformbeheerders where email = lower(btrim(p_email)))
$$;

-- ---------------------------------------------------------------------
-- 8. Rechten (Row Level Security)
-- ---------------------------------------------------------------------

alter table public.organisaties enable row level security;

drop policy if exists "eigen organisatie lezen" on public.organisaties;
create policy "eigen organisatie lezen" on public.organisaties
  for select using (id = public.mijn_organisatie() or public.is_platformbeheerder());
drop policy if exists "beheerder wijzigt huisstijl" on public.organisaties;
create policy "beheerder wijzigt huisstijl" on public.organisaties
  for update using (public.is_beheerder() and id = public.mijn_organisatie())
  with check (public.is_beheerder() and id = public.mijn_organisatie());

-- Een beheerder mag alleen de huisstijl wijzigen, niet de korte naam of de status.
revoke all on public.organisaties from anon, authenticated;
grant select on public.organisaties to authenticated;
grant update (naam, logo_url, site_url, thema, bedrijf_website) on public.organisaties to authenticated;

drop policy if exists "commissie leest toegang" on public.toegang;
create policy "commissie leest toegang" on public.toegang
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());

drop policy if exists "commissie leest verkiezingen" on public.verkiezingen;
create policy "commissie leest verkiezingen" on public.verkiezingen
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());
drop policy if exists "beheerder maakt verkiezing" on public.verkiezingen;
create policy "beheerder maakt verkiezing" on public.verkiezingen
  for insert with check (public.is_beheerder() and organisatie_id = public.mijn_organisatie());
drop policy if exists "beheerder wijzigt verkiezing" on public.verkiezingen;
create policy "beheerder wijzigt verkiezing" on public.verkiezingen
  for update using (public.is_beheerder() and organisatie_id = public.mijn_organisatie())
  with check (public.is_beheerder() and organisatie_id = public.mijn_organisatie());
drop policy if exists "beheerder verwijdert verkiezing" on public.verkiezingen;
create policy "beheerder verwijdert verkiezing" on public.verkiezingen
  for delete using (public.is_beheerder() and organisatie_id = public.mijn_organisatie());

drop policy if exists "commissie leest kandidaten" on public.kandidaten;
create policy "commissie leest kandidaten" on public.kandidaten
  for select using (public.is_commissie() and public.mag_verkiezing(verkiezing_id));
drop policy if exists "beheerder maakt kandidaat" on public.kandidaten;
create policy "beheerder maakt kandidaat" on public.kandidaten
  for insert with check (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));
drop policy if exists "beheerder wijzigt kandidaat" on public.kandidaten;
create policy "beheerder wijzigt kandidaat" on public.kandidaten
  for update using (public.is_beheerder() and public.mag_verkiezing(verkiezing_id))
  with check (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));
drop policy if exists "beheerder verwijdert kandidaat" on public.kandidaten;
create policy "beheerder verwijdert kandidaat" on public.kandidaten
  for delete using (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));

drop policy if exists "beheerder leest kiezers" on public.kiezers;
create policy "beheerder leest kiezers" on public.kiezers
  for select using (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));

drop policy if exists "commissie leest meldingen" on public.meldingen;
create policy "commissie leest meldingen" on public.meldingen
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());
drop policy if exists "commissie leest logboek" on public.logboek;
create policy "commissie leest logboek" on public.logboek
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());
drop policy if exists "beheerder leest wachtrij" on public.mail_wachtrij;
create policy "beheerder leest wachtrij" on public.mail_wachtrij
  for select using (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));

-- Logo's en foto's: elke organisatie in een eigen map (<organisatie-id>/...).
-- Bestaande bestanden blijven gewoon werken.
drop policy if exists "beheerder uploadt media" on storage.objects;
create policy "beheerder uploadt media" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'media' and public.is_beheerder()
    and (storage.foldername(name))[1] = public.mijn_organisatie()::text);
drop policy if exists "beheerder wijzigt media" on storage.objects;
create policy "beheerder wijzigt media" on storage.objects
  for update to authenticated using (
    bucket_id = 'media' and public.is_beheerder()
    and (storage.foldername(name))[1] = public.mijn_organisatie()::text);
drop policy if exists "beheerder verwijdert media" on storage.objects;
create policy "beheerder verwijdert media" on storage.objects
  for delete to authenticated using (
    bucket_id = 'media' and public.is_beheerder()
    and (storage.foldername(name))[1] = public.mijn_organisatie()::text);

-- Functies: standaard voor niemand, daarna precies toekennen.
revoke execute on all functions in schema public from public, anon, authenticated;
revoke execute on all functions in schema private from public, anon, authenticated;

grant execute on function public.stembiljet(text) to anon, authenticated;
grant execute on function public.stem_uitbrengen(text, uuid, boolean, text, text) to anon, authenticated;

grant execute on function public.mijn_rol(), public.is_beheerder(), public.is_commissie(),
                          public.mijn_account(), public.mijn_organisatie(), public.mijn_huisstijl(),
                          public.is_platformbeheerder(), public.mag_verkiezing(uuid)
                          to authenticated;
grant execute on function public.dashboard(uuid), public.melding_afhandelen(bigint, text),
                          public.meldingen_lijst(uuid),
                          public.kiezers_toevoegen(uuid, jsonb), public.kiezer_verwijderen(uuid),
                          public.kiezers_leegmaken(uuid),
                          public.samenvoeglijst(uuid, text), public.mail_inplannen(uuid, text),
                          public.commissie_uitnodigen(text, text), public.commissie_verwijderen(text),
                          public.commissie_lijst(), public.naam_wijzigen(text, text),
                          public.logboek_leegmaken(),
                          public.stemmen_vernietigen(uuid), public.vernietigen_verlopen(),
                          public.verkiezing_verwijderen(uuid, text),
                          public.organisaties_overzicht(), public.organisatie_aanmaken(text, text, text, text),
                          public.organisatie_status(uuid, text)
                          to authenticated;

grant execute on function public.mail_wachtrij_pakken(int), public.mail_resultaat(bigint, boolean, text, boolean),
                          public.is_platformbeheerder_email(text)
  to service_role;

commit;

-- Controle: dit moet 1 organisatie tonen met al je verkiezingen.
select o.naam, o.slug,
       (select count(*) from public.verkiezingen v where v.organisatie_id = o.id) as verkiezingen,
       (select count(*) from public.toegang t where t.organisatie_id = o.id) as accounts
from public.organisaties o;
