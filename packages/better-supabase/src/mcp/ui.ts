/**
 * MCP Apps (`io.modelcontextprotocol/ui`, 2026-01-26): the HTML views a server
 * declares as `ui://` resources, and the tool metadata that links a tool's
 * result to one.
 */

import type { Json } from "./json-rpc.ts";
import type { ToolInfo } from "./protocol.ts";

import { isObject, META_CAPABILITIES } from "./json-rpc.ts";

/** The extension a server and a host negotiate MCP Apps with. */
export const UI_EXTENSION = "io.modelcontextprotocol/ui";

/** The only content type MCP Apps 2026-01-26 defines for a view. */
export const UI_MIME_TYPE = "text/html;profile=mcp-app";

/**
 * The origins a view may reach. A host blocks every origin that is not listed,
 * so an empty or absent list means none.
 */
export interface UiCsp {
  /** `connect-src`: fetch, XHR and WebSocket. */
  readonly connectDomains?: readonly string[];
  /** Images, scripts, styles, fonts and media. `https://*.example.com` works. */
  readonly resourceDomains?: readonly string[];
  /** `frame-src`: nested iframes. */
  readonly frameDomains?: readonly string[];
  /** `base-uri`. */
  readonly baseUriDomains?: readonly string[];
}

/** Browser features a view asks its host for. A host may refuse any of them. */
export type UiPermission =
  | "camera"
  | "microphone"
  | "geolocation"
  | "clipboardWrite";

/**
 * A view: one HTML document, the same for every caller. It gets its data from
 * the tool result the host passes to it, so nothing about a tenant or a user
 * belongs in `html`.
 */
export interface UiView {
  /** The name hosts list the view under. */
  readonly name: string;
  readonly title?: string;
  readonly description?: string;
  /** A complete HTML5 document. `viewDocument` builds one. */
  readonly html: string;
  /** Origins the view needs. Without it the host allows no external origin. */
  readonly csp?: UiCsp;
  readonly permissions?: readonly UiPermission[];
  /** A sandbox origin of the view's own, in the format the host documents. */
  readonly domain?: string;
  /** Whether the host draws a border and a background around the view. */
  readonly prefersBorder?: boolean;
}

/** Views by the `ui://` URI tools link to. */
export type UiResources = Readonly<Record<`ui://${string}`, UiView>>;

/** Who a host may let call a tool: the model, the server's own views, or both. */
export type ToolAudience = "model" | "app";

/** The view that renders a tool's results. */
export interface ToolUi {
  /** A key of `createMcp({ uiResources })`. */
  readonly resourceUri: `ui://${string}`;
  /**
   * Who the host lets call the tool. Defaults to both. `["app"]` hides it from
   * the model, for a button in the view. The host applies it, not this server,
   * so it is no access check: the tool's `permission` is.
   */
  readonly visibility?: readonly ToolAudience[];
}

/**
 * An origin of a CSP source list: a scheme, a host that may start with `*.`,
 * and a port. Anything else could add a directive to the host's policy.
 */
const ORIGIN =
  /^(?:https?|wss?):\/\/(?:\*\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)*(?::\d{1,5})?$/i;

const CSP_FIELDS = [
  "connectDomains",
  "resourceDomains",
  "frameDomains",
  "baseUriDomains",
] as const;

/** Throws when a view can't be served as MCP Apps describes it. */
function checkView(uri: string, view: UiView): void {
  if (!/^ui:\/\/[^\s/][^\s]*$/.test(uri)) {
    throw new TypeError(
      `createMcp: the view URI ${JSON.stringify(uri)} must start with ui:// and hold no spaces`,
    );
  }

  if (!/^\s*<!doctype html>/i.test(view.html)) {
    throw new TypeError(
      `createMcp: the view ${uri} must be an HTML5 document that starts with <!doctype html>`,
    );
  }

  for (const field of CSP_FIELDS) {
    for (const origin of view.csp?.[field] ?? []) {
      if (!ORIGIN.test(origin)) {
        throw new TypeError(
          `createMcp: ${JSON.stringify(origin)} in csp.${field} of ${uri} is not an origin such as https://api.example.com`,
        );
      }
    }
  }
}

/** What a host reads of a view before it renders it (`_meta.ui`). */
function viewMeta(view: UiView): Json | undefined {
  const { csp, permissions, domain, prefersBorder } = view;

  const meta = {
    ...(csp === undefined ? {} : { csp }),
    ...(permissions === undefined
      ? {}
      : {
          permissions: Object.fromEntries(permissions.map((key) => [key, {}])),
        }),
    ...(domain === undefined ? {} : { domain }),
    ...(prefersBorder === undefined ? {} : { prefersBorder }),
  };

  return Object.keys(meta).length === 0 ? undefined : { ui: meta };
}

/** The views of one server. */
export interface UiRegistry {
  /** What the server adds to its capabilities. */
  readonly capabilities: Json;
  /** Throws when a tool names a view the server doesn't have. */
  check(tool: ToolInfo): void;
  /** The `resources/list` entries. */
  list(): readonly Json[];
  /** The `resources/read` contents, or `undefined` for an unknown URI. */
  read(uri: unknown): readonly Json[] | undefined;
}

/** A field of a listed tool's `_meta.ui`. */
function uiField({ _meta: meta }: ToolInfo, field: keyof ToolUi): unknown {
  const ui = meta?.["ui"];

  return isObject(ui) ? ui[field] : undefined;
}

export function uiRegistry(views: UiResources): UiRegistry {
  const entries = new Map<unknown, UiView>(Object.entries(views));

  for (const [uri, view] of Object.entries(views)) {
    checkView(uri, view);
  }

  return {
    capabilities:
      entries.size === 0
        ? {}
        : {
            resources: { listChanged: false },
            extensions: { [UI_EXTENSION]: {} },
          },
    check(tool) {
      const uri = uiField(tool, "resourceUri");

      if (uri !== undefined && !entries.has(uri)) {
        throw new TypeError(
          `createMcp: tool "${tool.name}" links to ${JSON.stringify(uri)}, which uiResources does not have.`,
        );
      }
    },
    list: () =>
      [...entries].map(([uri, view]) => ({
        uri,
        name: view.name,
        ...(view.title === undefined ? {} : { title: view.title }),
        ...(view.description === undefined
          ? {}
          : { description: view.description }),
        mimeType: UI_MIME_TYPE,
      })),
    read(uri) {
      const view = entries.get(uri);

      if (view === undefined) {
        return;
      }

      const meta = viewMeta(view);

      return [
        {
          uri,
          mimeType: UI_MIME_TYPE,
          text: view.html,
          ...(meta === undefined ? {} : { _meta: meta }),
        },
      ];
    },
  };
}

/** A tool's `_meta` with the view that renders it. */
export function toolMeta(ui: ToolUi | undefined): { readonly _meta?: Json } {
  return ui === undefined
    ? {}
    : {
        _meta: {
          ui: {
            resourceUri: ui.resourceUri,
            ...(ui.visibility === undefined
              ? {}
              : { visibility: [...ui.visibility] }),
          },
        },
      };
}

/** Whether a request's client says it renders MCP Apps views. */
export function rendersViews(params: Json | undefined): boolean {
  const meta = params?.["_meta"];
  const capabilities = isObject(meta) ? meta[META_CAPABILITIES] : undefined;

  const extensions = isObject(capabilities)
    ? capabilities["extensions"]
    : undefined;

  const ui = isObject(extensions) ? extensions[UI_EXTENSION] : undefined;
  const types = isObject(ui) ? ui["mimeTypes"] : undefined;

  return Array.isArray(types) && types.includes(UI_MIME_TYPE);
}

/** Whether a tool is for the server's own views only. */
export function isViewOnly(tool: ToolInfo): boolean {
  const visibility = uiField(tool, "visibility");

  return Array.isArray(visibility) && !visibility.includes("model");
}
