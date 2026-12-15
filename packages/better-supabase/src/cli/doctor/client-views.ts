/**
 * Result views of the database client. `withBetterResult(db, { Result, mapError
 * })` from `better-supabase/better-result` returns a view whose repositories
 * and `$` methods are the client's own, so `rdb.customers.list()` makes the
 * same request as `db.customers.list()`. The source rules that match a receiver
 * by its name read a call through a view as a call on the client it wraps, and
 * key the finding by that client, so moving reads behind a view keeps their
 * baseline entries.
 */
import type { Node } from "oxc-parser";

import { walk } from "oxc-walker";

import type { TextFile } from "./rules.ts";
import type { CallSite, SourceModel } from "./source-scan.ts";

import { bindingNames, sourceModel, unwrap } from "./source-scan.ts";

/** The module that exports the view factory, and the factory's name. */
const VIEW_MODULE = "better-supabase/better-result";
const VIEW_FACTORY = "withBetterResult";

/** A client expression as written: `db`, `ctx.db`, `this.db`, `bsb.db()`. */
const CLIENT_TEXT = /^[A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*(?:\(\))?$/;

/** A variable bound to a view, where the binding is in scope. */
export interface ClientView {
  /** The variable: `rdb`. */
  readonly name: string;
  /** The client it wraps, as written: `db`. */
  readonly client: string;
  readonly from: number;
  readonly to: number;
}

/** A call, with the view it was made through when it was made through one. */
export interface ViewCall extends CallSite {
  readonly view?: ClientView;
}

/** A source model whose calls through a view read as calls on the client. */
export type ViewModel = SourceModel & { readonly calls: readonly ViewCall[] };

/**
 * The callee paths in `model` that call the view factory itself: its local name
 * from a named import, or `ns.withBetterResult` from a namespace import.
 */
function factoryPaths(model: SourceModel): Set<string> {
  const paths = new Set<string>();

  for (const statement of model.program.body) {
    if (
      statement.type !== "ImportDeclaration" ||
      statement.source.value !== VIEW_MODULE
    ) {
      continue;
    }

    for (const specifier of statement.specifiers) {
      if (
        specifier.type === "ImportSpecifier" &&
        specifier.imported.type === "Identifier" &&
        specifier.imported.name === VIEW_FACTORY
      ) {
        paths.add(specifier.local.name);
      }

      if (specifier.type === "ImportNamespaceSpecifier") {
        paths.add(`${specifier.local.name}.${VIEW_FACTORY}`);
      }
    }
  }

  return paths;
}

/** The callee of `call` as a path of names, such as `br.withBetterResult`. */
function calleePath(call: Node): string | undefined {
  const callee = unwrap(call);

  if (callee.type === "Identifier") {
    return callee.name;
  }

  if (
    callee.type === "MemberExpression" &&
    !callee.computed &&
    callee.property.type === "Identifier"
  ) {
    const object = calleePath(callee.object);

    return object === undefined
      ? undefined
      : `${object}.${callee.property.name}`;
  }

  return undefined;
}

const isFunction = (node: Node): boolean =>
  node.type === "FunctionDeclaration" ||
  node.type === "FunctionExpression" ||
  node.type === "ArrowFunctionExpression";

/** The name a function is declared under: its own, or its variable's. */
function declaredName(fn: Node, parent: Node | undefined): string | undefined {
  if (
    (fn.type === "FunctionDeclaration" || fn.type === "FunctionExpression") &&
    fn.id
  ) {
    return fn.id.name;
  }

  return parent?.type === "VariableDeclarator" &&
    parent.init === fn &&
    parent.id.type === "Identifier"
    ? parent.id.name
    : undefined;
}

/**
 * Functions in `model` that return a view of their first parameter: they pass
 * that parameter as the first argument of a call to the factory or to a known
 * wrapper, as `withDomainResult(db, mapError)` passes `db` to
 * `withBetterResult`. A helper inside one that takes no client, such as a lazy
 * `resolve()`, is not a wrapper.
 */
function wrappersIn(model: SourceModel, makers: ReadonlySet<string>): string[] {
  const found: string[] = [];
  const stack: Node[] = [];

  walk(model.program, {
    enter(node) {
      stack.push(node);

      if (node.type !== "CallExpression") {
        return;
      }

      const path = calleePath(node.callee);
      const [argument] = node.arguments;
      const client = argument === undefined ? undefined : unwrap(argument);

      if (
        path === undefined ||
        !makers.has(path) ||
        client?.type !== "Identifier"
      ) {
        return;
      }

      for (let index = stack.length - 2; index >= 0; index -= 1) {
        const fn = stack[index]!;

        if (!isFunction(fn) || !("params" in fn)) {
          continue;
        }

        const [first] = fn.params;

        if (bindingNames(first).at(0) !== client.name) {
          continue;
        }

        const name = declaredName(fn, stack[index - 1]);

        if (name !== undefined) {
          found.push(name);
        }

        break;
      }
    },
    leave() {
      stack.pop();
    },
  });

  return found;
}

/** The starts of the declarators of the module's own top-level variables. */
function topLevelDeclarators(model: SourceModel): Set<number> {
  const starts = new Set<number>();

  for (const statement of model.program.body) {
    const declaration =
      statement.type === "ExportNamedDeclaration"
        ? statement.declaration
        : statement;

    if (declaration?.type === "VariableDeclaration") {
      for (const declarator of declaration.declarations) {
        starts.add(declarator.start);
      }
    }
  }

  return starts;
}

/** The views a project defines for its other files to use. */
export interface ProjectViews {
  /**
   * Names of functions that return a view of the client they are given. A call
   * to one of these names in any file reads as a view, as the factory does.
   */
  readonly wrappers: ReadonlySet<string>;
  /**
   * Module-level views, such as `export const rdb = withBetterResult(db,
   * toResult)`, by name, with the client each wraps. A file that imports one of
   * these names reads it as the view.
   */
  readonly modules: ReadonlyMap<string, string>;
  /** Whether `text` may use a view: it binds one or names a module-level one. */
  readonly usedIn: (text: string) => boolean;
}

/** The project views of `wrappers` and `modules`. */
function viewsOf(
  wrappers: ReadonlySet<string>,
  modules: ReadonlyMap<string, string>,
): ProjectViews {
  return {
    wrappers,
    modules,
    usedIn: (text) =>
      mayHoldViews(text, wrappers) ||
      [...modules.keys()].some((name) => text.includes(name)),
  };
}

const NO_VIEWS: ProjectViews = viewsOf(new Set(), new Map());

const projectCache = new WeakMap<readonly TextFile[], ProjectViews>();

/**
 * The wrappers and module-level views across `sources`, followed through
 * wrappers of wrappers.
 */
export function projectViews(sources: readonly TextFile[]): ProjectViews {
  const cached = projectCache.get(sources);

  if (cached) {
    return cached;
  }

  const wrappers = new Set<string>();
  const models = new Map<TextFile, SourceModel>();

  const modelOf = (file: TextFile): SourceModel => {
    let model = models.get(file);

    if (!model) {
      model = sourceModel(file.text);
      models.set(file, model);
    }

    return model;
  };

  let grew = true;

  while (grew) {
    grew = false;

    for (const file of sources) {
      if (!mayHoldViews(file.text, wrappers)) {
        continue;
      }

      const model = modelOf(file);
      const makers = new Set([...factoryPaths(model), ...wrappers]);

      for (const name of wrappersIn(model, makers)) {
        if (!wrappers.has(name)) {
          wrappers.add(name);
          grew = true;
        }
      }
    }
  }

  const modules = new Map<string, string>();

  for (const model of models.values()) {
    const tops = topLevelDeclarators(model);

    for (const view of localViews(model, wrappers)) {
      if (tops.has(view.from)) {
        modules.set(view.name, view.client);
      }
    }
  }

  const found =
    wrappers.size === 0 && modules.size === 0
      ? NO_VIEWS
      : viewsOf(wrappers, modules);

  projectCache.set(sources, found);

  return found;
}

/** Whether `text` may bind a view: it names the factory or a wrapper. */
function mayHoldViews(text: string, wrappers: ReadonlySet<string>): boolean {
  return (
    text.includes(VIEW_FACTORY) ||
    [...wrappers].some((name) => text.includes(name))
  );
}

/**
 * The views `model` imports by name from the module-level views of the project,
 * in scope in the whole file.
 */
function importedViews(
  model: SourceModel,
  project: ProjectViews,
): ClientView[] {
  const views: ClientView[] = [];

  for (const statement of model.program.body) {
    if (statement.type !== "ImportDeclaration") {
      continue;
    }

    for (const specifier of statement.specifiers) {
      const client =
        specifier.type === "ImportSpecifier" &&
        specifier.imported.type === "Identifier"
          ? project.modules.get(specifier.imported.name)
          : undefined;

      if (client !== undefined) {
        views.push({
          name: specifier.local.name,
          client,
          from: 0,
          to: model.text.length,
        });
      }
    }
  }

  return views;
}

/**
 * The variables in `model` bound to a view, such as `const rdb =
 * withBetterResult(db, ...)`, `const rdb = withDomainResult(db, mapError)` or
 * an imported module-level `rdb`, each with the client it wraps. A view of a
 * view wraps the first client.
 */
export function clientViews(
  model: SourceModel,
  project: ProjectViews,
): ClientView[] {
  if (!project.usedIn(model.text)) {
    return [];
  }

  return localViews(model, project.wrappers, importedViews(model, project));
}

/** The views `model` binds itself, after the `outer` ones it imports. */
function localViews(
  model: SourceModel,
  wrappers: ReadonlySet<string>,
  outer: readonly ClientView[] = [],
): ClientView[] {
  const makers = new Set([...factoryPaths(model), ...wrappers]);
  const views: ClientView[] = [...outer];

  if (!mayHoldViews(model.text, wrappers)) {
    return views;
  }

  for (const declaration of model.declarations) {
    const init = unwrap(declaration.init);

    if (
      declaration.pattern.type !== "Identifier" ||
      init.type !== "CallExpression"
    ) {
      continue;
    }

    const path = calleePath(init.callee);
    const [argument] = init.arguments;

    if (path === undefined || !makers.has(path) || argument === undefined) {
      continue;
    }

    const written = model.text
      .slice(argument.start, argument.end)
      .replaceAll(/\s+/g, "");

    if (!CLIENT_TEXT.test(written)) {
      continue;
    }

    const outer = viewAt(views, written, declaration.start);

    views.push({
      name: declaration.pattern.name,
      client: outer === undefined ? written : outer.client,
      from: declaration.start,
      to: declaration.scopeEnd,
    });
  }

  return views;
}

/** The view bound to `name` at `offset`, the innermost when several are. */
function viewAt(
  views: readonly ClientView[],
  name: string,
  offset: number,
): ClientView | undefined {
  return views.findLast(
    (view) => view.name === name && offset >= view.from && offset < view.to,
  );
}

/**
 * `model.calls`, with each call made through a view rewritten to the client:
 * `rdb.customers.list` reads `db.customers.list`, and the offsets of its names
 * keep pointing at the source as written.
 */
export function throughViews(
  calls: readonly CallSite[],
  views: readonly ClientView[],
): ViewCall[] {
  if (views.length === 0) {
    return [...calls];
  }

  return calls.map((call): ViewCall => {
    const { path } = call;
    const head = path === undefined ? undefined : /^[\w$]+/.exec(path)?.[0];

    const view =
      head === undefined || path?.[head.length] !== "."
        ? undefined
        : viewAt(views, head, call.start);

    if (path === undefined || view === undefined) {
      return call;
    }

    const shift = view.client.length - view.name.length;
    const names = new Map<number, number>();

    for (const [index, offset] of call.names) {
      names.set(index === 0 ? 0 : index + shift, offset);
    }

    return {
      ...call,
      path: view.client + path.slice(view.name.length),
      names,
      view,
    };
  });
}

/**
 * `written` with the view's name swapped for its client, when it starts with
 * it. A finding's target uses it, so `rdb.customers.list` keeps the target
 * `db.customers.list` had before the call moved behind the view.
 */
export function asClient(
  written: string,
  view: ClientView | undefined,
): string {
  return view !== undefined &&
    written.startsWith(view.name) &&
    written[view.name.length] === "."
    ? view.client + written.slice(view.name.length)
    : written;
}

/**
 * `text`, which starts at `offset`, with a leading view swapped for its client:
 * `await rdb.customers.list()` reads `await db.customers.list()`.
 */
export function viewedText(
  views: readonly ClientView[],
  text: string,
  offset: number,
): string {
  const match = /^(\s*(?:await\s+)?)([\w$]+)\./.exec(text);
  const view = match === null ? undefined : viewAt(views, match[2]!, offset);

  return match === null || view === undefined
    ? text
    : match[1]! + view.client + text.slice(match[1]!.length + view.name.length);
}

/**
 * `model` with its calls read through the views it binds or imports. `client`
 * is the pattern of a client name; a view whose client does not end in one,
 * such as `withBetterResult(raw, ...)`, still wraps the client, so its calls
 * read as `db` calls.
 */
export function viewModel(
  model: SourceModel,
  project: ProjectViews,
  client: string,
): ViewModel {
  const named = new RegExp(`${client}$`);

  const views = clientViews(model, project).map((view) =>
    named.test(view.client) ? view : { ...view, client: "db" },
  );

  return { ...model, calls: throughViews(model.calls, views) };
}
