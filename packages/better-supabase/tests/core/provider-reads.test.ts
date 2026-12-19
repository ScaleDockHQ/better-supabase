import { describe, expect, it } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { providerReads } from "../../src/core/provider-reads.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const ID = "7d9f1c2e-0000-4000-8000-000000000001";
const ID_2 = "7d9f1c2e-0000-4000-8000-000000000002";

const snakeSchema = defineSchema({
  version: 1,
  casing: "snake",
  tables: {
    customers: {
      key: "customers",
      name: "customers",
      schema: "public",
      kind: "table",
      primaryKey: ["customer_id"],
      uniqueKeys: {},
      flags: { tenant: "organization_id" },
      columns: {
        customer_id: { db: "customer_id", type: "uuid" },
        organization_id: { db: "organization_id", type: "uuid" },
        billing_email: { db: "billing_email", type: "text", nullable: true },
        tax_id: { db: "tax_id", type: "text", nullable: true },
      },
      relations: {},
    },
  },
  enums: {},
  functions: {},
});

const camelSchema = defineSchema({
  version: 1,
  casing: "camel",
  tables: {
    customers: {
      key: "customers",
      name: "customers",
      schema: "public",
      kind: "table",
      primaryKey: ["customerId"],
      uniqueKeys: {},
      flags: { tenant: "organizationId" },
      columns: {
        customerId: { db: "customer_id", type: "uuid" },
        organizationId: { db: "organization_id", type: "uuid" },
        billingEmail: { db: "billing_email", type: "text", nullable: true },
        taxId: { db: "tax_id", type: "text", nullable: true },
      },
      relations: {},
    },
  },
  enums: {},
  functions: {},
});

function connect(
  provider: Parameters<typeof providerReads>[0],
  context: { readonly purpose?: string } = {},
  respond?: Parameters<typeof capturingClient>[0],
) {
  const captured = capturingClient(respond);

  const db = createSupabase(schema)
    .use(providerReads(provider))
    .connect(captured.client, { tenant: "org-1", ...context });

  return { db, ...captured };
}

function connectSchema(
  targetSchema: typeof snakeSchema,
  provider: Parameters<typeof providerReads>[0],
  context: { readonly purpose?: string } = {},
  respond?: Parameters<typeof capturingClient>[0],
) {
  const captured = capturingClient(respond);

  const db = createSupabase(targetSchema)
    .use(providerReads(provider))
    .connect(captured.client, { tenant: "org-1", ...context });

  return { db, ...captured };
}

describe("providerReads: no entries", () => {
  it("leaves reads and writes as they were", async () => {
    const { db, requests } = connect({});

    await db.customers.list({ limit: 5 });

    expect(requests.at(-1)?.method).toBe("GET");
    expect(requests.at(-1)?.path).toBe("/rest/v1/customers");
  });
});

describe("providerReads: fieldViews", () => {
  const provider = {
    fieldViews: {
      customers: { view: "public.customers_visible", fieldsColumn: "_fields" },
    },
  };

  it("reads through the masked view and returns the decisions as fields", async () => {
    const fields = { name: { read: true, write: false } };

    const { db, requests } = connect(provider, {}, () => ({
      body: [{ id: ID, name: "Ada", fields }],
    }));

    const result = await db["customers"].list({ limit: 5 });

    expect(requests.at(-1)?.path).toBe("/rest/v1/customers_visible");
    expect(requests.at(-1)?.params.get("select")).toContain("fields:_fields");
    expect(result.data?.[0]).toMatchObject({ id: ID, name: "Ada", fields });
  });

  it("without a fieldsColumn adds no fields", async () => {
    const { db, requests } = connect(
      { fieldViews: { customers: { view: "public.customers_visible" } } },
      {},
      () => ({ body: [{ id: ID, name: "Ada" }] }),
    );

    const result = await db["customers"].list({ limit: 5 });

    expect(requests.at(-1)?.path).toBe("/rest/v1/customers_visible");
    expect(requests.at(-1)?.params.get("select")).not.toContain("fields");
    expect(result.data?.[0]).not.toHaveProperty("fields");
  });

  it("leaves writes on the table", async () => {
    const { db, requests } = connect(provider);

    const result = await db.customers.update(
      { where: { id: ID } },
      { name: "x" },
    );

    expect(result.error).toBeNull();

    expect(requests.at(-1)?.method).toBe("PATCH");
    expect(requests.at(-1)?.path).toBe("/rest/v1/customers");
  });
});

describe("providerReads: readLogged", () => {
  const provider = {
    readLogged: {
      customers: {
        function: "public.read_customers_logged",
        permission: "customers.read",
      },
    },
  };

  it("calls the function with a POST, the key, the ids and the purpose", async () => {
    const { db, requests } = connect(
      provider,
      { purpose: "treatment" },
      () => ({ body: [{ id: ID, name: "Ada" }] }),
    );

    const result = await db.customers.get({ where: { id: ID } });

    const request = requests.at(-1);

    expect(request?.method).toBe("POST");
    expect(request?.path).toBe("/rest/v1/rpc/read_customers_logged");
    expect(request?.body).toStrictEqual({
      p_permission: "customers.read",
      p_ids: [ID],
      p_purpose: "treatment",
    });
    expect(result.error).toBeNull();
  });

  it("sends a null purpose when the context has none, and honours args", async () => {
    const { db, requests } = connect({
      readLogged: {
        customers: {
          ...provider.readLogged.customers,
          args: { ids: "record_ids" },
        },
      },
    });

    await db.customers.list({ where: { id: { in: [ID] } } });

    expect(requests.at(-1)?.body).toStrictEqual({
      p_permission: "customers.read",
      record_ids: [ID],
      p_purpose: null,
    });
  });

  it("refuses a read that names no ids instead of logging every row", async () => {
    const { db, requests } = connect(provider, { purpose: "treatment" });

    const result = await db["customers"].list({ limit: 5 });

    expect(result.error).toMatchObject({ kind: "invalid_request" });
    expect(requests).toHaveLength(0);
  });

  it("returns the function's purpose refusal as forbidden", async () => {
    const { db } = connect(provider, { purpose: "marketing" }, () => ({
      status: 403,
      body: {
        code: "42501",
        message: "purpose not allowed",
        details: null,
        hint: "purpose",
      },
    }));

    const result = await db.customers.get({ where: { id: ID } });

    expect(result.error).toMatchObject({ kind: "forbidden", hint: "purpose" });
  });
});

describe("providerReads: casing, masked vs actual nulls, and logged reads", () => {
  it("distinguishes masked nulls from actual nulls under snake casing", async () => {
    const fields = {
      billing_email: { read: true, write: true },
      tax_id: { read: false, write: false },
    };

    const { db, requests } = connectSchema(
      snakeSchema,
      {
        fieldViews: {
          customers: {
            view: "public.customers_visible",
            fieldsColumn: "_fields",
          },
        },
      },
      {},
      () => ({
        body: [
          {
            customer_id: ID,
            organization_id: "org-1",
            billing_email: null,
            tax_id: null,
            fields,
          },
        ],
      }),
    );

    const result = await db["customers"]!.list({ limit: 5 });

    expect(requests.at(-1)?.path).toBe("/rest/v1/customers_visible");
    expect(requests.at(-1)?.params.get("select")).toContain("fields:_fields");
    expect(result.data).toStrictEqual([
      {
        customer_id: ID,
        organization_id: "org-1",
        billing_email: null,
        tax_id: null,
        fields,
      },
    ]);

    // Both columns are null on the wire; fields distinguishes actual null (read: true) from masked null (read: false).
    const row = result.data?.[0] as {
      billing_email: string | null;
      tax_id: string | null;
      fields: typeof fields;
    };

    expect(row.billing_email).toBeNull();
    expect(row.fields.billing_email.read).toBe(true);
    expect(row.tax_id).toBeNull();
    expect(row.fields.tax_id.read).toBe(false);
  });

  it("distinguishes masked nulls from actual nulls under camel casing", async () => {
    const fields = {
      billing_email: { read: true, write: true },
      tax_id: { read: false, write: false },
    };

    const { db, requests } = connectSchema(
      camelSchema,
      {
        fieldViews: {
          customers: {
            view: "public.customers_visible",
            fieldsColumn: "_fields",
          },
        },
      },
      {},
      () => ({
        body: [
          {
            customerId: ID,
            organizationId: "org-1",
            billingEmail: null,
            taxId: null,
            fields,
          },
        ],
      }),
    );

    const result = await db["customers"]!.list({ limit: 5 });

    expect(requests.at(-1)?.path).toBe("/rest/v1/customers_visible");
    const select = requests.at(-1)?.params.get("select") ?? "";
    expect(select).toContain("billingEmail:billing_email");
    expect(select).toContain("taxId:tax_id");
    expect(select).toContain("fields:_fields");
    expect(result.data).toStrictEqual([
      {
        customerId: ID,
        organizationId: "org-1",
        billingEmail: null,
        taxId: null,
        fields,
      },
    ]);
  });

  it("omits fields selection when fieldsColumn is absent or blank", async () => {
    const { db, requests } = connectSchema(
      camelSchema,
      {
        fieldViews: {
          customers: { view: "public.customers_visible", fieldsColumn: "   " },
        },
      },
      {},
      () => ({
        body: [
          {
            customerId: ID,
            organizationId: "org-1",
            billingEmail: null,
            taxId: null,
          },
        ],
      }),
    );

    const result = await db["customers"]!.list({ limit: 5 });

    expect(requests.at(-1)?.params.get("select")).not.toContain("fields:");
    expect(result.data?.[0]).not.toHaveProperty("fields");
  });

  it("routes logged reads by primary key under both snake and camel casing", async () => {
    const provider = {
      readLogged: {
        customers: {
          function: "app_auth.read_customers",
          permission: "customers.read",
        },
      },
    };

    const snake = connectSchema(
      snakeSchema,
      provider,
      { purpose: "audit" },
      () => ({
        body: [
          {
            customer_id: ID,
            organization_id: "org-1",
            billing_email: null,
            tax_id: "NL123",
          },
        ],
      }),
    );

    await snake.db["customers"]!.list({
      where: { customer_id: { in: [ID, ID_2] } },
    });

    expect(snake.requests.at(-1)).toMatchObject({
      method: "POST",
      path: "/rest/v1/rpc/read_customers",
      body: {
        p_permission: "customers.read",
        p_ids: [ID, ID_2],
        p_purpose: "audit",
      },
    });
    expect(snake.requests.at(-1)?.headers.get("content-profile")).toBe(
      "app_auth",
    );

    const camel = connectSchema(
      camelSchema,
      provider,
      { purpose: "support" },
      () => ({
        body: [
          {
            customerId: ID,
            organizationId: "org-1",
            billingEmail: null,
            taxId: "NL123",
          },
        ],
      }),
    );

    await camel.db["customers"]!.get({ where: { customerId: ID } });

    expect(camel.requests.at(-1)).toMatchObject({
      method: "POST",
      path: "/rest/v1/rpc/read_customers",
      body: {
        p_permission: "customers.read",
        p_ids: [ID],
        p_purpose: "support",
      },
    });
    expect(camel.requests.at(-1)?.headers.get("content-profile")).toBe(
      "app_auth",
    );
  });
});
