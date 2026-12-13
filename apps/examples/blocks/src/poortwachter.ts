import {
  poortwachterTasks,
  poortwachterTimeline,
} from "better-supabase/blocks/sick-leave";

/** A sick-leave case as the sick-leave block reads it: dates only. */
export interface CaseDates {
  readonly startedOn: string;
  readonly returnedOn?: string;
}

/** The Gatekeeper tasks to create for a person's cases on `asOf`. */
export function gatekeeperTasks(cases: readonly CaseDates[], asOf: string) {
  return poortwachterTasks(poortwachterTimeline({ episodes: cases, asOf }));
}
