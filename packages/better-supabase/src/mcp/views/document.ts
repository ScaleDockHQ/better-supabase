/**
 * The document a view is: its styles, its elements and the bridge that talks to
 * the host over `postMessage` (MCP Apps 2026-01-26, "Communication Protocol").
 */

import type { UiView } from "../ui.ts";

import { SPEC_PINS } from "../../core/spec-pins.ts";

/** What `viewDocument` puts in the document. */
export interface ViewDocumentOptions {
  readonly title: string;
  /** The `lang` until the host names a locale. Defaults to `en`. */
  readonly lang?: string;
  /** CSS after the base styles. */
  readonly css?: string;
  /**
   * JavaScript that runs after the bridge, with `host`, `el` and `root` in
   * scope. It sets `host.onresult` and reads the tool result from it. Text goes
   * into the page through `el`, which sets `textContent` and never parses
   * HTML.
   */
  readonly script: string;
  /** JSON the script reads as `config`, such as labels. Never caller data. */
  readonly config?: unknown;
}

const BASE_CSS = `
:root { color-scheme: light dark; }
* { box-sizing: border-box; }
body {
  margin: 0;
  padding: 1rem;
  background: var(--color-background-primary, light-dark(#ffffff, #171717));
  color: var(--color-text-primary, light-dark(#171717, #fafafa));
  font-family: var(--font-sans, system-ui, sans-serif);
  font-size: var(--font-text-md-size, 1rem);
  line-height: 1.5;
}
h1 { margin: 0; font-size: var(--font-heading-sm-size, 1.125rem); }
h2 { margin: 1rem 0 0.5rem; font-size: 1rem; }
p { margin: 0.25rem 0; }
.muted { color: var(--color-text-secondary, light-dark(#525252, #a3a3a3)); }
.notice {
  padding: 0.5rem 0.75rem;
  border: 1px solid var(--color-border-primary, light-dark(#d4d4d4, #404040));
  border-radius: var(--border-radius-md, 0.5rem);
}
button {
  min-height: 2.75rem;
  padding: 0.5rem 1rem;
  border: 1px solid var(--color-border-primary, light-dark(#737373, #a3a3a3));
  border-radius: var(--border-radius-md, 0.5rem);
  background: transparent;
  color: inherit;
  font: inherit;
  cursor: pointer;
}
button:focus-visible {
  outline: 2px solid var(--color-ring-primary, light-dark(#171717, #fafafa));
  outline-offset: 2px;
}
button[aria-pressed="true"], button.primary {
  background: var(--color-background-inverse, light-dark(#171717, #fafafa));
  color: var(--color-text-inverse, light-dark(#fafafa, #171717));
}
button:disabled { opacity: 0.6; cursor: default; }
`;

/**
 * The bridge. It answers only messages from the parent window, sends nothing
 * before the handshake but `ui/initialize`, and reports the size the content
 * takes.
 */
const BRIDGE = `
const el = (tag, props = {}, ...children) => {
  const node = document.createElement(tag);

  for (const [key, value] of Object.entries(props)) {
    if (key === "onclick") node.addEventListener("click", value);
    else if (value !== undefined && value !== false) node.setAttribute(key, value === true ? "" : String(value));
  }

  for (const child of children.flat()) {
    if (child === undefined || child === null || child === "") continue;
    if (typeof child === "object") node.append(child);
    else node.append(document.createTextNode(String(child)));
  }

  return node;
};

const root = document.getElementById("root");

const host = (() => {
  const waiting = new Map();
  let last = 0;

  const post = (message) => window.parent.postMessage({ jsonrpc: "2.0", ...message }, "*");

  const request = (method, params) => new Promise((resolve, reject) => {
    last += 1;
    waiting.set(last, { resolve, reject });
    post({ id: last, method, params });
  });

  const self = {
    context: {},
    capabilities: {},
    onresult() {},
    oncancel() {},
    callTool: (name, args) => request("tools/call", { name, arguments: args }),
    /** Tells the model what happened, without starting a turn. */
    tell: (text) => self.capabilities.updateModelContext === undefined
      ? Promise.resolve()
      : request("ui/update-model-context", { content: [{ type: "text", text }] }).catch(() => {}),
    get locale() {
      try {
        return Intl.getCanonicalLocales(self.context.locale ?? document.documentElement.lang)[0];
      } catch {
        return "en";
      }
    },
  };

  const apply = (context) => {
    Object.assign(self.context, context);
    const { theme, styles } = self.context;
    if (theme === "light" || theme === "dark") document.documentElement.style.colorScheme = theme;
    if (self.context.locale !== undefined) document.documentElement.lang = self.locale;

    for (const [name, value] of Object.entries(styles?.variables ?? {})) {
      if (name.startsWith("--") && typeof value === "string") document.documentElement.style.setProperty(name, value);
    }
  };

  const notifications = {
    "ui/notifications/tool-result": (params) => self.onresult(params),
    "ui/notifications/tool-cancelled": () => self.oncancel(),
    "ui/notifications/host-context-changed": apply,
  };

  window.addEventListener("message", (event) => {
    if (event.source !== window.parent) return;
    const message = event.data;
    if (message === null || typeof message !== "object" || message.jsonrpc !== "2.0") return;

    if (message.method === undefined) {
      const entry = waiting.get(message.id);
      waiting.delete(message.id);
      if (message.error) entry?.reject(new Error(String(message.error.message)));
      else entry?.resolve(message.result ?? {});
    } else if (message.id === undefined) {
      if (Object.hasOwn(notifications, message.method)) notifications[message.method](message.params ?? {});
    } else if (message.method === "ping" || message.method === "ui/resource-teardown") {
      post({ id: message.id, result: {} });
    } else {
      post({ id: message.id, error: { code: -32601, message: "Method not found" } });
    }
  });

  self.connect = async () => {
    const answer = await request("ui/initialize", {
      appInfo: { name: document.title, version: "1.0.0" },
      appCapabilities: { availableDisplayModes: ["inline"] },
      protocolVersion: PROTOCOL,
    });

    self.capabilities = answer.hostCapabilities ?? {};
    apply(answer.hostContext ?? {});
    post({ method: "ui/notifications/initialized", params: {} });

    new ResizeObserver(() => {
      const { width, height } = document.documentElement.getBoundingClientRect();
      post({ method: "ui/notifications/size-changed", params: { width: Math.ceil(width), height: Math.ceil(height) } });
    }).observe(document.documentElement);
  };

  return self;
})();

/** The readable text of a result, for an error or a tool without data. */
const textOf = (result) => {
  const data = result?.structuredContent;
  if (typeof data?.detail === "string") return data.detail;
  if (typeof data?.title === "string") return data.title;
  const first = (result?.content ?? []).find((part) => part.type === "text");
  return first?.text ?? "";
};

const isCut = (result) => Array.isArray(result?._meta?.["com.bettersupabase/cut"]);
`;

/** JSON that can't end the script element it sits in. */
function scriptJson(value: unknown): string {
  return JSON.stringify(value ?? null).replaceAll("<", String.raw`\u003c`);
}

function escapeHtml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll('"', "&quot;");
}

/**
 * The HTML document of a view, with base styles that follow the host's theme
 * and a bridge to the host, so a view's script only renders a tool result. It
 * loads nothing from another origin, so the view needs no `csp`.
 */
export function viewDocument(options: ViewDocumentOptions): string {
  const { title, lang = "en", css = "", script, config } = options;

  return `<!doctype html>
<html lang="${escapeHtml(lang)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escapeHtml(title)}</title>
<style>${BASE_CSS}${css}</style>
</head>
<body>
<main id="root"></main>
<script type="module">
const PROTOCOL = ${scriptJson(SPEC_PINS.mcpApps)};
const config = ${scriptJson(config)};
${BRIDGE}${script}
host.connect();
</script>
</body>
</html>
`;
}

/** What both block views take. */
export interface BlockViewOptions<Labels> {
  /** The name hosts list the view under. */
  readonly name?: string;
  /** The `lang` until the host names a locale. Defaults to `en`. */
  readonly lang?: string;
  /** Texts in another language. */
  readonly labels?: Partial<Labels>;
}

/** A view of this module: no external origin, and a border around it. */
export function blockView(
  view: Pick<UiView, "name" | "description" | "html">,
): UiView {
  return { ...view, prefersBorder: true };
}
