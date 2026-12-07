// Kiesreglement van de eigen OR: alle regels en termijnen als instellingen.
import { db, $, $$, el, t, fmtKort, laadHuisstijl, vereisLogin, uitloggen, foutTekst } from "./gemeen.js?v=20261207c";
import { STAPPEN, SJABLONEN, compleet, termijnInvoer } from "./regels.js?v=20261207c";

let account;
let rij = null;          // opgeslagen reglement
let sjabloon = "leeg";   // sjabloon waar het reglement op gebaseerd is
let regels = null;       // regels zoals op het scherm
const lezers = [];       // functies die de invoer terug in `regels` zetten

const isBeheerder = () => account?.rol === "beheerder";

function toonFout(e) {
  const f = $("#fout");
  f.textContent = e ? foutTekst(e) : "";
  f.hidden = !e;
}

/* ---------------- Velden ---------------- */

const ORGANEN = [["OR", "Ondernemingsraad (OR)"], ["COR", "Centrale ondernemingsraad (COR)"], ["GOR", "Groepsondernemingsraad (GOR)"],
  ["PVT", "Personeelsvertegenwoordiging (PVT)"], ["OC", "Onderdeelcommissie (OC)"], ["MR", "Medezeggenschapsraad (MR)"]];

// Per onderdeel de instellingen. pad = plek in de regels.
const ONDERDELEN = [
  { id: "algemeen", titel: "Algemeen", velden: [
    { pad: "orgaan", label: "Soort orgaan", soort: "keuze", opties: ORGANEN },
  ] },
  { id: "samenstelling", titel: "Samenstelling", velden: [
    { pad: "samenstelling.zetels", label: "Aantal zetels", soort: "getal", min: 1, max: 99 },
    { pad: "samenstelling.zittingsduur_jaar", label: "Zittingsduur in jaren", soort: "getal", min: 1, max: 6 },
    { pad: "samenstelling.aftreden", label: "Aftreden", soort: "keuze", opties: [["tegelijk", "Allemaal tegelijk"], ["rooster", "Volgens rooster"]] },
    { pad: "samenstelling.herkiesbaar", label: "Direct herkiesbaar", soort: "vink" },
    { pad: "samenstelling.art", label: "Artikel", soort: "art" },
  ], extra: "kiesgroepen" },
  { id: "commissie", titel: "Commissie", velden: [
    { pad: "commissie.leden", label: "Aantal leden van de verkiezingscommissie", soort: "getal", min: 1, max: 5 },
    { pad: "commissie.secretaris", label: "Secretaris verplicht (tekent ontvangstbewijzen)", soort: "vink" },
    { pad: "commissie.stembureaus", label: "Stembureaus (alleen meekijken)", soort: "vink" },
    { pad: "commissie.art", label: "Artikel", soort: "art" },
  ] },
  { id: "kiezers", titel: "Kiezers", velden: [
    { pad: "kiezers.uitleg", label: "Wie is kiesgerechtigd en verkiesbaar", soort: "tekst", uitleg: "Alleen als uitleg; de app filtert de lijst niet." },
    { pad: "kiezers.inzage", label: "Kiezerslijst ter inzage (zonder e-mailadressen)", soort: "vink" },
    { pad: "kiezers.art", label: "Artikel", soort: "art" },
  ] },
  { id: "kandidaatstelling", titel: "Kandidaatstelling", velden: [
    { pad: "kandidaatstelling.wijze", label: "Kandidaten aanmelden", soort: "keuze", opties: [["online", "Online (standaard)"], ["handmatig", "Handmatig door de commissie"], ["beide", "Allebei"]] },
    { pad: "kandidaatstelling.stelsel", label: "Stelsel", soort: "keuze", opties: [["lijsten", "Kandidatenlijsten"], ["personen", "Losse kandidaten (personen)"]] },
    { pad: "kandidaatstelling.vakbondsronde", label: "Vakbonden dienen eerst lijsten in", soort: "vink" },
    { pad: "kandidaatstelling.vrije_lijsten", label: "Collega's kunnen zich kandidaat stellen (vrije lijsten)", soort: "vink" },
    { pad: "kandidaatstelling.verklaring_geen_lid", label: "Indiener verklaart geen lid te zijn van een vakbond die lijsten indiende", soort: "vink" },
    { pad: "kandidaatstelling.steunbetuigingen", label: "Steunbetuigingen nodig", soort: "vink" },
    { pad: "kandidaatstelling.steun_aantal", label: "Aantal steunbetuigingen", soort: "getal", min: 0, max: 999 },
    { pad: "kandidaatstelling.instemming", label: "Kandidaat bevestigt zelf deelname (instemming)", soort: "vink" },
    { pad: "kandidaatstelling.max_per_lijst", label: "Maximaal aantal kandidaten per lijst (0 = geen maximum)", soort: "getal", min: 0, max: 99 },
    { pad: "kandidaatstelling.art", label: "Artikel", soort: "art" },
  ] },
  { id: "stemmen", titel: "Stemmen", velden: [
    { pad: "stemmen.wie", label: "Kiezers stemmen op", soort: "keuze", opties: [["eigen_kiesgroep", "Kandidaten van de eigen kiesgroep"], ["alle", "Alle kandidaten"]] },
    { pad: "stemmen.keuzes", label: "Aantal keuzes per kiezer", soort: "keuze", opties: [["een", "Eén kandidaat"], ["maximaal", "Maximaal het aantal zetels"], ["precies", "Precies het aantal zetels"]] },
    { pad: "stemmen.blanco", label: "Blanco stemmen toegestaan", soort: "vink" },
    { pad: "stemmen.art", label: "Artikel", soort: "art" },
  ] },
  { id: "uitslag", titel: "Uitslag", velden: [
    { pad: "uitslag.verdeling", label: "Zetelverdeling", soort: "keuze", opties: [["meeste_stemmen", "Meeste stemmen (per kiesgroep)"], ["evenredig", "Evenredig per lijst, daarna voorkeurstemmen"]] },
    { pad: "uitslag.gelijk", label: "Bij gelijke stand", soort: "keuze", opties: [["loting_app", "Loting in de app"], ["loting_buiten", "Loting buiten de app, uitkomst vastleggen"], ["lijstvolgorde", "Plaats op de lijst"]] },
    { pad: "uitslag.tekort", label: "Minimum van een kiesgroep niet gehaald", soort: "keuze", opties: [["naar_rato", "Zetels naar rato over andere kiesgroepen"], ["vacant", "Zetels blijven vacant"]] },
    { pad: "uitslag.aanvaarding", label: "Gekozenen bevestigen dat ze de zetel aannemen", soort: "vink" },
    { pad: "uitslag.art", label: "Artikel", soort: "art" },
  ] },
  { id: "termijnen", titel: "Termijnen", velden: [
    { pad: "stemdag_venster.aan", label: "Controleer of de stemdag goed valt ten opzichte van het einde van de zittingsperiode", soort: "vink" },
    { pad: "stemdag_venster.min_weken", label: "Stemdag minimaal … weken voor het einde", soort: "getal", min: 0, max: 52 },
    { pad: "stemdag_venster.max_weken", label: "Stemdag maximaal … weken voor het einde", soort: "getal", min: 0, max: 52 },
    { pad: "stemdag_venster.art", label: "Artikel", soort: "art" },
  ], extra: "termijnen" },
  { id: "bezwaar", titel: "Bezwaar en vacatures", velden: [
    { pad: "bezwaar.aan", label: "Bezwaar mogelijk", soort: "vink" },
    { pad: "bezwaar.dagen", label: "Bezwaartermijn in dagen", soort: "getal", min: 1, max: 60 },
    { pad: "bezwaar.art", label: "Artikel bezwaar", soort: "art" },
    { pad: "vacatures.opvolging", label: "Vacature opvullen uit de reservelijst", soort: "vink" },
    { pad: "vacatures.termijn_maanden", label: "Opvolger aanwijzen binnen … maanden", soort: "getal", min: 0, max: 12 },
    { pad: "vacatures.geen_tussentijds_binnen_maanden", label: "Geen tussentijdse verkiezing als de reguliere binnen … maanden valt", soort: "getal", min: 0, max: 36 },
    { pad: "vacatures.art", label: "Artikel vacatures", soort: "art" },
    { pad: "bewaren.stemmen_maanden", label: "Stemmen vernietigen na … maanden", soort: "getal", min: 1, max: 24 },
    { pad: "bewaren.art", label: "Artikel bewaren", soort: "art" },
  ] },
];

const lees = (o, pad) => pad.split(".").reduce((x, k) => (x == null ? x : x[k]), o);
function zet(o, pad, waarde) {
  const d = pad.split(".");
  let x = o;
  for (const k of d.slice(0, -1)) x = x[k] ??= {};
  x[d[d.length - 1]] = waarde;
}

let veldNr = 0;
function maakVeld(v) {
  const id = `r-${veldNr++}`;
  const w = lees(regels, v.pad);
  let invoer;
  if (v.soort === "vink") {
    invoer = el("input", { id, type: "checkbox", checked: !!w });
    lezers.push(() => zet(regels, v.pad, invoer.checked));
    return el("label", { class: "rij vink-veld", for: id }, invoer, t(v.label));
  }
  if (v.soort === "keuze") {
    invoer = el("select", { id }, v.opties.map(([waarde, tekst]) => el("option", { value: waarde, text: t(tekst), selected: w === waarde })));
    lezers.push(() => zet(regels, v.pad, invoer.value));
  } else if (v.soort === "getal") {
    invoer = el("input", { id, type: "number", min: v.min, max: v.max, step: "1", value: w ?? "" });
    lezers.push(() => zet(regels, v.pad, invoer.value === "" ? null : Number(invoer.value)));
  } else {
    invoer = el("input", { id, type: "text", maxlength: v.soort === "art" ? "40" : "300", value: w ?? "", placeholder: v.soort === "art" ? t("bijv. 7.3") : "" });
    lezers.push(() => zet(regels, v.pad, invoer.value.trim()));
  }
  return el("label", { class: "veld", for: id }, t(v.label), v.uitleg ? el("span", { class: "uitleg", text: t(v.uitleg) }) : null, invoer);
}

/* ---------------- Kiesgroepen ---------------- */

function kiesgroepenBlok() {
  const body = el("tbody");
  const rijen = [];
  const voegToe = (g = { naam: "", min: 0, max: 0, zetels: 0 }) => {
    const naam = el("input", { type: "text", maxlength: "60", value: g.naam, "aria-label": t("Naam kiesgroep") });
    const getal = (w, label) => el("input", { type: "number", min: "0", max: "99", step: "1", value: w ?? 0, "aria-label": label, class: "smal-getal" });
    const min = getal(g.min, t("Minimum")), max = getal(g.max, t("Maximum")), zetels = getal(g.zetels, t("Standaard aantal zetels"));
    const r = { naam, min, max, zetels };
    const tr = el("tr", {}, el("td", {}, naam), el("td", {}, min), el("td", {}, max), el("td", {}, zetels),
      el("td", {}, el("button", { type: "button", class: "knop licht klein", text: t("Weghalen"), onclick: () => { tr.remove(); rijen.splice(rijen.indexOf(r), 1); } })));
    rijen.push(r);
    body.append(tr);
  };
  for (const g of regels.samenstelling.kiesgroepen || []) voegToe(g);
  lezers.push(() => {
    regels.samenstelling.kiesgroepen = rijen.filter((r) => r.naam.value.trim()).map((r) => ({
      naam: r.naam.value.trim(), min: Number(r.min.value) || 0, max: Number(r.max.value) || 0, zetels: Number(r.zetels.value) || 0,
    }));
  });
  return el("div", { class: "stapel krap" },
    el("h3", { text: t("Kiesgroepen") }),
    el("p", { class: "hint", text: t("Geen kiesgroepen? Laat de tabel leeg: dan stemt iedereen op alle kandidaten.") }),
    el("div", { class: "tabel" }, el("table", {},
      el("thead", {}, el("tr", {}, ...[t("Naam"), t("Minimum"), t("Maximum"), t("Standaard"), ""].map((x) => el("th", { text: x })))), body)),
    el("div", { class: "rij", "data-alleen-beheerder": true }, el("button", { type: "button", class: "knop licht klein", text: t("Kiesgroep toevoegen"), onclick: () => voegToe() })));
}

/* ---------------- Termijnen per stap ---------------- */

function termijnenBlok() {
  const body = el("tbody");
  for (const s of STAPPEN) {
    const tm = regels.termijnen[s.sleutel] || {};
    const aan = el("input", { type: "checkbox", checked: tm.aan !== false, "aria-label": t("{stap} doet mee", { stap: t(s.titel) }) });
    const vanNodig = s.soort === "periode" || s.soort === "vanaf";
    const totNodig = !["vanaf", "moment"].includes(s.soort) && s.sleutel !== "afronden";
    const van = vanNodig ? termijnInvoer(tm.van, t("Begin")) : null;
    const tot = totNodig ? termijnInvoer(tm.tot, t("Uiterlijk")) : null;
    const herstel = s.sleutel === "controleren" ? el("input", { type: "number", min: "0", max: "60", value: tm.herstel ?? 0, class: "smal-getal", "aria-label": t("Hersteltermijn in dagen") }) : null;
    const bezwaar = el("input", { type: "checkbox", checked: !!tm.bezwaar, "aria-label": t("Bezwaar mogelijk na {stap}", { stap: t(s.titel) }) });
    const art = el("input", { type: "text", maxlength: "40", value: tm.art || "", placeholder: t("bijv. 7.3"), class: "smal-tekst", "aria-label": t("Artikel") });
    lezers.push(() => {
      const nieuw = { ...tm, aan: aan.checked, bezwaar: bezwaar.checked, art: art.value.trim() };
      if (van) nieuw.van = van.waarde(); else if (s.sleutel !== "stemmen") delete nieuw.van;
      if (tot) nieuw.tot = tot.waarde(); else delete nieuw.tot;
      if (herstel) nieuw.herstel = Number(herstel.value) || 0;
      for (const k of ["van", "tot"]) if (nieuw[k] === null) delete nieuw[k];
      regels.termijnen[s.sleutel] = nieuw;
    });
    let termijn;
    if (s.sleutel === "stemmen") termijn = el("span", { class: "hint", text: t("De stemdag (bij de verkiezing)") });
    else if (s.sleutel === "afronden") termijn = el("span", { class: "hint", text: t("Na de bewaartermijn (onder Bezwaar en vacatures)") });
    else termijn = el("div", { class: "stapel krap" },
      van ? el("div", { class: "rij" }, el("span", { class: "hint", text: t("vanaf") }), van.element) : null,
      tot ? el("div", { class: "rij" }, el("span", { class: "hint", text: t("uiterlijk") }), tot.element) : null,
      herstel ? el("label", { class: "rij" }, el("span", { class: "hint", text: t("hersteltermijn") }), herstel, t("dagen")) : null);
    body.append(el("tr", {},
      el("td", {}, el("label", { class: "rij" }, aan, el("b", { text: t(s.titel) }))),
      el("td", {}, termijn),
      el("td", {}, el("label", { class: "rij" }, bezwaar, t("bezwaar"))),
      el("td", {}, art)));
  }
  return el("div", { class: "stapel krap" },
    el("h3", { text: t("Termijnen per stap") }),
    el("p", { class: "hint", text: t("Alle termijnen tellen vanaf de stemdag. Zet stappen uit die niet in jullie reglement staan. Vakbondsronde en vrije lijsten volgen ook de instellingen onder Kandidaatstelling.") }),
    el("div", { class: "tabel" }, el("table", { class: "termijnen" },
      el("thead", {}, el("tr", {}, ...[t("Stap"), t("Termijn"), t("Bezwaar"), t("Artikel")].map((x) => el("th", { text: x })))), body)));
}

/* ---------------- Opbouw ---------------- */

let actieveTab = "algemeen";
function toonTab(id) {
  actieveTab = id;
  for (const k of $$("#tabs button")) k.setAttribute("aria-selected", String(k.dataset.tab === id));
  for (const s of $$("#regels-form section")) s.classList.toggle("actief", s.dataset.tab === id);
}

function bouw() {
  lezers.length = 0;
  veldNr = 0;
  $("#tabs").replaceChildren(...ONDERDELEN.map((o, i) => el("button", {
    type: "button", role: "tab", "data-tab": o.id, id: `knop-${o.id}`, "aria-controls": `tab-${o.id}`, onclick: () => toonTab(o.id),
  }, el("span", { class: "nr", text: String(i + 1) }), t(o.titel))));
  $("#regels-form").replaceChildren(...ONDERDELEN.map((o) => el("section", {
    class: "kaart", id: `tab-${o.id}`, "data-tab": o.id, role: "tabpanel", "aria-labelledby": `knop-${o.id}`,
  }, el("h2", { text: t(o.titel) }),
  el("div", { class: "velden" }, o.velden.filter((v) => v.soort !== "vink").map(maakVeld)),
  el("div", { class: "stapel krap" }, o.velden.filter((v) => v.soort === "vink").map(maakVeld)),
  o.extra === "kiesgroepen" ? kiesgroepenBlok() : null,
  o.extra === "termijnen" ? termijnenBlok() : null)));
  toonTab(actieveTab);
  // Commissie: alleen lezen.
  if (!isBeheerder()) {
    for (const x of $$("#regels-form input, #regels-form select")) x.disabled = true;
    for (const x of $$("#regels-form [data-alleen-beheerder]")) x.hidden = true;
  }
  $("#versie").textContent = rij
    ? t("Versie {v} · {sjabloon} · {wanneer}", { v: rij.versie, sjabloon: t(SJABLONEN[rij.sjabloon]?.naam || rij.sjabloon), wanneer: fmtKort(rij.bijgewerkt_at) })
    : t("Nog niet opgeslagen");
  $("#versie").className = `chip ${rij ? "ok" : "warn"}`;
}

function toonSjabloonUitleg() {
  $("#sjabloon-uitleg").textContent = t(SJABLONEN[$("#sjabloon").value]?.uitleg || "");
}

$("#sjabloon").addEventListener("change", toonSjabloonUitleg);
$("#sjabloon-toepassen").addEventListener("click", () => { $("#sjabloon-bevestig").hidden = false; });
$("#sjabloon-nee").addEventListener("click", () => { $("#sjabloon-bevestig").hidden = true; });
$("#sjabloon-ja").addEventListener("click", () => {
  sjabloon = $("#sjabloon").value;
  regels = compleet(JSON.parse(JSON.stringify(SJABLONEN[sjabloon].regels)));
  $("#sjabloon-bevestig").hidden = true;
  bouw();
  $("#opslaan-ok").textContent = t("Sjabloon toegepast. Controleer de instellingen en klik op Reglement opslaan.");
});

$("#regels-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  if (!isBeheerder()) return;
  for (const l of lezers) l();
  const knop = $("button[form=regels-form]");
  knop.disabled = true;
  const { data, error } = await db.rpc("reglement_opslaan", { p_sjabloon: sjabloon, p_regels: regels });
  knop.disabled = false;
  if (error) return toonFout(error);
  toonFout(null);
  await laad();
  bouw();
  $("#opslaan-ok").textContent = t("Reglement opgeslagen (versie {v}).", { v: data });
});

async function laad() {
  const { data, error } = await db.from("reglementen").select("*").maybeSingle();
  if (error) throw error;
  rij = data;
  sjabloon = data?.sjabloon || "tkvh";
  regels = compleet(data?.regels || SJABLONEN[sjabloon]?.regels || SJABLONEN.leeg.regels);
}

$("#uitloggen").addEventListener("click", uitloggen);

(async function start() {
  account = await vereisLogin("commissie");
  $("#wie").textContent = [t("Ingelogd als {naam}", { naam: account.naam }), account.organisatie].filter(Boolean).join(" · ");
  for (const x of $$("[data-alleen-beheerder]")) x.hidden = !isBeheerder();
  for (const x of $$("[data-alleen-commissie]")) x.hidden = isBeheerder();
  $("#sjabloon").replaceChildren(...Object.entries(SJABLONEN).map(([k, s]) => el("option", { value: k, text: t(s.naam) })));
  $("#pagina").hidden = false;
  laadHuisstijl().catch(() => {});
  try {
    await laad();
    $("#sjabloon").value = sjabloon;
    toonSjabloonUitleg();
    bouw();
    if (!rij && isBeheerder()) $("#opslaan-ok").textContent = t("Nog niet opgeslagen. Kies een sjabloon, controleer de instellingen en klik op Reglement opslaan.");
  } catch (e) { toonFout(e); }
})();
