import { CVSS4_MACRO_VECTORS } from "./cvss4-lookup.ts";

type Metrics = Readonly<Record<string, string>>;

/** The values of a base metric, worst first; a step apart is one place. */
const ORDER: Readonly<Record<string, string>> = {
  AV: "NALP",
  PR: "NLH",
  UI: "NPA",
  AC: "LH",
  AT: "NP",
  VC: "HLN",
  VI: "HLN",
  VA: "HLN",
  SC: "HLN",
  SI: "HLN",
  SA: "HLN",
};

/** One level of an equivalence set: its worst vectors and its depth in steps. */
interface Level {
  readonly worst: readonly Metrics[];
  readonly depth: number;
}

// Only what a base vector can reach (specification section 8.2). EQ4 starts at
// level 1, because only a modified metric has the value Safety. The security
// requirements count as High, so EQ6 follows from EQ3.
const EQ1: readonly Level[] = [
  { worst: [{ AV: "N", PR: "N", UI: "N" }], depth: 1 },
  {
    worst: [
      { AV: "A", PR: "N", UI: "N" },
      { AV: "N", PR: "L", UI: "N" },
      { AV: "N", PR: "N", UI: "P" },
    ],
    depth: 4,
  },
  {
    worst: [
      { AV: "P", PR: "N", UI: "N" },
      { AV: "A", PR: "L", UI: "P" },
    ],
    depth: 5,
  },
];

const EQ2: readonly Level[] = [
  { worst: [{ AC: "L", AT: "N" }], depth: 1 },
  {
    worst: [
      { AC: "H", AT: "N" },
      { AC: "L", AT: "P" },
    ],
    depth: 2,
  },
];

const EQ3: readonly Level[] = [
  { worst: [{ VC: "H", VI: "H", VA: "H" }], depth: 7 },
  {
    worst: [
      { VC: "L", VI: "H", VA: "H" },
      { VC: "H", VI: "L", VA: "H" },
    ],
    depth: 8,
  },
  { worst: [{ VC: "L", VI: "L", VA: "L" }], depth: 10 },
];

const EQ4: readonly Level[] = [
  { worst: [{ SC: "H", SI: "H", SA: "H" }], depth: 5 },
  { worst: [{ SC: "L", SI: "L", SA: "L" }], depth: 4 },
];

const place = (key: string, value: string | undefined): number =>
  ORDER[key]?.indexOf(value ?? "") ?? 0;

/** How far a vector is through its level, as a part of the level's depth. */
function progress(metrics: Metrics, level: Level | undefined): number {
  for (const worst of level?.worst ?? []) {
    const steps = Object.entries(worst).map(
      ([key, value]) => place(key, metrics[key]) - place(key, value),
    );

    // The first worst vector that is nowhere less severe is the one to use.
    if (steps.every((step) => step >= 0)) {
      return steps.reduce((sum, step) => sum + step, 0) / (level?.depth ?? 1);
    }
  }

  return 0;
}

/**
 * The CVSS-B score of a vector with every base metric: the score of its
 * MacroVector, less the mean of how far it is towards each next lower one.
 */
export function baseScoreV4(metrics: Metrics): number {
  const is = (key: string, value: string): boolean => metrics[key] === value;

  if (["VC", "VI", "VA", "SC", "SI", "SA"].every((key) => is(key, "N"))) {
    return 0;
  }

  const open = ["AV", "PR", "UI"].filter((key) => is(key, "N")).length;
  const eq1 = open === 3 ? 0 : open > 0 && !is("AV", "P") ? 1 : 2;
  const eq2 = is("AC", "L") && is("AT", "N") ? 0 : 1;

  const eq3 =
    is("VC", "H") && is("VI", "H")
      ? 0
      : ["VC", "VI", "VA"].some((key) => is(key, "H"))
        ? 1
        : 2;

  const eq4 = ["SC", "SI", "SA"].some((key) => is(key, "H")) ? 1 : 2;
  const eq6 = eq3 === 2 ? 1 : 0;

  const scoreOf = (...[a, b, c, d, f]: readonly number[]): number | undefined =>
    CVSS4_MACRO_VECTORS[`${a}${b}${c}${d}0${f}`];

  const score = scoreOf(eq1, eq2, eq3, eq4, eq6) ?? 0;

  // EQ3 and EQ6 move together. From level 0 both can go down, and the one that
  // scores higher counts.
  const below3 = [
    scoreOf(eq1, eq2, eq3, eq4, eq6 + 1),
    ...(eq3 === 0 ? [scoreOf(eq1, eq2, eq3 + 1, eq4, eq6)] : []),
  ].filter((lower) => lower !== undefined);

  const lower: readonly (readonly [number | undefined, number])[] = [
    [scoreOf(eq1 + 1, eq2, eq3, eq4, eq6), progress(metrics, EQ1[eq1])],
    [scoreOf(eq1, eq2 + 1, eq3, eq4, eq6), progress(metrics, EQ2[eq2])],
    [
      below3.length === 0 ? undefined : Math.max(...below3),
      progress(metrics, EQ3[eq3]),
    ],
    [scoreOf(eq1, eq2, eq3, eq4 + 1, eq6), progress(metrics, EQ4[eq4 - 1])],
  ];

  const distances = lower.flatMap(([next, part]) =>
    next === undefined ? [] : [(score - next) * part],
  );

  // A base vector counts as attacked (E:A), so it made no progress in EQ5. That
  // set always has a next lower level, which counts in the mean.
  const mean =
    distances.reduce((sum, distance) => sum + distance, 0) /
    (distances.length + 1);

  return Math.round(Math.min(Math.max(score - mean, 0), 10) * 10) / 10;
}
