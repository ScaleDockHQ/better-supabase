import type { QueryData, SupabaseClient } from "@supabase/supabase-js";

import { describe, expectTypeOf, it } from "vitest";

import type { EnrichDatabase } from "../../src/schema/enrich.ts";
import type { StoragePath } from "../../src/storage/path.ts";
import type { Database as Raw, Json } from "../fixtures/database.types.ts";

type Status = "active" | "archived";

interface Metadata {
  readonly tags: string[];
}

type Database = EnrichDatabase<
  Raw,
  {
    public: {
      contacts: { email_domain: "example.org" };
      customers: {
        logo_path: StoragePath<"logos">;
        metadata: Metadata;
        status: Status;
      };
      customers_with_owner: { status: Status };
      tasks: { status: Status; missing: "ignored" };
    };
  }
>;

type Tables = Database["public"]["Tables"];

declare const client: SupabaseClient<Database>;

describe("EnrichDatabase", () => {
  it("keeps CHECK unions on rows, defaulted inserts and partial updates", () => {
    type Task = Tables["tasks"];

    expectTypeOf<Task["Row"]["status"]>().toEqualTypeOf<Status>();
    expectTypeOf<Pick<Task["Insert"], "status" | "title">>().toEqualTypeOf<{
      status?: Status;
      title: string;
    }>();
    expectTypeOf<Pick<Task["Update"], "status">>().toEqualTypeOf<{
      status?: Status;
    }>();
    expectTypeOf<keyof Task["Row"]>().toEqualTypeOf<
      keyof Raw["public"]["Tables"]["tasks"]["Row"]
    >();

    void client
      .from("tasks")
      .insert({ organization_id: "o", project_id: "p", title: "Review" });
    // @ts-expect-error An insert still requires the title.
    void client.from("tasks").insert({ organization_id: "o", project_id: "p" });
    void client.from("tasks").update({ status: "active" });
    // @ts-expect-error CHECK values must not widen to string.
    void client.from("tasks").update({ status: "other" });
    // @ts-expect-error A non-nullable column cannot be cleared.
    void client.from("tasks").update({ status: null });
  });

  it("keeps generated columns readable but never writable", () => {
    type Contact = Tables["contacts"];

    expectTypeOf<Contact["Row"]["email_domain"]>().toEqualTypeOf<
      "example.org" | null
    >();
    expectTypeOf<Pick<Contact["Insert"], "email_domain">>().toEqualTypeOf<{
      email_domain?: never;
    }>();
    expectTypeOf<Pick<Contact["Update"], "email_domain">>().toEqualTypeOf<{
      email_domain?: never;
    }>();

    // @ts-expect-error An override cannot make a generated column writable.
    void client.from("contacts").update({ email_domain: "example.org" });
  });

  it("replaces JSON with the configured type alongside other overrides", () => {
    type Customer = Tables["customers"];

    expectTypeOf<Customer["Row"]["metadata"]>().toEqualTypeOf<Metadata>();
    expectTypeOf<
      Customer["Row"]["logo_path"]
    >().toEqualTypeOf<StoragePath<"logos"> | null>();
    expectTypeOf<
      Pick<Customer["Insert"], "metadata" | "status">
    >().toEqualTypeOf<{ metadata?: Metadata; status?: Status }>();

    void client.from("customers").update({ metadata: { tags: ["new"] } });
    // @ts-expect-error The JSON column no longer accepts arbitrary JSON.
    void client.from("customers").update({ metadata: { tags: [123] } });
  });

  it("preserves readonly, optional and generated fields on both paths", () => {
    type Fields = {
      readonly id: string;
      readonly status?: string | null;
      readonly label: string;
      derived?: never;
      metadata?: Json;
    };

    type Row = { Row: Fields; Insert: never };

    type Checks = { status: Status; label: "name"; derived: "saved" };

    type Views = EnrichDatabase<
      { api: { Views: { checks: Row; mixed: Row } } },
      { api: { checks: Checks; mixed: Checks & { metadata: Metadata } } }
    >["api"]["Views"];

    type Expected = {
      readonly id: string;
      readonly status?: Status | null;
      readonly label: "name";
      derived?: never;
    };

    expectTypeOf<
      Pick<Views["checks"]["Row"], keyof Expected>
    >().toEqualTypeOf<Expected>();
    expectTypeOf<
      Pick<Views["mixed"]["Row"], keyof Expected>
    >().toEqualTypeOf<Expected>();
    expectTypeOf<Views["mixed"]["Row"]["metadata"]>().toEqualTypeOf<
      Metadata | null | undefined
    >();
    expectTypeOf<Views["mixed"]["Insert"]>().toEqualTypeOf<never>();
  });

  it("leaves relationships, read-only views and unrelated types intact", () => {
    type View = Database["public"]["Views"]["customers_with_owner"];

    const query = client.from("tasks").select("status, projects(name)");

    expectTypeOf<QueryData<typeof query>>().toEqualTypeOf<
      { status: Status; projects: { name: string } }[]
    >();
    expectTypeOf<View["Row"]["status"]>().toEqualTypeOf<Status>();
    expectTypeOf<keyof View>().toEqualTypeOf<
      keyof Raw["public"]["Views"]["customers_with_owner"]
    >();
    expectTypeOf<Tables["tasks"]["Relationships"]>().toEqualTypeOf<
      Raw["public"]["Tables"]["tasks"]["Relationships"]
    >();
    expectTypeOf<Tables["projects"]>().toEqualTypeOf<
      Raw["public"]["Tables"]["projects"]
    >();
    expectTypeOf<Database["public"]["Functions"]>().toEqualTypeOf<
      Raw["public"]["Functions"]
    >();
    expectTypeOf<Database["__InternalSupabase"]>().toEqualTypeOf<
      Raw["__InternalSupabase"]
    >();
  });
});
