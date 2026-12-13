import { createSla } from "better-supabase/blocks/sla";

type Transport = Parameters<typeof createSla>[0]["transport"];

/** The actual and the pause-excluded minutes of a ticket's resolution clock. */
export async function resolutionMinutes(
  transport: Transport,
  ticketId: string,
) {
  const clocks = await createSla({ transport })
    .clocks({ type: "ticket", id: ticketId })
    .orThrow();

  const clock = clocks.find((candidate) => candidate.metric === "resolution");

  return clock
    ? {
        actual: Math.round(clock.elapsedSeconds / 60),
        adjusted: Math.round(clock.activeSeconds / 60),
      }
    : undefined;
}
