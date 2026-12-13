import { temporal } from "../../core/temporal-required.ts";

/**
 * The steps the Dutch Gatekeeper Improvement Act (Wet verbetering poortwachter)
 * asks of employer and employee during the first two years of sickness.
 */
export type PoortwachterMilestoneKey =
  | "problem_analysis"
  | "action_plan"
  | "uwv_report"
  | "first_year_evaluation"
  | "wia_application";

/** One step: the sick week it is due in and a title for a task. */
export interface PoortwachterMilestoneDefinition {
  readonly key: PoortwachterMilestoneKey;
  readonly week: number;
  readonly title: string;
}

/**
 * The default steps: the occupational physician's problem analysis
 * (probleemanalyse) in week 6, the action plan (plan van aanpak) in week 8, the
 * sickness report to the UWV (the Dutch employee insurance agency) in week 42,
 * the first-year evaluation (eerstejaarsevaluatie) in week 52 and the
 * application for disability benefit (WIA aanvraag) around week 91.
 */
export const POORTWACHTER_MILESTONES: readonly PoortwachterMilestoneDefinition[] =
  Object.freeze([
    {
      key: "problem_analysis",
      week: 6,
      title: "Problem analysis (probleemanalyse)",
    },
    { key: "action_plan", week: 8, title: "Action plan (plan van aanpak)" },
    {
      key: "uwv_report",
      week: 42,
      title: "Sickness report to the UWV (ziekmelding)",
    },
    {
      key: "first_year_evaluation",
      week: 52,
      title: "First-year evaluation (eerstejaarsevaluatie)",
    },
    {
      key: "wia_application",
      week: 91,
      title: "WIA application (WIA aanvraag)",
    },
  ]);

/**
 * Periods of sickness less than this many days apart count as one case: the
 * deadlines run on, and the healthy days in between do not count.
 */
export const POORTWACHTER_JOIN_DAYS = 28;

/** One period of sickness. Only dates: never a diagnosis. */
export interface SicknessEpisode {
  readonly startedOn: Temporal.PlainDate | string;
  /** The first day back at work; unset while the person is sick. */
  readonly returnedOn?: Temporal.PlainDate | string | undefined;
}

/** What `poortwachterTimeline` needs. */
export interface PoortwachterInput {
  /** The person's periods of sickness, oldest first, not overlapping. */
  readonly episodes: readonly SicknessEpisode[];
  readonly asOf: Temporal.PlainDate | string;
  /** Other weeks per step, such as `{ wia_application: 93 }`. */
  readonly weeks?:
    | Readonly<Partial<Record<PoortwachterMilestoneKey, number>>>
    | undefined;
}

/** One step on the timeline. */
export type PoortwachterMilestone =
  | {
      readonly key: PoortwachterMilestoneKey;
      readonly week: number;
      /** `upcoming` for a deadline still ahead, `passed` for one behind. */
      readonly status: "upcoming" | "passed";
      readonly dueOn: Temporal.PlainDate;
    }
  | {
      readonly key: PoortwachterMilestoneKey;
      readonly week: number;
      /**
       * `suspended` while a recovered person may relapse within 4 weeks,
       * `cancelled` once the case closed.
       */
      readonly status: "suspended" | "cancelled";
      /** No date while the case is not running. */
      readonly dueOn?: undefined;
    };

/** The deadlines of a person's latest case. */
export interface PoortwachterTimeline {
  readonly firstSickDay: Temporal.PlainDate;
  /** Sick days counted so far, without the healthy days in between. */
  readonly sickDays: number;
  /** `open` while sick, `recovered` for 4 weeks after recovery, then `closed`. */
  readonly status: "open" | "recovered" | "closed";
  /** The day a recovered case closes unless the person falls sick again. */
  readonly closesOn?: Temporal.PlainDate;
  readonly milestones: readonly PoortwachterMilestone[];
}

/**
 * The Gatekeeper deadlines of a person's latest case of sickness on `asOf`. A
 * deadline falls on the last day of its sick week, counting only sick days, so
 * a relapse within 4 weeks continues the case and moves the open deadlines by
 * the healthy days. A recovered case suspends its open deadlines for 4 weeks
 * and then cancels them. Throws a `RangeError` for episodes that overlap, are
 * out of order, or follow one that has not ended.
 */
export function poortwachterTimeline(
  input: PoortwachterInput,
): PoortwachterTimeline {
  const { PlainDate } = temporal();
  const asOf = PlainDate.from(input.asOf);

  const episodes = input.episodes.map((episode) => ({
    start: PlainDate.from(episode.startedOn),
    end:
      episode.returnedOn === undefined
        ? undefined
        : PlainDate.from(episode.returnedOn),
  }));

  if (episodes.length === 0) {
    throw new RangeError("A timeline needs at least one episode");
  }

  let caseStart = 0;

  for (const [index, episode] of episodes.entries()) {
    if (episode.end && PlainDate.compare(episode.end, episode.start) <= 0) {
      throw new RangeError("An episode ends after it starts");
    }

    const before = episodes[index - 1];

    if (!before) {
      continue;
    }

    if (!before.end || PlainDate.compare(episode.start, before.end) < 0) {
      throw new RangeError(
        "Episodes are oldest first, and each starts after the one before ended",
      );
    }

    if (
      before.end.until(episode.start, { largestUnit: "days" }).days >=
      POORTWACHTER_JOIN_DAYS
    ) {
      caseStart = index;
    }
  }

  const current = episodes.slice(caseStart);
  const [first] = current;
  const last = current.at(-1);

  if (!first || !last) {
    throw new RangeError("A timeline needs at least one episode");
  }

  /** The day sick day number `n` of the case falls on, if the case got there. */
  const sickDay = (n: number): Temporal.PlainDate | undefined => {
    let left = n;

    for (const episode of current) {
      const length = episode.end
        ? episode.start.until(episode.end, { largestUnit: "days" }).days
        : Number.POSITIVE_INFINITY;

      if (left <= length) {
        return episode.start.add({ days: left - 1 });
      }

      left -= length;
    }

    return undefined;
  };

  let sickDays = 0;

  for (const episode of current) {
    if (PlainDate.compare(episode.start, asOf) > 0) {
      break;
    }

    const end =
      episode.end && PlainDate.compare(episode.end, asOf) <= 0
        ? episode.end
        : asOf.add({ days: 1 });

    sickDays += episode.start.until(end, { largestUnit: "days" }).days;
  }

  const closesOn = last.end?.add({ days: POORTWACHTER_JOIN_DAYS });

  const status =
    !last.end || PlainDate.compare(last.end, asOf) > 0
      ? "open"
      : closesOn && PlainDate.compare(asOf, closesOn) < 0
        ? "recovered"
        : "closed";

  const milestones = POORTWACHTER_MILESTONES.map(
    (definition): PoortwachterMilestone => {
      const week = input.weeks?.[definition.key] ?? definition.week;

      if (!Number.isInteger(week) || week < 1 || week > 104) {
        throw new RangeError(`${definition.key} is in a week from 1 to 104`);
      }

      const dueOn = sickDay(week * 7);

      if (dueOn && PlainDate.compare(dueOn, asOf) <= 0) {
        return { key: definition.key, week, status: "passed", dueOn };
      }

      switch (status) {
        case "open": {
          return dueOn
            ? { key: definition.key, week, status: "upcoming", dueOn }
            : { key: definition.key, week, status: "suspended" };
        }

        case "recovered": {
          return { key: definition.key, week, status: "suspended" };
        }

        case "closed": {
          return { key: definition.key, week, status: "cancelled" };
        }

        default: {
          const never: never = status;

          throw new TypeError(`Unknown status ${String(never)}`);
        }
      }
    },
  );

  return {
    firstSickDay: first.start,
    sickDays,
    status,
    ...(status === "open" || !closesOn ? {} : { closesOn }),
    milestones,
  };
}

/** A task for one upcoming deadline, shaped for the tasks block's `create`. */
export interface PoortwachterTask {
  readonly key: PoortwachterMilestoneKey;
  readonly title: string;
  readonly dueOn: Temporal.PlainDate;
}

/**
 * A task per upcoming deadline of a timeline. Create them with the tasks block,
 * and recreate them from a new timeline when the case closes or reopens.
 */
export function poortwachterTasks(
  timeline: PoortwachterTimeline,
): readonly PoortwachterTask[] {
  return timeline.milestones.flatMap((milestone) => {
    if (milestone.status !== "upcoming") {
      return [];
    }

    const definition = POORTWACHTER_MILESTONES.find(
      (candidate) => candidate.key === milestone.key,
    );

    return definition
      ? [
          {
            key: milestone.key,
            title: definition.title,
            dueOn: milestone.dueOn,
          },
        ]
      : [];
  });
}
