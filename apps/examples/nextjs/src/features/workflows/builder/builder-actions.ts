"use server";

import { dbError, err, ok } from "better-supabase";
import { wakeOnApproval } from "better-supabase/workflow-sdk";
import { refresh } from "next/cache";
import * as v from "valibot";

import { bsb } from "@/lib/supabase/server";

import { builderFor } from "./builder-server";
import { GRAPH_APPROVAL } from "./graph-steps";
import { runInput } from "./run-input";
import { wakeHumanTask } from "./wake-waiting-nodes";
import { templateOf, workflowTemplates } from "./workflow-templates";

const Id = v.pipe(v.string(), v.minLength(1), v.maxLength(100));

// A built-in kind or one the app registers with defineNodeKind; the database
// refuses a kind that is neither when the version is published.
const Kind = v.pipe(v.string(), v.regex(/^[a-z][a-z0-9_.-]{0,62}$/u));

const Graph = v.object({
  nodes: v.pipe(
    v.array(
      v.object({
        id: Id,
        kind: Kind,
        label: v.exactOptional(v.pipe(v.string(), v.maxLength(100))),
        step: v.exactOptional(Id),
        config: v.exactOptional(v.record(v.string(), v.unknown())),
        position: v.exactOptional(v.object({ x: v.number(), y: v.number() })),
      }),
    ),
    v.maxLength(100),
  ),
  edges: v.pipe(
    v.array(
      v.object({
        id: Id,
        source: Id,
        target: Id,
        branch: v.exactOptional(v.picklist(["true", "false"])),
      }),
    ),
    v.maxLength(200),
  ),
});

const slugOf = (name: string): string =>
  name
    .toLowerCase()
    .normalize("NFKD")
    .replaceAll(/[^a-z0-9]+/gu, "-")
    .replaceAll(/^-|-$/gu, "")
    .slice(0, 60) || "workflow";

export const createDefinition = bsb.action(
  {
    input: v.object({
      name: v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(100)),
    }),
    requireTenant: true,
    permission: "workflow_editor.write",
  },
  async ({ name }, { tenant, supabase }) => {
    const builder = builderFor(supabase);

    const saved = await builder.definitions.upsert({
      tenant,
      slug: slugOf(name),
      name,
    });

    if (!saved.ok) {
      return saved;
    }

    const draft = await builder.versions.upsert({
      definition: saved.data.id,
      graph: {
        nodes: [
          {
            id: "trigger",
            kind: "trigger",
            label: "Start",
            position: { x: 0, y: 0 },
          },
        ],
        edges: [],
      },
    });

    if (!draft.ok) {
      return draft;
    }

    refresh();

    return ok(saved.data.id);
  },
);

export const saveDraft = bsb.action(
  {
    input: v.object({ definition: Id, graph: Graph }),
    requireTenant: true,
    permission: "workflow_editor.write",
  },
  async ({ definition, graph }, { supabase }) => {
    const saved = await builderFor(supabase).versions.upsert({
      definition,
      graph,
    });

    if (!saved.ok) {
      return saved;
    }

    return ok(saved.data.id);
  },
);

/** Saves the canvas as the draft, then publishes it. */
export const publishGraph = bsb.action(
  {
    input: v.object({ definition: Id, graph: Graph }),
    requireTenant: true,
    permission: "workflow_editor.publish",
  },
  async ({ definition, graph }, { supabase }) => {
    const builder = builderFor(supabase);
    const draft = await builder.versions.upsert({ definition, graph });

    if (!draft.ok) {
      return draft;
    }

    const published = await builder.versions.publish({
      version: draft.data.id,
    });

    if (!published.ok) {
      return published;
    }

    refresh();

    return ok(published.data.version);
  },
);

export const runDefinition = bsb.action(
  {
    input: v.object({
      definition: Id,
      text: v.optional(v.pipe(v.string(), v.maxLength(20_000))),
    }),
    requireTenant: true,
    permission: "workflow_editor.run",
  },
  async ({ definition, text }, { auth, supabase }) => {
    if (auth.kind !== "user") {
      return err(dbError("unauthorized", "Sign in to run a workflow"));
    }

    return builderFor(supabase).run({
      definition,
      input: runInput(text ?? ""),
      actor: auth.user.id,
    });
  },
);

/**
 * Starts a test run of the open draft (or the published version): steps return
 * their stubs and never run, so nothing is sent. `stubs` maps a node id to the
 * output the node returns.
 */
export const testRun = bsb.action(
  {
    input: v.object({
      definition: Id,
      text: v.optional(v.pipe(v.string(), v.maxLength(20_000))),
      stubs: v.optional(v.record(Id, v.unknown()), {}),
    }),
    requireTenant: true,
    permission: "workflow_editor.write",
  },
  async ({ definition, text, stubs }, { supabase }) =>
    builderFor(supabase).test({
      definition,
      input: runInput(text ?? ""),
      stubs,
    }),
);

/** A version's graph, for the diff and for restoring it into the draft. */
export const loadVersionGraph = bsb.action(
  {
    input: v.object({ version: Id }),
    requireTenant: true,
    permission: "workflow_editor.write",
  },
  async ({ version }, { supabase }) => {
    const found = await builderFor(supabase).versions.get(version);

    if (!found.ok) {
      return found;
    }

    return found.data?.graph === undefined
      ? err(dbError("not_found", "No such version"))
      : ok(found.data.graph);
  },
);

/** A new definition from a gallery template, as a draft. */
export const createFromTemplate = bsb.action(
  {
    input: v.object({
      template: v.picklist(workflowTemplates.map((template) => template.id)),
    }),
    requireTenant: true,
    permission: "workflow_editor.write",
  },
  async ({ template }, { tenant, supabase }) => {
    const chosen = templateOf(template);

    if (chosen === undefined) {
      return err(dbError("not_found", "No such template"));
    }

    const created = await builderFor(supabase).starters.create({
      starter: chosen.id,
      tenant,
      slug: `${slugOf(chosen.name)}-${crypto.randomUUID().slice(0, 4)}`,
    });

    if (!created.ok) {
      return created;
    }

    refresh();

    return ok(created.data.definition.id);
  },
);

export const removeDefinition = bsb.action(
  {
    input: v.object({ id: Id }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ id }, { supabase }) => {
    const removed = await builderFor(supabase).definitions.remove(id);

    if (!removed.ok) {
      return removed;
    }

    refresh();

    return ok(removed.data);
  },
);

const TriggerKind = v.picklist(["manual", "webhook", "schedule", "event"]);

export const saveTrigger = bsb.action(
  {
    input: v.object({
      definition: Id,
      kind: TriggerKind,
      cron: v.optional(v.pipe(v.string(), v.trim(), v.maxLength(100))),
      event: v.optional(
        v.pipe(
          v.string(),
          v.trim(),
          v.regex(/^(?:[a-z][a-z0-9_.-]{0,99}|[a-z][a-z0-9_-]{0,60}\.\*)?$/u),
        ),
      ),
    }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ definition, kind, cron, event }, { tenant, supabase }) => {
    const builder = builderFor(supabase);

    if (kind === "event" && (event === undefined || event === "")) {
      return err(
        dbError(
          "invalid_input",
          "An event trigger names the event it listens for",
        ),
      );
    }

    const config =
      kind === "schedule"
        ? { cron: cron ?? "0 9 * * *" }
        : kind === "event"
          ? { event }
          : {};

    const saved = await builder.triggers.upsert({ definition, kind, config });

    if (!saved.ok) {
      return saved;
    }

    if (kind === "schedule") {
      const synced = await builder.triggers.syncSchedule({
        trigger: saved.data,
        tenant,
      });

      if (!synced.ok) {
        return synced;
      }
    }

    refresh();

    return ok(saved.data.id);
  },
);

export const removeTrigger = bsb.action(
  {
    input: v.object({ id: Id }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ id }, { supabase }) => {
    const removed = await builderFor(supabase).triggers.remove(id);

    if (!removed.ok) {
      return removed;
    }

    refresh();

    return ok(removed.data);
  },
);

/** A new webhook token; the caller shows it once. */
export const rotateWebhookToken = bsb.action(
  {
    input: v.object({ id: Id }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ id }, { supabase }) => builderFor(supabase).triggers.rotateToken(id),
);

/**
 * Stores a Slack bot token in Vault and the reference to it in the tenant's
 * credentials.
 */
export const createCredential = bsb.action(
  {
    input: v.object({
      name: v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(100)),
      secret: v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(4000)),
    }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ name, secret }, { tenant, supabase }) => {
    const created = await builderFor(supabase).credentials.create({
      tenant,
      kind: "slack",
      name,
      ref: {
        provider: "vault",
        secret: `workflow:${tenant}:${crypto.randomUUID()}`,
      },
      secret,
    });

    if (!created.ok) {
      return created;
    }

    refresh();

    return ok(created.data.id);
  },
);

export const revokeCredential = bsb.action(
  {
    input: v.object({ id: Id }),
    requireTenant: true,
    permission: "workflow_editor.manage",
  },
  async ({ id }, { supabase }) => {
    const revoked = await builderFor(supabase).credentials.revoke(id);

    if (!revoked.ok) {
      return revoked;
    }

    refresh();

    return ok(revoked.data);
  },
);

/**
 * Decides the approvals request of a graph run's approval node, then resumes
 * the run. The run is read under RLS and must belong to the active
 * organization, and the approvals block checks that the caller may decide the
 * request's current step.
 */
export const decideNode = bsb.action(
  {
    input: v.object({ run: Id, node: Id, approved: v.boolean() }),
    requireTenant: true,
    permission: "workflow_editor.run",
  },
  async ({ run, node, approved }, { tenant, auth, db }) => {
    if (auth.kind !== "user") {
      return err(dbError("unauthorized", "Sign in to decide"));
    }

    const found = await db.workflows.runs.get(run);

    if (!found.ok) {
      return found;
    }

    const key = found.data?.attributes["bsb.key"];

    if (found.data?.tenant !== tenant || !v.is(v.string(), key)) {
      return err(dbError("not_found", "No such run"));
    }

    const pending = await db.approvals.list({
      subject: { type: GRAPH_APPROVAL.subject, id: key },
    });

    if (!pending.ok) {
      return pending;
    }

    const request = pending.data.find(
      (candidate) => candidate.payload["node"] === node,
    );

    if (request === undefined) {
      return err(
        dbError("not_found", "The node is not waiting on an approval"),
      );
    }

    const decided = approved
      ? await db.approvals.approve({ id: request.id })
      : await db.approvals.reject({ id: request.id });

    if (!decided.ok) {
      return decided;
    }

    if (decided.data.status !== "pending") {
      // The outbox consumer delivers the same outcome and retries a wake that
      // finds no hook, so a miss here is acknowledged.
      await wakeOnApproval(
        {
          type: `approval.${decided.data.status}`,
          payload: { id: decided.data.id },
          createdAt: Temporal.Now.instant(),
        },
        undefined,
        { retryMissedForMs: 0 },
      );
    }

    return ok(true);
  },
);

/**
 * Marks a graph run's human task done, then resumes the run. The run is read
 * under RLS and must belong to the active organization, the node must be
 * waiting, and only the member the task was assigned to may complete it.
 */
export const completeHumanTask = bsb.action(
  {
    input: v.object({ run: Id, node: Id }),
    requireTenant: true,
    permission: "workflow_editor.run",
  },
  async ({ run, node }, { tenant, auth, supabase, db }) => {
    if (auth.kind !== "user") {
      return err(dbError("unauthorized", "Sign in to complete the task"));
    }

    const found = await db.workflows.runs.get(run);

    if (!found.ok) {
      return found;
    }

    const key = found.data?.attributes["bsb.key"];

    if (found.data?.tenant !== tenant || !v.is(v.string(), key)) {
      return err(dbError("not_found", "No such run"));
    }

    const nodes = await builderFor(supabase).nodeRuns.list(run);

    if (!nodes.ok) {
      return nodes;
    }

    const waiting = nodes.data.find(
      (candidate) => candidate.node === node && candidate.status === "waiting",
    );

    if (waiting === undefined) {
      return err(dbError("not_found", "The node is not waiting on a task"));
    }

    const assignee = v.safeParse(
      v.object({ assignee: v.string() }),
      waiting.output,
    );

    if (!assignee.success || assignee.output.assignee !== auth.user.id) {
      return err(
        dbError("forbidden", "Only the assignee can complete the task"),
      );
    }

    await wakeHumanTask(key, node, auth.user.id);

    return ok(true);
  },
);
