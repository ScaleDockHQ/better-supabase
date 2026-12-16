import { env } from "@/env";
import { checkKnowledgeRecall } from "@/features/knowledge/knowledge-recall";

/**
 * Checks the recall of the knowledge search. Call it nightly from a cron
 * (Vercel Cron sends `Authorization: Bearer $CRON_SECRET`).
 */
export async function GET(request: Request): Promise<Response> {
  const secret = env.CRON_SECRET;

  if (!secret || request.headers.get("authorization") !== `Bearer ${secret}`) {
    return new Response(null, { status: 401 });
  }

  const report = await checkKnowledgeRecall();

  return Response.json(report, { status: report.ok ? 200 : 503 });
}
