import type {
  Action,
  ActionCall,
  ActionClients,
  ActionContext,
  ActionFactory,
  ActionOrigin,
} from "../../core/automation.ts";
import type { AsyncResult, Result } from "../../core/result.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { ApprovalRequestInput } from "../approvals/approvals.ts";
import type { NotifierInput } from "../ports.ts";

import { defineAction } from "../../core/automation.ts";
import { dbError } from "../../core/errors.ts";
import { err, ok } from "../../core/result.ts";

/** The record and event an action runs for. */
export type RuleSubjectContext = ActionContext;

/**
 * The part of the approvals client the action calls. Its tenant must be the
 * context's `organizationId`.
 */
export interface RuleApprovals {
  request(input: {
    subject: RecordRef;
    input: ApprovalRequestInput;
  }): AsyncResult<unknown>;
}

function invalid(call: ActionCall, problem: string): Result<never> {
  return err(
    dbError(
      "invalid_request",
      `The ${call.origin.type} "${call.origin.name}" has a ${call.action.kind} action ${problem}`,
      { hint: "ACTION_CONFIG_INVALID" },
    ),
  );
}

function originLabel(origin: ActionOrigin): string {
  switch (origin.type) {
    case "automation": {
      return "Rule";
    }

    case "workflow": {
      return "Workflow";
    }

    case "sequence": {
      return "Sequence";
    }

    default: {
      const never: never = origin.type;

      return never;
    }
  }
}

function textConfig(
  config: Readonly<Record<string, unknown>> | undefined,
  key: string,
): string | undefined {
  const value = config?.[key];

  return typeof value === "string" && value !== "" ? value : undefined;
}

/**
 * The `approvals.request` action: starts an approval of the subject for the
 * action in `config.action`, such as `{ kind: "approvals.request", config: {
 * action: "manager_review" } }`.
 */
export function approvalsAction(approvals: RuleApprovals): Action {
  return defineAction({
    kind: "approvals.request",
    title: "Request an approval",
    run: (call) => {
      const { action, context, origin } = call;
      const name = textConfig(action.config, "action");

      if (name === undefined) {
        return invalid(call, "without config.action");
      }

      const reason = textConfig(action.config, "reason");

      return approvals.request({
        subject: { type: context.subjectType, id: context.subjectId },
        input: {
          action: name,
          reason: reason ?? `${originLabel(origin)}: ${origin.name}`,
          ...(context.payload === undefined
            ? {}
            : { payload: context.payload }),
        },
      });
    },
  });
}

/** The part of a `notifier` port (the notifications block) the action calls. */
export interface RuleNotifier {
  send(input: { type: string; input: NotifierInput }): unknown;
}

function recipientsOf(
  config: Readonly<Record<string, unknown>> | undefined,
  payload: Readonly<Record<string, unknown>> | undefined,
): readonly string[] {
  const listed = config?.["recipients"];
  const field = textConfig(config, "recipientField");
  const read = field === undefined ? undefined : payload?.[field];

  return [listed, read]
    .flat()
    .filter(
      (value): value is string => typeof value === "string" && value !== "",
    );
}

/**
 * The `notify` action: sends the notification type in `config.type` to the user
 * ids in `config.recipients` and in the payload column that
 * `config.recipientField` names, with `config.data` and the payload as its
 * data: `{ kind: "notify", config: { type: "task.assigned", recipientField:
 * "assignee_id" } }`.
 */
export function notifyAction(notifier: RuleNotifier): Action {
  return defineAction({
    kind: "notify",
    title: "Send a notification",
    run: async (call) => {
      const { action, context, origin } = call;
      const type = textConfig(action.config, "type");

      if (type === undefined) {
        return invalid(call, "without config.type");
      }

      const recipients = recipientsOf(action.config, context.payload);

      if (recipients.length === 0) {
        return invalid(
          call,
          "without recipients (config.recipients or a filled config.recipientField)",
        );
      }

      const data = action.config?.["data"];

      const sent = await notifier.send({
        type,
        input: {
          recipients,
          tenant: context.organizationId,
          key: call.key,
          subject: { type: context.subjectType, id: context.subjectId },
          data: {
            ...context.payload,
            ...(typeof data === "object" && data !== null ? data : {}),
            [origin.type === "automation" ? "rule" : origin.type]: origin.name,
          },
        },
      });

      return ok(sent);
    },
  });
}

/** What `setFieldAction` asks the app to write: one column of the subject's row. */
export interface RuleFieldWrite {
  readonly organizationId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  readonly field: string;
  readonly value: unknown;
}

/** Writes one field, such as through an app table repository's `update`. */
export type RuleFieldSetter = (
  write: RuleFieldWrite,
) => Result<unknown> | PromiseLike<Result<unknown>>;

/**
 * The `set_field` action: writes `config.value` to the subject's
 * `config.field`: `{ kind: "set_field", config: { field: "status", value:
 * "review" } }`. The setter decides which fields it accepts.
 */
export function setFieldAction(setField: RuleFieldSetter): Action {
  return defineAction({
    kind: "set_field",
    title: "Set a field",
    run: (call) => {
      const { action, context } = call;
      const field = textConfig(action.config, "field");

      if (field === undefined) {
        return invalid(call, "without config.field");
      }

      if (
        action.config === undefined ||
        !Object.hasOwn(action.config, "value")
      ) {
        return invalid(call, "without config.value");
      }

      return setField({
        organizationId: context.organizationId,
        subjectType: context.subjectType,
        subjectId: context.subjectId,
        field,
        value: action.config["value"],
      });
    },
  });
}

/** The part of the outgoing webhooks client the action calls. */
export interface RuleWebhooks {
  dispatch(input: {
    readonly endpointId: string;
    readonly type: string;
    readonly data: unknown;
    readonly eventId?: string;
  }): AsyncResult<string>;
}

/**
 * The `webhook` action: queues a delivery to the endpoint in
 * `config.endpointId`, typed `config.type` or the trigger, with the payload as
 * its data: `{ kind: "webhook", config: { endpointId: "..." } }`.
 */
export function webhookAction(webhooks: RuleWebhooks): Action {
  return defineAction({
    kind: "webhook",
    title: "Send a webhook",
    run: (call) => {
      const { action, context, origin } = call;
      const endpointId = textConfig(action.config, "endpointId");

      if (endpointId === undefined) {
        return invalid(call, "without config.endpointId");
      }

      const type = textConfig(action.config, "type") ?? origin.trigger;

      if (type === undefined) {
        return invalid(call, "without config.type");
      }

      return webhooks.dispatch({
        endpointId,
        type,
        data: {
          subjectType: context.subjectType,
          subjectId: context.subjectId,
          ...context.payload,
        },
        ...(context.eventId === undefined ? {} : { eventId: context.eventId }),
      });
    },
  });
}

/** One file attached to a rule's email. */
export interface RuleEmailAttachment {
  readonly filename: string;
  readonly contentType: string;
  /** The file's bytes, or text for a text file. */
  readonly content: Uint8Array | string;
}

/** The email the `email` action hands to the mailer. */
export interface RuleEmail {
  /** One address per message. */
  readonly to: string;
  readonly subject: string;
  readonly text?: string;
  readonly html?: string;
  readonly replyTo?: string;
  readonly attachments: readonly RuleEmailAttachment[];
  /**
   * The same for every retry of the action for this event or occurrence; pass
   * it to the provider as its idempotency key, so a retry sends once.
   */
  readonly key: string;
  /**
   * The template the message was rendered from, when `config.template` named
   * one.
   */
  readonly template?: string;
}

/**
 * Sends one email through your provider, such as a Resend or SES client or the
 * notifications block's email channel. Return a `Result`, or let it throw.
 */
export type RuleMailer = (
  email: RuleEmail,
) => Result<unknown> | PromiseLike<Result<unknown>>;

/**
 * An email template as the action stores it: `{{ field }}` merge fields
 * allowed.
 */
export interface RuleEmailTemplate {
  readonly subject: string;
  readonly text?: string;
  readonly html?: string;
}

export interface EmailActionOptions {
  readonly mailer: RuleMailer;
  /** Templates by key, named in `config.template`. */
  readonly templates?: Readonly<Record<string, RuleEmailTemplate>>;
  /**
   * Fills merge fields: `renderMergeFields` from
   * `better-supabase/blocks/templates` fits. `escape` is `"html"` for the HTML
   * body and `"text"` for the subject and the text body, so a renderer that
   * escapes by default leaves plain text as written.
   */
  readonly render?: (input: {
    readonly text: string;
    readonly values: Readonly<Record<string, unknown>>;
    readonly escape: "html" | "text";
  }) => string;
  /**
   * Attachments by name, named in `config.attachments`: each builds the file
   * for one record, such as the contract's PDF. `undefined` skips the
   * attachment.
   */
  readonly attachments?: Readonly<
    Record<
      string,
      (
        call: ActionCall,
      ) =>
        | RuleEmailAttachment
        | undefined
        | PromiseLike<RuleEmailAttachment | undefined>
    >
  >;
}

function readPath(record: unknown, path: string): unknown {
  let value: unknown = record;

  for (const key of path.split(".")) {
    if (typeof value !== "object" || value === null) {
      return undefined;
    }

    // SAFETY: a non-null object was checked above.
    value = (value as Readonly<Record<string, unknown>>)[key];
  }

  return value;
}

/**
 * The `email` action: sends an email to the addresses in `config.to` and in the
 * payload column `config.toField` names (dotted for a nested value), from the
 * template in `config.template` or the `config.subject`, `config.text` and
 * `config.html` written in the rule, with the files `config.attachments` names:
 * `{ kind: "email", config: { toField: "owner.email", template:
 * "contract-ending", attachments: ["contract"] } }`. Merge fields read the
 * payload, then `config.data`, with `rule` as the rule's name.
 */
export function emailAction(options: EmailActionOptions): Action {
  return defineAction({
    kind: "email",
    title: "Send an email",
    run: async (call) => {
      const { action, context, origin } = call;
      const config = action.config;
      const toField = textConfig(config, "toField");
      const listed = config?.["to"];

      const read =
        toField === undefined ? undefined : readPath(context.payload, toField);

      const recipients = [...new Set([listed, read].flat())].filter(
        (value): value is string =>
          typeof value === "string" && value.includes("@"),
      );

      if (recipients.length === 0) {
        return invalid(
          call,
          "without a recipient (config.to or a filled config.toField)",
        );
      }

      const templateKey = textConfig(config, "template");

      const stored =
        templateKey === undefined
          ? undefined
          : options.templates?.[templateKey];

      if (templateKey !== undefined && stored === undefined) {
        return invalid(call, `with the unknown template "${templateKey}"`);
      }

      const body: RuleEmailTemplate | undefined =
        stored ??
        (textConfig(config, "subject") === undefined
          ? undefined
          : {
              subject: textConfig(config, "subject") ?? "",
              ...(textConfig(config, "text") === undefined
                ? {}
                : { text: textConfig(config, "text") ?? "" }),
              ...(textConfig(config, "html") === undefined
                ? {}
                : { html: textConfig(config, "html") ?? "" }),
            });

      if (body === undefined) {
        return invalid(call, "without config.template or config.subject");
      }

      const data = config?.["data"];

      const values: Readonly<Record<string, unknown>> = {
        ...context.payload,
        ...(typeof data === "object" && data !== null ? data : {}),
        rule: origin.name,
      };

      const fill = (text: string, escape: "html" | "text" = "text"): string =>
        options.render === undefined
          ? text
          : options.render({ text, values, escape });

      const attachments: RuleEmailAttachment[] = [];
      const names = config?.["attachments"];

      for (const name of Array.isArray(names) ? names : []) {
        const build =
          typeof name === "string" ? options.attachments?.[name] : undefined;

        if (build === undefined) {
          return invalid(call, `with the unknown attachment "${String(name)}"`);
        }

        const file = await build(call);

        if (file !== undefined) {
          attachments.push(file);
        }
      }

      const replyTo = textConfig(config, "replyTo");

      for (const to of recipients) {
        const sent = await options.mailer({
          to,
          subject: fill(body.subject),
          ...(body.text === undefined ? {} : { text: fill(body.text) }),
          ...(body.html === undefined ? {} : { html: fill(body.html, "html") }),
          ...(replyTo === undefined ? {} : { replyTo }),
          attachments,
          key: recipients.length === 1 ? call.key : `${call.key}:${to}`,
          ...(templateKey === undefined ? {} : { template: templateKey }),
        });

        if (!sent.ok) {
          return sent;
        }
      }

      return ok(recipients);
    },
  });
}

/** The part of the workflow editor client the action calls. */
export interface RuleWorkflows {
  run(input: {
    readonly definition: string;
    readonly input?: unknown;
    readonly idempotencyKey?: string;
    readonly subject?: { readonly type: string; readonly id: string };
    readonly tenant?: string;
  }): AsyncResult<string>;
}

/**
 * The `workflow` action: starts the workflow definition in `config.definition`
 * on the subject, with the payload as its input: `{ kind: "workflow", config: {
 * definition: "..." } }`. Workflows start only this way, so a retried event
 * starts no second run.
 */
export function workflowAction(workflows: RuleWorkflows): Action {
  return defineAction({
    kind: "workflow",
    title: "Start a workflow",
    run: (call) => {
      const { action, context } = call;
      const definition = textConfig(action.config, "definition");

      if (definition === undefined) {
        return invalid(call, "without config.definition");
      }

      return workflows.run({
        definition,
        input: context.payload ?? {},
        idempotencyKey: call.key,
        subject: { type: context.subjectType, id: context.subjectId },
        tenant: context.organizationId,
      });
    },
  });
}

/** What `blockActions` reads from a manifest. */
export interface ActionManifest {
  readonly handlers?: Readonly<Record<string, ActionFactory>>;
}

/**
 * The actions the installed blocks ship, built from their manifests'
 * `handlers`, ready for `createActionRegistry`. `clients` returns the block
 * clients for one organization over a service connection, with the event that
 * caused the work (`db.$with({ tenant, cause })`). Add the actions the app
 * writes itself, such as `setFieldAction`, next to the result:
 *
 * ```ts
 * createActionRegistry([
 *   ...blockActions(blocks, { clients }),
 *   setFieldAction(setTaskField),
 * ]);
 * ```
 */
export function blockActions(
  blocks: Readonly<Record<string, ActionManifest>>,
  options: { readonly clients: ActionClients },
): readonly Action[] {
  const byKind = new Map<string, ActionFactory>();

  for (const manifest of Object.values(blocks)) {
    for (const [kind, factory] of Object.entries(manifest.handlers ?? {})) {
      // A renamed copy of a block ships the same kinds; the first one wins.
      if (!byKind.has(kind)) {
        byKind.set(kind, factory);
      }
    }
  }

  return [...byKind.values()].map((factory) => factory(options));
}
