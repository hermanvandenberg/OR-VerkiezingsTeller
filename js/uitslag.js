// Uitslag per kiesgroep (of voor de hele lijst) en wie er gekozen is.
// Gebruikt door het dashboard en de PDF, zodat beide hetzelfde laten zien.
import { t } from "./gemeen.js?v=20261207b";

const ONTHOUDEN = 1000000; // volgorde van de regel "Onthouden" in de uitslag

/**
 * Groepen met rijen { naam, stemmen, onth, gekozen, gelijk } uit de rpc "dashboard".
 * gekozen: binnen het aantal zetels; gelijk: gelijk aantal stemmen op de grens (reglement: loting).
 */
export function uitslagGroepen(d) {
  const zetelsLijst = Number(d.stemregels?.zetels) || 1;
  const gesloten = d.status === "gesloten";
  const perGroep = Array.isArray(d.kiesgroepen) && d.kiesgroepen.some((g) => Array.isArray(g.kandidaten));
  let groepen;
  if (perGroep) {
    groepen = d.kiesgroepen.map((g) => ({
      naam: g.naam,
      zetels: Number(g.zetels) || 1,
      kiezers: Number(g.kiezers) || 0,
      gestemd: Number(g.gestemd) || 0,
      geen_stemming: !!g.geen_stemming,
      rijen: [
        ...g.kandidaten.map((k) => ({ naam: k.naam, stemmen: Number(k.stemmen) || 0, onth: false })),
        ...(Number(g.blanco) || d.stemregels?.blanco !== false ? [{ naam: t("Onthouden"), stemmen: Number(g.blanco) || 0, onth: true }] : []),
      ],
    }));
  } else {
    groepen = [{
      naam: null, zetels: zetelsLijst, kiezers: Number(d.kiezers) || 0, gestemd: Number(d.gestemd) || 0, geen_stemming: false,
      rijen: (d.uitslag || []).map((r) => ({
        naam: r.volgorde === ONTHOUDEN ? t(r.naam) : r.naam, stemmen: Number(r.stemmen) || 0, onth: r.volgorde === ONTHOUDEN,
      })),
    }];
  }
  for (const g of groepen) {
    const kand = g.rijen.filter((r) => !r.onth);
    if (g.geen_stemming) {
      for (const r of kand) r.gekozen = true;
      g.rijen = kand;
      continue;
    }
    // Bij meer zetels: van hoog naar laag, zodat de gekozenen bovenaan staan.
    if (g.zetels > 1 || perGroep) {
      g.rijen = [...kand.sort((a, b) => b.stemmen - a.stemmen), ...g.rijen.filter((r) => r.onth)];
    }
    if (!gesloten) continue;
    const volgorde = [...kand].sort((a, b) => b.stemmen - a.stemmen);
    const grens = volgorde[g.zetels - 1]?.stemmen;
    const erna = volgorde[g.zetels]?.stemmen;
    for (const [i, r] of volgorde.entries()) {
      if (r.stemmen <= 0) continue;
      if (erna !== undefined && grens === erna && r.stemmen === grens) r.gelijk = true;
      else if (i < g.zetels) r.gekozen = true;
    }
    g.gelijk = volgorde.some((r) => r.gelijk);
  }
  return groepen;
}

export const totaalStemmen = (g) => g.rijen.reduce((s, r) => s + r.stemmen, 0);
