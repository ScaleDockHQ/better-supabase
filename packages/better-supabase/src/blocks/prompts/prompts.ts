import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AiAccessOption } from "../ai-access.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { pageRowsOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { pageCursorKeys } from "../../core/cursor.ts";
import {
  entityList,
  foundOrNotFound,
  optionalTenant,
} from "../../core/entity-list.ts";
import { AsyncResult } from "../../core/result.ts";
import { accessDenied, accessOf } from "../ai-access.ts";
import {
  applyTemporal,
  blockCall,
  instantOf,
  isRecord,
  optionalText,
  recordOf,
  textOf,
} from "../shared.ts";
import { promptListSurface } from "./lists.ts";

/** One prompt name with what its versions say, from `Prompts.list`. */
export interface PromptSummary {
  /** The tenant that owns the prompt; `undefined` for a system prompt. */
  readonly organizationId: string | undefined;
  readonly name: string;
  readonly latestVersion: number;
  readonly versionCount: number;
  /** Each label and the version it points at. */
  readonly labels: Readonly<Record<string, number>>;
  /** When the latest version was saved; `undefined` without the column. */
  readonly updatedAt: Temporal.Instant | undefined;
}

/**
 * The model and sampling settings a prompt version was written and evaluated
 * for. A version's output depends on them as much as on the template, so they
 * are saved with it and never change.
 */
export interface PromptConfig {
  /** The model id, such as `openai/gpt-5`. */
  readonly model?: string;
  readonly temperature?: number;
  readonly topP?: number;
  readonly maxOutputTokens?: number;
  readonly seed?: number;
  /** Any other provider setting, as plain JSON. */
  readonly [setting: string]: unknown;
}

/** One saved, immutable version of a named prompt template. */
export interface PromptVersion {
  readonly id: string;
  /** The tenant that owns the prompt; `undefined` for a system prompt. */
  readonly organizationId: string | undefined;
  readonly name: string;
  readonly version: number;
  readonly template: string;
  /** The variable names the template expects. */
  readonly variables: readonly string[];
  /** The model and sampling settings saved with the version; `{}` when none. */
  readonly config: PromptConfig;
  readonly createdAt: Temporal.Instant | undefined;
  /** The labels pointing at this version; set by `versions` only. */
  readonly labels: readonly string[];
}

/** A prompt resolved by label or version, ready to render. */
export interface Prompt extends PromptVersion {
  /** Fills the variables and throws when one is missing or undeclared. */
  render(values: Readonly<Record<string, string | number | boolean>>): string;
}

export interface PromptSaveOptions {
  /** The tenant that owns the prompt. Omit for a system prompt. */
  readonly organizationId?: string;
  /** Variable names; default: the `{{name}}` placeholders in the template. */
  readonly variables?: readonly string[];
  /** A label (such as `production`) to move to the new version. */
  readonly label?: string;
  /** The model and sampling settings this version is written for. */
  readonly config?: PromptConfig;
  /**
   * The user the call acts for. It goes on the `prompt_label.changed` event and
   * the audit entry when `label` moves.
   */
  readonly actorId?: string;
}

export interface PromptOptions extends BlockTemporalOptions {
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Prompts>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** Calls as the service role: templates can hold instructions and secrets. */
  readonly transport: BlockTransport;
  /**
   * The caller these calls act for, or `"trusted"` for server code that serves
   * no user. Required: without it every method fails with `forbidden`
   * (`AI_ACCESS_REQUIRED`). With an `AiAccess`, every method fails with
   * `forbidden` unless the caller has an organization and the permission, and a
   * call must name that organization in `organizationId`.
   */
  readonly access?: AiAccessOption;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

export interface Prompts {
  /**
   * Creates the next version from `template` as the next version of `name`.
   * Versions never change.
   */
  create(
    input: { name: string; template: string } & PromptSaveOptions,
  ): AsyncResult<PromptVersion>;
  /**
   * The version `label` (default `production`) points at, or an exact
   * `version`. A tenant's prompt wins over the system prompt of that name.
   * `undefined` when there is none.
   */
  get(
    input: { name: string } & {
      readonly label?: string;
      readonly version?: number;
      readonly organizationId?: string;
    },
  ): AsyncResult<Prompt | undefined>;
  /**
   * One page of the prompt names of an organization (the system's without one),
   * in name order, with the latest version, the version count and the labels.
   * Templates are not read: use `get` or `versions` for one name. `limit`
   * defaults to 50 and is capped at 200; pass `nextCursor` as `after`.
   *
   * A capped convenience; `page` pages by keyset (ADR 1077).
   */
  list(options?: {
    readonly organizationId?: string;
    readonly limit?: number;
    /** The previous page's opaque `nextCursor`. */
    readonly after?: string;
  }): AsyncResult<ListPage<PromptSummary>>;
  /**
   * One keyset page of the prompt names of an organization (the system's
   * without one). `filters` takes `name` and `label` as lists, `q` searches the
   * name, and `sort` is `name`, `updatedAt` or `versionCount`.
   */
  page(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<PromptSummary>>;
  /**
   * The facets of a prompt name: a name has no single-valued column to count,
   * so the result is empty and `count` is the way to size a filter.
   */
  facets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many prompt names match the page's `q` and filters. */
  count(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /**
   * `get` that answers a missing prompt with a `not_found` error. A prompt is
   * keyed by name, so this takes the name and not an id.
   */
  getPrompt(
    input: { name: string } & {
      readonly label?: string;
      readonly version?: number;
      readonly organizationId?: string;
    },
  ): AsyncResult<Prompt>;
  /**
   * Points `label` at an existing version, to promote or roll back. A move
   * records `prompt_label.changed` with the previous version and `actorId`.
   */
  setLabel(
    input: { name: string; label: string; version: number } & {
      readonly organizationId?: string;
      /** The user the call acts for, recorded on the event and audit entry. */
      readonly actorId?: string;
    },
  ): AsyncResult<PromptVersion>;
  /** Every version of `name`, newest first, with its labels. */
  versions(
    input: { name: string } & { readonly organizationId?: string },
  ): AsyncResult<readonly PromptVersion[]>;
}

const PLACEHOLDER = /\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}/g;

function placeholders(template: string): string[] {
  return [
    ...new Set(
      [...template.matchAll(PLACEHOLDER)].flatMap((match) =>
        match[1] === undefined ? [] : [match[1]],
      ),
    ),
  ];
}

/**
 * Fills the `{{name}}` placeholders of `template`. A value is inserted as text,
 * never evaluated. It throws on a placeholder without a value or a value the
 * template doesn't use, so a renamed variable fails loudly.
 */
export function renderPrompt(
  template: string,
  values: Readonly<Record<string, string | number | boolean>>,
): string {
  const used = new Set(placeholders(template));

  for (const name of used) {
    if (!Object.hasOwn(values, name)) {
      throw new TypeError(`Prompt variable "${name}" has no value`);
    }
  }

  for (const name of Object.keys(values)) {
    if (!used.has(name)) {
      throw new TypeError(`Prompt has no variable "${name}"`);
    }
  }

  return template.replaceAll(PLACEHOLDER, (_match, name: string) =>
    String(values[name]),
  );
}

function summaryOf(value: unknown): PromptSummary {
  const row = recordOf(value, "list_prompts");
  const labels = row["labels"];

  const entries =
    typeof labels === "object" && labels !== null && !Array.isArray(labels)
      ? Object.entries(labels).map(([label, version]): [string, number] => [
          label,
          Number(version),
        ])
      : [];

  return {
    organizationId: optionalText(row["tenant_id"]),
    name: textOf(row["name"]),
    latestVersion: Number(row["latest_version"]),
    versionCount: Number(row["version_count"]),
    labels: Object.fromEntries(entries),
    updatedAt:
      row["updated_at"] === null || row["updated_at"] === undefined
        ? undefined
        : instantOf(row["updated_at"]),
  };
}

function versionOf(value: unknown): PromptVersion {
  const row = recordOf(value, "prompt_versions");
  const variables = row["variables"];
  const labels = row["labels"];

  const names = (list: unknown): string[] =>
    Array.isArray(list)
      ? list.filter((item): item is string => typeof item === "string")
      : [];

  const raw = row["config"];

  const config: PromptConfig = isRecord(raw) ? raw : {};

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    name: textOf(row["name"]),
    version: Number(row["version"]),
    template: textOf(row["template"]),
    variables: names(variables),
    config,
    createdAt:
      row["created_at"] === null || row["created_at"] === undefined
        ? undefined
        : instantOf(row["created_at"]),
    labels: names(labels),
  };
}

/**
 * Versioned prompt templates in Postgres with labels, read and written as the
 * service role.
 */
export function createPrompts(options: PromptOptions): Prompts {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const names = entityList<PromptSummary, TenantOption>({
    entity: "prompt",
    surface: promptListSurface,
    call,
    tenant: optionalTenant,
    fn: "page_prompts",
    rowOf: (row) => summaryOf(row),
  });

  const client: Prompts = {
    create: ({ name, template, ...saveOptions }) =>
      call(
        "create_prompt_version",
        {
          name,
          template,
          tenant: saveOptions.organizationId,
          variables: saveOptions.variables ?? placeholders(template),
          label: saveOptions.label,
          config: saveOptions.config,
          actor: saveOptions.actorId,
        },
        versionOf,
      ),
    get: ({ name, ...getOptions }) =>
      call(
        "get_prompt",
        {
          name,
          label: getOptions.label ?? "production",
          version: getOptions.version,
          tenant: getOptions.organizationId,
        },
        (value) => {
          if (value === null || value === undefined) {
            return;
          }

          const found = versionOf(value);

          return {
            ...found,
            render: (values) => renderPrompt(found.template, values),
          };
        },
      ),
    page: names.page,
    facets: names.facets,
    count: names.count,
    getPrompt: (input) =>
      client
        .get(input)
        .andThen((prompt) => foundOrNotFound("prompt", prompt, input.name)),
    list: (listOptions = {}) => {
      const after = pageCursorKeys(listOptions.after);

      return after.ok
        ? call(
            "list_prompts",
            {
              tenant: listOptions.organizationId,
              after: after.data?.[0],
              max_rows: listOptions.limit,
            },
            (value) => {
              const page = pageRowsOf(value, "list_prompts");

              return { ...page, items: page.items.map(summaryOf) };
            },
          )
        : AsyncResult.err(after.error);
    },
    setLabel: ({ name, label, version, ...labelOptions }) =>
      call(
        "set_prompt_label",
        {
          name,
          label,
          version,
          tenant: labelOptions.organizationId,
          actor: labelOptions.actorId,
        },
        versionOf,
      ),
    versions: ({ name, ...listOptions }) =>
      call(
        "list_prompt_versions",
        { name, tenant: listOptions.organizationId },
        (value) => (Array.isArray(value) ? value.map(versionOf) : []),
      ),
  };

  const access = accessOf(options.access);

  const scoped: Prompts = {
    create: (input) => {
      const denied = accessDenied(access, [input.organizationId]);

      return denied ? AsyncResult.err(denied) : client.create(input);
    },
    get: (input) => {
      const denied = accessDenied(access, [input.organizationId]);

      return denied ? AsyncResult.err(denied) : client.get(input);
    },
    list: (listOptions) => {
      const denied = accessDenied(access, [listOptions?.organizationId]);

      return denied ? AsyncResult.err(denied) : client.list(listOptions);
    },
    page: (pageOptions) => {
      const denied = accessDenied(access, [pageOptions?.organizationId]);

      return denied ? AsyncResult.err(denied) : client.page(pageOptions);
    },
    facets: (facetOptions) => {
      const denied = accessDenied(access, [facetOptions?.organizationId]);

      return denied ? AsyncResult.err(denied) : client.facets(facetOptions);
    },
    count: (countOptions) => {
      const denied = accessDenied(access, [countOptions?.organizationId]);

      return denied ? AsyncResult.err(denied) : client.count(countOptions);
    },
    getPrompt: (input) => {
      const denied = accessDenied(access, [input.organizationId]);

      return denied ? AsyncResult.err(denied) : client.getPrompt(input);
    },
    setLabel: (input) => {
      const denied = accessDenied(access, [input.organizationId]);

      return denied ? AsyncResult.err(denied) : client.setLabel(input);
    },
    versions: (input) => {
      const denied = accessDenied(access, [input.organizationId]);

      return denied ? AsyncResult.err(denied) : client.versions(input);
    },
  };

  return withBlockHooks(
    options.access === "trusted" ? client : scoped,
    options.hooks,
    { block: "prompts", ...(options.logger ? { logger: options.logger } : {}) },
  );
}
