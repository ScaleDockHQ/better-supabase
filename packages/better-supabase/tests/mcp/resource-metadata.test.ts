import { describe, expect, it } from "vitest";

import { resourceMetadata } from "../../src/mcp/resource-metadata.ts";

const request = new Request(
  "https://app.example.com/.well-known/oauth-protected-resource/mcp",
);

const base = {
  resource: "https://app.example.com/mcp",
  authorizationServers: ["https://project.supabase.co/auth/v1"],
};

describe("resourceMetadata", () => {
  it("answers with the @supabase/server document when there is nothing to add", async () => {
    const response = resourceMetadata(request, base);

    expect(response.headers.get("access-control-allow-origin")).toBe("*");
    expect(await response.json()).toEqual({
      resource: base.resource,
      authorization_servers: base.authorizationServers,
      bearer_methods_supported: ["header"],
    });
  });

  it("adds the scopes once each, without offline_access, and the docs page", async () => {
    const response = resourceMetadata(request, {
      ...base,
      scopes: ["tasks:read", "offline_access", "tasks:read", "tasks:write"],
      resourceDocumentation: "https://app.example.com/docs/mcp",
    });

    expect(response.headers.get("access-control-allow-origin")).toBe("*");
    expect(await response.json()).toEqual({
      resource: base.resource,
      authorization_servers: base.authorizationServers,
      bearer_methods_supported: ["header"],
      scopes_supported: ["tasks:read", "tasks:write"],
      resource_documentation: "https://app.example.com/docs/mcp",
    });
  });
});
