import { describe, expect, it } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { providerReads } from "../../src/core/provider-reads.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const ID = "7d9f1c2e-0000-4000-8000-000000000001";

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

    const result = await db.customers.list({ limit: 5 });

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

    const result = await db.customers.list({ limit: 5 });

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

    const result = await db.customers.list({ limit: 5 });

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
