import type {
  TurnStepInput,
  TurnStepName,
  TurnStepOutput,
} from "better-supabase/ai-sdk/workflow";
import type { AiMessage, AiRunStepInput } from "better-supabase/blocks/ai-chat";

import { generateText } from "ai";
import { runDurableStep } from "better-supabase/ai-sdk/workflow";
import { createAiChat } from "better-supabase/blocks/ai-chat";
import { rpcTransport } from "better-supabase/blocks/organizations";
import { Temporal } from "temporal-polyfill";

import { blockConfig } from "@/lib/supabase/blocks.config";

import {
  serviceNotifications,
  serviceSupabase,
} from "../../workflows/workflow-steps";

/** The API schema `gen` wrote for the ai-chat block. */
const API_SCHEMA = blockConfig["ai-chat"].api;

/**
 * Steps run in the workflow's step route, outside any request, so the chat
 * block acts through the service role. The step bundle doesn't load
 * `@/lib/supabase`, so it passes Temporal itself.
 */
function serviceOptions() {
  return {
    transport: rpcTransport(serviceSupabase(), { schema: API_SCHEMA }),
    schema: API_SCHEMA,
    temporal: Temporal,
  };
}

/**
 * The durable turn's one step function: claim, save, approvals, decisions,
 * expire and release.
 */
export async function chatStep<K extends TurnStepName>(
  name: K,
  input: TurnStepInput<K, AiMessage>,
): Promise<TurnStepOutput<K>> {
  "use step";

  return runDurableStep(createAiChat(serviceOptions()), name, input);
}

/**
 * Records one step of a research run in `ai_run_steps`, for the activity
 * console.
 */
export async function recordRunStep(
  runId: string,
  step: AiRunStepInput,
): Promise<void> {
  "use step";
  await createAiChat(serviceOptions())
    .runs.steps.record({ runId, step })
    .orThrow();
}

/** The research agent's subagent: answers one question on its own. */
export async function answerQuestion(
  model: string,
  question: string,
): Promise<string> {
  "use step";

  const { text } = await generateText({
    model,
    instructions:
      "Answer the question in at most five sentences. Say when you are unsure.",
    prompt: question,
    telemetry: { functionId: "assistant.research.answer" },
  });

  return text;
}

/** Sends the research report's title to the chat's owner as a notification. */
export async function deliverReport(
  organizationId: string,
  userId: string,
  title: string,
): Promise<void> {
  "use step";
  await serviceNotifications()
    .send({
      type: "workflow.message",
      input: {
        tenant: organizationId,
        recipients: [userId],
        includeActor: true,
        data: { title },
      },
    })
    .orThrow();
}
