import type { SessionActor, SessionDelegation } from "../auth/actor.ts";
import type { Impersonator } from "../auth/impersonation.ts";

/**
 * Claims of a Supabase access token where someone acts for the user, with what
 * `toSession` reads from them: `actor`, `impersonator` and `delegation`. Plain
 * data, so another library that reads the same `act` claim (RFC 8693) can test
 * against the same fixtures.
 */
export interface SupabaseClaimFixture {
  /** Without `iat` and `exp`, so a test signer sets them. */
  readonly claims: { readonly sub: string; readonly [claim: string]: unknown };
  readonly expect: {
    readonly actor: SessionActor;
    /** Set for support and impersonated sessions only. */
    readonly impersonator?: Impersonator;
    /**
     * Set for an `oauth-client` actor, and an `agent` on a token with a
     * `scope`.
     */
    readonly delegation?: SessionDelegation;
  };
}

export type SupabaseClaimFixtureName =
  | "supportSession"
  | "supportSessionReadOnly"
  | "impersonation"
  | "oauthClient"
  | "agentChain"
  | "agentRun"
  | "agentRunReadOnly";

const base = {
  sub: "6f1c2c1e-5d0a-4d9e-9a51-6b1f0e7c2a10",
  aud: "authenticated",
  role: "authenticated",
  iss: "https://project.supabase.co/auth/v1",
  aal: "aal1",
  session_id: "b7a8f9c0-1111-4222-8333-944455556666",
  is_anonymous: false,
} as const;

const admin = "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d";
const supportSessionId = "4e5f6a7b-8c9d-4e0f-9a1b-2c3d4e5f6a7b";
const client = "5f0e4d3c-2b1a-4098-8776-655443322110";
const chain = { sub: "agent-runner", act: { sub: "mcp-client-42" } } as const;

const agentAct = {
  kind: "agent",
  sub: "agent-7",
  tools: ["search_knowledge"],
  read_only: false,
  act: chain,
} as const;

const agentActReadOnly = {
  kind: "agent",
  sub: "agent-7",
  tools: ["search_knowledge"],
  read_only: true,
  act: chain,
} as const;

/**
 * `supportSession` and `supportSessionReadOnly` are what `supportClaims` mints
 * (`act.kind: "support"`), `impersonation` what `actingAs` mints (`act.kind:
 * "impersonation"`), `oauthClient` a Supabase OAuth server token (its identity
 * scopes `openid` and `email` are left out of the delegation), `agentChain` an
 * RFC 8693 chain without `kind`, and `agentRun` and `agentRunReadOnly` what
 * `agentClaims` mints over that chain (`act.kind: "agent"`, with `readOnly:
 * false` for the first and the default `readOnly: true` for the second).
 */
export const supabaseClaimFixtures: Readonly<
  Record<SupabaseClaimFixtureName, SupabaseClaimFixture>
> = {
  supportSession: {
    claims: {
      ...base,
      act: {
        kind: "support",
        sub: admin,
        reason: "ticket 42",
        session_id: supportSessionId,
        session_kind: "support",
        read_only: false,
      },
    },
    expect: {
      actor: {
        kind: "support",
        id: admin,
        sessionId: supportSessionId,
        sessionKind: "support",
        readOnly: false,
        reason: "ticket 42",
      },
      impersonator: {
        kind: "support",
        id: admin,
        sessionId: supportSessionId,
        sessionKind: "support",
        readOnly: false,
        reason: "ticket 42",
      },
    },
  },
  supportSessionReadOnly: {
    claims: {
      ...base,
      act: {
        kind: "support",
        sub: admin,
        reason: "ticket 42",
        session_id: supportSessionId,
        session_kind: "support",
        read_only: true,
      },
    },
    expect: {
      actor: {
        kind: "support",
        id: admin,
        sessionId: supportSessionId,
        sessionKind: "support",
        readOnly: true,
        reason: "ticket 42",
      },
      impersonator: {
        kind: "support",
        id: admin,
        sessionId: supportSessionId,
        sessionKind: "support",
        readOnly: true,
        reason: "ticket 42",
      },
    },
  },
  impersonation: {
    claims: {
      ...base,
      act: { kind: "impersonation", sub: admin, reason: "ticket 42" },
    },
    expect: {
      actor: { kind: "impersonation", id: admin, reason: "ticket 42" },
      impersonator: { kind: "impersonation", id: admin, reason: "ticket 42" },
    },
  },
  oauthClient: {
    claims: { ...base, client_id: client, scope: "openid email posts:read" },
    expect: {
      actor: { kind: "oauth-client", id: client },
      delegation: { scopes: ["posts:read"] },
    },
  },
  agentChain: {
    claims: { ...base, scope: "posts:read", act: chain },
    expect: {
      actor: { kind: "oauth-client", id: "agent-runner", chain },
      delegation: { scopes: ["posts:read"], chain },
    },
  },
  agentRun: {
    claims: { ...base, scope: "posts:read", act: agentAct },
    expect: {
      actor: {
        kind: "agent",
        id: "agent-7",
        tools: ["search_knowledge"],
        readOnly: false,
        chain: agentAct,
      },
      delegation: { scopes: ["posts:read"], chain: agentAct },
    },
  },
  agentRunReadOnly: {
    claims: { ...base, scope: "posts:read", act: agentActReadOnly },
    expect: {
      actor: {
        kind: "agent",
        id: "agent-7",
        tools: ["search_knowledge"],
        readOnly: true,
        chain: agentActReadOnly,
      },
      delegation: { scopes: ["posts:read"], chain: agentActReadOnly },
    },
  },
};

/**
 * Claims whose `act` chain better-supabase refuses, so the session must not
 * pass as the user alone. `resolveAuth` and `toSession` both answer with this
 * verdict.
 */
export interface SupabaseInvalidClaimFixture {
  /** Without `iat` and `exp`, so a test signer sets them. */
  readonly claims: { readonly sub: string; readonly [claim: string]: unknown };
  readonly expect: {
    readonly kind: "invalid";
    readonly reason: "actor";
    readonly code: "ACTOR_INVALID";
  };
}

export type SupabaseInvalidClaimFixtureName =
  | "legacySupportSession"
  | "supportReadOnlyNotBoolean"
  | "agentWithSessionId"
  | "agentEmptyToolName"
  | "agentToolsNotArray"
  | "agentReadOnlyNotBoolean"
  | "unknownKind"
  | "levelWithoutSub";

const refused = {
  kind: "invalid",
  reason: "actor",
  code: "ACTOR_INVALID",
} as const;

/**
 * `legacySupportSession` is a 0.5.0 support token: `session_id` without `kind`.
 * better-supabase refuses it instead of reading it as a support session; mint a
 * new one with `supportClaims`. The others are malformed levels: a support or
 * agent `read_only` that is not a boolean, an agent with a `session_id`, an
 * empty tool name or `tools` that is not a list, a `kind` better-supabase does
 * not know, and a nested level without `sub`.
 */
export const supabaseInvalidClaimFixtures: Readonly<
  Record<SupabaseInvalidClaimFixtureName, SupabaseInvalidClaimFixture>
> = {
  legacySupportSession: {
    claims: {
      ...base,
      act: { sub: admin, session_id: supportSessionId, reason: "ticket 42" },
    },
    expect: refused,
  },
  supportReadOnlyNotBoolean: {
    claims: {
      ...base,
      act: {
        kind: "support",
        sub: admin,
        session_id: supportSessionId,
        read_only: "false",
      },
    },
    expect: refused,
  },
  agentWithSessionId: {
    claims: {
      ...base,
      act: { kind: "agent", sub: "agent-7", session_id: supportSessionId },
    },
    expect: refused,
  },
  agentEmptyToolName: {
    claims: {
      ...base,
      act: { kind: "agent", sub: "agent-7", tools: ["search_knowledge", ""] },
    },
    expect: refused,
  },
  agentToolsNotArray: {
    claims: {
      ...base,
      act: { kind: "agent", sub: "agent-7", tools: "search_knowledge" },
    },
    expect: refused,
  },
  agentReadOnlyNotBoolean: {
    claims: {
      ...base,
      act: { kind: "agent", sub: "agent-7", read_only: "true" },
    },
    expect: refused,
  },
  unknownKind: {
    claims: { ...base, act: { kind: "delegate", sub: "agent-7" } },
    expect: refused,
  },
  levelWithoutSub: {
    claims: {
      ...base,
      act: { kind: "agent", sub: "agent-7", act: { client_id: client } },
    },
    expect: refused,
  },
};
