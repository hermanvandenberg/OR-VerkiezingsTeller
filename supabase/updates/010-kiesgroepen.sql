-- =====================================================================
-- OR-VerkiezingsTeller · update 010: kiesgroepen en stembiljet met meerdere keuzes
-- Eenmalig uitvoeren in de SQL Editor van Supabase (Run), na update 009.
-- Twee keer uitvoeren kan geen kwaad.
--
-- Wat dit doet:
--  1. Nieuwe tabel kiesgroepen per verkiezing (naam, zetels, minimum,
--     maximum). Kiezers en kandidaten krijgen een kiesgroep.
--  2. Het stembiljet volgt de stemregels uit het reglement van de
--     verkiezing: stemmen op de eigen kiesgroep of op alle kiesgroepen,
--     één keuze, maximaal of precies het aantal zetels, blanco wel of niet.
--     De database controleert het aantal keuzes vóór het opslaan, zodat
--     een ongeldig biljet niet kan ontstaan.
--  3. Een kiesgroep met niet meer kandidaten dan zetels heeft geen stemming
--     nodig: de kandidaten zijn gekozen en de kiezers van die kiesgroep
--     krijgen geen stemlink.
--  4. De uitslag wordt per kiesgroep geteld (ook in het archief na het
--     vernietigen van de stemmen).
--  5. Een verkiezing die al gehouden is (zoals de tussentijdse verkiezing
--     van november 2026) kun je op de tijdlijn op "Tussentijds" zetten
--     zonder dat hij de regels van het nieuwe reglement krijgt.
--
-- Stemmen blijven 100% anoniem: elke keuze is een losse regel zonder
-- kiezer, tijdstip of biljetnummer. Verkiezingen zonder vastgezette regels
-- (zoals die van november 2026) werken zoals altijd: één keuze, blanco mag.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1. Tabellen
-- ---------------------------------------------------------------------

create table if not exists public.kiesgroepen (
  id             uuid primary key default gen_random_uuid(),
  verkiezing_id  uuid not null references public.verkiezingen (id) on delete cascade,
  organisatie_id uuid not null references public.organisaties (id) on delete cascade,
  naam           text not null check (char_length(trim(naam)) between 1 and 60),
  zetels         int not null default 1 check (zetels between 0 and 99),
  minimum        int not null default 0 check (minimum between 0 and 99),
  maximum        int not null default 0 check (maximum between 0 and 99),
  volgorde       int not null default 0,
  unique (verkiezing_id, naam)
);

alter table public.kiezers    add column if not exists kiesgroep_id uuid references public.kiesgroepen (id) on delete set null;
alter table public.kandidaten add column if not exists kiesgroep_id uuid references public.kiesgroepen (id) on delete set null;
alter table public.stemmen    add column if not exists kiesgroep_id uuid references public.kiesgroepen (id) on delete set null;

create index if not exists kiezers_kiesgroep on public.kiezers (kiesgroep_id);
create index if not exists kandidaten_kiesgroep on public.kandidaten (kiesgroep_id);
create index if not exists stemmen_verkiezing on public.stemmen (verkiezing_id, kiesgroep_id);

-- Organisatie vanzelf invullen, wijzigen alleen vóór de start.
create or replace function private.kiesgroep_bewaken() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_verkiezing uuid := case when tg_op = 'DELETE' then old.verkiezing_id else new.verkiezing_id end;
  v_start timestamptz;
begin
  select start_at into v_start from public.verkiezingen where id = v_verkiezing;
  -- Bij het verwijderen van een hele verkiezing (cascade) is de verkiezing al weg.
  if v_start is not null and v_start <= now() then
    raise exception 'Kiesgroepen liggen vast zodra de stemming is begonnen';
  end if;
  if tg_op = 'INSERT' then
    new.organisatie_id := (select organisatie_id from public.verkiezingen where id = new.verkiezing_id);
  elsif tg_op = 'UPDATE' and (new.verkiezing_id <> old.verkiezing_id or new.organisatie_id <> old.organisatie_id) then
    raise exception 'Een kiesgroep kan niet naar een andere verkiezing';
  end if;
  if v_start is not null then
    perform private.log('kiesgroep ' || lower(tg_op),
                        jsonb_build_object('naam', case when tg_op = 'DELETE' then old.naam else new.naam end,
                                           'zetels', case when tg_op = 'DELETE' then old.zetels else new.zetels end),
                        v_verkiezing);
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

drop trigger if exists kiesgroep_bewaken on public.kiesgroepen;
create trigger kiesgroep_bewaken before insert or update or delete on public.kiesgroepen
  for each row execute function private.kiesgroep_bewaken();

-- Kiesgroep van een kiezer of kandidaat moet bij dezelfde verkiezing horen.
create or replace function private.kiesgroep_controleren() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.kiesgroep_id is not null and not exists (
       select 1 from public.kiesgroepen g where g.id = new.kiesgroep_id and g.verkiezing_id = new.verkiezing_id) then
    raise exception 'Deze kiesgroep hoort niet bij deze verkiezing';
  end if;
  return new;
end $$;

drop trigger if exists kiesgroep_controleren on public.kiezers;
create trigger kiesgroep_controleren before insert or update of kiesgroep_id on public.kiezers
  for each row execute function private.kiesgroep_controleren();
drop trigger if exists kiesgroep_controleren on public.kandidaten;
create trigger kiesgroep_controleren before insert or update of kiesgroep_id on public.kandidaten
  for each row execute function private.kiesgroep_controleren();

-- ---------------------------------------------------------------------
-- 2. Stemregels en het stembiljet
-- ---------------------------------------------------------------------

-- Stemregels van een verkiezing: uit de vastgezette regels, met afwijkingen
-- van een tussentijdse verkiezing. Zonder regels: één keuze, blanco mag.
create or replace function private.stemregels(v public.verkiezingen) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'keuzes', coalesce(v.afwijkingen ->> 'stemmen.keuzes', v.regels #>> '{stemmen,keuzes}', 'een'),
    'wie',    coalesce(v.afwijkingen ->> 'stemmen.wie', v.regels #>> '{stemmen,wie}', 'alle'),
    'blanco', coalesce((v.afwijkingen ->> 'stemmen.blanco')::boolean, (v.regels #>> '{stemmen,blanco}')::boolean, true),
    'zetels', greatest(1, coalesce((v.afwijkingen ->> 'samenstelling.zetels')::int,
                                   (v.regels #>> '{samenstelling,zetels}')::int, 1)))
$$;

-- Heeft een kiesgroep geen stemming nodig? (niet meer kandidaten dan zetels)
create or replace function private.geen_stemming(p_kiesgroep uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (select count(*) from public.kandidaten c where c.kiesgroep_id = g.id) <= g.zetels
  from public.kiesgroepen g where g.id = p_kiesgroep
$$;

-- Onderdelen van het stembiljet voor een kiezer. Elk onderdeel: een
-- kiesgroep (of alle kandidaten als er geen kiesgroepen zijn), met het
-- minimum en maximum aantal keuzes en de kandidaten.
-- Geeft null als de kiezer niet hoeft te stemmen.
create or replace function private.biljet_onderdelen(p_kiezer uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  k public.kiezers;
  v public.verkiezingen;
  r jsonb;
  g record;
  v_uit jsonb := '[]'::jsonb;
  v_n int;
  v_aantal int;
  v_min int;
  v_max int;
begin
  select * into k from public.kiezers where id = p_kiezer;
  select * into v from public.verkiezingen where id = k.verkiezing_id;
  r := private.stemregels(v);

  if not exists (select 1 from public.kiesgroepen where verkiezing_id = v.id) then
    v_aantal := (select count(*) from public.kandidaten where verkiezing_id = v.id);
    -- Met vastgezette regels: niet meer kandidaten dan zetels = geen stemming nodig.
    if v.regels is not null and v_aantal <= (r ->> 'zetels')::int then
      return null;
    end if;
    v_n := case when r ->> 'keuzes' = 'een' then 1 else least((r ->> 'zetels')::int, v_aantal) end;
    return jsonb_build_array(jsonb_build_object(
      'kiesgroep_id', null, 'naam', null, 'zetels', (r ->> 'zetels')::int,
      'min', case when r ->> 'keuzes' = 'precies' then v_n else 1 end,
      'max', v_n,
      'kandidaten', (select coalesce(jsonb_agg(c.id order by c.volgorde, c.naam), '[]'::jsonb)
                       from public.kandidaten c where c.verkiezing_id = v.id)));
  end if;

  for g in
    select * from public.kiesgroepen
     where verkiezing_id = v.id
       and (r ->> 'wie' = 'alle' or id = k.kiesgroep_id)
     order by volgorde, naam
  loop
    v_aantal := (select count(*) from public.kandidaten where kiesgroep_id = g.id);
    if v_aantal <= g.zetels then
      continue;  -- geen stemming nodig in deze kiesgroep
    end if;
    v_max := case when r ->> 'keuzes' = 'een' then 1 else g.zetels end;
    v_min := case when r ->> 'keuzes' = 'precies' then v_max else 1 end;
    v_uit := v_uit || jsonb_build_object(
      'kiesgroep_id', g.id, 'naam', g.naam, 'zetels', g.zetels, 'min', v_min, 'max', v_max,
      'kandidaten', (select coalesce(jsonb_agg(c.id order by c.volgorde, c.naam), '[]'::jsonb)
                       from public.kandidaten c where c.kiesgroep_id = g.id));
  end loop;
  if jsonb_array_length(v_uit) = 0 then
    return null;
  end if;
  return v_uit;
end $$;

-- Moet deze kiezer een stemlink krijgen?
create or replace function private.moet_stemmen(p_kiezer uuid) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  k public.kiezers;
  v public.verkiezingen;
begin
  select * into k from public.kiezers where id = p_kiezer;
  select * into v from public.verkiezingen where id = k.verkiezing_id;
  if not exists (select 1 from public.kiesgroepen where verkiezing_id = v.id) then
    return true;
  end if;
  if private.stemregels(v) ->> 'wie' = 'eigen_kiesgroep' and k.kiesgroep_id is null then
    return true;  -- nog niet ingedeeld: de stempagina meldt dat
  end if;
  return private.biljet_onderdelen(p_kiezer) is not null;
end $$;

create or replace function public.stembiljet(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_kiezer uuid;
  k public.kiezers;
  v public.verkiezingen;
  o public.organisaties;
  r jsonb;
  v_onderdelen jsonb;
  v_fout text;
begin
  v_kiezer := private.kiezer_bij_token(p_token);
  if v_kiezer is null then
    perform private.ongeldige_poging();
    return jsonb_build_object('fout', 'ongeldig');
  end if;
  select * into k from public.kiezers where id = v_kiezer;
  select * into v from public.verkiezingen where id = k.verkiezing_id;
  select * into o from public.organisaties where id = v.organisatie_id;
  r := private.stemregels(v);
  if exists (select 1 from public.kiesgroepen where verkiezing_id = v.id)
     and r ->> 'wie' = 'eigen_kiesgroep' and k.kiesgroep_id is null then
    v_fout := 'geen_kiesgroep';
  else
    v_onderdelen := private.biljet_onderdelen(k.id);
    if v_onderdelen is null then
      v_fout := 'geen_stemming';
    end if;
  end if;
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
    'blanco', (r ->> 'blanco')::boolean,
    'keuzes', r ->> 'keuzes',
    'melding', v_fout,
    'kiesgroep', (select g.naam from public.kiesgroepen g where g.id = k.kiesgroep_id),
    'onderdelen', coalesce(v_onderdelen, '[]'::jsonb),
    'kandidaten', coalesce((
      select jsonb_agg(jsonb_build_object('id', c.id, 'naam', c.naam, 'functie', c.functie,
                                          'tekst', c.tekst, 'foto_url', c.foto_url, 'kiesgroep_id', c.kiesgroep_id)
                       order by c.volgorde, c.naam)
      from public.kandidaten c
      where c.verkiezing_id = v.id
        and (v_onderdelen is null or exists (
              select 1 from jsonb_array_elements(v_onderdelen) d, jsonb_array_elements_text(d -> 'kandidaten') x
              where x::uuid = c.id))), '[]'::jsonb));
end $$;

-- Stem uitbrengen met één of meer keuzes. p_onthouden = blanco.
create or replace function public.stem_uitbrengen_keuzes(p_token text, p_keuzes uuid[], p_onthouden boolean)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_kiezer uuid;
  k public.kiezers;
  v public.verkiezingen;
  r jsonb;
  v_onderdelen jsonb;
  d jsonb;
  v_keuzes uuid[] := coalesce(p_keuzes, '{}');
  v_toegestaan uuid[] := '{}';
  v_in_deel int;
begin
  v_kiezer := private.kiezer_bij_token(p_token);
  if v_kiezer is null then
    perform private.ongeldige_poging();
    return jsonb_build_object('fout', 'ongeldig');
  end if;

  -- Rij vergrendelen zodat twee gelijktijdige pogingen niet allebei slagen.
  select * into k from public.kiezers where id = v_kiezer for update;
  select * into v from public.verkiezingen where id = k.verkiezing_id;

  if k.gestemd then
    update public.meldingen
       set aantal = aantal + 1
     where kiezer_id = k.id and soort = 'opnieuw_geprobeerd' and status = 'open';
    if not found then
      insert into public.meldingen (verkiezing_id, soort, omschrijving, kiezer_id)
      values (v.id, 'opnieuw_geprobeerd',
              'Iemand probeerde opnieuw te stemmen met een link die al gebruikt is. De eerste stem blijft gelden.',
              k.id);
    end if;
    return jsonb_build_object('fout', 'al_gestemd');
  end if;

  if private.status_van(v) = 'nog_niet_open' then
    return jsonb_build_object('fout', 'nog_niet_open');
  elsif private.status_van(v) = 'gesloten' then
    return jsonb_build_object('fout', 'gesloten');
  end if;

  r := private.stemregels(v);
  v_onderdelen := private.biljet_onderdelen(k.id);
  if v_onderdelen is null then
    return jsonb_build_object('fout', 'geen_stemming');
  end if;

  if coalesce(p_onthouden, false) then
    if not (r ->> 'blanco')::boolean then
      return jsonb_build_object('fout', 'geen_blanco');
    end if;
    if cardinality(v_keuzes) > 0 then
      return jsonb_build_object('fout', 'geen_keuze');
    end if;
    -- Eén blanco regel per onderdeel, zodat blanco per kiesgroep geteld kan worden.
    insert into public.stemmen (verkiezing_id, kandidaat_id, kiesgroep_id, status)
    select v.id, null, nullif(e ->> 'kiesgroep_id', '')::uuid, 'geldig'
      from jsonb_array_elements(v_onderdelen) e;
  else
    if cardinality(v_keuzes) <> (select count(distinct x) from unnest(v_keuzes) x) then
      return jsonb_build_object('fout', 'geen_keuze');  -- dubbele keuze
    end if;
    for d in select * from jsonb_array_elements(v_onderdelen) loop
      v_in_deel := (select count(*) from unnest(v_keuzes) x
                     where x::text in (select jsonb_array_elements_text(d -> 'kandidaten')));
      if v_in_deel < (d ->> 'min')::int or v_in_deel > (d ->> 'max')::int then
        return jsonb_build_object('fout', 'aantal', 'kiesgroep', d ->> 'naam',
                                  'min', (d ->> 'min')::int, 'max', (d ->> 'max')::int);
      end if;
      v_toegestaan := v_toegestaan || array(select jsonb_array_elements_text(d -> 'kandidaten')::uuid);
    end loop;
    if cardinality(v_keuzes) = 0 or not (v_keuzes <@ v_toegestaan) then
      return jsonb_build_object('fout', 'geen_keuze');
    end if;
    -- Elke keuze een losse regel: geen biljetnummer, geen kiezer, geen tijdstip.
    insert into public.stemmen (verkiezing_id, kandidaat_id, kiesgroep_id, status)
    select v.id, c.id, c.kiesgroep_id, 'geldig'
      from public.kandidaten c
     where c.id = any (v_keuzes)
     order by random();
  end if;

  update public.kiezers set gestemd = true where id = k.id;
  return jsonb_build_object('ok', true);
end $$;

-- De oude functie (één keuze) blijft werken voor een stempagina die nog open
-- stond, en volgt dezelfde regels.
create or replace function public.stem_uitbrengen(
  p_token text, p_kandidaat uuid, p_onthouden boolean,
  p_naam text default null, p_email text default null
) returns jsonb
language sql volatile security definer set search_path = '' as $$
  select public.stem_uitbrengen_keuzes(
    p_token, case when p_kandidaat is null then '{}'::uuid[] else array[p_kandidaat] end, p_onthouden)
$$;

-- ---------------------------------------------------------------------
-- 3. Stemlinks alleen voor kiezers die moeten stemmen
-- ---------------------------------------------------------------------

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
    update public.kiezers k set uitgenodigd_at = coalesce(k.uitgenodigd_at, now())
     where k.verkiezing_id = p_verkiezing and private.moet_stemmen(k.id);
  end if;
  perform private.log('samenvoeglijst gemaakt', jsonb_build_object('soort', p_soort), p_verkiezing);
  return query
    select k.naam, k.email, v_site || '/stem.html#' || private.token_voor(k.id, k.token_versie)
    from public.kiezers k
    where k.verkiezing_id = p_verkiezing
      and (p_soort = 'uitnodiging' or not k.gestemd)
      and private.moet_stemmen(k.id)
    order by k.naam, k.email;
end $$;

create or replace function private.mail_inplannen(p_verkiezing uuid, p_soort text) returns int
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_aantal int;
begin
  if p_soort = 'uitnodiging' then
    insert into public.mail_wachtrij (verkiezing_id, kiezer_id, soort)
    select k.verkiezing_id, k.id, 'uitnodiging'
    from public.kiezers k
    where k.verkiezing_id = p_verkiezing and k.uitgenodigd_at is null
      and private.moet_stemmen(k.id)
      and not exists (select 1 from public.mail_wachtrij w
                      where w.kiezer_id = k.id and w.soort = 'uitnodiging' and w.status in ('wacht', 'bezig'));
  elsif p_soort = 'herinnering' then
    insert into public.mail_wachtrij (verkiezing_id, kiezer_id, soort)
    select k.verkiezing_id, k.id, 'herinnering'
    from public.kiezers k
    where k.verkiezing_id = p_verkiezing and not k.gestemd and k.uitgenodigd_at is not null
      and private.moet_stemmen(k.id)
      and not exists (select 1 from public.mail_wachtrij w
                      where w.kiezer_id = k.id and w.status in ('wacht', 'bezig'));
  else
    raise exception 'Onbekende soort';
  end if;
  get diagnostics v_aantal = row_count;
  return v_aantal;
end $$;

-- ---------------------------------------------------------------------
-- 4. Kiezers met kiesgroep importeren en indelen
-- ---------------------------------------------------------------------

-- Lijst: [{ "email": ..., "naam": ..., "kiesgroep": "Vloot" }]. Een onbekende
-- kiesgroepnaam wordt geteld als "zonder kiesgroep".
create or replace function public.kiezers_toevoegen(p_verkiezing uuid, p_lijst jsonb) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  r jsonb;
  v_email text;
  v_groep uuid;
  v_groepnaam text;
  v_nieuw int := 0;
  v_dubbel int := 0;
  v_ongeldig int := 0;
  v_onbekend int := 0;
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
    v_groepnaam := nullif(trim(coalesce(r ->> 'kiesgroep', '')), '');
    v_groep := null;
    if v_groepnaam is not null then
      select id into v_groep from public.kiesgroepen
       where verkiezing_id = p_verkiezing and lower(naam) = lower(v_groepnaam);
      if v_groep is null then
        v_onbekend := v_onbekend + 1;
      end if;
    end if;
    insert into public.kiezers (verkiezing_id, naam, email, kiesgroep_id)
    values (p_verkiezing, left(trim(coalesce(r ->> 'naam', '')), 200), v_email, v_groep)
    on conflict (verkiezing_id, email) do nothing;
    if found then
      v_nieuw := v_nieuw + 1;
    else
      v_dubbel := v_dubbel + 1;
      update public.kiezers set naam = left(trim(r ->> 'naam'), 200)
       where verkiezing_id = p_verkiezing and email = v_email and naam = ''
         and trim(coalesce(r ->> 'naam', '')) <> '';
      if v_groep is not null then
        update public.kiezers set kiesgroep_id = v_groep
         where verkiezing_id = p_verkiezing and email = v_email and not gestemd;
      end if;
    end if;
  end loop;
  perform private.log('kiezers toegevoegd',
                      jsonb_build_object('nieuw', v_nieuw, 'dubbel', v_dubbel, 'ongeldig', v_ongeldig,
                                         'onbekende_kiesgroep', v_onbekend),
                      p_verkiezing);
  return jsonb_build_object('nieuw', v_nieuw, 'dubbel', v_dubbel, 'ongeldig', v_ongeldig,
                            'onbekende_kiesgroep', v_onbekend);
end $$;

-- Eén kiezer in een kiesgroep zetten (of eruit, met null). Niet meer na het stemmen.
create or replace function public.kiezer_kiesgroep(p_kiezer uuid, p_kiesgroep uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  k public.kiezers;
begin
  if not public.is_beheerder() then
    raise exception 'Geen toegang';
  end if;
  select * into k from public.kiezers where id = p_kiezer;
  if not found then
    raise exception 'Kiezer niet gevonden';
  end if;
  perform private.eigen_verkiezing(k.verkiezing_id);
  if k.gestemd then
    raise exception 'Deze kiezer heeft al gestemd';
  end if;
  update public.kiezers set kiesgroep_id = p_kiesgroep where id = p_kiezer;
  perform private.log('kiezer ingedeeld',
                      jsonb_build_object('kiesgroep', (select naam from public.kiesgroepen where id = p_kiesgroep)),
                      k.verkiezing_id);
end $$;

-- Overzicht van de kiesgroepen voor beheer en commissie (aantallen, geen namen).
create or replace function public.kiesgroepen_overzicht(p_verkiezing uuid)
returns table (id uuid, naam text, zetels int, minimum int, maximum int, volgorde int,
               kiezers bigint, kandidaten bigint, geen_stemming boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_commissie() then
    raise exception 'Geen toegang';
  end if;
  perform private.eigen_verkiezing(p_verkiezing);
  return query
    select g.id, g.naam, g.zetels, g.minimum, g.maximum, g.volgorde,
           (select count(*) from public.kiezers k where k.kiesgroep_id = g.id),
           (select count(*) from public.kandidaten c where c.kiesgroep_id = g.id),
           coalesce(private.geen_stemming(g.id), false)
      from public.kiesgroepen g
     where g.verkiezing_id = p_verkiezing
     order by g.volgorde, g.naam;
end $$;

-- ---------------------------------------------------------------------
-- 5. Uitslag per kiesgroep
-- ---------------------------------------------------------------------

create or replace function private.uitslag_kiesgroepen(p_verkiezing uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'naam', g.naam, 'zetels', g.zetels, 'minimum', g.minimum, 'maximum', g.maximum,
           'kiezers', (select count(*) from public.kiezers k where k.kiesgroep_id = g.id),
           'gestemd', (select count(*) from public.kiezers k where k.kiesgroep_id = g.id and k.gestemd),
           'geen_stemming', coalesce(private.geen_stemming(g.id), false),
           'blanco', (select count(*) from public.stemmen s
                       where s.verkiezing_id = p_verkiezing and s.kiesgroep_id = g.id
                         and s.kandidaat_id is null and s.status = 'geldig'),
           'kandidaten', (select coalesce(jsonb_agg(jsonb_build_object(
                             'naam', c.naam,
                             'stemmen', (select count(*) from public.stemmen s
                                          where s.kandidaat_id = c.id and s.status = 'geldig'))
                             order by c.volgorde, c.naam), '[]'::jsonb)
                            from public.kandidaten c where c.kiesgroep_id = g.id))
         order by g.volgorde, g.naam), '[]'::jsonb)
  from public.kiesgroepen g where g.verkiezing_id = p_verkiezing
$$;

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
      'stemregels', private.stemregels(v),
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
    'stemregels', private.stemregels(v),
    'vernietigen_op', v.vernietigen_op,
    'vernietigd_at', null,
    -- Kiezers in een kiesgroep zonder stemming tellen niet mee voor de opkomst.
    'kiezers', (select count(*) from public.kiezers k where k.verkiezing_id = v.id and private.moet_stemmen(k.id)),
    'gestemd', (select count(*) from public.kiezers where verkiezing_id = v.id and gestemd),
    'apart', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'apart'),
    'afgekeurd', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'afgekeurd'),
    'open_meldingen', (select count(*) from public.meldingen m
                       where (m.verkiezing_id = v.id
                              or (m.verkiezing_id is null and m.organisatie_id = v.organisatie_id))
                         and m.status = 'open'),
    'uitslag', case when v_zichtbaar then private.uitslag_tellen(v.id) else null end,
    'kiesgroepen', case when v_zichtbaar then private.uitslag_kiesgroepen(v.id)
                        else (select coalesce(jsonb_agg(jsonb_build_object(
                                'naam', g.naam, 'zetels', g.zetels,
                                'kiezers', (select count(*) from public.kiezers k where k.kiesgroep_id = g.id),
                                'gestemd', (select count(*) from public.kiezers k where k.kiesgroep_id = g.id and k.gestemd),
                                'geen_stemming', coalesce(private.geen_stemming(g.id), false))
                              order by g.volgorde, g.naam), '[]'::jsonb)
                              from public.kiesgroepen g where g.verkiezing_id = v.id) end
  );
end $$;

-- Archief bij het vernietigen: ook de uitslag per kiesgroep bewaren.
create or replace function private.stemmen_vernietigen(p_verkiezing uuid) returns void
language plpgsql volatile security definer set search_path = '' as $$
declare
  v public.verkiezingen;
  v_archief jsonb;
begin
  select * into v from public.verkiezingen where id = p_verkiezing for update;
  if not found then
    raise exception 'Verkiezing niet gevonden';
  end if;
  if v.vernietigd_at is not null then
    return;
  end if;
  if private.status_van(v) <> 'gesloten' then
    raise exception 'Stemmen kunnen pas vernietigd worden als de stemming gesloten is';
  end if;

  v_archief := jsonb_build_object(
    'kiezers', (select count(*) from public.kiezers k where k.verkiezing_id = v.id and private.moet_stemmen(k.id)),
    'gestemd', (select count(*) from public.kiezers where verkiezing_id = v.id and gestemd),
    'apart', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'apart'),
    'afgekeurd', (select count(*) from public.stemmen where verkiezing_id = v.id and status = 'afgekeurd'),
    'uitslag', private.uitslag_tellen(v.id),
    'kiesgroepen', private.uitslag_kiesgroepen(v.id));

  perform set_config('or.vernietigen', 'aan', true);
  update public.verkiezingen set vernietigd_at = now(), uitslag_archief = v_archief where id = v.id;
  perform set_config('or.vernietigen', '', true);

  delete from public.meldingen where verkiezing_id = v.id;
  delete from public.mail_wachtrij where verkiezing_id = v.id;
  delete from public.stemmen where verkiezing_id = v.id;
  delete from public.kiezers where verkiezing_id = v.id;
end $$;

-- ---------------------------------------------------------------------
-- 6. Soort van een eerdere verkiezing aanpassen (bv. tussentijds)
-- ---------------------------------------------------------------------

-- Bij "Instellen" op de tijdlijn kreeg een verkiezing die al gehouden was
-- het huidige reglement mee. Dat klopt niet: er is toen gestemd zonder die
-- regels (één keuze). Die verkiezingen krijgen hun oude stemregels terug.
update public.verkiezingen
   set regels = null, regels_versie = null
 where regels is not null
   and start_at < timestamptz '2026-12-07 00:00 Europe/Amsterdam';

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

  -- Een verkiezing die al begonnen is houdt de regels waarmee gestemd is:
  -- zonder vastgezette regels blijft het één keuze per kiezer.
  if (v.regels is null and v.start_at > now()) or coalesce(p_regels_vernieuwen, false) then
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

-- ---------------------------------------------------------------------
-- 7. Rechten
-- ---------------------------------------------------------------------

alter table public.kiesgroepen enable row level security;

drop policy if exists "commissie leest kiesgroepen" on public.kiesgroepen;
create policy "commissie leest kiesgroepen" on public.kiesgroepen
  for select using (public.is_commissie() and organisatie_id = public.mijn_organisatie());
drop policy if exists "beheerder maakt kiesgroep" on public.kiesgroepen;
create policy "beheerder maakt kiesgroep" on public.kiesgroepen
  for insert with check (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));
drop policy if exists "beheerder wijzigt kiesgroep" on public.kiesgroepen;
create policy "beheerder wijzigt kiesgroep" on public.kiesgroepen
  for update using (public.is_beheerder() and organisatie_id = public.mijn_organisatie())
  with check (public.is_beheerder() and public.mag_verkiezing(verkiezing_id));
drop policy if exists "beheerder verwijdert kiesgroep" on public.kiesgroepen;
create policy "beheerder verwijdert kiesgroep" on public.kiesgroepen
  for delete using (public.is_beheerder() and organisatie_id = public.mijn_organisatie());

revoke all on public.kiesgroepen from anon, authenticated;
grant select, insert, delete on public.kiesgroepen to authenticated;
grant update (naam, zetels, minimum, maximum, volgorde) on public.kiesgroepen to authenticated;

revoke execute on function private.kiesgroep_bewaken(), private.kiesgroep_controleren(),
                           private.stemregels(public.verkiezingen), private.geen_stemming(uuid),
                           private.biljet_onderdelen(uuid), private.moet_stemmen(uuid),
                           private.uitslag_kiesgroepen(uuid), private.stemmen_vernietigen(uuid),
                           private.mail_inplannen(uuid, text),
                           public.stembiljet(text), public.stem_uitbrengen_keuzes(text, uuid[], boolean),
                           public.stem_uitbrengen(text, uuid, boolean, text, text),
                           public.samenvoeglijst(uuid, text), public.kiezers_toevoegen(uuid, jsonb),
                           public.kiezer_kiesgroep(uuid, uuid), public.kiesgroepen_overzicht(uuid),
                           public.dashboard(uuid)
  from public, anon, authenticated;

grant execute on function public.stembiljet(text), public.stem_uitbrengen_keuzes(text, uuid[], boolean),
                          public.stem_uitbrengen(text, uuid, boolean, text, text)
  to anon, authenticated;
grant execute on function public.samenvoeglijst(uuid, text), public.kiezers_toevoegen(uuid, jsonb),
                          public.kiezer_kiesgroep(uuid, uuid), public.kiesgroepen_overzicht(uuid),
                          public.dashboard(uuid)
  to authenticated;

commit;

-- Controle: per verkiezing de stemregels en het aantal kiesgroepen.
select v.titel, private.stemregels(v) as stemregels,
       (select count(*) from public.kiesgroepen g where g.verkiezing_id = v.id) as kiesgroepen
from public.verkiezingen v
order by v.stemdag desc nulls last;
