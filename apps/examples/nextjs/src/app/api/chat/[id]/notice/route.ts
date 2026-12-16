import { dbError, err } from "better-supabase";
import * as v from "valibot";

import { aiChat } from "../../../../../features/assistant/assistant-server";
import { bsbShell as bsb } from "../../../../../lib/supabase/server-shell";

const noticeBody = v.object({
  version: v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(100)),
  locale: v.optional(v.pipe(v.string(), v.minLength(2), v.maxLength(35))),
});

/**
 * `POST /api/chat/[id]/notice`: records that the user was shown a version of
 * the notice that they talk to an AI system. The chat calls it when the notice
 * renders, before the first message.
 */
export const POST = bsb.route<{ id: string }, true>(
  async (request, { supabase, params }) => {
    const body = v.safeParse(
      noticeBody,
      await request.json().catch(() => null),
    );

    return body.success
      ? aiChat(supabase).notices.record({
          chatId: params.id,
          version: body.output.version,
          locale: body.output.locale,
        })
      : err(
          dbError("validation", "The request body is invalid", {
            issues: body.issues.map((issue) => ({ message: issue.message })),
          }),
        );
  },
  { requireTenant: true },
);
