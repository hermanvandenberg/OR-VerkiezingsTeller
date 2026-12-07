// Tijdlijn van het voortraject: startpagina voor beheerder en kiescommissie.
import { db, $, $$, el, t, fmtDag, fmtKort, laadHuisstijl, vereisLogin, uitloggen, foutTekst } from "./gemeen.js?v=20261207a";
import {
  STAPPEN, compleet, metAfwijkingen, berekenTijdlijn, controles, termijnTekst, termijnInvoer,
  vandaag, verschilDagen, dagTekst, naarDag, plusMaanden, plusDagen,
} from "./regels.js?v=20261207a";

let account;
let reglement = null;     // rij uit reglementen (of null)
let verkiezingen = [];
let huidig = null;        // verkiezing
let taken = new Map();    // stap -> taak
let afwijkingInvoer = []; // invoervelden voor afwijkingen

const isBeheerder = () => account?.rol === "beheerder";

function toonFout(e) {
  const f = $("#fout");
  f.textContent = foutTekst(e);
  f.hidden = !e;
}

function meld(sel, tekst) {
  const m = $(sel);
  m.textContent = tekst;
  setTimeout(() => { if (m.textContent === tekst) m.textContent = ""; }, 4000);
}

// Regels die voor deze verkiezing gelden: de vastgezette kopie, anders het huidige reglement.
const regelsVan = (v) => metAfwijkingen(v?.regels || reglement?.regels || {}, v?.afwijkingen);
const basisRegels = (v) => compleet(v?.regels || reglement?.regels || {});

async function laadAlles() {
  const [r, v] = await Promise.all([
    db.from("reglementen").select("*").maybeSingle(),
    db.from("verkiezingen").select("id, titel, start_at, eind_at, soort, stemdag, einde_zitting, regels, regels_versie, afwijkingen, grondslag, vernietigen_op")
      .order("stemdag", { ascending: false, nullsFirst: false }),
  ]);
  if (r.error) throw r.error;
  if (v.error) throw v.error;
  reglement = r.data;
  verkiezingen = v.data;
}

function kiesStandaard() {
  const nu = dagTekst(vandaag());
  // Eerstvolgende verkiezing, anders de laatste.
  const komend = verkiezingen.filter((v) => (v.stemdag || "") >= nu).sort((a, b) => a.stemdag.localeCompare(b.stemdag));
  return komend[0] || verkiezingen[0] || null;
}

async function laadTaken() {
  taken = new Map();
  if (!huidig) return;
  const { data, error } = await db.from("verkiezing_taken").select("*").eq("verkiezing_id", huidig.id);
  if (error) throw error;
  for (const tk of data) taken.set(tk.stap, tk);
}

/* ---------------- Weergave ---------------- */

function toonKeuze() {
  const sel = $("#verkiezing");
  sel.replaceChildren(...verkiezingen.map((v) => el("option", { value: v.id, text: `${v.titel} (${fmtDag(v.stemdag)})` })));
  if (huidig) sel.value = huidig.id;
  $("#keuze-rij").hidden = !verkiezingen.length;
  $("#leeg").hidden = verkiezingen.length > 0;
}

function toonSamenvatting() {
  const v = huidig;
  $("#instellingen").hidden = !v;
  if (!v) return;
  const afw = Object.keys(v.afwijkingen || {}).length;
  $("#samenvatting").replaceChildren(...[
    el("span", { class: `chip ${v.soort === "tussentijds" ? "warn" : ""}`, text: v.soort === "tussentijds" ? t("Tussentijds") : t("Regulier") }),
    el("span", {}, el("b", { text: t("Stemdag") }), " ", fmtDag(v.stemdag)),
    v.einde_zitting ? el("span", {}, el("b", { text: t("Einde zittingsperiode") }), " ", fmtDag(v.einde_zitting)) : null,
    afw ? el("span", { class: "chip warn", text: afw === 1 ? t("1 afwijking") : t("{n} afwijkingen", { n: afw }) }) : null,
  ].filter(Boolean));
  let info;
  if (v.regels) {
    info = t("Regels vastgezet bij deze verkiezing (reglement versie {v}).", { v: v.regels_versie || "?" });
    if (reglement && v.regels_versie && reglement.versie !== v.regels_versie) info += " " + t("Er is een nieuwere versie van het reglement ({v}).", { v: reglement.versie });
  } else if (reglement) {
    info = t("Deze verkiezing volgt nog het huidige reglement. Bij Opslaan worden de regels vastgezet.");
  } else {
    info = "";
  }
  if (v.grondslag) info += " " + t("Grondslag afwijkingen: {g}", { g: v.grondslag });
  $("#regels-info").textContent = info;
  $("#regels-info").hidden = !info;
}

function statusVan(stap) {
  const taak = taken.get(stap.sleutel);
  const nu = vandaag();
  if (taak?.klaar) return { chip: "ok", tekst: t("Klaar") };
  if (stap.sleutel === "stemmen" && huidig?.eind_at && new Date(huidig.eind_at) <= new Date()) return { chip: "ok", tekst: t("Gesloten") };
  const begin = stap.van;
  const eind = stap.tot;
  if (begin && nu < begin) {
    const n = verschilDagen(nu, begin);
    return { chip: "", tekst: n === 1 ? t("Begint morgen") : t("Begint over {n} dagen", { n }) };
  }
  if (eind && nu > eind) return { chip: "rood", tekst: t("Termijn verstreken") };
  if (eind) {
    const n = verschilDagen(nu, eind);
    if (begin) return { chip: "warn", tekst: n === 0 ? t("Loopt, laatste dag") : t("Loopt, nog {n} dagen", { n }) };
    return { chip: n <= 7 ? "warn" : "", tekst: n === 0 ? t("Vandaag") : t("Nog {n} dagen", { n }) };
  }
  if (begin) return { chip: "warn", tekst: t("Bezig") };
  return { chip: "", tekst: "" };
}

function datumRegel(stap) {
  const delen = [];
  if (stap.sleutel === "stemmen") {
    delen.push(+stap.van === +stap.tot ? fmtDag(dagTekst(stap.van)) : `${fmtDag(dagTekst(stap.van))} – ${fmtDag(dagTekst(stap.tot))}`);
  } else if (stap.van && stap.tot) {
    delen.push(`${fmtDag(dagTekst(stap.van))} – ${fmtDag(dagTekst(stap.tot))}`);
  } else if (stap.van) {
    delen.push(t("vanaf {d}", { d: fmtDag(dagTekst(stap.van)) }));
  } else if (stap.tot) {
    delen.push(t("uiterlijk {d}", { d: fmtDag(dagTekst(stap.tot)) }));
  }
  if (stap.herstelTot) delen.push(t("herstel tot {d}", { d: fmtDag(dagTekst(stap.herstelTot)) }));
  if (stap.bezwaarTot) delen.push(t("bezwaar t/m {d}", { d: fmtDag(dagTekst(stap.bezwaarTot)) }));
  return delen.join(" · ");
}

function toonTijdlijn() {
  const kaart = $("#tijdlijn-kaart");
  const lijst = $("#stappen");
  const w = $("#waarschuwingen");
  w.replaceChildren();
  if (!huidig || (!huidig.regels && !reglement)) { kaart.hidden = true; return; }
  const r = regelsVan(huidig);
  const stappen = berekenTijdlijn(r, huidig);
  kaart.hidden = !stappen.length;

  const waarsch = controles(r, huidig, stappen);
  w.replaceChildren(...waarsch.map((x) => el("div", { class: "notitie warn", role: "note", text: x.tekst })));

  let klaar = 0;
  lijst.replaceChildren(...stappen.map((s, i) => {
    const taak = taken.get(s.sleutel);
    const st = statusVan(s);
    if (st.chip === "ok") klaar += 1;
    const art = s.termijn.art ? t("art. {a}", { a: s.termijn.art }) : "";
    const notitieVeld = el("input", { type: "text", maxlength: "500", placeholder: t("Notitie (optioneel)"), value: taak?.notitie || "", "aria-label": t("Notitie bij {stap}", { stap: t(s.titel) }) });
    const knop = el("button", {
      type: "button", class: `knop klein ${taak?.klaar ? "licht" : ""}`,
      text: taak?.klaar ? t("Weer openzetten") : t("Afvinken"),
      onclick: () => afvinken(s.sleutel, !taak?.klaar, notitieVeld.value, knop),
    });
    return el("li", { class: `stap ${st.chip}`, "data-stap": s.sleutel },
      el("span", { class: "stap-nr", "aria-hidden": "true", text: st.chip === "ok" ? "✓" : String(i + 1) }),
      el("div", { class: "stap-inhoud" },
        el("div", { class: "kop" },
          el("h3", { text: t(s.titel) }),
          st.tekst ? el("span", { class: `chip ${st.chip}`, text: st.tekst }) : null),
        el("div", { class: "stap-datum", text: datumRegel(s) }),
        el("p", { class: "hint", text: [t(s.wat), art].filter(Boolean).join(" ") }),
        taak?.klaar ? el("p", { class: "hint", text: t("Afgevinkt door {wie} op {wanneer}.", { wie: taak.afgerond_door || "?", wanneer: fmtKort(taak.afgerond_at) }) + (taak.notitie ? ` ${taak.notitie}` : "") }) : null,
        el("div", { class: "rij stap-acties" }, taak?.klaar ? null : notitieVeld, knop)));
  }));
  $("#voortgang").textContent = t("{k} van {n} klaar", { k: klaar, n: stappen.length });
}

function toonVolgende() {
  const blok = $("#volgende");
  const r = compleet(reglement?.regels || {});
  // Laatste reguliere verkiezing met een einde zittingsperiode of stemdag.
  const regulier = verkiezingen.filter((v) => v.soort !== "tussentijds" && v.stemdag);
  const laatste = regulier.sort((a, b) => b.stemdag.localeCompare(a.stemdag))[0];
  const nu = dagTekst(vandaag());
  if (!reglement || !laatste || laatste.stemdag >= nu) { blok.hidden = true; return; }
  const jaren = Number(r.samenstelling.zittingsduur_jaar) || 3;
  const einde = laatste.einde_zitting ? plusMaanden(naarDag(laatste.einde_zitting), 12 * jaren) : null;
  const stemdag = einde ? plusDagen(einde, -7 * (Number(r.stemdag_venster.max_weken) + Number(r.stemdag_venster.min_weken)) / 2) : plusMaanden(naarDag(laatste.stemdag), 12 * jaren);
  const eerste = Math.min(...STAPPEN.map((s) => r.termijnen[s.sleutel]?.van ?? r.termijnen[s.sleutel]?.tot).filter(Number.isFinite));
  const start = plusDagen(stemdag, eerste);
  blok.hidden = false;
  $("#volgende-tekst").textContent = (einde
    ? t("De zittingsperiode loopt tot ongeveer {einde}. De volgende reguliere verkiezing valt dan rond {stemdag}.", { einde: fmtDag(dagTekst(einde)), stemdag: fmtDag(dagTekst(stemdag)) })
    : t("Na {j} jaar valt de volgende reguliere verkiezing rond {stemdag}.", { j: jaren, stemdag: fmtDag(dagTekst(stemdag)) }))
    + " " + t("Begin uiterlijk {start} met het voortraject ({termijn}).", { start: fmtDag(dagTekst(start)), termijn: termijnTekst(eerste) });
}

function toonAlles() {
  $("#geen-reglement").hidden = !!reglement;
  toonKeuze();
  toonSamenvatting();
  toonTijdlijn();
  toonVolgende();
}

/* ---------------- Afvinken ---------------- */

async function afvinken(stap, klaar, notitie, knop) {
  knop.disabled = true;
  const { error } = await db.rpc("stap_afvinken", { p_verkiezing: huidig.id, p_stap: stap, p_klaar: klaar, p_notitie: notitie || null });
  knop.disabled = false;
  if (error) return toonFout(error);
  toonFout(null);
  await laadTaken();
  toonTijdlijn();
}

/* ---------------- Instellen (beheerder) ---------------- */

const AFWIJKBAAR = STAPPEN.filter((s) => !["stemmen", "afronden"].includes(s.sleutel));

function vulAfwijkingen(afw) {
  const basis = basisRegels(huidig);
  afwijkingInvoer = [];
  $("#afwijkingen").replaceChildren(...AFWIJKBAAR.map((s) => {
    const tm = basis.termijnen[s.sleutel] || {};
    const pad = (veld) => `termijnen.${s.sleutel}.${veld}`;
    const waarde = (veld) => (pad(veld) in afw ? afw[pad(veld)] : tm[veld]);
    const aan = el("input", { type: "checkbox", checked: waarde("aan") !== false, "aria-label": t("{stap} doet mee", { stap: t(s.titel) }) });
    const van = Number.isFinite(tm.van) || s.soort === "periode" || s.soort === "vanaf" ? termijnInvoer(waarde("van"), t("Begin")) : null;
    const tot = s.soort !== "vanaf" ? termijnInvoer(waarde("tot"), t("Uiterlijk")) : null;
    afwijkingInvoer.push({ s, tm, aan, van, tot });
    const standaard = [tm.aan === false ? t("uit") : null,
      Number.isFinite(tm.van) ? t("vanaf {x}", { x: termijnTekst(tm.van) }) : null,
      Number.isFinite(tm.tot) ? t("uiterlijk {x}", { x: termijnTekst(tm.tot) }) : null].filter(Boolean).join(", ");
    return el("tr", {},
      el("td", { text: t(s.titel) }),
      el("td", { class: "hint", text: standaard }),
      el("td", {}, el("div", { class: "stapel krap" },
        el("label", { class: "rij" }, aan, t("doet mee")),
        van ? el("div", { class: "rij" }, el("span", { class: "hint", text: t("vanaf") }), van.element) : null,
        tot ? el("div", { class: "rij" }, el("span", { class: "hint", text: t("uiterlijk") }), tot.element) : null)));
  }));
}

function leesAfwijkingen() {
  const afw = {};
  for (const { s, tm, aan, van, tot } of afwijkingInvoer) {
    const p = (veld) => `termijnen.${s.sleutel}.${veld}`;
    if (aan.checked !== (tm.aan !== false)) afw[p("aan")] = aan.checked;
    if (van) { const x = van.waarde(); if (x !== (Number.isFinite(tm.van) ? tm.van : null)) afw[p("van")] = x; }
    if (tot) { const x = tot.waarde(); if (x !== (Number.isFinite(tm.tot) ? tm.tot : null)) afw[p("tot")] = x; }
  }
  return afw;
}

function openInstellen() {
  const v = huidig;
  $("#i-soort").value = v.soort || "regulier";
  $("#i-stemdag").value = v.stemdag || "";
  $("#i-einde").value = v.einde_zitting || "";
  $("#i-grondslag").value = v.grondslag || "";
  vulAfwijkingen(v.afwijkingen || {});
  $("#afwijkingen-blok").hidden = $("#i-soort").value !== "tussentijds";
  const begonnen = new Date(v.start_at) <= new Date();
  const ouder = v.regels && reglement && v.regels_versie !== reglement.versie;
  $("#vernieuwen-rij").hidden = !(ouder && !begonnen);
  $("#i-vernieuwen").checked = false;
  $("#vernieuwen-tekst").textContent = t("Regels van de nieuwste versie van het reglement overnemen (versie {v})", { v: reglement?.versie });
  $("#instel-form").hidden = false;
  $("#instellen").hidden = true;
}

function sluitInstellen() {
  $("#instel-form").hidden = true;
  $("#instellen").hidden = !isBeheerder();
}

$("#i-soort").addEventListener("change", () => { $("#afwijkingen-blok").hidden = $("#i-soort").value !== "tussentijds"; });
$("#standaard").addEventListener("click", () => { vulAfwijkingen({}); $("#i-grondslag").value = ""; });
$("#instellen").addEventListener("click", openInstellen);
$("#instel-annuleren").addEventListener("click", sluitInstellen);

$("#instel-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const form = e.currentTarget;
  if (!$("#i-stemdag").value) { toonFout(new Error(t("Vul de stemdag in"))); return; }
  const soort = $("#i-soort").value;
  const afw = soort === "tussentijds" ? leesAfwijkingen() : {};
  if (Object.keys(afw).length && !$("#i-grondslag").value.trim()) {
    toonFout(new Error(t("Vul de grondslag voor de afwijkingen in (bijvoorbeeld het OR-besluit)")));
    $("#i-grondslag").focus();
    return;
  }
  const knop = form.querySelector("button[type=submit]");
  knop.disabled = true;
  const { error } = await db.rpc("tijdlijn_instellen", {
    p_verkiezing: huidig.id, p_soort: soort, p_stemdag: $("#i-stemdag").value, p_einde_zitting: $("#i-einde").value || null,
    p_afwijkingen: afw, p_grondslag: soort === "tussentijds" ? $("#i-grondslag").value.trim() : null,
    p_regels_vernieuwen: $("#i-vernieuwen").checked,
  });
  knop.disabled = false;
  if (error) return toonFout(error);
  toonFout(null);
  const id = huidig.id;
  await laadAlles();
  huidig = verkiezingen.find((v) => v.id === id) || null;
  sluitInstellen();
  toonAlles();
  meld("#instel-ok", t("Opgeslagen"));
});

/* ---------------- Start ---------------- */

$("#verkiezing").addEventListener("change", async (e) => {
  huidig = verkiezingen.find((v) => v.id === e.target.value) || null;
  sluitInstellen();
  try { await laadTaken(); } catch (err) { toonFout(err); }
  toonAlles();
});
$("#uitloggen").addEventListener("click", uitloggen);

(async function start() {
  account = await vereisLogin("commissie");
  $("#wie").textContent = [t("Ingelogd als {naam}", { naam: account.naam }), account.organisatie].filter(Boolean).join(" · ");
  for (const x of $$("[data-alleen-beheerder]")) x.hidden = !isBeheerder();
  for (const x of $$("[data-alleen-commissie]")) x.hidden = isBeheerder();
  $("#pagina").hidden = false;
  laadHuisstijl().catch(() => {});
  try {
    await laadAlles();
    huidig = kiesStandaard();
    await laadTaken();
    toonAlles();
  } catch (e) { toonFout(e); }
})();
