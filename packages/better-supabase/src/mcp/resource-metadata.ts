import { resourceMetadataResponse } from "@supabase/server/oauth-protected-resource";

/** What a protected resource's RFC 9728 metadata document says. */
export interface ResourceMetadataInput {
  /** The resource URI, such as `https://app.example.com/mcp`. */
  readonly resource: string;
  /** The authorization servers that issue tokens for it. */
  readonly authorizationServers: readonly string[];
  /**
   * The scopes a client may ask for, as `scopes_supported`. Duplicates are
   * dropped, and so is `offline_access`, which no resource checks.
   */
  readonly scopes?: readonly string[];
  /** A page that documents the resource, as `resource_documentation`. */
  readonly resourceDocumentation?: string;
}

/**
 * The RFC 9728 protected resource metadata response for `request`: the document
 * `@supabase/server`'s `resourceMetadataResponse` writes, plus
 * `scopes_supported` and `resource_documentation` when given. For an MCP server
 * that `createMcp` does not build, such as an SDK `McpServer`.
 */
export function resourceMetadata(
  request: Request,
  input: ResourceMetadataInput,
): Response {
  const scopes = [...new Set(input.scopes)].filter(
    (scope) => scope !== "offline_access",
  );

  const authorizationServers = [...input.authorizationServers];

  if (scopes.length === 0 && input.resourceDocumentation === undefined) {
    return resourceMetadataResponse(request, {
      resource: input.resource,
      authorizationServers,
    });
  }

  // Workaround for supabase/server#214: `resourceMetadataResponse` writes no
  // `scopes_supported` or `resource_documentation`, and merging into its body
  // would make this synchronous function async. Use it for every case once it
  // takes those fields.
  return Response.json(
    {
      resource: input.resource,
      authorization_servers: authorizationServers,
      bearer_methods_supported: ["header"],
      ...(scopes.length > 0 ? { scopes_supported: scopes } : {}),
      ...(input.resourceDocumentation === undefined
        ? {}
        : { resource_documentation: input.resourceDocumentation }),
    },
    { headers: { "access-control-allow-origin": "*" } },
  );
}
