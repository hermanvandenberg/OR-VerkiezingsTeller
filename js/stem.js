// Stempagina: één of meer kandidaten (per kiesgroep) of onthouden kiezen en bevestigen. De persoonlijke link is de controle.
import { db, $, $$, el, t, fmtDatum, fotoOf } from "./gemeen.js?v=20261207c";
import { pasThemaToe } from "./thema.js?v=20261207c";

const token = location.hash.replace(/^#/, "").trim().toLowerCase();
// Voorbeeld vanuit het beheerscherm: gegevens komen van dat venster, er wordt niets verstuurd.
const voorbeeld = token === "voorbeeld";

// Stand van het biljet. Een onderdeel is een kiesgroep (of de hele lijst zonder kiesgroepen).
let onderdelen = [];   // [{ naam, min, max, kandidaten: [id], gekozen: Set, tegels: [], teller }]
let namen = new Map(); // kandidaat-id -> naam
let onthouden = false;
let blancoMag = true;
let nieuweFunctie = true; // false: database zonder update 010, dan de oude functie gebruiken

function geenStem(kop, tekst) {
  // Zonder logo van de OR het vaste OR-icoon tonen.
  const logo = $("img.logo");
  for (const icoon of $$(".or-icoon[data-reserve]")) icoon.toggleAttribute("hidden", !!(logo && !logo.hidden));
  $("#laden").hidden = true;
  $("#biljet").hidden = true;
  $("#geen-stem-kop").textContent = kop;
  $("#geen-stem-tekst").textContent = tekst;
  $("#geen-stem").hidden = false;
}

function bericht(tekst, isFout = false) {
  const b = $("#bericht");
  b.textContent = tekst;
  b.className = isFout ? "fout" : "hint";
}

// Opdracht per onderdeel, bv. "Kies 3 kandidaten" of "Kies 1 tot en met 3 kandidaten".
function opdracht(d) {
  if (d.max === 1) return t("Kies één kandidaat.");
  if (d.min === d.max) return t("Kies precies {n} kandidaten.", { n: d.max });
  return t("Kies {min} tot en met {max} kandidaten.", { min: d.min, max: d.max });
}

function aantalGekozen() {
  return onderdelen.reduce((s, d) => s + d.gekozen.size, 0);
}

function klopt() {
  if (onthouden) return true;
  return aantalGekozen() > 0 && onderdelen.every((d) => d.gekozen.size >= d.min && d.gekozen.size <= d.max);
}

function bijwerken() {
  for (const d of onderdelen) {
    for (const tegel of d.tegels) tegel.setAttribute("aria-checked", d.gekozen.has(tegel.dataset.id) ? "true" : "false");
    if (d.teller) {
      d.teller.textContent = t("{x} van {n} gekozen", { x: d.gekozen.size, n: d.max });
      d.teller.classList.toggle("vol", d.gekozen.size === d.max);
    }
  }
  $("#onthouden").setAttribute("aria-checked", onthouden ? "true" : "false");
  $("#versturen").setAttribute("aria-disabled", klopt() ? "false" : "true");
  if (onthouden) bericht(t("Gekozen: {naam}", { naam: t("Onthouden") }));
  else if (aantalGekozen() === 0) bericht(blancoMag ? t("Kies eerst een kandidaat of onthouden.") : t("Kies eerst een kandidaat."));
  else if (onderdelen.length === 1 && onderdelen[0].max === 1) bericht(t("Gekozen: {naam}", { naam: namen.get([...onderdelen[0].gekozen][0]) }));
  else bericht(t("{x} gekozen", { x: aantalGekozen() }));
}

function kiesKandidaat(d, id) {
  onthouden = false;
  if (d.max === 1) {
    d.gekozen = new Set([id]);
  } else if (d.gekozen.has(id)) {
    d.gekozen.delete(id);
  } else if (d.gekozen.size >= d.max) {
    bijwerken();
    const waar = d.naam ? t(" in {groep}", { groep: d.naam }) : "";
    return bericht(t("Je kunt maximaal {n} kandidaten kiezen{waar}. Haal eerst een vinkje weg.", { n: d.max, waar }), true);
  } else {
    d.gekozen.add(id);
  }
  bijwerken();
}

// Gekozen namen, per kiesgroep als er meer dan één onderdeel is.
function keuzeLijst() {
  if (onthouden) return el("p", { text: t("Onthouden") });
  const delen = onderdelen.filter((d) => d.gekozen.size);
  if (delen.length === 1 && delen[0].gekozen.size === 1 && onderdelen.length === 1) {
    return el("p", { text: namen.get([...delen[0].gekozen][0]) });
  }
  return el("div", {}, delen.flatMap((d) => [
    onderdelen.length > 1 && d.naam ? el("p", { class: "groep", text: d.naam }) : null,
    el("ul", {}, d.kandidaten.filter((id) => d.gekozen.has(id)).map((id) => el("li", { text: namen.get(id) }))),
  ]));
}

function toonBiljet(b) {
  $("#titel").textContent = b.titel;
  document.title = t("Stemmen · {titel}", { titel: b.titel });
  $("#sluit").textContent = t("Stemmen kan tot {datum}", { datum: fmtDatum(b.eind_at) });
  // Huisstijl van de OR waar deze verkiezing bij hoort.
  if (b.thema) pasThemaToe(b.thema);
  for (const img of $$("img.logo")) {
    if (b.logo_url) { img.src = b.logo_url; img.alt = b.organisatie || t("Logo"); img.hidden = false; }
  }
  // Het vaste OR-icoon alleen tonen als er geen logo is.
  for (const icoon of $$(".or-icoon[data-reserve]")) icoon.toggleAttribute("hidden", !!b.logo_url);

  if (b.al_gestemd) return geenStem(t("Je hebt al gestemd"), t("Met deze link is al een stem uitgebracht. Iedere collega kan één keer stemmen."));
  if (b.status === "nog_niet_open") return geenStem(t("De stemming is nog niet open"), t("Je kunt stemmen vanaf {datum}. Bewaar de mail met je link.", { datum: fmtDatum(b.start_at) }));
  if (b.status === "gesloten") return geenStem(t("De stemming is gesloten"), t("Stemmen is niet meer mogelijk. De uitslag wordt bekendgemaakt door de OR."));
  if (b.melding === "geen_kiesgroep") return geenStem(t("Je bent nog niet ingedeeld"), t("Je bent nog niet ingedeeld in een kiesgroep. Neem contact op met de verkiezingscommissie."));
  if (b.melding === "geen_stemming") return geenStem(t("Er is geen stemming nodig"), t("Er zijn niet meer kandidaten dan zetels. Alle kandidaten zijn daarom gekozen zonder stemming."));

  $("#toelichting").textContent = b.toelichting || "";
  $("#toelichting").hidden = !b.toelichting;

  // Database zonder update 010: één keuze uit alle kandidaten, zoals voorheen.
  nieuweFunctie = Array.isArray(b.onderdelen);
  const delen = nieuweFunctie && b.onderdelen.length
    ? b.onderdelen
    : [{ naam: null, min: 1, max: 1, kandidaten: b.kandidaten.map((k) => k.id) }];
  blancoMag = b.blanco !== false;
  const perId = new Map(b.kandidaten.map((k) => [k.id, k]));
  namen = new Map(b.kandidaten.map((k) => [k.id, k.naam]));

  // Algemene uitleg boven het biljet.
  if (delen.length === 1) {
    $("#uitleg").textContent = opdracht(delen[0]) + (blancoMag ? " " + t("Je kunt ook onthouden.") : "");
  } else {
    $("#uitleg").textContent = t("Dit stembiljet heeft {n} onderdelen. Kies in elk onderdeel het aangegeven aantal kandidaten.", { n: delen.length })
      + (blancoMag ? " " + t("Je kunt ook onthouden.") : "");
  }

  const bak = $("#onderdelen");
  bak.replaceChildren();
  let nr = 0;
  onderdelen = delen.map((deel) => {
    const d = { naam: deel.naam, min: deel.min, max: deel.max, kandidaten: deel.kandidaten.filter((id) => perId.has(id)), gekozen: new Set(), tegels: [], teller: null };
    const enkel = d.max === 1;
    const tegels = el("div", { class: "tegels", role: enkel ? "radiogroup" : "group", "aria-label": d.naam || t("Kandidaten") });
    if (d.kandidaten.length > 2) tegels.classList.add("drie");
    d.kandidaten.forEach((id) => {
      const k = perId.get(id);
      const tegel = el("button", { type: "button", class: "tegel", role: enkel ? "radio" : "checkbox", "aria-checked": "false", "data-id": id },
        el("span", { class: "vink", "aria-hidden": "true" }),
        fotoOf(k.naam, k.foto_url, nr++),
        el("h3", { text: k.naam }),
        k.functie ? el("p", { class: "functie", text: k.functie }) : null,
        k.tekst ? el("p", { class: "bio", text: k.tekst }) : null,
      );
      tegel.addEventListener("click", () => kiesKandidaat(d, id));
      d.tegels.push(tegel);
      tegels.append(tegel);
    });
    // Pijltjestoetsen binnen één keuze, zoals bij gewone keuzerondjes.
    if (enkel) {
      d.tegels.forEach((tegel, i) => tegel.addEventListener("keydown", (e) => {
        const stap = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
        if (!stap) return;
        e.preventDefault();
        const volgende = d.tegels[(i + stap + d.tegels.length) % d.tegels.length];
        volgende.focus();
        volgende.click();
      }));
    }
    const kop = [];
    if (delen.length > 1 || d.naam) {
      kop.push(el("div", { class: "onderdeel-kop" },
        el("h2", { text: d.naam ? t("Kiesgroep {naam}", { naam: d.naam }) : t("Kandidaten") }),
        d.max > 1 ? (d.teller = el("span", { class: "teller", "aria-live": "polite" })) : null));
      if (delen.length > 1) kop.push(el("p", { class: "hint", text: opdracht(d) }));
    } else if (d.max > 1) {
      kop.push(el("div", { class: "onderdeel-kop" }, el("span"), d.teller = el("span", { class: "teller", "aria-live": "polite" })));
    }
    bak.append(el("section", { class: "onderdeel" }, kop, tegels));
    return d;
  });

  const ont = $("#onthouden");
  ont.hidden = !blancoMag;
  ont.addEventListener("click", () => {
    onthouden = !onthouden;
    if (onthouden) for (const d of onderdelen) d.gekozen.clear();
    bijwerken();
  });

  $("#geheim-uitleg").textContent = t("Jouw stem is 100% anoniem. Er wordt nergens opgeslagen op wie jij hebt gestemd; alleen dát je gestemd hebt.");

  bijwerken();
  $("#laden").hidden = true;
  $("#biljet").hidden = false;
}

function fouteAantal() {
  const d = onderdelen.find((x) => x.gekozen.size < x.min || x.gekozen.size > x.max);
  if (!d) return null;
  const waar = d.naam ? t(" in {groep}", { groep: d.naam }) : "";
  if (d.min === d.max) return t("Kies precies {n} kandidaten{waar}. Je hebt er nu {x}.", { n: d.max, waar, x: d.gekozen.size });
  return t("Kies {min} tot en met {max} kandidaten{waar}. Je hebt er nu {x}.", { min: d.min, max: d.max, waar, x: d.gekozen.size });
}

$("#biljet").addEventListener("submit", (e) => {
  e.preventDefault();
  if (!onthouden && aantalGekozen() === 0) {
    return bericht(blancoMag ? t("Je hebt nog geen kandidaat gekozen. Kies een tegel of onthouden.") : t("Je hebt nog geen kandidaat gekozen."), true);
  }
  if (!klopt()) return bericht(fouteAantal(), true);
  $("#bevestig-keuze").replaceChildren(keuzeLijst());
  $("#bevestig-fout").hidden = true;
  $("#bevestig").showModal();
});

$("#bevestig-nee").addEventListener("click", () => $("#bevestig").close());

function bedankt(hint) {
  $("#bevestig").close();
  $("#biljet").hidden = true;
  $("#bedankt-keuze").replaceChildren(keuzeLijst());
  if (hint) $("#bedankt-hint").textContent = hint;
  $("#bedankt").hidden = false;
}

$("#bevestig-ja").addEventListener("click", async () => {
  const knop = $("#bevestig-ja");
  if (voorbeeld) return bedankt(t("Dit was een voorbeeld: er is geen stem opgeslagen. Je kunt dit venster sluiten."));
  knop.disabled = true;
  knop.textContent = t("Bezig met versturen…");
  const keuzes = onderdelen.flatMap((d) => [...d.gekozen]);
  const { data, error } = nieuweFunctie
    ? await db.rpc("stem_uitbrengen_keuzes", { p_token: token, p_keuzes: onthouden ? [] : keuzes, p_onthouden: onthouden })
    : await db.rpc("stem_uitbrengen", { p_token: token, p_kandidaat: onthouden ? null : keuzes[0], p_onthouden: onthouden });
  knop.disabled = false;
  knop.textContent = t("Ja, verstuur mijn stem");

  if (error) {
    $("#bevestig-fout").textContent = t("Versturen lukte niet. Controleer je internetverbinding en probeer het opnieuw.");
    $("#bevestig-fout").hidden = false;
    return;
  }
  if (data?.ok) {
    bedankt();
    history.replaceState(null, "", location.pathname);
    return;
  }
  $("#bevestig").close();
  const teksten = {
    al_gestemd: [t("Je hebt al gestemd"), t("Met deze link is al een stem uitgebracht.")],
    nog_niet_open: [t("De stemming is nog niet open"), t("Probeer het later opnieuw.")],
    gesloten: [t("De stemming is gesloten"), t("Stemmen is niet meer mogelijk.")],
    ongeldig: [t("Deze link werkt niet"), t("Gebruik de link uit je meest recente uitnodiging. Lukt het niet, neem dan contact op met de OR.")],
    geen_stemming: [t("Er is geen stemming nodig"), t("Er zijn niet meer kandidaten dan zetels. Alle kandidaten zijn daarom gekozen zonder stemming.")],
  };
  if (teksten[data?.fout]) return geenStem(...teksten[data.fout]);
  if (data?.fout === "aantal") {
    const waar = data.kiesgroep ? t(" in {groep}", { groep: data.kiesgroep }) : "";
    return bericht(t("Kies {min} tot en met {max} kandidaten{waar}.", { min: data.min, max: data.max, waar }), true);
  }
  if (data?.fout === "geen_blanco") return bericht(t("Onthouden is bij deze verkiezing niet mogelijk. Kies een kandidaat."), true);
  bericht(blancoMag ? t("Kies een kandidaat of onthouden.") : t("Kies een kandidaat."), true);
});

function startVoorbeeld() {
  document.title = t("Voorbeeld stempagina");
  $("#voorbeeld-balk").hidden = false;
  if (!window.opener) {
    return geenStem(t("Voorbeeld niet beschikbaar"), t("Open het voorbeeld via de knop \"Voorbeeld stempagina\" in het beheerscherm."));
  }
  window.addEventListener("message", (e) => {
    if (e.origin !== location.origin || e.source !== window.opener || e.data?.soort !== "voorbeeld-biljet") return;
    pasThemaToe(e.data.thema);
    toonBiljet({ ...e.data.biljet, status: "open", al_gestemd: false });
  }, { once: true });
  window.opener.postMessage({ soort: "voorbeeld-klaar" }, location.origin);
}

async function start() {
  if (voorbeeld) return startVoorbeeld();
  if (!/^[0-9a-f]{64}$/.test(token)) {
    return geenStem(t("Deze link werkt niet"), t("Open de stempagina via de knop in je uitnodigingsmail. Kopieer je de link, neem dan de hele link mee."));
  }
  const { data, error } = await db.rpc("stembiljet", { p_token: token });
  if (error) return geenStem(t("Er ging iets mis"), t("Het stembiljet kon niet worden geladen. Probeer het over een paar minuten opnieuw."));
  if (data?.fout) return geenStem(t("Deze link werkt niet"), t("Gebruik de link uit je meest recente uitnodiging. Lukt het niet, neem dan contact op met de OR."));
  toonBiljet(data);
}

start();
