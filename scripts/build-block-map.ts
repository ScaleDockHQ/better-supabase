// Writes `docs/agents/block-map.generated.json`: for every SQL module and block
// manifest, its source files, golden SQL, unit tests, pgTAP files, integration
// tests, docs page and example usage, so `pnpm block:prove <block>` knows what
// proves a block. Every link is derived, none is listed by hand:
//
// - sources: the module's file in `src/sql/modules` and the files it imports
//   there, up to another module's own file, plus the block's `src/blocks` folder;
// - unit tests: the `tests/` mirror of a source, a `tests/sql/modules` or
//   `tests/blocks` file named after a source or folder (the longest name wins),
//   and every test in the block's `tests/blocks` folder;
// - pgTAP and integration tests: the file name (`-` and `_` count the same, the
//   longest block name wins), the `schema.object` names the file references that
//   the block's SQL in `supabase/schemas/_better_supabase` creates, and, for
//   integration tests, the block sources they import and the module names they
//   pass to `renderBlocks([...])` or `.install([...])`.
//
// `--check` fails when the file is stale; `pnpm regen block-map` rewrites it.
import { existsSync, globSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join, normalize, relative } from "node:path";
import { argv, exit } from "node:process";
import * as v from "valibot";

import type { BlockEntry, BlockMap } from "./block-map-data.ts";

import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";
import { BLOCK_CATALOG } from "../packages/better-supabase/src/preset/block-catalog.generated.ts";
import { SQL_MODULES } from "../packages/better-supabase/src/sql/index.ts";
import { BLOCK_MAP_PATH, formatBlockMap, ROOTS } from "./block-map-data.ts";

const ROOT = join(import.meta.dirname, "..");
const LIB = "packages/better-supabase";
const MODULES_DIR = `${LIB}/src/sql/modules`;
const BLOCKS_DIR = `${LIB}/src/blocks`;
const PGTAP_DIR = "supabase/tests/database";
const INSTALLED_DIR = "supabase/schemas/_better_supabase";
const DOCS_DIR = "apps/docs/content/docs/(blocks)/blocks";

const files = (pattern: string, cwd = ROOT): string[] =>
  globSync(pattern, { cwd, exclude: (path) => path.includes("node_modules") })
    .map((file) => file.replaceAll("\\", "/"))
    .toSorted();

const read = (file: string): string => readFileSync(join(ROOT, file), "utf-8");

const sqlName = (name: string): string => name.replaceAll("-", "_");

const stem = (file: string, suffix: RegExp): string =>
  basename(file).replace(suffix, "");

/**
 * The name in `names` that `value` is or starts with (followed by `-` or `_`),
 * the longest one when several are.
 */
function longestPrefix(
  value: string,
  names: readonly string[],
): string | undefined {
  const wanted = sqlName(value);

  return names
    .filter((name) => {
      const candidate = sqlName(name);

      return wanted === candidate || wanted.startsWith(`${candidate}_`);
    })
    .toSorted((a, b) => b.length - a.length)[0];
}

/** Relative `import ... from "./x.ts"` targets of a file, resolved. */
function relativeImports(file: string): string[] {
  const text = read(file);

  return [
    ...text.matchAll(/(?:from|import)\s*\(?\s*"(\.{1,2}\/[^"]+\.(?:ts|tsx))"/g),
  ].flatMap((match) =>
    match[1] === undefined
      ? []
      : [normalize(join(dirname(file), match[1])).replaceAll("\\", "/")],
  );
}

/** Each module's own file: `<name>.ts`, or the file that declares its name. */
function moduleFiles(names: readonly string[]): Map<string, string> {
  const all = files(`${MODULES_DIR}/*.ts`);
  const found = new Map<string, string>();

  for (const name of names) {
    const own = `${MODULES_DIR}/${name}.ts`;

    const file = all.includes(own)
      ? own
      : all.find((each) =>
          new RegExp(`^\\s*name:\\s*"${name}",`, "m").test(read(each)),
        );

    if (file === undefined) {
      throw new Error(`build-block-map: no file declares the ${name} module.`);
    }

    found.set(name, file);
  }

  return found;
}

/**
 * The module's file and the files under `src/sql/modules` it imports, without
 * crossing into another module's own file.
 */
function moduleSources(
  main: string,
  mains: ReadonlySet<string>,
): readonly string[] {
  const seen = new Set([main]);
  const queue = [main];

  for (let file = queue.shift(); file !== undefined; file = queue.shift()) {
    for (const target of relativeImports(file)) {
      if (
        target.startsWith(`${MODULES_DIR}/`) &&
        !seen.has(target) &&
        !mains.has(target) &&
        existsSync(join(ROOT, target))
      ) {
        seen.add(target);
        queue.push(target);
      }
    }
  }

  return [...seen].toSorted();
}

/** Each manifest's folder under `src/blocks`, by manifest name. */
async function manifestFolders(): Promise<Map<string, string>> {
  const folders = new Map<string, string>();

  for (const manifest of files(`${BLOCKS_DIR}/*/manifest.ts`)) {
    const exported = Object.values(
      v.parse(
        v.record(v.string(), v.unknown()),
        await import(join(ROOT, manifest)),
      ),
    );

    for (const block of BLOCK_MANIFESTS.filter((each) =>
      exported.includes(each),
    )) {
      folders.set(block.name, basename(dirname(manifest)));
    }
  }

  return folders;
}

const DEFINITION =
  /create\s+(?:or\s+replace\s+)?(?:function|procedure|table|view|materialized\s+view|type)\s+(?:if\s+not\s+exists\s+)?"?([a-z_][a-z0-9_]*)"?\."?([a-z_][a-z0-9_]*)"?/gi;

/** `schema.object` to the module whose installed SQL creates it. */
function objectOwners(modules: ReadonlySet<string>): Map<string, string> {
  const owners = new Map<string, string>();

  for (const file of files(`${INSTALLED_DIR}/*.sql`)) {
    const text = read(file);
    const module = /@bsb-block ([a-z0-9-]+)@/.exec(text)?.[1];

    if (module === undefined || !modules.has(module)) {
      continue;
    }

    for (const match of text.matchAll(DEFINITION)) {
      const key = `${match[1] ?? ""}.${match[2] ?? ""}`.toLowerCase();

      if (!owners.has(key)) {
        owners.set(key, module);
      }
    }
  }

  return owners;
}

/** The modules whose objects `text` names as `schema.object` or `.rpc("x")`. */
function referencedModules(
  text: string,
  owners: ReadonlyMap<string, string>,
): Set<string> {
  const found = new Set<string>();
  const lower = text.toLowerCase();

  for (const match of lower.matchAll(
    /\b([a-z_][a-z0-9_]*)"?\s*\.\s*"?([a-z_][a-z0-9_]*)\b/g,
  )) {
    const owner = owners.get(`${match[1] ?? ""}.${match[2] ?? ""}`);

    if (owner !== undefined) {
      found.add(owner);
    }
  }

  for (const match of lower.matchAll(/\.rpc\(\s*["'`]([a-z_][a-z0-9_]*)/g)) {
    for (const schema of ["api", "better_supabase", "public"]) {
      const owner = owners.get(`${schema}.${match[1] ?? ""}`);

      if (owner !== undefined) {
        found.add(owner);
      }
    }
  }

  return found;
}

/** Module names in the array literals a test renders or installs. */
function installedModules(
  text: string,
  modules: ReadonlySet<string>,
): Set<string> {
  const found = new Set<string>();

  for (const match of text.matchAll(
    /(?:renderBlocks|\.install)\(\s*\[([^\]]*)\]/g,
  )) {
    for (const name of (match[1] ?? "").matchAll(/"([a-z0-9-]+)"/g)) {
      if (name[1] !== undefined && modules.has(name[1])) {
        found.add(name[1]);
      }
    }
  }

  return found;
}

/** The docs page named after the entry, or the page the catalog links it to. */
function docsPage(
  name: string,
  pages: readonly string[],
  catalogDocs: ReadonlyMap<string, string>,
): string | null {
  const byName = (page: string): string | undefined =>
    pages.find((file) => basename(file) === `${page}.mdx`);

  const url = catalogDocs.get(name);

  const fromUrl = url?.startsWith("/docs/blocks/")
    ? byName(url.slice("/docs/blocks/".length))
    : undefined;

  return byName(name) ?? fromUrl ?? null;
}

/** Module name to the docs page the committed block catalog links it to. */
function catalogDocsUrls(): Map<string, string> {
  return new Map(BLOCK_CATALOG.blocks.map((block) => [block.name, block.docs]));
}

/**
 * Example files that import `better-supabase/blocks/<folder>`, by folder.
 * Generated files (`*.generated.*`, `lib/supabase/`) import every block and are
 * left out.
 */
function exampleUsage(): Map<string, string[]> {
  const usage = new Map<string, string[]>();

  for (const file of files("apps/examples/**/*.{ts,tsx}")) {
    if (/\.generated\.|\/lib\/supabase\/|\/\.next\//.test(file)) {
      continue;
    }

    const text = read(file);

    for (const match of text.matchAll(
      /from\s+"better-supabase\/blocks\/([a-z0-9-]+)(?:\/[^"]*)?"/g,
    )) {
      const folder = match[1] ?? "";
      const list = usage.get(folder) ?? [];

      if (!list.includes(file)) {
        usage.set(folder, [...list, file]);
      }
    }
  }

  return usage;
}

const sorted = (values: Iterable<string>): string[] =>
  [...new Set(values)].toSorted();

export async function buildBlockMap(): Promise<BlockMap> {
  const moduleNames = Object.keys(SQL_MODULES);
  const moduleSet = new Set(moduleNames);
  const mains = moduleFiles(moduleNames);
  const mainSet = new Set(mains.values());
  const folders = await manifestFolders();

  const sourcesOf = new Map(
    moduleNames.map((name) => [
      name,
      moduleSources(mains.get(name) ?? "", mainSet),
    ]),
  );

  const owningBlock = (module: string): string | null =>
    BLOCK_MANIFESTS.find((block) => block.sql.includes(module))?.name ?? null;

  const manifestNames = BLOCK_MANIFESTS.map((block) => block.name);

  const names = sorted([...moduleNames, ...manifestNames]);

  const entryModules = new Map(
    names.map((name) => {
      const manifest = BLOCK_MANIFESTS.find((block) => block.name === name);

      return [name, manifest === undefined ? [name] : [...manifest.sql]];
    }),
  );

  const entrySources = new Map(
    names.map((name) => {
      const folder = folders.get(name);

      return [
        name,
        sorted([
          ...(entryModules.get(name) ?? []).flatMap(
            (module) => sourcesOf.get(module) ?? [],
          ),
          ...(folder === undefined
            ? []
            : files(`${BLOCKS_DIR}/${folder}/**/*.{ts,tsx}`)),
        ]),
      ];
    }),
  );

  const bySource = new Map<string, string[]>();

  for (const [name, sources] of entrySources) {
    for (const source of sources) {
      bySource.set(source, [...(bySource.get(source) ?? []), name]);
    }
  }

  // Unit tests.
  const unit = new Map<string, Set<string>>(names.map((n) => [n, new Set()]));
  let unownedUnit = 0;

  const moduleStems = files(`${MODULES_DIR}/*.ts`).map((file) =>
    stem(file, /\.ts$/),
  );

  const folderNames = [...new Set(folders.values())];

  const entriesOfFolder = (folder: string): string[] =>
    [...folders].filter(([, each]) => each === folder).map(([name]) => name);

  for (const test of files(`${LIB}/tests/**/*.test.{ts,tsx}`)) {
    if (test.endsWith(".integration.test.ts")) {
      continue;
    }

    const owners = new Set<string>();
    const mirror = test.replace(`${LIB}/tests/`, `${LIB}/src/`);

    for (const source of [
      mirror.replace(/\.test\.(ts|tsx)$/, ".$1"),
      mirror.replace(/\.test\.tsx?$/, ".ts"),
    ]) {
      for (const name of bySource.get(source) ?? []) {
        owners.add(name);
      }
    }

    const inModules = `${LIB}/tests/sql/modules/`;

    if (
      test.startsWith(inModules) &&
      !test.slice(inModules.length).includes("/")
    ) {
      const source = longestPrefix(stem(test, /\.test\.tsx?$/), moduleStems);

      for (const name of bySource.get(`${MODULES_DIR}/${source ?? ""}.ts`) ??
        []) {
        owners.add(name);
      }
    }

    const inBlocks = `${LIB}/tests/blocks/`;

    if (test.startsWith(inBlocks)) {
      const rest = test.slice(inBlocks.length);

      const folder = rest.includes("/")
        ? rest.slice(0, rest.indexOf("/"))
        : longestPrefix(stem(rest, /\.test\.tsx?$/), folderNames);

      for (const name of entriesOfFolder(folder ?? "")) {
        owners.add(name);
      }
    }

    if (
      owners.size === 0 &&
      (test.startsWith(inModules) || test.startsWith(inBlocks))
    ) {
      unownedUnit += 1;
    }

    for (const name of owners) {
      unit.get(name)?.add(test);
    }
  }

  // pgTAP and integration tests.
  const owners = objectOwners(moduleSet);

  const entriesOfModules = (modules: Iterable<string>): Set<string> => {
    const wanted = new Set(modules);

    return new Set(
      names.filter((name) =>
        (entryModules.get(name) ?? []).some((module) => wanted.has(module)),
      ),
    );
  };

  // A module that another found module needs or works with is a dependency
  // of the test, not what it proves: a tasks test that emits through the
  // outbox proves tasks. `requires` is followed transitively, `integrates` and
  // `contributes` one step from the module and what it requires, since the
  // optional links form cycles. Two modules that reach each other both stay.
  const required = new Map<string, Set<string>>();

  const requiredBy = (module: string): Set<string> => {
    const known = required.get(module);

    if (known !== undefined) {
      return known;
    }

    const found = new Set<string>();
    required.set(module, found);

    for (const next of SQL_MODULES[module]?.requires ?? []) {
      if (next !== module) {
        found.add(next);

        for (const deeper of requiredBy(next)) {
          found.add(deeper);
        }
      }
    }

    return found;
  };

  const reachOf = (module: string): Set<string> => {
    const found = new Set(requiredBy(module));

    for (const each of [module, ...requiredBy(module)]) {
      const spec = SQL_MODULES[each];

      for (const next of [
        ...(spec?.integrates ?? []),
        ...Object.keys(spec?.contributes ?? {}),
      ]) {
        found.add(next);
      }
    }

    found.delete(module);

    return found;
  };

  const leaves = (modules: ReadonlySet<string>): Set<string> =>
    new Set(
      [...modules].filter(
        (module) =>
          ![...modules].some(
            (other) =>
              other !== module &&
              reachOf(other).has(module) &&
              !reachOf(module).has(other),
          ),
      ),
    );

  /**
   * Links each test to the entry its name starts with, the entries whose
   * sources it imports, and the leaf modules among those it references or
   * installs (with the named entry's modules counted as found).
   */
  const linkTests = (
    tests: readonly string[],
    suffix: RegExp,
    installs: (text: string) => Iterable<string>,
  ) => {
    const linked = new Map<string, Set<string>>(
      names.map((n) => [n, new Set()]),
    );

    let unowned = 0;

    for (const test of tests) {
      const text = read(test);
      const byName = longestPrefix(stem(test, suffix), names);

      const named =
        byName === undefined ? [] : (entryModules.get(byName) ?? []);

      const modules = leaves(
        new Set([
          ...named,
          ...referencedModules(text, owners),
          ...installs(text),
        ]),
      );

      const found = new Set([
        ...(byName === undefined ? [] : [byName]),
        ...relativeImports(test).flatMap(
          (target) => bySource.get(target) ?? [],
        ),
        ...entriesOfModules(
          [...modules].filter((module) => !named.includes(module)),
        ),
      ]);

      if (found.size === 0) {
        unowned += 1;
      }

      for (const name of found) {
        linked.get(name)?.add(test);
      }
    }

    return { linked, unowned };
  };

  const pgtap = linkTests(
    files(`${PGTAP_DIR}/*.test.sql`),
    /\.test\.sql$/,
    () => [],
  );

  const integration = linkTests(
    files(`${LIB}/tests/**/*.integration.test.ts`),
    /\.integration\.test\.ts$/,
    (text) => installedModules(text, moduleSet),
  );

  const pages = files(`${DOCS_DIR}/**/*.mdx`);
  const catalogDocs = catalogDocsUrls();
  const examples = exampleUsage();

  const under = (root: string, paths: Iterable<string>): string[] =>
    sorted([...paths].map((path) => path.slice(root.length)));

  const blocks = names.map((name): BlockEntry => {
    const modules = entryModules.get(name) ?? [];
    const folder = folders.get(name);
    const docs = docsPage(name, pages, catalogDocs);

    return {
      name,
      block: folders.has(name) ? null : owningBlock(name),
      modules,
      sources: under(ROOTS.sources, [
        ...modules.flatMap((module) => sourcesOf.get(module) ?? []),
        ...(folder === undefined ? [] : [`${BLOCKS_DIR}/${folder}/`]),
      ]),
      golden: under(
        ROOTS.golden,
        modules
          .map((module) => `${LIB}/tests/sql/__golden__/${module}.sql`)
          .filter((file) => existsSync(join(ROOT, file))),
      ),
      unit: under(ROOTS.unit, unit.get(name) ?? []),
      pgtap: under(ROOTS.pgtap, pgtap.linked.get(name) ?? []),
      integration: under(ROOTS.integration, integration.linked.get(name) ?? []),
      docs: docs === null ? null : docs.slice(ROOTS.docs.length),
      examples: under(
        ROOTS.examples,
        folder === undefined ? [] : (examples.get(folder) ?? []),
      ),
    };
  });

  const count = (test: (entry: BlockEntry) => boolean): number =>
    blocks.filter(test).length;

  return {
    roots: ROOTS,
    about:
      "Written by `pnpm regen block-map` (scripts/build-block-map.ts); do not edit. `pnpm block:prove <name>` runs an entry's unit, golden, pgTAP and integration tests. An empty pgtap or integration list means the block has none.",
    counts: {
      entries: blocks.length,
      withGolden: count((entry) => entry.golden.length > 0),
      withPgtap: count((entry) => entry.pgtap.length > 0),
      withoutPgtap: count((entry) => entry.pgtap.length === 0),
      withIntegration: count((entry) => entry.integration.length > 0),
      withoutIntegration: count((entry) => entry.integration.length === 0),
      unownedUnit,
      unownedPgtap: pgtap.unowned,
      unownedIntegration: integration.unowned,
    },
    blocks,
  };
}

if (import.meta.main) {
  const text = formatBlockMap(await buildBlockMap());
  const file = join(ROOT, BLOCK_MAP_PATH);

  if (argv.includes("--check")) {
    if (!existsSync(file) || readFileSync(file, "utf-8") !== text) {
      console.error(
        `build-block-map: ${relative(ROOT, file)} is stale; run \`pnpm regen block-map\`.`,
      );
      exit(1);
    }
  } else if (!existsSync(file) || readFileSync(file, "utf-8") !== text) {
    writeFileSync(file, text);
  }
}
