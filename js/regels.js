// Kiesreglement en tijdlijn: sjablonen, de 14 stappen en het terugrekenen van datums.
// Termijnen staan in dagen ten opzichte van de stemdag (T): -91 is 13 weken ervoor.
import { t, el } from "./gemeen.js?v=20261207b";

// De 14 stappen van het voortraject, in volgorde.
// wie: wie de stap normaal uitvoert. soort: "uiterlijk" (deadline), "periode" (van-tot) of "moment".
export const STAPPEN = [
  { sleutel: "aanmaken", titel: "Verkiezing aanmaken", wat: "Soort kiezen (regulier of tussentijds), stemdag en einde zittingsperiode invullen. De app rekent alle andere datums terug.", soort: "uiterlijk" },
  { sleutel: "commissie", titel: "Verkiezingscommissie", wat: "De OR stelt de verkiezingscommissie in en wijst de secretaris aan. Eventueel stembureaus.", soort: "uiterlijk" },
  { sleutel: "bekendmaken", titel: "Datum bekendmaken", wat: "Stemdag en tijden naar ondernemer, collega's en vakbonden.", soort: "uiterlijk" },
  { sleutel: "kiezerslijst", titel: "Kiezerslijst bekendmaken", wat: "Lijst van kiesgerechtigden en verkiesbaren (per kiesgroep) bekendmaken. Collega's kunnen een fout melden.", soort: "uiterlijk" },
  { sleutel: "vakbonden", titel: "Kandidaatstelling vakbonden", wat: "Vakbonden dienen kandidatenlijsten in. Kandidaten bevestigen zelf dat ze meedoen.", soort: "periode", als: (r) => r.kandidaatstelling?.vakbondsronde },
  { sleutel: "vakbonden_bekend", titel: "Vakbondslijsten bekendmaken", wat: "Bekendmaken welke vakbonden lijsten hebben ingediend.", soort: "uiterlijk", als: (r) => r.kandidaatstelling?.vakbondsronde },
  { sleutel: "vrije_lijsten", titel: "Kandidaatstelling collega's", wat: "Collega's dienen een lijst in of melden zich aan als kandidaat.", soort: "periode", als: (r) => r.kandidaatstelling?.vrije_lijsten },
  { sleutel: "controleren", titel: "Lijsten controleren", wat: "Verkiesbaarheid, instemming en dubbele namen controleren. Een ongeldige lijst krijgt een reden en een hersteltermijn.", soort: "vanaf" },
  { sleutel: "kandidaten_bekend", titel: "Kandidaten bekendmaken", wat: "Definitieve kandidaten (per kiesgroep) bekendmaken.", soort: "uiterlijk" },
  { sleutel: "stemlinks", titel: "Stemlinks klaarzetten", wat: "Kandidaten vergrendelen, stempagina controleren, uitnodigingen klaarzetten.", soort: "uiterlijk" },
  { sleutel: "stemmen", titel: "Stemmen", wat: "Persoonlijke stemlink, één keer anoniem stemmen, herinneringen aan wie nog niet stemde.", soort: "moment" },
  { sleutel: "uitslag_vaststellen", titel: "Uitslag vaststellen", wat: "Zetels toewijzen, bij gelijke stand loten, proces-verbaal opmaken.", soort: "uiterlijk" },
  { sleutel: "uitslag_bekend", titel: "Uitslag bekendmaken", wat: "Uitslag naar ondernemer, collega's en vakbonden. Gekozenen bevestigen dat ze de zetel aannemen.", soort: "uiterlijk" },
  { sleutel: "afronden", titel: "Afronden", wat: "Stemmen vernietigen na de bewaartermijn, archiveren, reservelijst bijhouden.", soort: "uiterlijk" },
];
export const stapTitel = (sleutel) => t(STAPPEN.find((s) => s.sleutel === sleutel)?.titel || sleutel);

const W = 7;
// Termijnen van het reglement van OR thyssenkrupp Veerhaven (24-4-2024).
const TERMIJNEN_TKVH = {
  aanmaken: { aan: true, tot: -13 * W },
  commissie: { aan: true, tot: -13 * W, art: "4" },
  bekendmaken: { aan: true, tot: -13 * W, bezwaar: true, art: "6.1" },
  kiezerslijst: { aan: true, tot: -9 * W, bezwaar: true, art: "7.1" },
  vakbonden: { aan: true, van: -9 * W, tot: -6 * W, art: "7.3" },
  vakbonden_bekend: { aan: true, tot: -5 * W, art: "7.4" },
  vrije_lijsten: { aan: true, van: -5 * W, tot: -3 * W, art: "7.5-7.6" },
  controleren: { aan: true, van: -3 * W, herstel: 7, art: "8" },
  kandidaten_bekend: { aan: true, tot: -2 * W, bezwaar: true, art: "8" },
  stemlinks: { aan: true, tot: -1 * W },
  stemmen: { aan: true, van: 0, art: "10-12" },
  uitslag_vaststellen: { aan: true, tot: 1, art: "13.1" },
  uitslag_bekend: { aan: true, tot: 1, bezwaar: true, art: "13.3" },
  afronden: { aan: true, art: "14" },
};

// Termijnen zoals in de SER-modelreglementen (globaal; de OR past ze aan aan het eigen reglement).
const TERMIJNEN_SER = {
  aanmaken: { aan: true, tot: -13 * W },
  commissie: { aan: true, tot: -13 * W },
  bekendmaken: { aan: true, tot: -13 * W, bezwaar: true },
  kiezerslijst: { aan: true, tot: -10 * W, bezwaar: true },
  vakbonden: { aan: true, van: -10 * W, tot: -8 * W },
  vakbonden_bekend: { aan: true, tot: -7 * W },
  vrije_lijsten: { aan: true, van: -7 * W, tot: -6 * W },
  controleren: { aan: true, van: -6 * W, herstel: 7 },
  kandidaten_bekend: { aan: true, tot: -3 * W, bezwaar: true },
  stemlinks: { aan: true, tot: -1 * W },
  stemmen: { aan: true, van: 0 },
  uitslag_vaststellen: { aan: true, tot: 1 },
  uitslag_bekend: { aan: true, tot: 2, bezwaar: true },
  afronden: { aan: true },
};

const TERMIJNEN_PVT = {
  aanmaken: { aan: true, tot: -8 * W },
  commissie: { aan: true, tot: -8 * W },
  bekendmaken: { aan: true, tot: -6 * W, bezwaar: false },
  kiezerslijst: { aan: true, tot: -5 * W, bezwaar: false },
  vakbonden: { aan: false, van: -5 * W, tot: -4 * W },
  vakbonden_bekend: { aan: false, tot: -4 * W },
  vrije_lijsten: { aan: true, van: -5 * W, tot: -3 * W },
  controleren: { aan: true, van: -3 * W, herstel: 3 },
  kandidaten_bekend: { aan: true, tot: -2 * W, bezwaar: false },
  stemlinks: { aan: true, tot: -1 * W },
  stemmen: { aan: true, van: 0 },
  uitslag_vaststellen: { aan: true, tot: 1 },
  uitslag_bekend: { aan: true, tot: 1, bezwaar: false },
  afronden: { aan: true },
};

const BASIS = {
  orgaan: "OR",
  samenstelling: { zetels: 7, kiesgroepen: [], zittingsduur_jaar: 3, aftreden: "tegelijk", herkiesbaar: true, art: "" },
  commissie: { leden: 3, secretaris: true, stembureaus: false, art: "" },
  kiezers: { uitleg: "", inzage: true, art: "" },
  kandidaatstelling: { wijze: "online", stelsel: "personen", vakbondsronde: true, vrije_lijsten: true, verklaring_geen_lid: false, steunbetuigingen: false, steun_aantal: 0, instemming: true, max_per_lijst: 0, art: "" },
  stemmen: { wie: "alle", keuzes: "maximaal", blanco: true, art: "" },
  uitslag: { verdeling: "meeste_stemmen", gelijk: "loting_app", tekort: "vacant", aanvaarding: true, art: "" },
  bezwaar: { aan: true, dagen: 7, art: "" },
  vacatures: { opvolging: true, termijn_maanden: 1, geen_tussentijds_binnen_maanden: 6, art: "" },
  bewaren: { stemmen_maanden: 3, art: "" },
  stemdag_venster: { aan: false, min_weken: 2, max_weken: 4, art: "" },
  termijnen: TERMIJNEN_SER,
};

const kloon = (o) => JSON.parse(JSON.stringify(o));
const samen = (basis, extra) => {
  const uit = kloon(basis);
  for (const [k, v] of Object.entries(extra)) {
    uit[k] = v && typeof v === "object" && !Array.isArray(v) && uit[k] && typeof uit[k] === "object" && !Array.isArray(uit[k])
      ? { ...uit[k], ...kloon(v) } : kloon(v);
  }
  return uit;
};

export const SJABLONEN = {
  tkvh: {
    naam: "tkVH (kiesgroepen, vakbondslijsten en vrije lijsten)",
    uitleg: "Het reglement van OR thyssenkrupp Veerhaven (24-4-2024): 7 zetels in 3 kiesgroepen, eerst vakbondslijsten, daarna vrije lijsten, stemmen op personen.",
    regels: samen(BASIS, {
      samenstelling: { zetels: 7, zittingsduur_jaar: 3, aftreden: "tegelijk", herkiesbaar: true, art: "2, 3",
        kiesgroepen: [{ naam: "Vloot", min: 4, max: 6, zetels: 4 }, { naam: "Havenduwboot BISON", min: 1, max: 2, zetels: 1 }, { naam: "Kantoor", min: 2, max: 4, zetels: 2 }] },
      commissie: { leden: 3, secretaris: true, stembureaus: false, art: "4" },
      kiezers: { uitleg: "Kiesgerechtigd en verkiesbaar na 3 maanden in dienst.", inzage: true, art: "5" },
      kandidaatstelling: { wijze: "online", stelsel: "lijsten", vakbondsronde: true, vrije_lijsten: true, verklaring_geen_lid: true, steunbetuigingen: false, steun_aantal: 0, instemming: true, max_per_lijst: 0, art: "7, 8" },
      stemmen: { wie: "eigen_kiesgroep", keuzes: "precies", blanco: false, art: "11, 12c" },
      uitslag: { verdeling: "meeste_stemmen", gelijk: "loting_app", tekort: "naar_rato", aanvaarding: true, art: "13" },
      bezwaar: { aan: true, dagen: 7, art: "16" },
      vacatures: { opvolging: true, termijn_maanden: 1, geen_tussentijds_binnen_maanden: 6, art: "15" },
      bewaren: { stemmen_maanden: 3, art: "14" },
      stemdag_venster: { aan: true, min_weken: 2, max_weken: 4, art: "6.2" },
      termijnen: TERMIJNEN_TKVH,
    }),
  },
  ser_personen: {
    naam: "SER personenstelsel",
    uitleg: "Geen kiesgroepen, losse kandidaten, de kandidaten met de meeste stemmen zijn gekozen.",
    regels: samen(BASIS, {
      kandidaatstelling: { stelsel: "personen", vakbondsronde: true, vrije_lijsten: true, steunbetuigingen: true, steun_aantal: 30 },
      stemmen: { wie: "alle", keuzes: "een", blanco: false },
    }),
  },
  ser_lijsten: {
    naam: "SER lijstenstelsel met kiesgroepen",
    uitleg: "Zetels eerst per lijst verdeeld naar stemmen, daarna binnen de lijst naar voorkeurstemmen.",
    regels: samen(BASIS, {
      samenstelling: { kiesgroepen: [{ naam: "Kiesgroep 1", min: 1, max: 3, zetels: 2 }, { naam: "Kiesgroep 2", min: 1, max: 3, zetels: 2 }] },
      kandidaatstelling: { stelsel: "lijsten", vakbondsronde: true, vrije_lijsten: true, verklaring_geen_lid: true, steunbetuigingen: true, steun_aantal: 30 },
      stemmen: { wie: "eigen_kiesgroep", keuzes: "een", blanco: false },
      uitslag: { verdeling: "evenredig", gelijk: "loting_app", tekort: "vacant", aanvaarding: true },
    }),
  },
  pvt: {
    naam: "Personeelsvertegenwoordiging (PVT)",
    uitleg: "Eenvoudig: weinig zetels, geen kiesgroepen en geen vakbondsronde, korte termijnen.",
    regels: samen(BASIS, {
      orgaan: "PVT",
      samenstelling: { zetels: 3, kiesgroepen: [], zittingsduur_jaar: 3 },
      commissie: { leden: 2, secretaris: false },
      kandidaatstelling: { stelsel: "personen", vakbondsronde: false, vrije_lijsten: true, steunbetuigingen: false },
      stemmen: { wie: "alle", keuzes: "maximaal", blanco: true },
      bezwaar: { aan: false, dagen: 7 },
      termijnen: TERMIJNEN_PVT,
    }),
  },
  leeg: {
    naam: "Leeg (alles zelf instellen)",
    uitleg: "Start met algemene standaardwaarden en vul je eigen reglement in.",
    regels: kloon(BASIS),
  },
};

// Vult ontbrekende onderdelen aan (bijvoorbeeld uit een ouder reglement).
export function compleet(regels) {
  const uit = samen(BASIS, regels || {});
  uit.termijnen = { ...kloon(BASIS.termijnen), ...(regels?.termijnen || {}) };
  for (const s of STAPPEN) uit.termijnen[s.sleutel] = { ...BASIS.termijnen[s.sleutel], ...(regels?.termijnen?.[s.sleutel] || {}) };
  return uit;
}

// Afwijkingen van een tussentijdse verkiezing: { "termijnen.bekendmaken.tot": -42, ... }
export function metAfwijkingen(regels, afwijkingen) {
  const uit = compleet(regels);
  for (const [pad, waarde] of Object.entries(afwijkingen || {})) {
    const delen = pad.split(".");
    let o = uit;
    for (const d of delen.slice(0, -1)) {
      if (!o[d] || typeof o[d] !== "object") o[d] = {};
      o = o[d];
    }
    o[delen[delen.length - 1]] = waarde;
  }
  return uit;
}

/* ---------------- Datums ---------------- */

// Datums als "JJJJ-MM-DD", rekenen in UTC zodat zomertijd niet stoort.
export const naarDag = (s) => (s ? new Date(`${String(s).slice(0, 10)}T00:00:00Z`) : null);
export const dagTekst = (d) => d.toISOString().slice(0, 10);
export const plusDagen = (d, n) => new Date(d.getTime() + n * 864e5);
export function plusMaanden(d, n) {
  const x = new Date(d);
  const dag = x.getUTCDate();
  x.setUTCDate(1);
  x.setUTCMonth(x.getUTCMonth() + n);
  const laatste = new Date(Date.UTC(x.getUTCFullYear(), x.getUTCMonth() + 1, 0)).getUTCDate();
  x.setUTCDate(Math.min(dag, laatste));
  return x;
}
export const vandaag = () => naarDag(new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Amsterdam" }).format(new Date()));
export const verschilDagen = (a, b) => Math.round((b - a) / 864e5);

function pasen(jaar) {
  // Anonieme Gregoriaanse berekening.
  const a = jaar % 19, b = Math.floor(jaar / 100), c = jaar % 100, d = Math.floor(b / 4), e = b % 4;
  const f = Math.floor((b + 8) / 25), g = Math.floor((b - f + 1) / 3), h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4), k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = Math.floor((a + 11 * h + 22 * l) / 451);
  const maand = Math.floor((h + l - 7 * m + 114) / 31), dag = ((h + l - 7 * m + 114) % 31) + 1;
  return new Date(Date.UTC(jaar, maand - 1, dag));
}

const feestCache = {};
export function feestdagen(jaar) {
  if (feestCache[jaar]) return feestCache[jaar];
  const p = pasen(jaar);
  const koning = new Date(Date.UTC(jaar, 3, 27));
  if (koning.getUTCDay() === 0) koning.setUTCDate(26);
  const lijst = [
    [new Date(Date.UTC(jaar, 0, 1)), "Nieuwjaarsdag"],
    [p, "Eerste paasdag"], [plusDagen(p, 1), "Tweede paasdag"],
    [koning, "Koningsdag"], [new Date(Date.UTC(jaar, 4, 5)), "Bevrijdingsdag"],
    [plusDagen(p, 39), "Hemelvaartsdag"], [plusDagen(p, 49), "Eerste pinksterdag"], [plusDagen(p, 50), "Tweede pinksterdag"],
    [new Date(Date.UTC(jaar, 11, 25)), "Eerste kerstdag"], [new Date(Date.UTC(jaar, 11, 26)), "Tweede kerstdag"],
  ];
  feestCache[jaar] = new Map(lijst.map(([d, n]) => [dagTekst(d), n]));
  return feestCache[jaar];
}

// Valt deze dag in het weekend of op een feestdag? Geeft de naam terug, anders null.
export function vrijeDag(d) {
  if (!d) return null;
  const f = feestdagen(d.getUTCFullYear()).get(dagTekst(d));
  if (f) return t(f);
  const wd = d.getUTCDay();
  return wd === 6 ? t("zaterdag") : wd === 0 ? t("zondag") : null;
}

/* ---------------- Tijdlijn ---------------- */

// Rekent de stappen uit. verkiezing: { stemdag, einde_zitting, start_at, eind_at, vernietigen_op }.
export function berekenTijdlijn(regels, verkiezing) {
  const r = compleet(regels);
  const T = naarDag(verkiezing.stemdag || (verkiezing.start_at && verkiezing.start_at.slice(0, 10)));
  if (!T) return [];
  const stappen = [];
  for (const s of STAPPEN) {
    const tm = r.termijnen[s.sleutel] || {};
    const aan = tm.aan !== false && (!s.als || s.als(r));
    if (!aan) continue;
    const stap = { ...s, termijn: tm, van: null, tot: null, bezwaarTot: null, herstelTot: null };
    if (s.sleutel === "stemmen") {
      stap.van = verkiezing.start_at ? naarDag(new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Amsterdam" }).format(new Date(verkiezing.start_at))) : T;
      stap.tot = verkiezing.eind_at ? naarDag(new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Amsterdam" }).format(new Date(verkiezing.eind_at))) : T;
    } else if (s.sleutel === "afronden") {
      stap.tot = verkiezing.vernietigen_op ? naarDag(verkiezing.vernietigen_op) : plusMaanden(T, Number(r.bewaren.stemmen_maanden) || 3);
    } else {
      if (Number.isFinite(tm.van)) stap.van = plusDagen(T, tm.van);
      if (Number.isFinite(tm.tot)) stap.tot = plusDagen(T, tm.tot);
    }
    if (s.sleutel === "controleren" && Number(tm.herstel) > 0 && stap.van) stap.herstelTot = plusDagen(stap.van, Number(tm.herstel));
    if (tm.bezwaar && r.bezwaar.aan && stap.tot) stap.bezwaarTot = plusDagen(stap.tot, Number(r.bezwaar.dagen) || 7);
    stappen.push(stap);
  }
  return stappen;
}

// Controles die een waarschuwing geven. Geeft een lijst { stap?, tekst } terug.
export function controles(regels, verkiezing, stappen) {
  const r = compleet(regels);
  const uit = [];
  const T = naarDag(verkiezing.stemdag);
  const einde = naarDag(verkiezing.einde_zitting);
  const v = r.stemdag_venster;
  if (T && einde && v.aan && verkiezing.soort !== "tussentijds") {
    const weken = verschilDagen(T, einde) / 7;
    if (weken < Number(v.min_weken) || weken > Number(v.max_weken)) {
      uit.push({ tekst: t("De stemdag ligt {w} weken voor het einde van de zittingsperiode. Volgens het reglement{art} moet dat tussen {min} en {max} weken zijn.", {
        w: Math.round(weken * 10) / 10, min: v.min_weken, max: v.max_weken, art: v.art ? ` (art. ${v.art})` : "" }) });
    }
  }
  if (!einde && verkiezing.soort !== "tussentijds") {
    uit.push({ tekst: t("Vul het einde van de zittingsperiode in, dan controleert de app of de stemdag goed valt.") });
  }
  for (const s of stappen) {
    for (const [d, wat] of [[s.van, t("begint")], [s.tot, t("eindigt")]]) {
      if (s.sleutel === "afronden" || s.sleutel === "stemmen" && wat === t("eindigt") && s.van && s.tot && +s.van === +s.tot) continue;
      const vrij = vrijeDag(d);
      if (vrij) uit.push({ stap: s.sleutel, tekst: t("{stap} {wat} op een {vrij} ({datum}).", { stap: t(s.titel), wat, vrij, datum: dagTekst(d) }) });
    }
  }
  const ctrl = stappen.find((s) => s.sleutel === "controleren");
  const bekend = stappen.find((s) => s.sleutel === "kandidaten_bekend");
  if (ctrl?.herstelTot && bekend?.tot && ctrl.herstelTot > bekend.tot) {
    uit.push({ stap: "controleren", tekst: t("Krap: na de controle is er {n} dagen hersteltijd, maar de kandidaten moeten al eerder bekend zijn. Controleer de lijsten daarom direct na de sluiting.", { n: ctrl.termijn.herstel }) });
  }
  return uit;
}

// Termijn in leesbare vorm: "13 weken voor de stemdag".
export function termijnTekst(dagen) {
  if (!Number.isFinite(dagen)) return "";
  if (dagen === 0) return t("op de stemdag");
  const n = Math.abs(dagen);
  const eenheid = n % 7 === 0 ? (n / 7 === 1 ? t("1 week") : t("{n} weken", { n: n / 7 })) : (n === 1 ? t("1 dag") : t("{n} dagen", { n }));
  return dagen < 0 ? t("{x} voor de stemdag", { x: eenheid }) : t("{x} na de stemdag", { x: eenheid });
}

// Invoer voor een termijn: [getal] [weken|dagen] [voor|na de stemdag]. Leeg = geen termijn.
export function termijnInvoer(dagen, label) {
  const heeft = Number.isFinite(dagen);
  const n = heeft ? Math.abs(dagen) : "";
  const inWeken = !heeft || n % 7 === 0;
  const getal = el("input", { type: "number", min: "0", max: "400", step: "1", value: heeft ? (inWeken ? n / 7 : n) : "", "aria-label": label, class: "termijn-getal" });
  const eenheid = el("select", { "aria-label": t("Eenheid") },
    el("option", { value: "w", text: t("weken"), selected: inWeken }), el("option", { value: "d", text: t("dagen"), selected: !inWeken }));
  const richting = el("select", { "aria-label": t("Voor of na de stemdag") },
    el("option", { value: "-1", text: t("voor de stemdag"), selected: !heeft || dagen <= 0 }), el("option", { value: "1", text: t("na de stemdag"), selected: heeft && dagen > 0 }));
  const element = el("span", { class: "termijn" }, getal, eenheid, richting);
  return {
    element,
    waarde() {
      if (getal.value === "") return null;
      const x = Math.round(Number(getal.value) * (eenheid.value === "w" ? 7 : 1));
      return x === 0 ? 0 : x * Number(richting.value);
    },
  };
}
