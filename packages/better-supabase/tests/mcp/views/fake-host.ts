import { runInNewContext } from "node:vm";

/** A DOM node as far as a view's script uses one. */
export class FakeNode {
  readonly tag: string;
  readonly attributes: Map<string, string>;
  readonly children: (FakeNode | string)[] = [];
  readonly listeners: (() => unknown)[] = [];
  readonly style: Record<string, unknown> = {
    setProperty: (name: string, value: string) => {
      this.style[name] = value;
    },
  };

  constructor(tag: string) {
    this.tag = tag;
    this.attributes = new Map();
  }

  append(node: FakeNode | string): void {
    this.children.push(node);
  }

  replaceChildren(...nodes: (FakeNode | string)[]): void {
    this.children.splice(0, this.children.length, ...nodes);
  }

  setAttribute(name: string, value: string): void {
    this.attributes.set(name, value);
  }

  addEventListener(_type: string, listener: () => unknown): void {
    this.listeners.push(listener);
  }

  set textContent(text: string) {
    this.replaceChildren(text);
  }

  get textContent(): string {
    return this.children
      .map((child) => (typeof child === "string" ? child : child.textContent))
      .join("");
  }

  set disabled(value: boolean) {
    if (value) {
      this.attributes.set("disabled", "");
    } else {
      this.attributes.delete("disabled");
    }
  }

  get disabled(): boolean {
    return this.attributes.has("disabled");
  }

  getBoundingClientRect(): { width: number; height: number } {
    return { width: 320.4, height: 200 };
  }

  /** Every node under this one with `tag`. */
  all(tag: string): FakeNode[] {
    return this.children.flatMap((child) =>
      typeof child === "string"
        ? []
        : [...(child.tag === tag ? [child] : []), ...child.all(tag)],
    );
  }

  async click(): Promise<void> {
    if (!this.disabled) {
      await Promise.all(this.listeners.map((listener) => listener()));
    }
  }
}

export type Message = Readonly<Record<string, unknown>>;

const tick = (): Promise<void> =>
  new Promise((resolve) => {
    setImmediate(resolve);
  });

/** Runs a view's script against a fake page and a host that answers it. */
export function hostView(
  html: string,
  options: {
    readonly capabilities?: Message;
    readonly context?: Message;
    readonly answer?: (message: Message) => Message;
  } = {},
): {
  readonly root: FakeNode;
  readonly document: FakeNode & { lang?: string };
  /** Every message the view posted. */
  readonly posted: readonly Message[];
  /** Posts a message to the view, from its parent unless `source` is set. */
  send(message: unknown, source?: unknown): Promise<void>;
  /** The tool result the host passes on. */
  result(params: Message): Promise<void>;
  ready: Promise<void>;
} {
  const script = /<script type="module">(?<code>[\s\S]*)<\/script>/.exec(html)
    ?.groups?.["code"];

  if (script === undefined) {
    throw new Error("The view has no script");
  }

  const root = new FakeNode("main");
  const documentElement: FakeNode & { lang?: string } = new FakeNode("html");
  documentElement.lang = "en";
  const posted: Message[] = [];
  const listeners: ((event: unknown) => void)[] = [];

  const deliver = (data: unknown, source: unknown): void => {
    for (const listener of listeners) {
      listener({ data, source });
    }
  };

  const parent = {
    postMessage(message: Message, _target: string) {
      posted.push(structuredClone(message));

      if (message["id"] === undefined || message["method"] === undefined) {
        return;
      }

      const body =
        message["method"] === "ui/initialize"
          ? {
              result: {
                protocolVersion: "2026-01-26",
                hostInfo: { name: "test", version: "1" },
                hostCapabilities: options.capabilities ?? {},
                hostContext: options.context ?? {},
              },
            }
          : (options.answer?.(message) ?? { result: {} });

      queueMicrotask(() => {
        deliver({ jsonrpc: "2.0", id: message["id"], ...body }, parent);
      });
    },
  };

  runInNewContext(script, {
    window: {
      parent,
      addEventListener: (_type: string, listener: (event: unknown) => void) => {
        listeners.push(listener);
      },
    },
    document: {
      title: "View",
      documentElement,
      getElementById: () => root,
      createElement: (tag: string) => new FakeNode(tag),
      createTextNode: (text: string) => text,
    },
    ResizeObserver: class {
      readonly #report: () => void;

      constructor(report: () => void) {
        this.#report = report;
      }

      observe(): void {
        this.#report();
      }
    },
  });

  return {
    root,
    document: documentElement,
    posted,
    ready: tick(),
    async send(message, source = parent) {
      deliver(message, source);
      await tick();
    },
    async result(params) {
      deliver(
        { jsonrpc: "2.0", method: "ui/notifications/tool-result", params },
        parent,
      );
      await tick();
    },
  };
}
