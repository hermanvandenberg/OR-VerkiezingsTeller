-- =====================================================================
-- OR-VerkiezingsTeller · update 009: kiesreglement en tijdlijn
-- Eenmalig uitvoeren in de SQL Editor van Supabase (Run), na update 008.
-- Twee keer uitvoeren kan geen kwaad.
--
-- Wat dit doet:
--  1. Nieuwe tabel reglementen: per organisatie (OR) één kiesreglement met
--     alle regels en termijnen. De OR kiest in de app een sjabloon (tkVH,
--     SER personenstelsel, SER lijstenstelsel, PVT of leeg) en past aan wat
--     afwijkt. Elke wijziging krijgt een nieuw versienummer en komt in het
--     logboek.
--  2. Verkiezingen krijgen: soort (regulier of tussentijds), stemdag, einde
--     zittingsperiode, een kopie van de regels en eventuele afwijkingen met
--     grondslag. Een latere wijziging van het reglement verandert dus nooit
--     een verkiezing die al loopt.
--  3. Nieuwe tabel verkiezing_taken: welke stap van de tijdlijn is klaar,
--     wanneer en door wie. Afvinken komt in het logboek.
--
-- Aan de stemmen verandert niets: stemmen blijven 100% anoniem.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Reglement per organisatie
-- ---------------------------------------------------------------------

create table if not exists public.reglementen (
  organisatie_id  uuid primary key references public.organisaties (id) on delete cascade,
  sjabloon        text not null default 'leeg' check (sjabloon ~ '^[a-z0-9_]{1,30}$'),
  regels          jsonb not null check (jsonb_typeof(regels) = 'object'),
  versie          int not null default 1,
  bijgewerkt_at   timestamptz not null default now(),
  bijgewerkt_door text
);

-- ---------------------------------------------------------------------
-- 2. Verkiezingen: soort, stemdag, zittingsperiode, regels
-- ---------------------------------------------------------------------

alter table public.verkiezingen add column if not exists soort text not null default 'regulier';
alter table public.verkiezingen add column if not exists stemdag date;
alter table public.verkiezingen add column if not exists einde_zitting date;
alter table public.verkiezingen add column if not exists regels jsonb;
alter table public.verkiezingen add column if not exists regels_versie int;
alter table public.verkiezingen add column if not exists afwijkingen jsonb not null default '{}'::jsonb;
alter table public.verkiezingen add column if not exists grondslag text;

do $do$
begin
  if not exists (select 1 from pg_constraint where conname = 'verkiezingen_soort_check') then
    alter table public.verkiezingen add constraint verkiezingen_soort_check
      check (soort in ('regulier', 'tussentijds'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'verkiezingen_afwijkingen_check') then
    alter table public.verkiezingen add constraint verkiezingen_afwijkingen_check
      check (jsonb_typeof(afwijkingen) = 'object');
  end if;
end $do$;

-- Bestaande verkiezingen: stemdag = eerste dag van de stemming.
update public.verkiezingen
   set stemdag = (start_at at time zone 'Europe/Amsterdam')::date
 where stemdag is null;

-- Nieuwe verkiezing: kopie van het reglement van de eigen organisatie.
create or replace function private.regels_kopieren() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  if new.regels is null then
    select regels, versie into r from public.reglementen where organisatie_id = new.organisatie_id;
    if found then
      new.regels := r.regels;
      new.regels_versie := r.versie;
    end if;
  end if;
  if new.stemdag is null then
    new.stemdag := (new.start_at at time zone 'Europe/Amsterdam')::date;
  end if;
  return new;
end $$;

-- Verschuift het startmoment in het beheerscherm, dan schuift de stemdag mee
-- (zolang die gelijk was aan de oude startdag).
create or replace function private.stemdag_volgen() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.start_at is distinct from old.start_at
     and old.stemdag = (old.start_at at time zone 'Europe/Amsterdam')::date
     and new.stemdag is not distinct from old.stemdag then
    new.stemdag := (new.start_at at time zone 'Europe/Amsterdam')::date;
  end if;
  return new;
end $$;

drop trigger if exists regels_kopieren on public.verkiezingen;
create trigger regels_kopieren before insert on public.verkiezingen
  for each row execute function private.regels_kopieren();
drop trigger if exists stemdag_volgen on public.verkiezingen;
create trigger stemdag_volgen before update on public.verkiezingen
  for each row execute function private.stemdag_volgen();

-- ---------------------------------------------------------------------
-- 3. Taken op de tijdlijn
-- ---------------------------------------------------------------------

create table if not exists public.verkiezing_taken (
  verkiezing_id  uuid not null references public.verkiezingen (id) on delete cascade,
  organisatie_id uuid not null references public.organisaties (id) on delete cascade,
  stap           text not null check (stap ~ '^[a-z_]{2,30}$'),
  klaar          boolean not null default false,
  afgerond_at    timestamptz,
  afgerond_door  text,
  notitie        text check (char_length(notitie) <= 500),
  primary key (verkiezing_id, stap)
);

-- ---------------------------------------------------------------------
-- 4. Functies
-- ---------------------------------------------------------------------

-- Reglement opslaan (alleen beheerder). Elke keer een nieuwe versie.
create or replace function public.reglement_opslaan(p_sjabloon text, p_regels jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare
  v_org uuid := public.mijn_organisatie();
  v_versie int;
begin
  if not public.is_beheerder() or v_org is null then
    raise exception 'Geen toegang';
  end if;
  if p_regels is null or jsonb_typeof(p_regels) <> 'object' then
    raise exception 'Het reglement is leeg of ongeldig';
  end if;
  if octet_length(p_regels::text) > 65536 then
    raise exception 'Het reglement is te groot';
  end if;
  insert into public.reglementen (organisatie_id, sjabloon, regels, versie, bijgewerkt_at, bijgewerkt_door)
  values (v_org, coalesce(nullif(p_sjabloon, ''), 'leeg'), p_regels, 1, now(), private.mijn_naam())
  on conflict (organisatie_id) do update
     set sjabloon = excluded.sjabloon, regels = excluded.regels,
         versie = public.reglementen.versie + 1,
         bijgewerkt_at = now(), bijgewerkt_door = excluded.bijgewerkt_door
  returning versie into v_versie;
  perform private.log('reglement opgeslagen',
                      jsonb_build_object('sjabloon', p_sjabloon, 'versie', v_versie), null);
  return v_versie;
end $$;

-- Tijdlijn van een verkiezing instellen (alleen beheerder).
-- p_regels_vernieuwen: neem de huidige versie van het reglement over
-- (alleen zolang de stemming nog niet is begonnen).
create or replace function public.tijdlijn_instellen(
  p_verkiezing uuid, p_soort text, p_stemdag date, p_einde_zitting date,
  p_afwijkingen jsonb, p_grondslag text, p_regels_vernieuwen boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v record;
  r record;
  v_afw jsonb := coalesce(p_afwijkingen, '{}'::jsonb);
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  if p_soort not in ('regulier', 'tussentijds') then
    raise exception 'Kies regulier of tussentijds';
  end if;
  if p_stemdag is null then
    raise exception 'Vul de stemdag in';
  end if;
  if p_einde_zitting is not null and p_einde_zitting < p_stemdag then
    raise exception 'Het einde van de zittingsperiode ligt vóór de stemdag';
  end if;
  if jsonb_typeof(v_afw) <> 'object' or octet_length(v_afw::text) > 16384 then
    raise exception 'De afwijkingen zijn ongeldig';
  end if;
  if v_afw <> '{}'::jsonb and coalesce(trim(p_grondslag), '') = '' then
    raise exception 'Vul de grondslag voor de afwijkingen in (bijvoorbeeld het OR-besluit)';
  end if;
  select * into v from public.verkiezingen where id = p_verkiezing;

  update public.verkiezingen
     set soort = p_soort, stemdag = p_stemdag, einde_zitting = p_einde_zitting,
         afwijkingen = v_afw, grondslag = nullif(trim(p_grondslag), '')
   where id = p_verkiezing;

  if v.regels is null or coalesce(p_regels_vernieuwen, false) then
    if v.regels is not null and v.start_at <= now() then
      raise exception 'De regels liggen vast zodra de stemming is begonnen';
    end if;
    select regels, versie into r from public.reglementen where organisatie_id = v.organisatie_id;
    if not found then
      raise exception 'Stel eerst het kiesreglement in';
    end if;
    update public.verkiezingen set regels = r.regels, regels_versie = r.versie where id = p_verkiezing;
  end if;

  perform private.log('tijdlijn ingesteld',
    jsonb_build_object('soort', p_soort, 'stemdag', p_stemdag, 'einde_zitting', p_einde_zitting,
                       'afwijkingen', v_afw, 'grondslag', nullif(trim(p_grondslag), '')),
    p_verkiezing);
end $$;

-- Stap afvinken of weer openzetten (beheerder en commissie).
create or replace function public.stap_afvinken(p_verkiezing uuid, p_stap text, p_klaar boolean, p_notitie text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_commissie() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  if p_stap !~ '^[a-z_]{2,30}$' then
    raise exception 'Onbekende stap';
  end if;
  insert into public.verkiezing_taken (verkiezing_id, organisatie_id, stap, klaar, afgerond_at, afgerond_door, notitie)
  values (p_verkiezing, public.mijn_organisatie(), p_stap, coalesce(p_klaar, false),
          case when p_klaar then now() end, case when p_klaar then private.mijn_naam() end,
          nullif(left(trim(coalesce(p_notitie, '')), 500), ''))
  on conflict (verkiezing_id, stap) do update
     set klaar = excluded.klaar, afgerond_at = excluded.afgerond_at,
         afgerond_door = excluded.afgerond_door, notitie = excluded.notitie;
  perform private.log(case when p_klaar then 'stap afgerond' else 'stap heropend' end,
                      jsonb_build_object('stap', p_stap, 'notitie', nullif(trim(coalesce(p_notitie, '')), '')),
                      p_verkiezing);
end $$;

-- ---------------------------------------------------------------------
-- 5. Rechten
-- ---------------------------------------------------------------------

alter table public.reglementen enable row level security;
alter table public.verkiezing_taken enable row level security;

drop policy if exists "commissie leest reglement" on public.reglementen;
create policy "commissie leest reglement" on public.reglementen
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());
drop policy if exists "commissie leest taken" on public.verkiezing_taken;
create policy "commissie leest taken" on public.verkiezing_taken
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());

-- Schrijven alleen via de functies hierboven.
revoke all on public.reglementen, public.verkiezing_taken from anon, authenticated;
grant select on public.reglementen, public.verkiezing_taken to authenticated;

-- De nieuwe kolommen van verkiezingen alleen via tijdlijn_instellen.
revoke update (soort, stemdag, einde_zitting, regels, regels_versie, afwijkingen, grondslag)
  on public.verkiezingen from authenticated;
do $do$
declare
  kolommen text;
begin
  -- Tabelbrede update-rechten vervangen door rechten op de bestaande kolommen.
  select string_agg(quote_ident(column_name), ', ') into kolommen
    from information_schema.columns
   where table_schema = 'public' and table_name = 'verkiezingen'
     and column_name not in ('id', 'organisatie_id', 'soort', 'stemdag', 'einde_zitting', 'regels',
                             'regels_versie', 'afwijkingen', 'grondslag', 'vernietigd_at', 'uitslag_archief',
                             'aangemaakt_at');
  execute 'revoke update on public.verkiezingen from authenticated';
  execute format('grant update (%s) on public.verkiezingen to authenticated', kolommen);
end $do$;

revoke execute on function public.reglement_opslaan(text, jsonb),
                           public.tijdlijn_instellen(uuid, text, date, date, jsonb, text, boolean),
                           public.stap_afvinken(uuid, text, boolean, text),
                           private.regels_kopieren(), private.stemdag_volgen()
  from public, anon, authenticated;
grant execute on function public.reglement_opslaan(text, jsonb),
                          public.tijdlijn_instellen(uuid, text, date, date, jsonb, text, boolean),
                          public.stap_afvinken(uuid, text, boolean, text)
  to authenticated;

commit;

-- Controle: per organisatie het reglement en het aantal verkiezingen met een stemdag.
select o.naam,
       coalesce(r.sjabloon, '(nog geen reglement)') as reglement,
       (select count(*) from public.verkiezingen v where v.organisatie_id = o.id and v.stemdag is not null) as verkiezingen
from public.organisaties o
left join public.reglementen r on r.organisatie_id = o.id;
