import { env } from "@/env";
import { scoreSampledAnswers } from "@/features/evals/evals-monitors";

/**
 * Scores a sample of the assistant's answers. Call it every few minutes from a
 * cron (Vercel Cron sends `Authorization: Bearer $CRON_SECRET`).
 */
export async function GET(request: Request): Promise<Response> {
  const secret = env.CRON_SECRET;

  if (!secret || request.headers.get("authorization") !== `Bearer ${secret}`) {
    return new Response(null, { status: 401 });
  }

  const results = await scoreSampledAnswers();

  return Response.json(
    results.map(({ monitor, processed, health }) => ({
      monitor: monitor.name,
      processed,
      status: health.status,
      passRateBps: health.passRateBps,
    })),
  );
}
