import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";

import { codeRanges } from "../../src/cli/config-document/ranges.ts";

const BLOCKS = join(import.meta.dirname, "../../src/blocks");

/**
 * Method signatures that keep several positional arguments on purpose, as
 * `<path under src/blocks>:<method>`: ports other libraries implement,
 * infrastructure backends, callbacks and standard APIs (ADR 0196). List methods
 * that take an id and an optional limit, and the import source port, stay
 * positional. A new block client method otherwise takes one object.
 */
const POSITIONAL = new Set<string>([
  "access-requests/access-requests.ts:rowOf",
  "compliance/compliance.ts:rowOf",
  "consents/consents.ts:rowOf",
  "impersonation/impersonation.ts:rowOf",
  "sequences/sequences.ts:rowOf",
  "advisories/feed.ts:epss",
  "advisories/feed.ts:osv",
  // The app's Request handler, called with the agent, and its replay store,
  // which `verifyWebhook` already takes as (id, until).
  "agent-checkout/agent-signature.ts:handler",
  "agent-checkout/agent-signature.ts:seen",
  "agent-checkout/x402.ts:onVerified",
  "agent-checkout/x402.ts:settle",
  "agent-checkout/x402.ts:verify",
  "ai-chat/durable.ts:list",
  "ai-evals/job.ts:task",
  "ai-keys/ai-keys.ts:list",
  "ai-keys/types.ts:list",
  "knowledge/extractors.ts:extractText",
  "knowledge/extractors.ts:return",
  "memory/import.ts:queryRaw",
  "accounting/accounting.ts:rowOf",
  "approvals/approvals.ts:cancel",
  "approvals/approvals.ts:rowOf",
  "banking/berlin-group.ts:transactions",
  "bulk-actions/bulk-actions.ts:bulk",
  "scores/scores.ts:rowOf",
  // An SSF event handler, called by the receiver as (set, context).
  "security-events/caep-handlers.ts:async",
  "expenses/expenses.ts:rowOf",
  "billable-time/billable-time.ts:rowOf",
  "banking/banking.ts:rowOf",
  "contracts/actions.ts:create",
  "contracts/contracts.ts:rowOf",
  "create-blocks.ts:serviceBlocks",
  "domains/provider.ts:add",
  "domains/provider.ts:addProjectDomain",
  "domains/provider.ts:body",
  "domains/provider.ts:getDomainConfig",
  "domains/provider.ts:getProjectDomain",
  "domains/provider.ts:remove",
  "domains/provider.ts:removeProjectDomain",
  "domains/provider.ts:status",
  "domains/provider.ts:verify",
  "domains/provider.ts:verifyProjectDomain",
  "content/seo.ts:translationUrlFor",
  "drive/documents.ts:rowOf",
  "e-prescribing/e-prescribing.ts:cancel",
  "e-prescribing/e-prescribing.ts:deliver",
  "forms/forms.ts:rowOf",
  "imports/chunks.ts:handler",
  "inventory/reads.ts:rowOf",
  "orders/reads.ts:rowOf",
  "maintenance/telemetry.ts:meterFor",
  // A callback of the telemetry handler, called with (points, batch).
  "maintenance/telemetry.ts:store",
  "qualifications/qualifications.ts:rowOf",
  "queue/leases.ts:claim",
  "queue/leases.ts:complete",
  "queue/leases.ts:extend",
  "queue/leases.ts:release",
  "queue/leases.ts:withLease",
  // Mirrors the browser page API that a Playwright or Puppeteer page implements.
  "print-formats/renderers.ts:setContent",
  "activities/recordings.ts:summarize",
  "activities/recordings.ts:transcribe",
  "ai-files/types.ts:createSignedUrl",
  "ai-files/types.ts:upload",
  "api-keys/api-keys.ts:Partial",
  "assets/record-binding.ts:get",
  "attachments/attachments.ts:createSignedUrl",
  "attachments/attachments.ts:getPublicUrl",
  "attachments/attachments.ts:publicUrl",
  "attachments/scanners.ts:scan",
  "attachments/attachments.ts:signedUrl",
  "attachments/attachments.ts:upload",
  "attachments/attachments.ts:uploadToSignedUrl",
  "attachments/client.ts:open",
  "attachments/client.ts:setRequestHeader",
  "attachments/list-controller.ts:onMessage",
  "attachments/record-binding.ts:get",
  "attachments/record-binding.ts:run",
  "audit/audit-log.ts:createSignedUrl",
  "audit/audit-log.ts:upload",
  "audit/audit.ts:between",
  "audit/audit.ts:purge",
  "audit/csv.ts:formatRow",
  "automations/automations.ts:onOutcomes",
  "automations/client.ts:change",
  "automations/conversion.ts:create",
  "automations/conversion.ts:map",
  "banking/feed.ts:transactions",
  "billable-time/record-binding.ts:get",
  "billable-time/record-binding.ts:run",
  "bulk-actions/bulk-actions.ts:async",
  "clinical-decision-support/clinical-decision-support.ts:evaluate",
  "comments/client.ts:onMessage",
  "comments/record-binding.ts:count",
  "comments/record-binding.ts:copy",
  "custom-fields/custom-fields.ts:bulkSet",
  "custom-fields/record-binding.ts:copy",
  "custom-fields/record-binding.ts:get",
  "custom-fields/record-binding.ts:run",
  "drive/helpers.ts:bulkShare",
  "drive/record-binding.ts:get",
  "drive/record-binding.ts:run",
  "field-history/record-binding.ts:get",
  "filespace/filespace.ts:bulkShare",
  "quotes/record-binding.ts:get",
  "reactions/record-binding.ts:get",
  "reactions/record-binding.ts:run",
  "record-bindings.ts:copy",
  "signatures/record-binding.ts:get",
  "signatures/signatures.ts:rowOf",
  "tags/record-binding.ts:copy",
  "comments/record-binding.ts:get",
  "comments/record-binding.ts:run",
  "contracts/record-binding.ts:get",
  "courses/record-binding.ts:get",
  "courses/record-binding.ts:run",
  "create-blocks.ts:call",
  "create-blocks.ts:client",
  "create-blocks.ts:on",
  "create-blocks.ts:portOf",
  "created-by/extension.ts:beforeMutation",
  "data-lifecycle/data-lifecycle.ts:createSignedUrl",
  "data-lifecycle/data-lifecycle.ts:list",
  "data-lifecycle/data-lifecycle.ts:upload",
  "data-lifecycle/importer.ts:start",
  "data-lifecycle/importer.ts:upsertBatch",
  "dispatch/record-binding.ts:get",
  "dispatch/record-binding.ts:run",
  "donations/record-binding.ts:get",
  "drive/changes.ts:nodeOf",
  "drive/documents.ts:nodeOf",
  "drive/extract.ts:extract",
  "deals/record-binding.ts:get",
  "bookings/record-binding.ts:get",
  "expenses/record-binding.ts:get",
  "leave/record-binding.ts:get",
  "risks/record-binding.ts:get",
  "drive/preview.ts:render",
  "employees/actions.ts:map",
  "employees/record-binding.ts:get",
  "employees/record-binding.ts:run",
  "enrollments/record-binding.ts:get",
  "flags/flags.ts:getBooleanDetails",
  "flags/flags.ts:getNumberDetails",
  "flags/flags.ts:getObjectDetails",
  "flags/flags.ts:getStringDetails",
  "flags/flags.ts:onEvaluate",
  "flags/flags.ts:resolveBooleanEvaluation",
  "flags/flags.ts:resolveNumberEvaluation",
  "flags/flags.ts:resolveObjectEvaluation",
  "flags/flags.ts:resolveStringEvaluation",
  "flags/flags.ts:roles",
  "funding/funding.ts:poll",
  "funding/funding.ts:render",
  "funding/funding.ts:send",
  "guests/record-binding.ts:get",
  "guests/record-binding.ts:run",
  "imports/app-table-import.ts:upsert",
  "imports/define-import.ts:finish",
  "imports/define-import.ts:insert",
  "imports/define-import.ts:upsertBatch",
  "imports/source.ts:start",
  "imports/source.ts:upsert",
  "inbox/client.ts:onEvent",
  "inbox/client.ts:onMessage",
  "inbox/client.ts:send",
  "invoices/collections.ts:invoice",
  "invoices/record-binding.ts:get",
  "knowledge/knowledge.ts:embed",
  "knowledge/knowledge.ts:extract",
  "financing/record-binding.ts:get",
  "leases/record-binding.ts:get",
  "rentals/record-binding.ts:get",
  "stored-value/record-binding.ts:get",
  "subscriptions/record-binding.ts:get",
  "ledger/record-binding.ts:get",
  "mail-sync/providers.ts:get",
  "mail-sync/providers.ts:post",
  "mail-sync/providers.ts:postText",
  "medications/medications.ts:get",
  "medications/medications.ts:search",
  "memory/memory.ts:call",
  "memberships/extension.ts:beforeMutation",
  "memberships/extension.ts:context",
  "memberships/extension.ts:transformQuery",
  "messaging/client.ts:onMessage",
  "messaging/messaging.ts:read",
  "messaging/messaging.ts:save",
  "messaging/summaries.ts:read",
  "messaging/summaries.ts:save",
  "metrics/manifest.ts:sink",
  "moderation/moderation.ts:bulk",
  "moderation/record-binding.ts:get",
  "notifications/api-types.ts:bulk",
  "notifications/api-types.ts:hydrate",
  "notifications/api-types.ts:render",
  "notifications/bulk.ts:update",
  "notifications/client.ts:onMessage",
  "notifications/client.ts:sort",
  "notifications/delivery.ts:send",
  "notifications/transports/resend.ts:send",
  "notifications/watcher-sink.ts:data",
  "oauth-server/oauth-server.ts:isRevoked",
  "invoices/conversions.ts:invoice",
  "orders/actions.ts:create",
  "outbox/outbox.ts:async",
  "outbox/outbox.ts:onError",
  "passes/record-binding.ts:get",
  "passes/record-binding.ts:run",
  "payments/stripe.ts:retrieve",
  "permissions/authorizer.ts:evaluations",
  "permissions/authorizer.ts:forOperation",
  "permissions/authorizer.ts:once",
  "pipelines/client.ts:BoardSnapshot",
  "push/push.ts:onTickets",
  "push/push.ts:send",
  "push/web-push.ts:send",
  "queue/backends.ts:advance",
  "queue/backends.ts:advanceSchedule",
  "queue/backends.ts:async",
  "queue/backends.ts:complete",
  "queue/backends.ts:dueSchedules",
  "queue/backends.ts:extend",
  "queue/backends.ts:fail",
  "queue/backends.ts:get",
  "queue/backends.ts:listDead",
  "queue/backends.ts:purge",
  "queue/backends.ts:read",
  "queue/backends.ts:replay",
  "queue/backends.ts:retryDead",
  "queue/backends.ts:rpc",
  "queue/backends.ts:schedule",
  "queue/backends.ts:send",
  "queue/backends.ts:sendBatch",
  "queue/backends.ts:sendOnce",
  "queue/backends.ts:unschedule",
  "queue/dead-letters.ts:listDead",
  "queue/dead-letters.ts:onDead",
  "queue/dead-letters.ts:retryDead",
  "queue/idempotency.ts:begin",
  "queue/idempotency.ts:complete",
  "queue/idempotency.ts:extend",
  "queue/idempotency.ts:release",
  "queue/lease.ts:acquire",
  "queue/lease.ts:extend",
  "queue/lease.ts:release",
  // The cron route handler, called as (request, instance).
  "queue/maintenance-route.ts:async",
  "queue/queue.ts:unschedule",
  "queue/backends.ts:disableSchedule",
  "queue/backends.ts:enableSchedule",
  "queue/backends.ts:getSchedule",
  "queue/backends.ts:runScheduleNow",
  "queue/backends.ts:scheduleOnce",
  "queue/queue.ts:disableSchedule",
  "queue/queue.ts:enableSchedule",
  "queue/queue.ts:getSchedule",
  "queue/queue.ts:runSchedule",
  "queue/types.ts:disableSchedule",
  "queue/types.ts:enableSchedule",
  "queue/types.ts:getSchedule",
  "queue/types.ts:runSchedule",
  "queue/runs.ts:get",
  "queue/types.ts:onError",
  "queue/types.ts:onFinish",
  "queue/types.ts:unschedule",
  "queue/vercel-queue.ts:handler",
  "queue/vercel-queue.ts:onReceive",
  "queue/vercel-queue.ts:receive",
  "queue/vercel-queue.ts:retry",
  "queue/vercel-queue.ts:send",
  "queue/vercel-queue.ts:sendBatch",
  "queue/vercel-route.ts:handleCallback",
  "queue/vercel-route.ts:handleNodeCallback",
  "queue/vercel-route.ts:onError",
  "queue/vercel-route.ts:retry",
  "queue/webhook-inbox.ts:handler",
  "queue/webhook-inbox.ts:verify",
  "quotes/actions.ts:create",
  "reactions/client.ts:onMessage",
  "record-bindings.ts:column",
  "record-bindings.ts:count",
  "record-bindings.ts:get",
  "record-bindings.ts:optimistic",
  "record-bindings.ts:run",
  "relations/record-binding.ts:get",
  "relations/record-binding.ts:run",
  "reminders/reminders.ts:list",
  "reminders/schedule.ts:markSent",
  "service-accounts/service-accounts.ts:list",
  "tasks/tasks.ts:bulk",
  "teams/teams.ts:list",
  "rename-block.ts:count",
  "rename-block.ts:get",
  "rename-block.ts:optimistic",
  "saved-views/client.ts:SavedViewsSnapshot",
  "saved-views/client.ts:onApplyState",
  "saved-views/client.ts:setPreference",
  "scores/record-binding.ts:get",
  "security-events/receiver.ts:setStatus",
  "security-events/receiver.ts:verify",
  "sessions/client.ts:approveAuthorization",
  "sessions/client.ts:denyAuthorization",
  "settings/client.ts:set",
  "settings/client.ts:setField",
  "share-links/record-binding.ts:get",
  "share-links/record-binding.ts:run",
  "shipments/carrier.ts:cancel",
  "shipments/carrier.ts:createLabel",
  "shipments/carrier.ts:proofOfDelivery",
  "shipments/carrier.ts:rates",
  "shipments/carrier.ts:track",
  "shipments/record-binding.ts:get",
  "shipments/record-binding.ts:run",
  "signing-keys/signing-keys.ts:signJwt",
  "sla/record-binding.ts:get",
  "sla/record-binding.ts:run",
  // Callbacks the app passes to `pull` and `run`: (item, connection) and (state, remote).
  "sync/sync.ts:apply",
  "sync/sync.ts:onRemote",
  "sso/scim-store.ts:delete",
  "sso/scim-store.ts:get",
  "sso/scim-store.ts:list",
  "sso/scim-store.ts:save",
  "stripe.ts:constructEventAsync",
  "stripe.ts:create",
  "stripe.ts:createTaxId",
  "stripe.ts:deleteTaxId",
  "stripe.ts:listTaxIds",
  "stripe.ts:new",
  "stripe.ts:update",
  "tags/record-binding.ts:get",
  "tags/record-binding.ts:run",
  "tasks/actions.ts:map",
  "tasks/record-binding.ts:get",
  "templates/merge-fields.ts:format",
  "templates/merge-fields.ts:render",
  "templates/recurring.ts:enqueueOnce",
  "templates/templates.ts:apply",
  "timeline/timeline.ts:describe",
  "trash/extension.ts:beforeMutation",
  "trash/extension.ts:restore",
  "trash/extension.ts:transformQuery",
  "updated-at/extension.ts:beforeMutation",
  "upload-claim.ts:claimSignedUpload",
  "vercel-marketplace/vercel-marketplace.ts:async",
  "vercel-marketplace/vercel-marketplace.ts:onError",
  "versions/record-binding.ts:get",
  "versions/record-binding.ts:run",
  "versions/versions.ts:rowOf",
  "webhooks/encoders.ts:encode",
  "webhooks/outgoing.ts:async",
  "webhooks/secrets.ts:rotate",
  "webhooks/url-policy.ts:lookup",
  "webhooks/verify.ts:handler",
  "warranty/warranty.ts:decide",
  "workflow-editor/executor.ts:approval",
  "workflow-editor/types.ts:list",
  "workflow-editor/workflow-editor.ts:list",
  "workflows/contract.ts:list",
  "workflows/workflows.ts:list",
]);

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);

    if (entry.isDirectory()) {
      return files(path);
    }

    return /\.tsx?$/.test(entry.name) && !entry.name.endsWith(".d.ts")
      ? [path]
      : [];
  });
}

const SIGNATURE =
  /^[ \t]*(?:(?:public|private|protected|static|readonly|async)\s+)*([A-Za-z_$][\w$]*)\??\s*(?::\s*)?(?:<[^()]*>)?\(/gm;

/** How many top-level parameters the parenthesis at `open` holds. */
function parameterCount(code: string, close: number, open: number): number {
  const body = code.slice(open + 1, close);
  let depth = 0;
  let commas = 0;

  for (const char of body) {
    if ("([{<".includes(char)) {
      depth += 1;
    } else if (")]}>".includes(char)) {
      depth -= 1;
    } else if (char === "," && depth === 0) {
      commas += 1;
    }
  }

  const trailing = /,\s*$/.test(body);

  return body.trim().length === 0 ? 0 : commas + 1 - (trailing ? 1 : 0);
}

/** `source` with strings and comments blanked: string contents become `x`. */
function mask(source: string): string {
  let out = "";
  let cursor = 0;

  const hide = (end: number): void => {
    const gap = source.slice(cursor, end);
    const quote = gap[0];

    if (quote === '"' || quote === "'" || quote === "`") {
      const closed = gap.length > 1 && gap.endsWith(quote);
      const inner = gap.slice(1, closed ? -1 : undefined);

      out += quote + inner.replaceAll(/[^\n]/g, "x") + (closed ? quote : "");
    } else {
      out += gap.replaceAll(/[^\n]/g, " ");
    }
  };

  for (const [start, end] of codeRanges(source)) {
    if (start > cursor) {
      hide(start);
    }

    out += source.slice(start, end);
    cursor = end;
  }

  if (cursor < source.length) {
    hide(source.length);
  }

  return out;
}

/** The index of the bracket that closes the one at `open` in masked `code`. */
function closeOf(code: string, open: number): number {
  let depth = 0;

  for (let index = open; index < code.length; index += 1) {
    const char = code.charAt(index);

    if ("([{".includes(char)) {
      depth += 1;
    } else if (")]}".includes(char)) {
      depth -= 1;

      if (depth === 0) {
        return index;
      }
    }
  }

  return code.length;
}

/** The `<file>:<method>` of every signature in `src/blocks` with 2+ parameters. */
function multiParameter(): string[] {
  const found = new Set<string>();

  for (const file of files(BLOCKS)) {
    const code = mask(readFileSync(file, "utf-8"));

    for (const match of code.matchAll(SIGNATURE)) {
      const open = match.index + match[0].length - 1;
      const close = closeOf(code, open);

      if (close >= code.length) {
        continue;
      }

      const after = /^\s*(\S+)/.exec(code.slice(close + 1))?.[1] ?? "";

      // A signature or a definition with a return type; a call has none.
      if (!after.startsWith(":") && !after.startsWith("=>")) {
        continue;
      }

      if (parameterCount(code, close, open) >= 2) {
        found.add(`${relative(BLOCKS, file)}:${match[1]}`);
      }
    }
  }

  return [...found].toSorted();
}

describe("block client methods", () => {
  it("take one object, except the listed ports", () => {
    const unexpected = multiParameter().filter((name) => !POSITIONAL.has(name));

    expect(unexpected).toEqual([]);
  });

  it("lists no exception that no longer applies", () => {
    const found = new Set(multiParameter());

    expect([...POSITIONAL].filter((name) => !found.has(name))).toEqual([]);
  });
});
