import { describe, expect, it } from "vitest";

import { TASKS_PERMISSIONS } from "../packages/better-supabase/src/sql/modules/tasks-meta.ts";
import {
  renderPermissionsFile,
  renderRegistryFile,
} from "./build-block-permissions.ts";

describe("build-block-permissions", () => {
  it("renders operations, scopes and wildcard/action role grants deterministically", () => {
    const permissions = renderPermissionsFile([TASKS_PERMISSIONS]);

    expect(permissions).toContain('"tasks.read": "tasks.read"');
    expect(permissions).toContain('"tasks.write": "tasks.write"');
    expect(permissions).toContain('"tasks.manage": "tasks.manage"');
    expect(permissions).toContain('"tasks.share": "tasks.share"');
    expect(permissions).toContain(
      'tasks: { read: "tenant", write: "tenant", manage: "tenant", share: "tenant" }',
    );
    expect(permissions).toContain('admin: ["tasks.*"]');
    expect(permissions).toContain(
      'member: ["tasks.read", "tasks.write", "tasks.share"]',
    );
  });

  it("renders registry imports and SQL module exports deterministically", () => {
    const registry = renderRegistryFile([TASKS_PERMISSIONS]);

    expect(registry).toContain(
      'import { WORK_ITEMS } from "./modules/tasks.ts";',
    );
    expect(registry).toContain("  WORK_ITEMS,");
  });
});
