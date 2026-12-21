import { describe, expect, it, vi } from "vitest";

import * as fresh from "../../src/cli/fresh-import.ts";
import {
  mergeRestated,
  probeRestated,
  probeRestatedReport,
} from "../../src/cli/restated-probe.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { defineReadSet } from "../../src/core/read-set.ts";
import { stubProvider } from "../fixtures/authorization-provider.ts";
import { schema } from "../fixtures/generated-camel.ts";

const config = (claimFormat: string) =>
  resolveConfig(
    { blocks: { memberships: { options: { claimFormat } }, tags: {} } },
    "/project",
  );

describe("probeRestated", () => {
  it("imports read sets once across trials and reloads them for the next config", async () => {
    const configure = () =>
      resolveConfig(
        {
          blocks: {
            memberships: { options: { claimFormat: "array" } },
            "read-sets": {},
          },
          gen: { readSets: ["reads.ts"] },
        },
        "/project",
      );

    const chrome = defineReadSet(createSupabase(schema), "chrome", {}, (s) => ({
      customers: s.customers.count(),
    }));

    const load = vi.spyOn(fresh, "importFresh").mockResolvedValue({ chrome });

    try {
      const report = await probeRestatedReport(configure());

      expect(report.trials).toBeGreaterThan(0);
      expect(load).toHaveBeenCalledOnce();

      const next = configure();
      load.mockRejectedValueOnce(new Error("changed read set"));

      await expect(probeRestated(next)).rejects.toThrow("changed read set");
      await expect(probeRestated(next)).resolves.toEqual(report.entries);
      expect(load).toHaveBeenCalledTimes(3);
    } finally {
      load.mockRestore();
    }
  });

  it("reports an option equal to its default", async () => {
    const entries = await probeRestated(config("array"));

    expect(entries.map((entry) => entry.path)).toContain(
      "blocks.memberships.options.claimFormat",
    );
  });

  it("keeps an option that changes the render", async () => {
    const entries = await probeRestated(config("map"));

    expect(entries.map((entry) => entry.path)).not.toContain(
      "blocks.memberships.options.claimFormat",
    );
  });

  it("stops after the first render when the budget is spent, and says so", async () => {
    const report = await probeRestatedReport(config("array"), { budgetMs: -1 });

    expect(report).toMatchObject({
      entries: [],
      settled: 0,
      trials: 0,
      stopped: "time",
    });
    expect(report.total).toBeGreaterThan(0);
    expect(report.baseMs).toBeGreaterThanOrEqual(0);
  });

  it("stops after its trial renders, and decides every entry without a limit", async () => {
    expect(
      await probeRestatedReport(config("array"), { maxRenders: 0 }),
    ).toMatchObject({ settled: 0, trials: 0, stopped: "renders" });

    const full = await probeRestatedReport(config("array"));

    expect(full.settled).toBe(full.total);
    expect(full.stopped).toBeUndefined();
  });

  it("keeps sameTenant entries the render needs", async () => {
    const entries = await probeRestated(
      resolveConfig(
        {
          blocks: {
            memberships: {
              options: {
                sameTenant: [
                  {
                    table: "tasks",
                    column: "project_id",
                    references: "projects",
                  },
                  { table: "notes", column: "task_id", references: "tasks" },
                ],
              },
            },
          },
        },
        "/project",
      ),
    );

    expect(entries.some((entry) => entry.path.includes("sameTenant"))).toBe(
      false,
    );
  });
});

describe("probeRestated on sameTenant elements", () => {
  // The two copies can't both go: the probe keeps what it found removed while
  // it tries the next entry, so it reports only what can be removed together.
  it("reports a repeated sameTenant element by its index", async () => {
    const entry = {
      table: "tasks",
      column: "project_id",
      references: "projects",
    };

    const entries = await probeRestated(
      resolveConfig(
        {
          blocks: { memberships: { options: { sameTenant: [entry, entry] } } },
        },
        "/project",
      ),
    );

    expect(entries.map((each) => [each.path, each.reason])).toEqual([
      [
        "blocks.memberships.options.sameTenant[0]",
        "equals the entry the block derives from the schema",
      ],
    ]);
  });
});

describe("probeRestated by kind", () => {
  it.each([
    [
      {
        blocks: { invitations: { permissions: { invite: "members.invite" } } },
      },
      [
        [
          "permission",
          "blocks.invitations.permissions.invite",
          "names the key the block would use anyway",
        ],
      ],
    ],
    [
      { blocks: { tags: { api: false } } },
      [
        [
          "api",
          "blocks.tags.api",
          "equals the exposure the block gets without it",
        ],
      ],
    ],
    [
      {
        blocks: { tags: { api: "api" }, memberships: { api: "api" } },
        sql: { api: "api" },
      },
      [],
    ],
    // `sql.api` gives each block an API schema, so `api: false` changes the
    // generated block config even where the SQL stays the same.
    [{ blocks: { "updated-at": { api: false } }, sql: { api: "api" } }, []],
    [
      {
        recordTypes: {
          task: { table: "public.tasks", idType: "uuid", cascade: true },
        },
        blocks: { tags: { on: { task: {} } } },
      },
      [
        [
          "recordType",
          "recordTypes.task.cascade",
          "is the value the block derives without it",
        ],
      ],
    ],
    [
      {
        blocks: {
          memberships: {
            tables: { memberships: "better_supabase.memberships" },
            hooks: { schema: "public" },
            columns: {
              memberships: {
                tenant: "organization_id",
                user: "member_id",
                role: "team_role",
                lastUsedAt: null,
              },
            },
          },
        },
      },
      [
        [
          "hook",
          "blocks.memberships.callbacks.schema",
          "names the hook function the block looks up anyway",
        ],
        [
          "table",
          "blocks.memberships.tables.memberships",
          "names the table or column the catalog gives without it",
        ],
        [
          "column",
          "blocks.memberships.columns.memberships.tenant",
          "names the table or column the catalog gives without it",
        ],
      ],
    ],
  ])("reports %j", async (input, expected) => {
    const entries = await probeRestated(
      resolveConfig(input as never, "/project"),
    );

    expect(
      entries.map((entry) => [entry.kind, entry.path, entry.reason]),
    ).toEqual(expected);
  });
});

describe("mergeRestated", () => {
  it("keeps structural entries and drops probed ones on the same path", () => {
    const entry = (path: string, reason: string) => ({
      kind: "option" as const,
      path,
      reason,
      value: undefined,
    });

    expect(
      mergeRestated(
        [entry("a", "structural")],
        [entry("a", "probed"), entry("b", "probed")],
      ),
    ).toEqual([entry("a", "structural"), entry("b", "probed")]);
  });

  it("keeps an identity mapping only when the probe renders the same files without it", () => {
    const identity = (path: string) => ({
      kind: "identity" as const,
      path,
      reason: "names the default column",
      value: "last_used_at",
    });

    const column = (path: string) => ({
      kind: "column" as const,
      path,
      reason: "names the table or column the catalog gives without it",
      value: undefined,
    });

    const same = "blocks.memberships.columns.memberships.lastUsedAt";
    const changes = "blocks.memberships.columns.memberships.disabledAt";

    expect(
      mergeRestated([identity(same), identity(changes)], [column(same)]),
    ).toEqual([identity(same)]);
  });

  it("writes hook paths under callbacks, the key the config file uses", async () => {
    const entries = await probeRestated(
      resolveConfig(
        {
          blocks: {
            organizations: {
              callbacks: {
                functions: {
                  after_organization_create: "after_organization_create",
                },
              },
            },
          },
        },
        "/project",
      ),
    );

    expect(entries.map((entry) => entry.path)).toContain(
      "blocks.organizations.callbacks.functions.after_organization_create",
    );
  });
});

describe("a block permissions entry its record types read", () => {
  const withProvider = (read: string) =>
    resolveConfig(
      {
        blocks: {
          calendar: { permissions: { read } },
          relations: { on: ["calendar_event"] },
        },
        authorization: {
          ...stubProvider,
          actionKeys: { blocks: { calendar: { read: "cal.view" } } },
        },
        // SAFETY: resolveConfig's input type leaves out the provider, which
        // defineConfig types; the object is a full config.
      } as never,
      "/project",
    );

  it("is restated when it repeats the provider's key", async () => {
    const entries = await probeRestated(withProvider("cal.view"));

    expect(entries.map((entry) => entry.path)).toContain(
      "blocks.calendar.permissions.read",
    );
  });

  it("is kept when it differs from the provider's key", async () => {
    const entries = await probeRestated(withProvider("calendar.see"));

    expect(entries.map((entry) => entry.path)).not.toContain(
      "blocks.calendar.permissions.read",
    );
  });
});

describe("a block permissions entry under both provider levels", () => {
  const withEntry = (read: string) =>
    resolveConfig(
      {
        blocks: {
          contacts: { permissions: { read } },
          relations: { on: ["person", "company"] },
        },
        authorization: {
          ...stubProvider,
          actionKeys: {
            blocks: { contacts: { read: "contacts.view" } },
            recordTypes: {
              person: { read: "people.view" },
              company: { read: "people.view" },
            },
          },
        },
        // SAFETY: resolveConfig's input type leaves out the provider, which
        // defineConfig types; the object is a full config.
      } as never,
      "/project",
    );

  const paths = async (read: string) =>
    (await probeRestated(withEntry(read))).map((entry) => entry.path);

  it("keeps an entry equal to the block key when the record type keys differ", async () => {
    expect(await paths("contacts.view")).not.toContain(
      "blocks.contacts.permissions.read",
    );
  });

  it("keeps an entry that changes the key", async () => {
    expect(await paths("crm.see")).not.toContain(
      "blocks.contacts.permissions.read",
    );
  });

  it("reports an entry equal to every provider key it would fall back to", async () => {
    const config = resolveConfig(
      {
        blocks: {
          contacts: { permissions: { read: "contacts.view" } },
          relations: { on: ["person", "company"] },
        },
        authorization: {
          ...stubProvider,
          actionKeys: {
            blocks: { contacts: { read: "contacts.view" } },
            recordTypes: {
              person: { read: "contacts.view" },
              company: { read: "contacts.view" },
            },
          },
        },
        // SAFETY: as above.
      } as never,
      "/project",
    );

    expect((await probeRestated(config)).map((entry) => entry.path)).toContain(
      "blocks.contacts.permissions.read",
    );
  });

  it("reports an entry equal to the block's default", async () => {
    const config = resolveConfig(
      {
        blocks: {
          contacts: { permissions: { read: "contacts.read" } },
          relations: { on: ["person", "company"] },
        },
      },
      "/project",
    );

    expect((await probeRestated(config)).map((entry) => entry.path)).toContain(
      "blocks.contacts.permissions.read",
    );
  });
});

describe("probeRestated by what the first render reads", () => {
  const withTables = (tables: Record<string, string>) =>
    resolveConfig(
      {
        blocks: {
          memberships: { options: { claimFormat: "array" } },
          tags: { tables },
        },
      },
      "/project",
    );

  const paths = (report: { readonly entries: readonly { path: string }[] }) =>
    report.entries.map((entry) => entry.path);

  it("confirms an entry equal to its fallback and tries the others one by one", async () => {
    const report = await probeRestatedReport(withTables({ tags: "tags" }));

    expect(report.verdicts).toEqual({ equal: 1, differs: 0, unknown: 1 });
    expect(report.trials).toBe(2);
    expect(paths(report)).toEqual([
      "blocks.tags.tables.tags",
      "blocks.memberships.options.claimFormat",
    ]);
  });

  it("decides an entry that differs from its fallback without a render", async () => {
    const report = await probeRestatedReport(config("map"), { maxRenders: 0 });

    expect(report).toMatchObject({
      entries: [],
      settled: 1,
      total: 1,
      trials: 0,
      verdicts: { equal: 0, differs: 1, unknown: 0 },
    });
    expect(report.stopped).toBeUndefined();
  });

  it("finds the entry that fails the confirming render and keeps the rest", async () => {
    const report = await probeRestatedReport(
      resolveConfig(
        {
          blocks: {
            contacts: { permissions: { read: "contacts.view" } },
            relations: { on: ["person", "company"] },
            memberships: { options: { claimFormat: "array" } },
          },
          authorization: {
            ...stubProvider,
            actionKeys: {
              blocks: { contacts: { read: "contacts.view" } },
              recordTypes: {
                person: { read: "people.view" },
                company: { read: "people.view" },
              },
            },
          },
          // SAFETY: resolveConfig's input type leaves out the provider, which
          // defineConfig types; the object is a full config.
        } as never,
        "/project",
      ),
    );

    // The module's fallback is the provider's key, but the record types read
    // another one, so the render without both differs.
    expect(report.verdicts).toEqual({ equal: 2, differs: 0, unknown: 0 });
    expect(report.trials).toBe(3);
    expect(paths(report)).toEqual(["blocks.memberships.options.claimFormat"]);
  });

  it("stops among the one-by-one trials and counts only what it decided", async () => {
    const report = await probeRestatedReport(
      withTables({ tags: "tags", taggings: "taggings" }),
      { maxRenders: 2 },
    );

    expect(report).toMatchObject({
      settled: 2,
      total: 3,
      trials: 2,
      stopped: "renders",
      verdicts: { equal: 1, differs: 0, unknown: 2 },
    });
    expect(paths(report)).toEqual([
      "blocks.tags.tables.tags",
      "blocks.memberships.options.claimFormat",
    ]);
  });

  it("takes no entries from a record type a block registers", async () => {
    const report = await probeRestatedReport(
      resolveConfig(
        {
          blocks: {
            contacts: { permissions: { read: "contacts.read" } },
            relations: { on: ["person", "company"] },
          },
        },
        "/project",
      ),
      { maxRenders: 0 },
    );

    expect(report.total).toBe(1);
  });
});
