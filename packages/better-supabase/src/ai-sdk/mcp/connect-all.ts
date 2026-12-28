import type { ToolSet } from "ai";

import type { ConnectorServer } from "../../blocks/connectors/connectors.ts";
import type { DbError } from "../../core/errors.ts";
import type {
  ConnectedTools,
  ConnectToolsOptions,
  McpToolApproval,
} from "./mcp.ts";

import { connectTools } from "./mcp.ts";

export interface ConnectAllOptions extends Omit<
  ConnectToolsOptions,
  "server" | "prefix"
> {
  /**
   * The transport options for one server, such as `{ redirect: "follow" }` for
   * a server that moved or `{ protocolVersionDiscovery: false }` for one that
   * needs `initialize` first. They win over the shared ones.
   */
  readonly serverOptions?: (
    server: ConnectorServer,
  ) => Pick<ConnectToolsOptions, "redirect" | "protocolVersionDiscovery">;
}

export interface ConnectAllResult {
  readonly tools: ToolSet;
  /** The merged `toolApproval` of the servers; see `ConnectedTools`. */
  readonly toolApproval: McpToolApproval;
  /** The servers left out, with why. */
  readonly skipped: readonly {
    readonly server: ConnectorServer;
    readonly error: DbError;
  }[];
  close(): Promise<void>;
}

/**
 * Connects to several servers (an agent's `connectorIds`) and merges their
 * tools, each prefixed with its server's name. A server that fails is skipped
 * and reported, not fatal.
 */
export async function connectAll(
  servers: readonly ConnectorServer[],
  options: ConnectAllOptions,
): Promise<ConnectAllResult> {
  const { serverOptions, ...shared } = options;

  const results = await Promise.all(
    servers.map(async (server) => ({
      server,
      result: await connectTools({
        ...shared,
        ...serverOptions?.(server),
        server,
        prefix: `${server.name.toLowerCase().replaceAll(/[^a-z0-9]+/g, "_")}_`,
      }),
    })),
  );

  const tools: ToolSet = {};
  const toolApproval: Record<string, "user-approval"> = {};
  const skipped: { server: ConnectorServer; error: DbError }[] = [];
  const open: ConnectedTools[] = [];

  for (const { server, result } of results) {
    if (result.ok) {
      Object.assign(tools, result.data.tools);
      Object.assign(toolApproval, result.data.toolApproval);
      open.push(result.data);
    } else {
      skipped.push({ server, error: result.error });
    }
  }

  return {
    tools,
    toolApproval,
    skipped,
    close: async () => {
      await Promise.all(open.map((connected) => connected.close()));
    },
  };
}
