/**
 * Renders a hook in a real React root, for behavior the synchronous runtime in
 * `hook-runtime.ts` cannot model: `<Activity>`, Strict Mode and unmounting. No
 * DOM library is installed, so react-dom's client renderer gets the few members
 * it reads from a container, its document and the window. The hook's component
 * renders nothing, so React never creates or moves a node.
 */
import { Activity, StrictMode, act, createElement } from "react";
import { createRoot } from "react-dom/client";

const listeners = {
  addEventListener: (): void => undefined,
  removeEventListener: (): void => undefined,
};

/** React asks whether the active element is an iframe; nothing here is one. */
class NeverAnIframe {
  readonly never = true;
}

function fakeContainer(): Element {
  const document: Record<string, unknown> = {
    nodeType: 9,
    activeElement: null,
    ...listeners,
  };

  const container = {
    nodeType: 1,
    tagName: "DIV",
    nodeName: "DIV",
    namespaceURI: "http://www.w3.org/1999/xhtml",
    ownerDocument: document,
    textContent: "",
    ...listeners,
  };

  // React reads the selection through `ownerDocument.defaultView`.
  document["body"] = container;
  document["documentElement"] = container;
  document["defaultView"] = {
    event: undefined,
    document,
    HTMLIFrameElement: NeverAnIframe,
    ...listeners,
  };

  // SAFETY: react-dom reads only the members above while it renders a tree
  // without host nodes.
  return container as unknown as Element;
}

/** What `act()` and react-dom's event priority read from the global scope. */
function prepareGlobals(container: Element): void {
  // SAFETY: both are test-only globals that React defines the meaning of.
  const scope = globalThis as {
    IS_REACT_ACT_ENVIRONMENT?: boolean;
    window?: unknown;
  };

  scope.IS_REACT_ACT_ENVIRONMENT = true;
  scope.window ??= container.ownerDocument.defaultView;
}

export interface MountedHook<R> {
  /** The hook's result from the latest render. */
  readonly result: R;
  /** Runs `run` and flushes the renders and effects it causes. */
  act(run: () => void | Promise<void>): Promise<void>;
  /** Hides the hook's `<Activity>`: React destroys its effects, keeps its state. */
  hide(): Promise<void>;
  /** Shows the `<Activity>` again. */
  show(): Promise<void>;
  unmount(): Promise<void>;
}

/**
 * Mounts `hook` inside `<Activity mode="visible">`, in `<StrictMode>` when
 * `strict` is set.
 */
export async function mountHook<R>(
  hook: () => R,
  options: { readonly strict?: boolean } = {},
): Promise<MountedHook<R>> {
  const container = fakeContainer();
  prepareGlobals(container);

  const out: { result?: R } = {};

  function Host(): null {
    out.result = hook();

    return null;
  }

  const root = createRoot(container);

  // `act` answers a promise only for a callback that returns one.
  const flushed = (work: () => void): Promise<void> =>
    act(async () => {
      work();
      await Promise.resolve();
    });

  const render = (mode: "visible" | "hidden"): Promise<void> =>
    flushed(() => {
      const tree = createElement(Activity, {
        mode,
        // oxlint-disable-next-line react/no-children-prop -- ActivityProps requires `children`, which createElement's rest arguments do not satisfy in a file without JSX.
        children: createElement(Host),
      });

      root.render(
        options.strict ? createElement(StrictMode, null, tree) : tree,
      );
    });

  await render("visible");

  return {
    get result(): R {
      // The first render above assigned it.
      return out.result!;
    },
    act: (run) =>
      act(async () => {
        await run();
      }),
    hide: () => render("hidden"),
    show: () => render("visible"),
    unmount: () =>
      flushed(() => {
        root.unmount();
      }),
  };
}
