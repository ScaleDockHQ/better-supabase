import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { AnyBlock } from "../../src/blocks/define-block.ts";

import { BLOCK_OPTION_SCHEMAS } from "../../src/blocks/options-registry.ts";
import { BLOCK_MANIFESTS } from "../../src/blocks/registry.ts";
import { statusEventTemplates } from "../../src/blocks/state-machine/events.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";

/**
 * The block contract (ADR 0029), checked over every manifest. Each allowlist
 * holds today's exceptions; shrink them to zero, never grow them.
 */

const BLOCKS_DIR = join(import.meta.dirname, "../../src/blocks");
const SRC_DIR = join(import.meta.dirname, "../../src");

/** The recipe lists, available and planned. */
const RECIPES_DIR = join(import.meta.dirname, "../../../../scripts/recipes");

/** Blocks whose creator is not `create<Name>(options)`. */
const CREATOR_NAME: readonly string[] = [];

/** Blocks with a TypeScript side but no `create`, or a positional creator. */
const NO_CREATOR: readonly string[] = [];

/** Blocks whose creator doesn't wrap its client with `withBlockHooks`. */
const NO_HOOKS: readonly string[] = [];

/** Blocks with calls that skip `blockCall`. */
const NO_BLOCK_CALL: readonly string[] = [];

/** The events a state machine records under the name of its record. */
const templatesOf = (block: string): readonly string[] =>
  block === "state-machine" ? statusEventTemplates.types : [];

/** Blocks with managed tables that take no `fields`. */
const NO_FIELDS: readonly string[] = [
  // Assignments and read receipts point at the app's record, which carries
  // the app's data.
  "acknowledgements",
  // Tenant-owned catalog rows; vulnerabilities and advisories are not app data.
  "advisories",
  // Sessions and mandates are protocol records; app data goes on the cart and order.
  "agent-checkout",
  // Cache entries keyed by a request hash; nothing for an app to extend.
  "ai-cache",
  // Datasets, items, runs and results are fixed records the block writes.
  "ai-evals",
  // Policies and the decision log are written by the block only.
  "ai-guardrails",
  // Provider keys and batch jobs the block writes itself.
  "ai-keys",
  // Cycles, appraisals, reviews and calibrations are fixed records; app data
  // goes on the people and goals they point at.
  "appraisals",
  // Locations and assets carry app data in `metadata`.
  "assets",
  // Queues and picks route records to members; app data lives on the records.
  "assignment",
  // An append-only log written by audit_event and triggers; adopted
  // columns already come back under `columns`.
  "audit",
  // Rules hold a filter tree and action references the editor writes; the
  // app's data lives on the subjects the rules test.
  "automations",
  // A rate is a price on the rate card; it carries no app fields.
  "billable-time",
  // Customer rows mirror Stripe and are written by the webhook sync.
  "billing",
  // Run records of the block's own bulk jobs.
  "bulk-actions",
  // Recipients, suppressions and conversions are the block's delivery log;
  // app data lives on the contact or subject a campaign reaches.
  "campaigns",
  // A channel names a conversation; app data goes on its linked record or on messages.
  "channels",
  // Rules and alerts are fixed records; app data goes on the medication orders.
  "clinical-decision-support",
  // Plans, entries and statements are fixed records the accrual functions write.
  "commissions",
  // A consent row is evidence of one decision; app data lives on the subject.
  "consents",
  // An entry's fields live in the JSON body its editor writes.
  "content",
  // The block is itself the app's extra fields.
  "custom-fields",
  // A record's data is the jsonb its object's runtime fields define.
  "custom-objects",
  // Renditions and usage rights are fixed records; app data goes on the
  // drive files.
  "dam",
  // Export and deletion requests are the module's bookkeeping, not app records.
  "data-lifecycle",
  // Deadlines are computed from facts by rule sets; app data goes on the subject.
  "deadlines",
  // Lifecycle rows only track the state of the app's own document.
  "document-lifecycle",
  // Links and closures are fixed bookkeeping between the app's documents.
  "document-links",
  // Templates, text blocks and snapshots are fixed records; per-template data
  // has no place, the variables come from the documents.
  "document-templates",
  // A document row is the Yjs container of one subject's field; app columns belong on the subject.
  "documents",
  // A hostname row is routing state the proxy reads; the organization holds app data.
  "domains",
  // Candidates and merge records are written by the block; the app's data
  // lives on the records they point at.
  "duplicates",
  "e-prescribing",
  // Results describe parties; app data lives on the companies and people.
  "enrichment",
  // Programs and enrollments track steps of a subject the app owns; the
  // subject's data stays in its own table.
  "enrollments",
  // History rows copy a record's columns; app data lives on the record.
  "field-history",
  // Snapshots copy deals; app data lives on the deals.
  "forecasts",
  // Guests and grants are access rows; who the guest is lives in their party.
  "guests",
  // Linked accounts and verification codes are auth bookkeeping.
  // Request keys and leases the block writes itself.
  "idempotency",
  "identities",
  // Sessions and requests come back as fixed records; the ticket or case an
  // admin works from goes in `metadata`.
  "impersonation",
  // Runs log an import; the imported rows land in the app's own tables.
  "imports",
  // chat-sdk-state is the Chat SDK's state store, which takes no app columns.
  "inbox",
  // Endpoints carry app data in metadata, which deliveries hand to the destination.
  "incoming-webhooks",
  // Documents carry app data in metadata, which search filters on.
  "knowledge",
  // A check row only marks a person or company to score again; app data lives
  // on the record, which lead models read.
  "lead-scoring",
  // Accounts and entries are double-entry bookkeeping other blocks post to;
  // per-account data goes in `metadata`.
  "ledger",
  // Legal entities are a fixed set of company details; per-entity data goes
  // in legal_entity_settings.
  "legal-entities",
  // Samples, methods and results are the laboratory's fixed records; app data
  // goes on the linked assets and forms.
  "lims",
  // Mailboxes, threads and messages mirror a provider's mail; app data goes on the linked records.
  "mail-sync",
  // Plans, meters and calibrations are fixed records; app data goes on the
  // dispatch work orders and the assets.
  "maintenance",
  // The model writes memories through memory commands, which carry no app columns.
  "memory",
  // Points are metric samples written by the sink.
  "metrics",
  // One row per tenant with the settings the module enforces.
  "mfa",
  // Items, reports and bans point at the app's subjects; the content stays in
  // its own table.
  "moderation",
  // Gapless counters the module owns; an app reads numbers, not these rows.
  "numbering",
  // Clients, grants and codes are protocol state; RFC 7591 metadata beyond the columns goes in metadata.
  "oauth-server",
  // An event log; the app's data goes in each event's payload.
  // Option sets are fixed records; app data goes on the subject.
  "option-sets",
  "outbox",
  "owner-statements",
  // Partner rows are the block's own records. App data stays on the tenant.
  "partners",
  // A pass is an admission credential; what it admits to lives on its booking or record.
  "passes",
  // Payroll runs and lines are fixed records that come from other blocks.
  "payroll-export",
  // Periods are dated ranges the engine creates; app data goes on the records they cover.
  "periods",
  // Role and catalog rows are the access model; the client reads permission keys.
  "permissions",
  // Letterheads, formats and printed snapshots are fixed records of the print
  // engine; the document body and its data stay with the app.
  "print-formats",
  // Updates and initiatives are fixed records the module's functions write.
  // App data lives on the project.
  "projects",
  // Versions are immutable templates; nothing for an app to extend.
  "prompts",
  // One user's emoji on a subject, and a custom emoji's image and shortcode.
  // Job rows, schedules and rate limit rules belong to the block's functions.
  "queue",
  "rate-limit",
  "reactions",
  // Codes and referrals are fixed records; app data belongs on the invited records.
  "referrals",
  // Requests, lines, invitations and quotes are fixed records; app data goes
  // on the linked contacts and purchase orders.
  "rfqs",
  // Assignments are fixed records; the app data lives on the scoped tables.
  "row-scopes",
  // Models hold rule trees and metrics; the app's data lives on the scored
  // subjects, which pass their fields to compute_score.
  "scores",
  // A derived index the sink rebuilds from each subject's own row.
  "search",
  // Stream rows mirror the SSF stream configuration a receiver sends; nothing for an app to extend.
  "security-events",
  // A segment is a saved filter; app data lives on the records it matches.
  "segments",
  // Sequences carry their content in steps and each recipient's values in
  // `variables`; app data lives on the enrolled record.
  "sequences",
  // Values of app-defined keys, typed by `defineSettings` schemas.
  "settings",
  // Key rows hold a public JWK and a Vault reference the module writes; nothing for an app to extend.
  "signing-keys",
  // Its rows mirror Supabase Auth SSO providers, DNS verification and the IdP's SCIM data, not records an app extends.
  "sso",
  // Triggers on the app's own record table write its history; the app's columns live on that table.
  "state-machine",
  // Record team rows grant access to a record; the app's data lives on the record.
  "subjects",
  // Tax codes, dated rates and returns are figures the block computes; a record keeps its own tax columns.
  "tax",
  // Phone numbers and call records are the provider's log; app data lives
  // on the contact or subject a call links to.
  "telephony",
  // Sessions, movements, counts and deposits are fixed records; app data goes on the till.
  "tills",
  // Entries are written from the outbox by the activity sink; they record app events.
  "timeline",
  // Counters and an append-only usage log written per unit; per-event data goes in `metadata`.
  "usage",
  // Installations, resources and invoices mirror what Vercel sends; the app's
  // data lives on the tenant an installation links to.
  "vercel-marketplace",
  // Waves, pick lists, lines and plans are fixed records; app data goes on
  // the documents and variants they point at.
  "warehouse",
  // A claim is a fixed record; app data goes on the asset and the attachments.
  "warranty",
  // The app writes and reads endpoints over its own Data API; the client only handles deliveries.
  "webhooks",
  // Engines write the run registry; per-run data goes in `attributes`.
  "workflows",
];

/** Blocks that build a sibling block's client. */
const SIBLING_CLIENTS: readonly string[] = [];

const pascal = (name: string): string =>
  name
    .split("-")
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join("");

/** Each block's directory, from the manifest that names it. */
const DIRS = new Map(
  readdirSync(BLOCKS_DIR)
    .filter((dir) => existsSync(join(BLOCKS_DIR, dir, "manifest.ts")))
    .flatMap((dir) =>
      [
        ...readFileSync(join(BLOCKS_DIR, dir, "manifest.ts"), "utf-8").matchAll(
          /name: "([a-z-]+)"/g,
        ),
      ].map((match) => [match[1] ?? "", join(BLOCKS_DIR, dir)] as const),
    ),
);

/** The directory a manifest lives in. */
const dirOf = (block: AnyBlock): string => {
  const dir = DIRS.get(block.name);

  if (dir === undefined) {
    throw new Error(`No manifest.ts names "${block.name}"`);
  }

  return dir;
};

const OWN_FILES = new Set([
  "index.ts",
  "manifest.ts",
  "events.ts",
  "client.ts",
]);

/** Code without its comments, so a doc comment naming a creator doesn't count. */
const withoutComments = (source: string): string =>
  source.replaceAll(/\/\*[\s\S]*?\*\//g, "").replaceAll(/^\s*\/\/.*$/gm, "");

/**
 * The block's own code: its creator's file, or every file of a one-block
 * directory.
 */
const readSources = (block: AnyBlock): string => {
  // The rate-limit creator lives in `better-supabase/rate-limit`; the queue
  // directory only holds its manifest.
  const dir =
    block.name === "rate-limit" ? join(SRC_DIR, "rate-limit") : dirOf(block);

  const files = readdirSync(dir).filter(
    (file) => file.endsWith(".ts") && !OWN_FILES.has(file),
  );

  const shared =
    BLOCK_MANIFESTS.filter((other) => dirOf(other) === dir).length > 1;

  const creator = block.create?.name;

  const picked =
    shared && creator !== undefined
      ? files.filter((file) =>
          new RegExp(`export (async )?function ${creator}\\b`).test(
            readFileSync(join(dir, file), "utf-8"),
          ),
        )
      : files;

  return picked
    .map((file) => withoutComments(readFileSync(join(dir, file), "utf-8")))
    .join("\n");
};

const SOURCES = new Map<string, string>();

/** `readSources`, read once per block, since several checks need it. */
const sourcesOf = (block: AnyBlock): string => {
  const source = SOURCES.get(block.name) ?? readSources(block);

  SOURCES.set(block.name, source);

  return source;
};

/** A block with a TypeScript side: a directory with an `index.ts` entry. */
/**
 * A block whose `index.ts` only exports its repository extension has no client,
 * and neither has a composite without helpers.
 */
const hasClient = (block: AnyBlock): boolean =>
  existsSync(join(dirOf(block), "index.ts")) &&
  (block.extension === undefined || block.create !== undefined) &&
  (Object.keys(block.composes ?? {}).length === 0 ||
    block.create !== undefined);

const withCreator = BLOCK_MANIFESTS.filter(
  (block) => block.create !== undefined,
);

const failing = (
  blocks: readonly AnyBlock[],
  check: (block: AnyBlock) => boolean,
): string[] =>
  blocks
    .filter((block) => !check(block))
    .map((block) => block.name)
    .toSorted();

const moduleNames = (name: string) => SQL_MODULES[name]?.names;

describe("block manifests", () => {
  it("installs every SQL module through exactly one block", () => {
    const owners = new Map<string, string[]>();

    for (const block of BLOCK_MANIFESTS) {
      for (const module of block.sql) {
        owners.set(module, [...(owners.get(module) ?? []), block.name]);
      }
    }

    expect(
      Object.keys(SQL_MODULES).filter(
        (module) => owners.get(module)?.length !== 1,
      ),
    ).toEqual([]);
    expect(
      [...owners.keys()].filter((module) => !(module in SQL_MODULES)),
    ).toEqual([]);
  });

  it("names every block once", () => {
    const names = BLOCK_MANIFESTS.map((block) => block.name);

    expect(names.filter((name, i) => names.indexOf(name) !== i)).toEqual([]);
  });

  it("takes the options each SQL module reads", () => {
    const mismatched = BLOCK_MANIFESTS.flatMap((block) =>
      block.sql.flatMap((module) => {
        const keys = [...(moduleNames(module)?.options ?? [])].toSorted();
        const schema = block.options[module];

        if (keys.length === 0) {
          return schema === undefined ? [] : [`${module}: has no options`];
        }

        if (schema === undefined) {
          return [`${module}: no options schema`];
        }

        const unknown = schema["~standard"].validate({ notAnOption: 1 });
        const declared = Object.keys(schema.specs).toSorted();

        if (JSON.stringify(declared) !== JSON.stringify(keys)) {
          return [`${module}: declares ${declared.join(", ")}`];
        }

        return "issues" in unknown && unknown.issues !== undefined
          ? []
          : [`${module}: accepts unknown options`];
      }),
    );

    expect(mismatched).toEqual([]);
  });

  it("lists every SQL module's options schema in the registry", () => {
    expect(Object.keys(BLOCK_OPTION_SCHEMAS).toSorted()).toEqual(
      Object.keys(SQL_MODULES).toSorted(),
    );

    const differing = BLOCK_MANIFESTS.flatMap((block) =>
      Object.entries(block.options).flatMap(([module, schema]) =>
        Object.entries(BLOCK_OPTION_SCHEMAS).some(
          ([name, listed]) => name === module && listed === schema,
        )
          ? []
          : [module],
      ),
    );

    expect(differing).toEqual([]);
  });

  it("lists the recipes that name the block", () => {
    const source = readdirSync(RECIPES_DIR)
      .filter((file) => file.endsWith(".ts"))
      .map((file) => readFileSync(join(RECIPES_DIR, file), "utf-8"))
      .join("\n");

    const named = [
      ...source.matchAll(
        /slug: "([a-z-]+)",\s*title: "[^"]*",\s*blocks: \[([^\]]*)\]/g,
      ),
    ].flatMap((match) =>
      [...(match[2] ?? "").matchAll(/"([a-z-]+)"/g)].map(
        (block) => `${block[1]}: ${match[1]}`,
      ),
    );

    const owner = (module: string) =>
      BLOCK_MANIFESTS.find((block) => block.sql.includes(module))?.name ??
      module;

    const listed = BLOCK_MANIFESTS.flatMap((block) =>
      block.recipes.map((slug) => `${block.name}: ${slug}`),
    );

    expect(
      named
        .map((entry) => {
          const [module = "", slug = ""] = entry.split(": ");

          return `${owner(module)}: ${slug}`;
        })
        .toSorted(),
    ).toEqual(listed.toSorted());
  });
});

describe("the block contract", () => {
  it("names the creator create<Name>", () => {
    expect(
      failing(
        withCreator,
        (block) => block.create?.name === `create${pascal(block.name)}`,
      ),
    ).toEqual(CREATOR_NAME);
  });

  it("gives every block with a client a creator", () => {
    expect(
      failing(
        BLOCK_MANIFESTS.filter(hasClient),
        (block) => block.create !== undefined,
      ),
    ).toEqual(NO_CREATOR);
  });

  it("accepts hooks", () => {
    expect(
      failing(withCreator, (block) =>
        sourcesOf(block).includes("withBlockHooks("),
      ),
    ).toEqual(NO_HOOKS);
  });

  it("calls the database through blockCall", () => {
    expect(
      failing(withCreator, (block) => {
        const source = sourcesOf(block);

        return (
          block.sql.length === 0 ||
          (source.includes("blockCall(") && !source.includes("transport.call("))
        );
      }),
    ).toEqual(NO_BLOCK_CALL);
  });

  it("takes fields on managed tables", () => {
    expect(
      failing(withCreator, (block) =>
        block.sql.every((module) => {
          const names = moduleNames(module);

          if (Object.keys(names?.tables ?? {}).length === 0) {
            return true;
          }

          return sourcesOf(block).includes("blockFields(");
        }),
      ),
    ).toEqual(NO_FIELDS);
  });

  it("has its own event map with every event its SQL records", () => {
    const missing = BLOCK_MANIFESTS.flatMap((block) => {
      const own = new Set([...block.events.types, ...templatesOf(block.name)]);

      return block.sql.flatMap((module) =>
        Object.keys(moduleNames(module)?.events ?? {})
          .filter((type) => !own.has(type))
          .map((type) => `${block.name}: ${type}`),
      );
    });

    expect(missing).toEqual([]);
  });

  it("declares only events its SQL records or its code emits", () => {
    const code = readdirSync(SRC_DIR, { recursive: true, encoding: "utf-8" })
      .filter((file) => file.endsWith(".ts") && !file.endsWith("events.ts"))
      .map((file) => readFileSync(join(SRC_DIR, file), "utf-8"))
      .join("\n");

    const unused = BLOCK_MANIFESTS.flatMap((block) => {
      const recorded = new Set(
        block.sql.flatMap((module) =>
          Object.keys(moduleNames(module)?.events ?? {}),
        ),
      );

      return block.events.types
        .filter((type) => !recorded.has(type) && !code.includes(`"${type}"`))
        .map((type) => `${block.name}: ${type}`);
    });

    expect(unused).toEqual([]);
  });

  it("creates no sibling block's client", () => {
    const creators = withCreator.map((block) => block.create?.name ?? "");

    expect(
      failing(withCreator, (block) => {
        // One pass over the source, not one per creator.
        const called = new Set(
          [...sourcesOf(block).matchAll(/\b(\w+)\(/gu)].map(
            (match) => match[1],
          ),
        );

        return creators.every(
          (creator) => creator === block.create?.name || !called.has(creator),
        );
      }),
    ).toEqual(SIBLING_CLIENTS);
  });
});

/** What is wrong with the composites in `manifests` (ADR 0196). */
function compositeProblems(
  manifests: readonly AnyBlock[],
  requires: (module: string) => readonly string[],
): string[] {
  const byName = new Map(manifests.map((block) => [block.name, block]));

  /** The SQL modules a block installs, parts included. */
  const modulesOf = (block: AnyBlock, seen: Set<string>): string[] => {
    if (seen.has(block.name)) {
      return [];
    }

    seen.add(block.name);

    return [
      ...block.sql,
      ...Object.keys(block.composes ?? {}).flatMap((part) => {
        const found = byName.get(part);

        return found === undefined ? [] : modulesOf(found, seen);
      }),
    ];
  };

  /** Every module `modules` need, themselves included. */
  const closure = (modules: readonly string[]): Set<string> => {
    const out = new Set<string>();

    const visit = (module: string): void => {
      if (!out.has(module)) {
        out.add(module);

        for (const need of requires(module)) {
          visit(need);
        }
      }
    };

    for (const module of modules) {
      visit(module);
    }

    return out;
  };

  return manifests.flatMap((block) => {
    const parts = Object.keys(block.composes ?? {});

    if (parts.length === 0) {
      return [];
    }

    const problems: string[] = [];

    for (const part of parts) {
      const found = byName.get(part);

      if (found === undefined) {
        problems.push(`${block.name}: part "${part}" is not a block`);
      } else if (found.composes?.[part] !== undefined || part === block.name) {
        problems.push(`${block.name}: part "${part}" composes itself`);
      } else if (block.composes?.[part] !== found) {
        problems.push(
          `${block.name}: part "${part}" is not the registered block`,
        );
      }
    }

    for (const [part, defaults] of Object.entries(block.defaults ?? {})) {
      const found = byName.get(part);

      if (!parts.includes(part)) {
        problems.push(
          `${block.name}: defaults name "${part}", which is not a part`,
        );
        continue;
      }

      const known = new Set(
        (found?.sql ?? []).flatMap((module) =>
          Object.keys(found?.options[module]?.specs ?? {}),
        ),
      );

      for (const key of Object.keys(defaults.options ?? {})) {
        if (!known.has(key)) {
          problems.push(`${block.name}: "${part}" has no option "${key}"`);
        }
      }
    }

    const partModules = closure(
      parts.flatMap((part) => {
        const found = byName.get(part);

        return found === undefined ? [] : modulesOf(found, new Set());
      }),
    );

    for (const module of block.sql) {
      for (const need of requires(module)) {
        if (!partModules.has(need) && !block.sql.includes(need)) {
          problems.push(
            `${block.name}: glue "${module}" reads "${need}", which no part installs`,
          );
        }
      }
    }

    return problems;
  });
}

describe("composite blocks", () => {
  const requiresOf = (module: string): readonly string[] =>
    SQL_MODULES[module]?.requires ?? [];

  it("compose registered blocks, set real options and read only their parts", () => {
    expect(compositeProblems(BLOCK_MANIFESTS, requiresOf)).toEqual([]);
  });

  it("catches a part that is missing, a default with no option and a stray read", () => {
    const comments = BLOCK_MANIFESTS.find((each) => each.name === "comments");
    const tags = BLOCK_MANIFESTS.find((each) => each.name === "tags");

    if (comments === undefined || tags === undefined) {
      throw new TypeError("comments and tags are blocks");
    }

    const bad = {
      ...comments,
      name: "bad",
      sql: [],
      composes: { comments, tags, ghost: tags },
      defaults: { comments: { options: { nope: 1 } }, other: {} },
    } satisfies AnyBlock;

    const problems = compositeProblems([comments, tags, bad], requiresOf);

    expect(problems).toContain('bad: part "ghost" is not a block');
    expect(problems).toContain('bad: "comments" has no option "nope"');
    expect(problems).toContain(
      'bad: defaults name "other", which is not a part',
    );
  });
});
