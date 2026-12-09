import { sha256Hex } from "../sha256.ts";
import { stableText } from "./render-key.ts";

/** The two inputs a module render reads: the layout and the installed names. */
export type ReadRoot = "layout" | "installed";

/**
 * One thing a render read, with what it saw. `value` is a primitive at `path`,
 * `type` the kind of object there, `keys` the own keys of the object, `has`
 * whether the key exists (`in` and absent reads), and `whole` an object the
 * render took by reference and may have read without the proxy (a map or a
 * set). `member` is whether an array holds the string that ends the path (the
 * array's own path is everything before it), so a render that asks `includes`
 * depends on that one answer and not on every element.
 */
export interface Read {
  readonly root: ReadRoot;
  readonly path: readonly string[];
  readonly kind: "value" | "type" | "keys" | "has" | "whole" | "member";
  readonly seen: string;
}

const isPlain = (value: object): boolean => {
  const proto: unknown = Object.getPrototypeOf(value);

  return proto === Object.prototype || proto === null;
};

const trackable = (value: unknown): value is object =>
  typeof value === "object" &&
  value !== null &&
  (Array.isArray(value) || isPlain(value));

/** Long texts are kept as their hash, so a read set stays small. */
const digest = (text: string): string =>
  text.length <= 64 ? text : `h:${sha256Hex(text)}`;

const kindOf = (value: unknown): string => {
  if (value === null) {
    return "null";
  }

  if (Array.isArray(value)) {
    return "array";
  }

  return typeof value === "object" && isPlain(value) ? "object" : typeof value;
};

/** `value` at `path` below `root`, or `undefined` when a step is missing. */
function resolvePath(root: unknown, path: readonly string[]): unknown {
  let current = root;

  for (const key of path) {
    if (
      typeof current !== "object" ||
      current === null ||
      !Object.hasOwn(current, key)
    ) {
      return undefined;
    }

    // SAFETY: `current` is an object with its own `key`, checked above.
    current = (current as Record<string, unknown>)[key];
  }

  return current;
}

/** What `read` would see in `layout` and `installed` now. */
function seenNow(
  read: Read,
  roots: Readonly<Record<ReadRoot, unknown>>,
): string | undefined {
  const root = roots[read.root];

  if (read.kind === "has") {
    const parent = resolvePath(root, read.path.slice(0, -1));
    const key = read.path.at(-1) ?? "";

    return typeof parent === "object" &&
      parent !== null &&
      Object.hasOwn(parent, key)
      ? "1"
      : "0";
  }

  if (read.kind === "member") {
    const list = resolvePath(root, read.path.slice(0, -1));

    return Array.isArray(list) && list.includes(read.path.at(-1)) ? "1" : "0";
  }

  const value = resolvePath(root, read.path);

  switch (read.kind) {
    case "type": {
      return kindOf(value);
    }

    case "keys": {
      return typeof value === "object" && value !== null
        ? digest(JSON.stringify(Object.keys(value)))
        : "-";
    }

    case "value":
    case "whole": {
      const text = stableText(value);

      return text === undefined ? undefined : digest(text);
    }

    default: {
      const never: never = read.kind;

      return never;
    }
  }
}

/** Whether every read in `reads` sees today what it saw when it was recorded. */
export function readsHold(
  reads: readonly Read[],
  roots: Readonly<Record<ReadRoot, unknown>>,
): boolean {
  return reads.every((read) => seenNow(read, roots) === read.seen);
}

/** The real value behind each proxy a tracker handed out. */
const realOf = new WeakMap<object, object>();

/**
 * `value` without its read-tracking proxy, so reading it records nothing. Only
 * for a check that every tracked render also runs untracked before it, so the
 * check still sees each change: a cached render never depends on it.
 */
export function untracked<T>(value: T): T {
  if (typeof value !== "object" || value === null) {
    return value;
  }

  // SAFETY: a proxy stands for the value it was made from, of the same type.
  return (realOf.get(value) as T | undefined) ?? value;
}

/** Records what a render reads through the values `wrap` returns. */
export interface ReadTracker {
  /** The reads so far, one per root, path and kind. */
  readonly reads: () => readonly Read[];
  /**
   * The render read something no read set can describe (a function) or wrote to
   * its input, so its result must not be cached.
   */
  readonly uncacheable: () => boolean;
  /** `value` behind a proxy that records every read of it. */
  readonly wrap: <T>(root: ReadRoot, value: T) => T;
}

/** The reads recorded under one path, and the proxies handed out below it. */
interface TrackedNode {
  readonly root: ReadRoot;
  readonly path: readonly string[];
  /** One read per kind and key below `path` (`""` for `path` itself). */
  readonly reads: Map<string, Read>;
  /** The proxy for each own key holding a plain object or array. */
  readonly children: Map<
    string,
    { readonly real: object; readonly proxy: object }
  >;
}

/**
 * A tracker for one render. The proxies forward to the real values, hold a
 * stand-in target (so a frozen input never breaks a proxy invariant) and hand
 * out proxies for nested plain objects and arrays. A map, set or class instance
 * is returned as it is and recorded as a whole.
 *
 * Each path gets one proxy for the life of the tracker, so reading the same
 * nested value twice gives the same object, as it does without tracking, and
 * the reads under a path are kept with it, keyed by kind and key, so a read
 * already recorded costs a lookup and no new text. Everything lives in the
 * tracker's closure and goes when the tracker does.
 */
export function createReadTracker(): ReadTracker {
  const nodes: TrackedNode[] = [];

  const roots = new Map<
    ReadRoot,
    { readonly real: object; readonly proxy: object }
  >();

  let blocked = false;

  /** Records a read of `key` below `node` (`""` for the node itself). */
  const record = (
    node: TrackedNode,
    key: string,
    kind: Read["kind"],
    seen: () => string | undefined,
  ): void => {
    const id = `${kind}\u0000${key}`;

    if (node.reads.has(id)) {
      return;
    }

    const text = seen();

    if (text === undefined) {
      blocked = true;

      return;
    }

    node.reads.set(id, {
      root: node.root,
      path: key === "" && kind === "keys" ? node.path : [...node.path, key],
      kind,
      seen: text,
    });
  };

  /** `record` for a read of the node's own path (the root's type). */
  const recordOwn = (
    node: TrackedNode,
    kind: Read["kind"],
    seen: string,
  ): void => {
    const id = `${kind}\u0000`;

    if (!node.reads.has(id)) {
      node.reads.set(id, { root: node.root, path: node.path, kind, seen });
    }
  };

  const view = (real: object, node: TrackedNode): object => {
    const proxy = new Proxy(Array.isArray(real) ? [] : {}, {
      get(_target, key) {
        if (typeof key === "symbol") {
          // SAFETY: a symbol key reads an inherited member such as `Symbol.iterator`.
          return (real as Record<symbol, unknown>)[key];
        }

        const own = Object.hasOwn(real, key);

        // `includes` of a string records the one answer, not every element.
        if (key === "includes" && Array.isArray(real)) {
          return (search: unknown, from?: number): boolean => {
            const found = real.includes(search, from);

            if (typeof search === "string" && from === undefined) {
              record(node, search, "member", () => (found ? "1" : "0"));
            } else {
              for (const [index, item] of real.entries()) {
                record(node, String(index), "value", () =>
                  digest(stableText(item) ?? ""),
                );
              }
            }

            return found;
          };
        }

        // Inherited members (`indexOf`, `hasOwnProperty`) read no data.
        if (!own && key in real) {
          // SAFETY: `key` is a string member of `real`, found by `in`.
          return (real as Record<string, unknown>)[key];
        }

        if (!own) {
          record(node, key, "has", () => "0");

          return;
        }

        // SAFETY: `real` has its own `key`, checked above.
        const value = (real as Record<string, unknown>)[key];

        if (trackable(value)) {
          record(node, key, "type", () => kindOf(value));

          return childOf(node, key, value);
        }

        if (typeof value === "function" || typeof value === "symbol") {
          blocked = true;

          return value;
        }

        const object = typeof value === "object" && value !== null;

        record(node, key, object ? "whole" : "value", () => {
          const text = stableText(value);

          return text === undefined ? undefined : digest(text);
        });

        return value;
      },
      has(_target, key) {
        const present = Reflect.has(real, key);

        if (typeof key === "string") {
          record(node, key, "has", () =>
            Object.hasOwn(real, key) ? "1" : "0",
          );
        }

        return present;
      },
      ownKeys() {
        const keys = Reflect.ownKeys(real);

        record(node, "", "keys", () =>
          digest(JSON.stringify(keys.filter((key) => typeof key === "string"))),
        );

        return keys;
      },
      getOwnPropertyDescriptor(_target, key) {
        const descriptor = Reflect.getOwnPropertyDescriptor(real, key);

        if (descriptor === undefined) {
          return;
        }

        if (Array.isArray(real) && key === "length") {
          return {
            value: real.length,
            writable: true,
            enumerable: false,
            configurable: false,
          };
        }

        return {
          value: undefined,
          writable: true,
          enumerable: descriptor.enumerable ?? false,
          configurable: true,
        };
      },
      getPrototypeOf() {
        return Reflect.getPrototypeOf(real);
      },
      set(_target, key, value) {
        blocked = true;

        return Reflect.set(real, key, value);
      },
      defineProperty(_target, key, descriptor) {
        blocked = true;

        return Reflect.defineProperty(real, key, descriptor);
      },
      deleteProperty(_target, key) {
        blocked = true;

        return Reflect.deleteProperty(real, key);
      },
    });

    realOf.set(proxy, real);

    return proxy;
  };

  /** The one proxy of `value` at `key` below `parent`. */
  const childOf = (parent: TrackedNode, key: string, value: object): object => {
    const held = parent.children.get(key);

    if (held?.real === value) {
      return held.proxy;
    }

    const node: TrackedNode = {
      root: parent.root,
      path: [...parent.path, key],
      reads: new Map(),
      children: new Map(),
    };

    nodes.push(node);
    const proxy = view(value, node);
    parent.children.set(key, { real: value, proxy });

    return proxy;
  };

  return {
    reads: () => nodes.flatMap((node) => [...node.reads.values()]),
    uncacheable: () => blocked,
    wrap<T>(root: ReadRoot, value: T): T {
      if (!trackable(value)) {
        return value;
      }

      const held = roots.get(root);

      if (held?.real === value) {
        // SAFETY: the held proxy was made from `value`, so it has its type.
        return held.proxy as T;
      }

      const node: TrackedNode = {
        root,
        path: [],
        reads: new Map(),
        children: new Map(),
      };

      nodes.push(node);
      recordOwn(node, "type", kindOf(value));
      const proxy = view(value, node);
      roots.set(root, { real: value, proxy });

      // SAFETY: the proxy forwards every operation to `value`, so it has the type of `value`.
      return proxy as T;
    },
  };
}
