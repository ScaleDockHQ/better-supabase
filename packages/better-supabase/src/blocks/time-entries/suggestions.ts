import type { RecordRef } from "../../schema/types.ts";

import { temporal } from "../../core/temporal-required.ts";

/** How sure a source is that the suggestion is right. */
export type SuggestionConfidence = "high" | "medium" | "low";

/** A time entry a source proposes. Nothing is written until it is approved. */
export interface TimeSuggestion {
  /** Set by `createTimeSuggestions`; a source does not choose it. */
  readonly id: string;
  /** The name of the source, such as `planning`, `history` or `calendar`. */
  readonly source: string;
  readonly userId: string;
  readonly on: Temporal.PlainDate;
  readonly minutes: number;
  readonly subject?: RecordRef | undefined;
  readonly description?: string | undefined;
  readonly billable?: boolean | undefined;
  readonly confidence: SuggestionConfidence;
  /** Why the source thinks so, for the person who approves. */
  readonly reason: string;
}

/** What a source returns; the id is added for it. */
export type TimeSuggestionDraft = Omit<TimeSuggestion, "id" | "userId" | "on">;

/** What a source is asked for. */
export interface SuggestionRequest {
  readonly userId: string;
  readonly on: Temporal.PlainDate;
}

/**
 * A place suggestions come from. A calendar is a source you implement against
 * your provider; `planningSource` and `historySource` use data the app has.
 */
export interface TimeSuggestionSource {
  readonly name: string;
  suggest(
    request: SuggestionRequest,
  ): Promise<readonly TimeSuggestionDraft[]> | readonly TimeSuggestionDraft[];
}

/** Work somebody was planned for, such as an assigned shift or a task. */
export interface PlannedWork {
  readonly userId: string;
  readonly on: Temporal.PlainDate | string;
  readonly minutes: number;
  readonly subject?: RecordRef | undefined;
  readonly description?: string | undefined;
  readonly billable?: boolean | undefined;
}

/** A source that suggests the work somebody was planned for that day. */
export function planningSource(
  planned: readonly PlannedWork[],
): TimeSuggestionSource {
  return {
    name: "planning",
    suggest({ userId, on }) {
      const { PlainDate } = temporal();

      return planned
        .filter(
          (work) =>
            work.userId === userId &&
            PlainDate.compare(PlainDate.from(work.on), on) === 0,
        )
        .map((work) => ({
          source: "planning",
          minutes: work.minutes,
          subject: work.subject,
          description: work.description,
          billable: work.billable,
          confidence: "high",
          reason: "Planned for this day",
        }));
    },
  };
}

/** An entry the person logged before. */
export interface PastEntry {
  readonly userId: string;
  readonly on: Temporal.PlainDate | string;
  readonly minutes: number;
  readonly subject?: RecordRef | undefined;
  readonly description?: string | undefined;
  readonly billable?: boolean | undefined;
}

/** Options for `historySource`. */
export interface HistorySourceOptions {
  /** How many weeks back to look. Default 8. */
  readonly weeks?: number | undefined;
  /**
   * How many of those weeks the same subject must appear on the same weekday to
   * be suggested. Default 3.
   */
  readonly minOccurrences?: number | undefined;
}

/**
 * A source that suggests what a person usually logs on this weekday: a subject
 * logged on the same weekday in at least `minOccurrences` of the last `weeks`
 * weeks, for the median number of minutes. Confidence is `high` when it
 * appeared in at least 3 of every 4 weeks, `medium` from half and `low` below.
 */
export function historySource(
  history: readonly PastEntry[],
  options: HistorySourceOptions = {},
): TimeSuggestionSource {
  const weeks = options.weeks ?? 8;
  const minOccurrences = options.minOccurrences ?? 3;

  return {
    name: "history",
    suggest({ userId, on }) {
      const { PlainDate } = temporal();
      const since = on.subtract({ weeks });
      const groups = new Map<string, PastEntry[]>();

      for (const entry of history) {
        const day = PlainDate.from(entry.on);

        if (
          entry.userId !== userId ||
          day.dayOfWeek !== on.dayOfWeek ||
          PlainDate.compare(day, since) < 0 ||
          PlainDate.compare(day, on) >= 0
        ) {
          continue;
        }

        const key = `${entry.subject?.type ?? ""}:${entry.subject?.id ?? ""}`;
        const list = groups.get(key) ?? [];

        list.push(entry);
        groups.set(key, list);
      }

      const out: TimeSuggestionDraft[] = [];

      for (const list of groups.values()) {
        const days = new Set(list.map((entry) => String(entry.on)));

        if (days.size < minOccurrences) {
          continue;
        }

        const sorted = list
          .map((entry) => entry.minutes)
          .toSorted((a, b) => a - b);

        const share = days.size / weeks;
        const [first] = list;

        out.push({
          source: "history",
          minutes: sorted[Math.floor(sorted.length / 2)] ?? 0,
          subject: first?.subject,
          description: first?.description,
          billable: first?.billable,
          confidence: share >= 0.75 ? "high" : share >= 0.5 ? "medium" : "low",
          reason: `Logged on ${days.size} of the last ${weeks} such days`,
        });
      }

      return out;
    },
  };
}

/** The fields of the entry an approved suggestion becomes. */
export interface ApprovedEntry {
  readonly userId: string;
  readonly on: Temporal.PlainDate;
  readonly minutes: number;
  readonly subject?: RecordRef | undefined;
  readonly description?: string | undefined;
  readonly billable?: boolean | undefined;
  /** The suggestion it came from, for the audit trail. */
  readonly suggestionId: string;
  readonly source: string;
  readonly approvedBy: string;
}

/** Options for `createTimeSuggestions`. */
export interface TimeSuggestionsOptions<T> {
  readonly sources: readonly TimeSuggestionSource[];
  /**
   * Writes the entry, for example with `timeEntries.log`. Called only from
   * `approve`, never from `suggest`.
   */
  readonly write: (entry: ApprovedEntry) => Promise<T>;
  /** Minutes already logged on the day; suggestions up to this are dropped. */
  readonly loggedMinutes?:
    | ((request: SuggestionRequest) => Promise<number> | number)
    | undefined;
}

/** What `suggest` returns. */
export interface SuggestResult {
  /** Best first: confidence, then source order. */
  readonly suggestions: readonly TimeSuggestion[];
  /** Sources that threw; the others still answer. */
  readonly errors: readonly {
    readonly source: string;
    readonly error: unknown;
  }[];
}

/** What `approve` takes: the suggestion, who approves it, and optional edits. */
export interface ApproveSuggestionInput {
  readonly suggestionId: string;
  readonly approvedBy: string;
  readonly minutes?: number;
  readonly description?: string;
}

/** The suggestion port. */
export interface TimeSuggestions<T> {
  suggest(request: SuggestionRequest): Promise<SuggestResult>;
  /**
   * Writes one suggestion the user accepted. Each suggestion can be approved
   * once, and only a suggestion this instance returned. `minutes` and
   * `description` may be edited on the way.
   */
  approve(input: ApproveSuggestionInput): Promise<T>;
}

const RANK: Record<SuggestionConfidence, number> = {
  high: 0,
  medium: 1,
  low: 2,
};

/**
 * Collects suggestions from sources and writes an entry only when a person
 * approves one. Two sources that suggest the same subject for a day keep the
 * one with the higher confidence. With `loggedMinutes`, the best suggestions
 * that the minutes already logged that day cover are dropped.
 */
export function createTimeSuggestions<T>(
  options: TimeSuggestionsOptions<T>,
): TimeSuggestions<T> {
  const open = new Map<string, TimeSuggestion>();
  let counter = 0;

  return {
    async suggest(request) {
      const errors: { source: string; error: unknown }[] = [];
      const found: TimeSuggestion[] = [];

      for (const source of options.sources) {
        try {
          for (const draft of await source.suggest(request)) {
            found.push({
              ...draft,
              source: source.name,
              id: "",
              userId: request.userId,
              on: request.on,
            });
          }
        } catch (error) {
          errors.push({ source: source.name, error });
        }
      }

      const best = new Map<string, TimeSuggestion>();

      for (const [index, item] of found.entries()) {
        const key = item.subject
          ? `${item.subject.type}:${item.subject.id}`
          : `none:${index}`;

        const current = best.get(key);

        if (!current || RANK[item.confidence] < RANK[current.confidence]) {
          best.set(key, item);
        }
      }

      const logged = options.loggedMinutes
        ? await options.loggedMinutes(request)
        : 0;

      const suggestions: TimeSuggestion[] = [];
      let covered = logged;

      for (const item of [...best.values()].toSorted(
        (a, b) => RANK[a.confidence] - RANK[b.confidence],
      )) {
        if (covered >= item.minutes) {
          covered -= item.minutes;
          continue;
        }

        counter += 1;

        const suggestion = { ...item, id: `suggestion-${counter}` };

        open.set(suggestion.id, suggestion);
        suggestions.push(suggestion);
      }

      return { suggestions, errors };
    },

    async approve({ suggestionId, approvedBy, ...edits }) {
      const suggestion = open.get(suggestionId);

      if (!suggestion) {
        throw new RangeError(
          `Unknown or already approved suggestion ${suggestionId}`,
        );
      }

      if (
        edits.minutes !== undefined &&
        (!Number.isSafeInteger(edits.minutes) || edits.minutes <= 0)
      ) {
        throw new RangeError("minutes is a whole number above zero");
      }

      open.delete(suggestionId);

      try {
        return await options.write({
          userId: suggestion.userId,
          on: suggestion.on,
          minutes: edits.minutes ?? suggestion.minutes,
          subject: suggestion.subject,
          description: edits.description ?? suggestion.description,
          billable: suggestion.billable,
          suggestionId,
          source: suggestion.source,
          approvedBy,
        });
      } catch (error) {
        open.set(suggestionId, suggestion);
        throw error;
      }
    },
  };
}
