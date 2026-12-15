"use client";
import * as React from "react";

/** Candidate-only scope; canonical headlines keep their existing accent phrases. */
export const CandidateHeadlineScope = React.createContext(false);
export function candidateHeadlinePhrase(enabled:boolean,id:string,locale:string,text:string):string|undefined {
  if (!enabled || id !== "recovery") return undefined;
  if (locale === "en") return text.match(/muscle\s+recovery/i)?.[0];
  const phrases:Record<string,string> = {
    zh:"一眼看清", "zh-Hant":"一眼看清", ja:"筋肉の回復", ko:"근육 회복",
    es:"Recuperación muscular", fr:"Récupération musculaire", de:"Muskelerholung",
    it:"Recupero muscolare", "pt-BR":"Recuperação muscular", ru:"Восстановление мышц",
    ar:"تعافي\nالعضلات",
  };
  const phrase=phrases[locale];
  return phrase && text.includes(phrase) ? phrase : undefined;
}
