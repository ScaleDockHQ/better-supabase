import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { sqlString } from "../../core/template.ts";
import { metersOf } from "./usage-meters.ts";

const METER = /^[a-z][a-z0-9_.:-]{0,63}$/;

/** Whether ai-chat meters runs into the usage block. */
export function meters(ctx: BlockSqlContext): boolean {
  return ctx.installed("usage") && ctx.flag("meterUsage", true);
}

/**
 * `perform record_usage(...)` of `quantity` on the meter `options.<option>`,
 * once per run and `key`, behind an `if` that skips a quantity that is not
 * positive and, with a meter catalog (`blocks.usage.options.meters`), a meter
 * the catalog lacks.
 */
function meterCall(
  ctx: BlockSqlContext,
  option: string,
  fallback: string,
  call: {
    readonly key: string;
    /** A check that `quantity` can be read, before it is compared. */
    readonly readable?: string;
    readonly quantity: string;
    readonly tenant: string;
    readonly run: string;
    readonly chat: string;
    readonly owner: string;
  },
  indent: string,
): string {
  const usage = ctx.of("usage");
  const name = ctx.text(option, fallback);

  if (!METER.test(name)) {
    throw new TypeError(
      `blocks.ai-chat.options.${option}: "${name}" is not a meter name`,
    );
  }

  const catalog =
    metersOf(usage) === undefined
      ? ""
      : ` and ${usage.fn("usage_meters")}() ? ${sqlString(name)}`;

  return `
${indent}if ${call.readable === undefined ? "" : `${call.readable} and `}${call.quantity} > 0${catalog} then
${indent}  perform ${usage.fn("record_usage")}(${call.tenant}, ${sqlString(name)}, ${call.quantity}, 'ai_run:' || ${call.run} || ':' || ${sqlString(call.key)}, 'ai-chat', jsonb_build_object('chatId', ${call.chat}, 'runId', ${call.run}), ${call.owner});
${indent}end if;`;
}

/**
 * PL/pgSQL that records a released run's tokens on the usage meters
 * (`options.inputMeter`, `options.outputMeter`) and its cost on
 * `options.costMeter`, once per run. Empty without the usage block or with
 * `options.meterUsage: false`.
 */
export function runMetering(ctx: BlockSqlContext, names: AiChatNames): string {
  if (!meters(ctx)) {
    return "";
  }

  const ch = names.c.chats;

  const token = (option: string, fallback: string, key: string): string => {
    const quantity = `v_usage -> ${sqlString(key)}`;

    return meterCall(
      ctx,
      option,
      fallback,
      {
        key,
        readable: `jsonb_typeof(${quantity}) = 'number'`,
        quantity: `(${quantity})::numeric`,
        tenant: "v_tenant",
        run: "v_run",
        chat: "release_ai_chat_stream.chat",
        owner: "v_owner",
      },
      "      ",
    );
  };

  return `
  if v_run is not null then
    select x.${ch.tenant} into v_tenant from ${names.t.chats} x where x.${ch.id} = release_ai_chat_stream.chat;
    if v_tenant is not null and jsonb_typeof(v_usage) = 'object' then${token("inputMeter", "ai.input_tokens", "inputTokens")}${token("outputMeter", "ai.output_tokens", "outputTokens")}
    end if;
    if v_tenant is not null then${meterCall(
      ctx,
      "costMeter",
      "ai.cost_micro_usd",
      {
        key: "cost",
        quantity: "coalesce(release_ai_chat_stream.cost_micro_usd, 0)",
        tenant: "v_tenant",
        run: "v_run",
        chat: "release_ai_chat_stream.chat",
        owner: "v_owner",
      },
      "      ",
    )}
    end if;
  end if;`;
}

/**
 * PL/pgSQL, inside `set_ai_run_cost`'s loop over the runs it updated (`v_run`),
 * that records each run's cost on `options.costMeter` once per run. Empty
 * without metering.
 */
export function costMetering(ctx: BlockSqlContext, names: AiChatNames): string {
  if (!meters(ctx)) {
    return "";
  }

  const r = names.c.runs;
  const ch = names.c.chats;

  const tenant = ctx.has("runs", "tenant")
    ? `coalesce(v_run.${r.tenant}, (select c.${ch.tenant} from ${names.t.chats} c where c.${ch.id} = v_run.${r.chat}))`
    : `(select c.${ch.tenant} from ${names.t.chats} c where c.${ch.id} = v_run.${r.chat})`;

  return `
    v_tenant := ${tenant};
    if v_tenant is not null then${meterCall(
      ctx,
      "costMeter",
      "ai.cost_micro_usd",
      {
        key: "cost",
        quantity: "coalesce(set_ai_run_cost.cost_micro_usd, 0)",
        tenant: "v_tenant",
        run: `v_run.${r.id}`,
        chat: `v_run.${r.chat}`,
        owner: `v_run.${r.owner}`,
      },
      "      ",
    )}
    end if;`;
}
