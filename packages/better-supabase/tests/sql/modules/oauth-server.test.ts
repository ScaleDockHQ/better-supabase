import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody } from "../../../src/sql/render.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("oauth-server", { modules })!;

const SERVICE_FUNCTIONS = [
  '"register_oauth_client"(text, text, text, text, text[], text[], text, text, jsonb, uuid)',
  '"oauth_client"(text)',
  '"verify_oauth_client"(text, text)',
  '"verify_oauth_registration_token"(text, text)',
  '"update_oauth_client"(text, text, text[], text[], text, jsonb)',
  '"rotate_oauth_client_secret"(text, text)',
  '"delete_oauth_client"(text)',
  '"create_oauth_authorization_code"(text, text, uuid, text, text, text, interval, text, text[])',
  '"redeem_oauth_authorization_code"(text, text, text, text, text[])',
  '"create_oauth_device_code"(text, text, text, text, interval, integer, text[])',
  '"oauth_device_request"(text)',
  '"decide_oauth_device_code"(text, uuid, boolean)',
  '"poll_oauth_device_code"(text, text, text[])',
  '"list_oauth_grants"(uuid, boolean)',
  '"revoke_oauth_grant"(uuid)',
  '"revoke_oauth_token"(text, timestamptz, uuid)',
  '"is_oauth_token_revoked"(text, text)',
  '"purge_oauth_server"()',
];

describe("oauth-server module", () => {
  it("keeps the protocol functions for the service role", () => {
    const sql = body();

    for (const signature of SERVICE_FUNCTIONS) {
      expect(unnamedChecks(sql)).toContain(
        `revoke execute on function "better_supabase".${signature} from public, anon, authenticated;`,
      );
      expect(unnamedChecks(sql)).toContain(
        `grant execute on function "better_supabase".${signature} to service_role;`,
      );
    }

    // Every service function plus the internal grant helper.
    expect(sql.match(/hint = 'OAUTH_SERVER_FORBIDDEN'/g)).toHaveLength(
      SERVICE_FUNCTIONS.length + 1,
    );
    expect(unnamedChecks(sql)).toContain(
      'revoke execute on function "better_supabase"."oauth_grant_for"(uuid, text, text[], text[]) from public, anon, authenticated, service_role;',
    );
  });

  it("lets a signed-in user list and revoke only their own grants", () => {
    const sql = body();

    for (const signature of [
      '"my_oauth_grants"()',
      '"revoke_my_oauth_grant"(uuid)',
    ]) {
      expect(unnamedChecks(sql)).toContain(
        `grant execute on function "better_supabase".${signature} to authenticated`,
      );
    }

    expect(unnamedChecks(sql)).toContain(
      'and g."user_id" = (select auth.uid())',
    );
  });

  it("stores only hashes and an S256 challenge", () => {
    const sql = body();

    expect(unnamedChecks(sql)).toContain(
      `"secret_hash" text check ("secret_hash" ~ '^[0-9a-f]{64}$')`,
    );
    expect(unnamedChecks(sql)).toContain(
      `"code_hash" text primary key check ("code_hash" ~ '^[0-9a-f]{64}$')`,
    );
    expect(unnamedChecks(sql)).toContain(
      `"code_challenge" text not null check ("code_challenge" ~ '^[A-Za-z0-9_-]{43}$')`,
    );
    expect(unnamedChecks(sql)).toContain(
      `check (("token_endpoint_auth_method" = 'none') = ("secret_hash" is null))`,
    );
  });

  it("revokes the grant when a code is redeemed twice", () => {
    const sql = body();

    const redeem = sql.slice(
      sql.indexOf(
        'function "better_supabase"."redeem_oauth_authorization_code"',
      ),
    );

    expect(redeem).toContain('if v_code."consumed_at" is not null then');
    expect(redeem).toContain("'replayed', true");
  });

  it("counts an unknown grant as revoked", () => {
    const sql = body();

    const check = sql.slice(
      sql.indexOf('function "better_supabase"."is_oauth_token_revoked"'),
    );

    expect(check).toContain("return not exists (");
  });

  it("stores RFC 8707 resources and refuses a wider request at exchange", () => {
    const sql = body();

    expect(unnamedChecks(sql)).toContain(
      `"resource" text[] not null default '{}'`,
    );
    expect(unnamedChecks(sql)).toContain(
      'not redeem_oauth_authorization_code.resource <@ v_code."resource"',
    );
    expect(unnamedChecks(sql)).toContain("'invalidTarget', true");
  });

  it("checks client ids against a configurable pattern", () => {
    expect(body()).toContain(
      `check ("client_id" ~ '^[A-Za-z0-9._~-]{8,128}$')`,
    );
    expect(
      body({ "oauth-server": { options: { clientIdPattern: "slug" } } }),
    ).toContain(`check ("client_id" ~ '^[a-z0-9][a-z0-9-]{2,63}$')`);
    expect(() =>
      body({ "oauth-server": { options: { clientIdPattern: "(" } } }),
    ).toThrow("clientIdPattern");
  });

  it("accepts any port on a loopback IP redirect URI, never on localhost", () => {
    const sql = body();

    expect(sql).toContain(
      String.raw`create_oauth_authorization_code.redirect_uri ~ '^http://(127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?([/?]|$)'`,
    );
    expect(sql).toContain(
      String.raw`regexp_replace(r, '^http://(127\.0\.0\.1|\[::1\]):[0-9]{1,5}([/?]|$)', 'http://\1\2')`,
    );
    expect(sql).not.toContain("localhost):");
  });
});
