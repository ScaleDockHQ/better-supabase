import type { AccessWidening, PlanDeltaLike } from "./access-widening.ts";
import type { Issue } from "./issue.ts";

import { accessWidening } from "./access-widening.ts";

/** The part of a pg-delta `Action` the gate reads. */
export interface PlanActionLike {
  readonly sql: string;
  readonly verb: "create" | "alter" | "drop";
  readonly dataLoss: "none" | "destructive";
}

/** The part of a pg-delta `RenameCandidate` the gate reads. */
export interface RenameCandidateLike {
  readonly kind: string;
  readonly from: string;
  readonly to: string;
  readonly status: "unambiguous" | "ambiguous" | "nearMiss";
  readonly reason?: string;
}

/**
 * The part of a pg-delta `Plan` the gate reads; the real plan fits it
 * structurally.
 */
export interface PlanLike {
  readonly actions: readonly PlanActionLike[];
  readonly renameCandidates: readonly RenameCandidateLike[];
  /** The before and after of each object, for access widening. */
  readonly deltas: readonly PlanDeltaLike[];
}

/** A rename the user recorded with `-- bsb: rename old -> new`. */
export interface RenameHint {
  readonly from: string;
  readonly to: string;
}

export interface GateOptions {
  /** Let destructive actions through (`--allow-data-loss`). */
  readonly allowDataLoss?: boolean;
  /** Let access widening through (`--allow-access-widening`). */
  readonly allowAccessWidening?: boolean;
  /** The target's restrictive policies, as `schema.table.policy`. */
  readonly restrictivePolicies?: ReadonlySet<string>;
  /** Renames recorded in the edit log; see `parseRenameHints`. */
  readonly hints?: readonly RenameHint[];
}

export interface PlanGate {
  /** Candidates a hint confirmed: apply these as renames. */
  readonly accepted: readonly RenameCandidateLike[];
  /** Unambiguous candidates nobody confirmed: ask the user. */
  readonly questions: readonly RenameCandidateLike[];
  /**
   * Ambiguous candidates and near misses: never guessed, they plan as drop and
   * create.
   */
  readonly unresolved: readonly RenameCandidateLike[];
  /** Hints that matched more than one candidate and were rejected. */
  readonly ambiguousHints: readonly RenameHint[];
  /** Ordinary drops (`verb: "drop"`, `dataLoss: "none"`), not blocked. */
  readonly ordinaryDrops: readonly PlanActionLike[];
  readonly destructive: readonly PlanActionLike[];
  /** Changes that let more people read or write rows (`accessWidening`). */
  readonly widening: readonly AccessWidening[];
  /**
   * `true` when a destructive action, access widening or an ambiguous hint
   * blocks the plan.
   */
  readonly blocked: boolean;
  readonly issues: readonly Issue[];
}

const HINT_LINE = /^--\s*bsb:\s*rename\s+(.+?)\s*->\s*(.+?)\s*$/gmu;

/** A parsed identifier segment; quoted segments preserve case, unquoted fold. */
interface IdentSegment {
  readonly value: string;
  readonly quoted: boolean;
}

interface ParsedIdent {
  readonly kind?: string;
  readonly segments: readonly IdentSegment[];
}

/** Parses `kind:schema."Table"."Col"` or `schema.table` preserving quotes. */
function parseIdentifier(raw: string): ParsedIdent {
  let input = raw.trim();
  let kind: string | undefined;

  const colon = findUnquotedColon(input);

  if (colon !== -1) {
    kind = input.slice(0, colon).trim().toLowerCase();
    input = input.slice(colon + 1);
  }

  const segments: IdentSegment[] = [];
  let index = 0;

  while (index < input.length) {
    if (input[index] === '"') {
      index += 1;
      let value = "";

      while (index < input.length) {
        if (input[index] === '"') {
          if (input[index + 1] === '"') {
            value += '"';
            index += 2;
          } else {
            index += 1;
            break;
          }
        } else {
          value += input[index] ?? "";
          index += 1;
        }
      }

      segments.push({ value, quoted: true });

      if (input[index] === ".") {
        index += 1;
      }
    } else {
      let end = index;

      while (end < input.length && input[end] !== ".") {
        end += 1;
      }

      const token = input.slice(index, end).trim();

      if (token !== "") {
        segments.push({ value: token.toLowerCase(), quoted: false });
      }

      index = end + 1;
    }
  }

  return kind === undefined ? { segments } : { kind, segments };
}

function findUnquotedColon(input: string): number {
  let inQuotes = false;

  for (let index = 0; index < input.length; index += 1) {
    const char = input[index];

    if (char === '"') {
      if (inQuotes && input[index + 1] === '"') {
        index += 1;
      } else {
        inQuotes = !inQuotes;
      }
    } else if (char === ":" && !inQuotes) {
      return index;
    }
  }

  return -1;
}

/** The `-- bsb: rename old -> new` lines of a migration or edit log. */
export function parseRenameHints(text: string): RenameHint[] {
  return [...text.matchAll(HINT_LINE)].flatMap((match) => {
    const [, from, to] = match;

    if (from === undefined || to === undefined) {
      return [];
    }

    const trimmedFrom = from.trim();
    const trimmedTo = to.trim();

    return trimmedFrom === "" || trimmedTo === ""
      ? []
      : [{ from: trimmedFrom, to: trimmedTo }];
  });
}

function segmentsEqual(have: IdentSegment, wanted: IdentSegment): boolean {
  if (have.quoted || wanted.quoted) {
    return have.value === wanted.value;
  }

  return have.value.toLowerCase() === wanted.value.toLowerCase();
}

/**
 * `id` names `name`, comparing parsed identifier segments from the right.
 * Quoted segments are case-sensitive; unquoted segments fold to lowercase.
 */
function names(id: string, name: string): boolean {
  const have = parseIdentifier(id);
  const wanted = parseIdentifier(name);

  if (
    wanted.segments.length === 0 ||
    wanted.segments.length > have.segments.length
  ) {
    return false;
  }

  if (
    wanted.kind !== undefined &&
    have.kind !== undefined &&
    wanted.kind !== have.kind
  ) {
    return false;
  }

  const offset = have.segments.length - wanted.segments.length;

  for (let index = 0; index < wanted.segments.length; index += 1) {
    const haveSeg = have.segments[offset + index];
    const wantedSeg = wanted.segments[index];

    if (
      haveSeg === undefined ||
      wantedSeg === undefined ||
      !segmentsEqual(haveSeg, wantedSeg)
    ) {
      return false;
    }
  }

  return true;
}

function matchesHint(
  candidate: RenameCandidateLike,
  hint: RenameHint,
): boolean {
  return names(candidate.from, hint.from) && names(candidate.to, hint.to);
}

function planIssue(
  code: `plan_${string}`,
  severity: Issue["severity"],
  table: string,
  message: string,
): Issue {
  return { code, severity, source: "plan", path: "", table, message };
}

/**
 * Applies the rules of ADR 0106 to a plan: only a recorded rename that binds
 * uniquely to one unambiguous candidate becomes a rename, an ambiguous
 * candidate or ambiguous hint never does, ordinary drops (`dataLoss: "none"`)
 * are distinguished from destructive actions, and destructive actions are
 * blocked unless data loss is allowed. Access widening is a class of its own
 * (ADR 1463): allowing one never allows the other.
 */
export function gatePlan(plan: PlanLike, options: GateOptions = {}): PlanGate {
  const hints = options.hints ?? [];

  const unambiguous = plan.renameCandidates.filter(
    (candidate) => candidate.status === "unambiguous",
  );

  const ambiguousHints: RenameHint[] = [];
  const acceptedSet = new Set<RenameCandidateLike>();

  for (const hint of hints) {
    const matched = unambiguous.filter((candidate) =>
      matchesHint(candidate, hint),
    );

    if (matched.length === 1) {
      const only = matched[0];

      if (only !== undefined) {
        acceptedSet.add(only);
      }
    } else if (matched.length > 1) {
      ambiguousHints.push(hint);
    }
  }

  const accepted: RenameCandidateLike[] = [];
  const questions: RenameCandidateLike[] = [];
  const unresolved: RenameCandidateLike[] = [];

  for (const candidate of plan.renameCandidates) {
    if (candidate.status !== "unambiguous") {
      unresolved.push(candidate);
    } else if (acceptedSet.has(candidate)) {
      accepted.push(candidate);
    } else {
      questions.push(candidate);
    }
  }

  const ordinaryDrops = plan.actions.filter(
    (action) => action.verb === "drop" && action.dataLoss === "none",
  );

  const destructive = plan.actions.filter(
    (action) => action.dataLoss === "destructive",
  );

  const widening = accessWidening(plan.deltas, {
    ...(options.restrictivePolicies === undefined
      ? {}
      : { restrictive: options.restrictivePolicies }),
  });

  const blocked =
    ambiguousHints.length > 0 ||
    (destructive.length > 0 && options.allowDataLoss !== true) ||
    (widening.length > 0 && options.allowAccessWidening !== true);

  const issues: Issue[] = [
    ...ambiguousHints.map((hint) =>
      planIssue(
        "plan_rename_hint_ambiguous",
        "error",
        hint.to,
        `Rename hint \`${hint.from} -> ${hint.to}\` matched multiple candidates. Qualify it with schema and table (for example \`public.orders.${hint.from} -> public.orders.${hint.to}\`).`,
      ),
    ),
    ...questions.map((candidate) =>
      planIssue(
        "plan_rename_question",
        "warning",
        candidate.to,
        `Is ${candidate.from} renamed to ${candidate.to}? Record \`-- bsb: rename\` or it plans as drop and create.`,
      ),
    ),
    ...unresolved.map((candidate) =>
      planIssue(
        "plan_rename_unresolved",
        "info",
        candidate.to,
        `${candidate.from} to ${candidate.to} is ${candidate.status}${candidate.reason === undefined ? "" : `: ${candidate.reason}`}; it plans as drop and create.`,
      ),
    ),
    ...destructive.map((action) =>
      planIssue(
        "plan_data_loss",
        options.allowDataLoss === true ? "warning" : "error",
        "",
        `Destroys data: ${action.sql.split("\n")[0] ?? ""}`,
      ),
    ),
    ...widening.map(({ object, message }) =>
      planIssue(
        "plan_access_widening",
        options.allowAccessWidening === true ? "warning" : "error",
        object,
        `Widens access: ${message}`,
      ),
    ),
  ];

  return {
    accepted,
    questions,
    unresolved,
    ambiguousHints,
    ordinaryDrops,
    destructive,
    widening,
    blocked,
    issues,
  };
}
