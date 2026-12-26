import { existsSync, mkdirSync } from "node:fs";
import { readdir, readFile, stat, writeFile } from "node:fs/promises";
import { basename, join, relative, resolve } from "node:path";
import { runInNewContext } from "node:vm";
import { brotliCompressSync, constants, gzipSync } from "node:zlib";
import { describe, expect, it } from "vitest";

const APP = resolve(import.meta.dirname, "../../apps/examples/nextjs");
const NEXT = join(APP, ".next");
const BASELINE = resolve(import.meta.dirname, "baseline.json");
const SERVER_BASELINE = resolve(import.meta.dirname, "server-baseline.json");
const PAYLOAD_BASELINE = resolve(import.meta.dirname, "payload-baseline.json");

/**
 * The three sizes a visitor pays for: minified, gzip and brotli (Vercel serves
 * brotli).
 */
interface Size {
  readonly raw: number;
  readonly gzip: number;
  readonly brotli: number;
}

type Baseline = Record<string, Size>;

interface BuildManifest {
  readonly rootMainFiles: readonly string[];
  readonly polyfillFiles: readonly string[];
}

interface ClientManifest {
  readonly entryJSFiles: Readonly<Record<string, readonly string[]>>;
}

/** The global a client reference manifest file writes its route to. */
interface ManifestGlobal {
  __RSC_MANIFEST?: Record<string, ClientManifest>;
}

/**
 * The key of the nomodule polyfill bundle. Until 0.58 it was added to every
 * route (113 KB raw, 35 KB brotli each), so each route's baseline before the
 * change read 112594 raw bytes higher.
 */
const NOMODULE = "(nomodule polyfill)";

/** Entries every route carries that do not belong to the route's own tree. */
const SHARED_ENTRIES = /\/(?:not-found|global-error)$/;

const MANIFEST_FILE = "page_client-reference-manifest.js";

async function files(dir: string): Promise<string[]> {
  const found: string[] = [];

  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name);

    if (entry.isDirectory()) {
      found.push(...(await files(path)));
    } else {
      found.push(path);
    }
  }

  return found;
}

/**
 * The route's own manifest. Next.js 16.4 wrote it as one JSON literal assigned
 * to `globalThis.__RSC_MANIFEST[route]`; 16.5 writes a small program that
 * builds the object from a table of chunk paths. Running the file in an empty
 * context reads both forms.
 */
async function clientManifest(
  file: string,
): Promise<{ route: string; manifest: ClientManifest }> {
  const sandbox: ManifestGlobal = {};

  runInNewContext(await readFile(file, "utf-8"), sandbox, { filename: file });

  const [entry] = Object.entries(sandbox.__RSC_MANIFEST ?? {});

  if (!entry) {
    throw new Error(`${file} has no __RSC_MANIFEST entry`);
  }

  // An object made in another context has that context's prototypes, so copy
  // it into this one before the tests compare it.
  return { route: entry[0], manifest: structuredClone(entry[1]) };
}

/** Chunks are shared across routes, so each one is compressed once. */
const chunkSizes = new Map<string, Promise<Size>>();

function chunkSize(chunk: string): Promise<Size> {
  let size = chunkSizes.get(chunk);

  if (size === undefined) {
    size = readFile(join(NEXT, chunk)).then((bytes) => ({
      raw: bytes.length,
      gzip: gzipSync(bytes, { level: 9 }).length,
      brotli: brotliCompressSync(bytes, {
        params: { [constants.BROTLI_PARAM_QUALITY]: 11 },
      }).length,
    }));

    chunkSizes.set(chunk, size);
  }

  return size;
}

async function measure(chunks: ReadonlySet<string>): Promise<Size> {
  const sizes = await Promise.all([...chunks].map(chunkSize));

  return {
    raw: sum(sizes, "raw"),
    gzip: sum(sizes, "gzip"),
    brotli: sum(sizes, "brotli"),
  };
}

function sum(sizes: readonly Size[], key: keyof Size): number {
  return sizes.reduce((total, size) => total + size[key], 0);
}

/** The chunks a route loads first: the root chunks and its own tree's. */
async function routeChunks(): Promise<Map<string, Set<string>>> {
  const build = JSON.parse(
    await readFile(join(NEXT, "build-manifest.json"), "utf-8"),
  ) as BuildManifest;

  // `polyfillFiles` is the nomodule bundle: modern browsers never fetch it, so
  // it is measured on its own (`NOMODULE`) and not charged to every route.
  const shared = [...build.rootMainFiles];
  const routes = new Map<string, Set<string>>();

  const manifests = (await files(join(NEXT, "server/app")))
    .filter((file) => file.endsWith(MANIFEST_FILE))
    .toSorted();

  for (const file of manifests) {
    const { route, manifest } = await clientManifest(file);
    const chunks = new Set(shared);

    for (const [entry, list] of Object.entries(manifest.entryJSFiles)) {
      if (!SHARED_ENTRIES.test(entry)) {
        for (const chunk of list) {
          chunks.add(chunk);
        }
      }
    }

    routes.set(route, chunks);
  }

  return routes;
}

/**
 * First Load JS per route: the root chunks every page loads, plus the chunks of
 * the layouts and the page the route renders.
 */
async function firstLoad(): Promise<Baseline> {
  const result: Baseline = {};

  for (const [route, chunks] of await routeChunks()) {
    result[route] = await measure(chunks);
  }

  const build = JSON.parse(
    await readFile(join(NEXT, "build-manifest.json"), "utf-8"),
  ) as BuildManifest;

  result[NOMODULE] = await measure(new Set(build.polyfillFiles));

  return result;
}

/** The text of every chunk a route loads first, joined. */
async function routeSource(chunks: ReadonlySet<string>): Promise<string> {
  const texts = await Promise.all(
    [...chunks].map((chunk) => readFile(join(NEXT, chunk), "utf-8")),
  );

  return texts.join("\n");
}

/** Entry files of the server's route modules: pages and route handlers. */
const SERVER_ENTRY = /\/(?:page|route)\.js$/;

const SERVER_CHUNK = /R\.c\("([^"]+)"\)/g;

/** The key of the proxy entry in the server baseline. */
const PROXY = "(proxy)";

/**
 * The server chunks each page and route handler loads when it starts, summed.
 * `page.js` lists them as `R.c("server/chunks/...")` before it evaluates the
 * route's module, so a route pays for what it imports (ADR 0450).
 */
async function serverRoutes(): Promise<ServerBaseline> {
  const root = join(NEXT, "server/app");
  const result: ServerBaseline = {};

  const entries = (await files(root))
    .filter((file) => SERVER_ENTRY.test(file))
    .toSorted();

  for (const entry of entries) {
    const source = await readFile(entry, "utf-8");

    const chunks = new Set(
      [...source.matchAll(SERVER_CHUNK)].flatMap((match) =>
        match[1] === undefined ? [] : [match[1]],
      ),
    );

    // `server/app/<route>/page.js` is the route `<route>/page`.
    const route = relative(root, entry).replace(/\.js$/, "");

    // A chunk is read relative to `.next`, like the client's.
    result[`/${route}`] = await serverSize(chunks);
  }

  // The proxy is its own entry (`server/middleware.js`); it must stay on the
  // session runtime (ADR 0635).
  const proxy = join(NEXT, "server/middleware.js");

  if (existsSync(proxy)) {
    const source = await readFile(proxy, "utf-8");

    result[PROXY] = await serverSize(
      new Set(
        [...source.matchAll(SERVER_CHUNK)].flatMap((match) =>
          match[1] === undefined ? [] : [match[1]],
        ),
      ),
    );
  }

  return result;
}

const SIZES = ["raw", "gzip", "brotli"] as const;

/**
 * Chunk file names carry a content hash that lands inside the compressed bytes,
 * so an unchanged root chunk compresses to a few bytes more or less between two
 * builds (raw stays identical). Compressed sizes may move by this much; raw
 * bytes never.
 */
const COMPRESSION_SLACK = 0.0025;

/**
 * Moving a module between chunks changes the chunk registration code each chunk
 * carries, so a route can move by a few dozen raw bytes when an unrelated
 * module changes chunks (+82 bytes on `/people/time` with no module added to
 * it). A module that lands in a route is far larger than this.
 */
const RAW_SLACK = 128;

/**
 * A server chunk set also moves between machines: the first CI run of the
 * combined branch measured 231 raw bytes more than the local build on the 51
 * routes that share the workflow chunks, with no source change between them
 * (0.005 percent of the smallest of these routes). A module that lands in a
 * server route is far larger than this.
 */
const SERVER_RAW_SLACK = 512;

/**
 * A server chunk is read from disk, never sent compressed, so only its raw
 * bytes are held. Its compressed sizes moved by up to 0.25 percent between CI
 * runs with identical raw sizes (eight routes failed the 0.78.0 release), while
 * any module that lands in a route adds raw bytes far past the slack.
 */
type ServerBaseline = Record<string, { readonly raw: number }>;

async function serverSize(
  chunks: ReadonlySet<string>,
): Promise<{ raw: number }> {
  const sizes = await Promise.all(
    [...chunks].map(async (chunk) => (await stat(join(NEXT, chunk))).size),
  );

  return { raw: sizes.reduce((total, size) => total + size, 0) };
}

/** The routes whose raw server bytes grew past the slack. */
function serverGrowth(
  current: ServerBaseline,
  baseline: ServerBaseline,
): string[] {
  return Object.entries(current).flatMap(([route, { raw }]) => {
    const allowed = (baseline[route]?.raw ?? 0) + SERVER_RAW_SLACK;

    return raw > allowed ? [`${route} raw: ${allowed} -> ${raw}`] : [];
  });
}

function slack(key: keyof Size, allowed: number): number {
  return key === "raw" ? RAW_SLACK : Math.ceil(allowed * COMPRESSION_SLACK);
}

/**
 * Keeps the committed number unless the measurement fell by more than the
 * slack.
 */
function keptCeiling(before: number, now: number, room: number): number {
  if (now < before - room) {
    return now;
  }

  return before;
}

/**
 * `NEXT_BUILD_UPDATE=1` lowers numbers and adds routes on this machine.
 * `NEXT_BUILD_UPDATE=ci` is for CI only: it also raises the numbers that grew
 * past their slack and writes the files to `NEXT_BUILD_OUT`, which the job
 * uploads as the `next-build-baselines` artifact. `pnpm regen next-build`
 * downloads that artifact, so no number is ever typed by hand or measured on a
 * machine other than CI's (ADR 1290).
 */
const MODE = process.env["NEXT_BUILD_UPDATE"] ?? "";
const UPDATE = MODE !== "";
const RAISE = MODE === "ci";
const OUT = process.env["NEXT_BUILD_OUT"];

/** What every failure that needs a new number tells the agent to run. */
const REGEN =
  "Do not edit the file or measure it here: build sizes differ between machines. Push, wait for CI (`pnpm ci:wait`), then run `pnpm regen next-build`, which downloads the numbers CI measured, and put the cause in the commit message.";

/** Where an update writes `file`: beside the committed one, or in `OUT` on CI. */
function target(file: string): string {
  if (!RAISE) {
    return file;
  }

  if (OUT === undefined || process.env["CI"] === undefined) {
    throw new Error(
      "NEXT_BUILD_UPDATE=ci runs on CI only and needs NEXT_BUILD_OUT, the folder the job uploads",
    );
  }

  mkdirSync(OUT, { recursive: true });

  return join(OUT, basename(file));
}

/**
 * The number an update writes. A measurement inside the slack keeps the
 * committed number, one that fell past it lowers the number, and one that grew
 * past it raises the number only when `raise` is set, which is the CI mode.
 */
function updatedCeiling(
  before: number,
  now: number,
  room: number,
  raise: boolean,
): number {
  if (now > before + room) {
    return raise ? now : before;
  }

  return keptCeiling(before, now, room);
}

async function readBaseline(file = BASELINE): Promise<Baseline> {
  // SAFETY: the file is written by the update below.
  return JSON.parse(await readFile(file, "utf-8")) as Baseline;
}

function sizeOf(sizes: Baseline, route: string): Size {
  const size = sizes[route];

  if (size === undefined) {
    throw new Error(`no size for ${route}`);
  }

  return size;
}

describe("the Next.js example's first-load JavaScript", () => {
  it("has a build to measure", () => {
    expect(
      existsSync(join(NEXT, "build-manifest.json")),
      `${relative(process.cwd(), NEXT)} is missing; run \`pnpm --filter @better-supabase/example-nextjs build\``,
    ).toBe(true);
  });

  it.skipIf(UPDATE)(
    "never grows past the baseline of any route",
    async () => {
      const current = await firstLoad();
      const baseline = await readBaseline();

      expect(
        Object.keys(current).filter((route) => !(route in baseline)),
        `a new route needs a baseline. ${REGEN}`,
      ).toEqual([]);

      expect(
        Object.keys(baseline).filter((route) => !(route in current)),
        `a removed route leaves the baseline. ${REGEN}`,
      ).toEqual([]);

      const grown = Object.entries(current).flatMap(([route, size]) =>
        SIZES.flatMap((key) => {
          const base = sizeOf(baseline, route)[key];
          const allowed = base + slack(key, base);

          return size[key] > allowed
            ? [`${route} ${key}: ${allowed} -> ${size[key]}`]
            : [];
        }),
      );

      expect(grown, `First Load JS grew. ${REGEN}`).toEqual([]);
    },
    120_000,
  );

  // The update lowers a number or adds a route. It raises one only in the CI mode.
  it.runIf(UPDATE)(
    "lowers the baseline",
    async () => {
      const current = await firstLoad();
      const previous = existsSync(BASELINE) ? await readBaseline() : {};
      const next: Baseline = {};
      const grown: string[] = [];

      for (const route of Object.keys(current).toSorted()) {
        const now = sizeOf(current, route);
        const before = previous[route];

        if (before === undefined) {
          next[route] = now;
          continue;
        }

        const kept = { ...before };

        for (const size of SIZES) {
          kept[size] = updatedCeiling(
            before[size],
            now[size],
            slack(size, before[size]),
            RAISE,
          );

          if (!RAISE && now[size] > before[size] + slack(size, before[size])) {
            grown.push(`${route} ${size}: ${before[size]} -> ${now[size]}`);
          }
        }

        next[route] = kept;
      }

      await writeFile(target(BASELINE), `${JSON.stringify(next, null, 2)}\n`);

      expect(grown, `a local update never raises a number. ${REGEN}`).toEqual(
        [],
      );
    },
    120_000,
  );

  // The browser client has no table registry (ADR 0262): a page carries the
  // table modules it imports, and the server's schema never reaches a route.
  it.skipIf(UPDATE)(
    "ships only the tables a page imports",
    async () => {
      const routes = await routeChunks();
      const sources = new Map<string, string>();

      for (const [route, chunks] of routes) {
        sources.set(route, await routeSource(chunks));
      }

      const customers = sources.get("/[locale]/(app)/customers/page");

      // The page defines its list over `customersTable` and nothing else.
      expect(customers, "the customers route").toBeDefined();
      expect(customers).toContain('key:"customers"');

      for (const other of ["clientNotes", "changeRequests", "savedViews"]) {
        expect(customers, `the customers route has ${other}`).not.toContain(
          `key:"${other}"`,
        );
      }

      // `generated-schema.ts` lists every table; only the server imports it.
      const leaks = [...sources]
        .filter(([, source]) => source.includes("tables:{changeRequests:"))
        .map(([route]) => route);

      expect(leaks, "routes that load the server's schema").toEqual([]);
    },
    120_000,
  );

  // Block config slices are exports of `blocks/slices.ts`: a route ships the
  // slices of the instances its client imports (`client.ts`, the records it
  // renders), never the composed `blockConfig` of the server.
  it.skipIf(UPDATE)(
    "ships only the block slices a page imports",
    async () => {
      const routes = await routeChunks();

      const count = async (route: string): Promise<number> =>
        (
          (await routeSource(routes.get(route) ?? new Set())).match(
            /schema:"better_supabase"/g,
          ) ?? []
        ).length;

      // The example installs more than 100 instances; the browser client wires
      // 22, and only the routes under `(app)` load it (ADR 0480).
      const slices = await count("/[locale]/(app)/customers/page");

      expect(slices, "slices on the customers route").toBeGreaterThan(0);
      expect(slices, "slices on the customers route").toBeLessThanOrEqual(30);
      expect(await count("/[locale]/(auth)/login/page")).toBe(0);

      for (const [route, chunks] of routes) {
        const source = await routeSource(chunks);

        // `ai-chat` has a list topic no client file reads.
        expect(source, `${route} has the ai-chat slice`).not.toContain(
          'listTopic:"ai-chats"',
        );
      }
    },
    120_000,
  );

  // Only the `(app)` layout, the OAuth consent page and the islands page render
  // `DataProviders`. The sign-in routes load the browser client on submit, so
  // they ship none of the data engine (ADR 0480).
  it.skipIf(UPDATE)(
    "keeps the data engine out of the sign-in routes",
    async () => {
      const routes = await routeChunks();

      const markers = [
        "GoTrueClient",
        "RealtimeClient",
        "Missing queryFn",
        'key:"customers"',
      ];

      for (const route of [
        "/[locale]/(auth)/login/page",
        "/[locale]/(auth)/signup/page",
        "/[locale]/(auth)/forgot-password/page",
        "/[locale]/(auth)/reset-password/page",
        "/[locale]/(auth)/mfa/page",
      ]) {
        const source = await routeSource(routes.get(route) ?? new Set());

        expect(source.length, `${route} has chunks`).toBeGreaterThan(0);

        for (const marker of markers) {
          expect(source, `${route} loads ${marker}`).not.toContain(marker);
        }
      }

      // The app routes still carry the engine, so the markers prove something.
      const customers = await routeSource(
        routes.get("/[locale]/(app)/customers/page") ?? new Set(),
      );

      expect(customers).toContain("GoTrueClient");
    },
    120_000,
  );

  // `better-supabase/storage/client` (ADR 0484) carries paths, limits and
  // `connect`. `defineBucket` from `better-supabase/storage` also writes the
  // bucket's SQL and policies, which no route needs in the browser.
  it.skipIf(UPDATE)(
    "keeps the storage SQL and policy code out of every route",
    async () => {
      const routes = await routeChunks();

      const markers = [
        "insert into storage.buckets",
        "on storage.objects",
        "storage.allow_any_operation",
        "[storage.buckets.",
      ];

      const customers = await routeSource(
        routes.get("/[locale]/(app)/customers/page") ?? new Set(),
      );

      // The customers page shows logos, so the client bucket is in its tree.
      expect(customers, "the customers route has the client bucket").toContain(
        "customer-logos",
      );

      for (const [route, chunks] of routes) {
        const source = await routeSource(chunks);

        for (const marker of markers) {
          expect(source, `${route} loads "${marker}"`).not.toContain(marker);
        }
      }
    },
    120_000,
  );

  // Markdown, syntax highlighting and json-render load when an answer renders.
  it.skipIf(UPDATE)(
    "defers the assistant's Markdown renderer",
    async () => {
      const routes = await routeChunks();

      const assistant = await routeSource(
        routes.get("/[locale]/(app)/assistant/page") ?? new Set(),
      );

      for (const marker of ["streamdown", "parse5", "vscode-textmate"]) {
        expect(assistant, `the assistant loads ${marker}`).not.toContain(
          marker,
        );
      }
    },
    120_000,
  );

  // A `lazy()` or `next/dynamic` boundary defers nothing when another module
  // imports its target statically (a barrel, a provider, a recipe). Each marker
  // is a string that only the lazy module contains; no route may carry it in
  // its first load (ADR 0484).
  it.skipIf(UPDATE)(
    "keeps lazily loaded modules out of every route's first load",
    async () => {
      const markers = new Map([
        ["the Help sheet", "acme:help:"],
        ["the mobile sidebar", "Displays the mobile sidebar."],
        ["sonner", "data-sonner-toaster"],
        ["the Markdown renderer", "streamdown"],
      ]);

      const leaks: string[] = [];

      for (const [route, chunks] of await routeChunks()) {
        const source = await routeSource(chunks);

        for (const [name, marker] of markers) {
          if (source.includes(marker)) {
            leaks.push(`${route} carries ${name}`);
          }
        }
      }

      expect(leaks, "lazy modules in a first load").toEqual([]);
    },
    120_000,
  );

  // The proxy takes the claims schemas, not the app definition. Next's own
  // runtime is about 510 KB of the proxy, so 400 KB is out of reach for the
  // whole bundle; the ceiling is the measured size (720 KB on Next.js 16.5.0,
  // 719 KB on 16.4.6, down from 855 KB; 727 KB after the ScaleDock standards
  // grew `./blocks/permissions`, which the proxy reads `permissionMatches`
  // from; 730.5 KB with supabase-js 2.120.1, whose client is one module this
  // repository can't trim; 731.1 KB after the generation checks that keep a
  // forgotten session or a purged JWKS fetch from writing the cache back; 733.4
  // KB since the routes load one contract: Turbopack then shares the `result`
  // chunk with the proxy, which imports none of it) and a schema or block import
  // pulling back in trips it.
  it.skipIf(UPDATE)(
    "keeps the proxy under 734 KB",
    async () => {
      const source = await readFile(
        join(NEXT, "server/middleware.js"),
        "utf-8",
      );

      const chunks = new Set(
        [...source.matchAll(SERVER_CHUNK)].flatMap((match) =>
          match[1] === undefined ? [] : [match[1]],
        ),
      );

      expect((await serverSize(chunks)).raw).toBeLessThan(734_000);
    },
    120_000,
  );

  // The proxy runs on every request, so it keeps off the flag definitions and
  // the generated table schema; each marker is a string only that code holds.
  it.skipIf(UPDATE)(
    "keeps the flag definitions out of the proxy",
    async () => {
      const proxy = join(NEXT, "server/middleware.js");
      const source = await readFile(proxy, "utf-8");
      const markers = ["signup-waitlist", "pricing-banner"];
      const leaks: string[] = [];

      for (const match of source.matchAll(SERVER_CHUNK)) {
        const chunk = match[1];

        if (chunk === undefined) {
          continue;
        }

        const text = await readFile(join(NEXT, chunk), "utf-8");

        for (const marker of markers) {
          if (text.includes(marker)) {
            leaks.push(`${chunk} carries ${marker}`);
          }
        }
      }

      expect(leaks, "flag code in the proxy").toEqual([]);
    },
    120_000,
  );

  // Server chunks per route (ADR 0450): a route loads the chunks of what it
  // imports, so a page that reads one table does not pay for the block set.
  it.skipIf(UPDATE)(
    "never grows past the server baseline of any route",
    async () => {
      const current = await serverRoutes();

      // SAFETY: the file is written by the update below.
      const baseline = JSON.parse(
        await readFile(SERVER_BASELINE, "utf-8"),
      ) as ServerBaseline;

      expect(
        Object.keys(current).filter((route) => !(route in baseline)),
        `a new route needs a server baseline. ${REGEN}`,
      ).toEqual([]);

      expect(
        Object.keys(baseline).filter((route) => !(route in current)),
        `a removed route leaves the server baseline. ${REGEN}`,
      ).toEqual([]);

      expect(
        serverGrowth(current, baseline),
        `server chunks grew. ${REGEN}`,
      ).toEqual([]);
    },
    120_000,
  );

  it.runIf(UPDATE)(
    "lowers the server baseline",
    async () => {
      const current = await serverRoutes();

      // SAFETY: the file is written by this update.
      const previous: ServerBaseline = existsSync(SERVER_BASELINE)
        ? (JSON.parse(
            await readFile(SERVER_BASELINE, "utf-8"),
          ) as ServerBaseline)
        : {};

      const next: Record<string, { raw: number }> = {};
      const grown: string[] = [];

      for (const route of Object.keys(current).toSorted()) {
        const now = current[route]?.raw ?? 0;
        const before = previous[route]?.raw;

        if (before === undefined) {
          next[route] = { raw: now };
          continue;
        }

        const raw = updatedCeiling(before, now, SERVER_RAW_SLACK, RAISE);

        if (!RAISE && now > before + SERVER_RAW_SLACK) {
          grown.push(`${route} raw: ${before} -> ${now}`);
        }

        next[route] = { raw };
      }

      await writeFile(
        target(SERVER_BASELINE),
        `${JSON.stringify(next, null, 2)}\n`,
      );

      expect(grown, `a local update never raises a number. ${REGEN}`).toEqual(
        [],
      );
    },
    120_000,
  );
});

/**
 * The prerendered HTML and RSC payload of the sign-in page and two `(app)`
 * routes: what a visitor downloads before any script runs. `/login` carries the
 * message catalog its client islands read.
 */
const PAYLOAD_FILES = [
  "en/login.html",
  "en/login.rsc",
  "en/customers.html",
  "en/projects.html",
] as const;

/** A byte count may move by this share between builds before the test fails. */
const PAYLOAD_SLACK = 0.01;

async function payloadSizes(): Promise<
  Record<string, { raw: number; gzip: number }>
> {
  const sizes: Record<string, { raw: number; gzip: number }> = {};

  for (const file of PAYLOAD_FILES) {
    const bytes = await readFile(join(NEXT, "server", "app", file));
    sizes[file] = { raw: bytes.length, gzip: gzipSync(bytes).length };
  }

  return sizes;
}

describe("the Next.js example's HTML and RSC payload", () => {
  it.skipIf(UPDATE)("never grows past the baseline", async () => {
    const current = await payloadSizes();

    // SAFETY: the file is written by the update below.
    const baseline = JSON.parse(
      await readFile(PAYLOAD_BASELINE, "utf-8"),
    ) as typeof current;

    const grown = Object.entries(current).flatMap(([file, size]) =>
      (["raw", "gzip"] as const).flatMap((key) => {
        const allowed = Math.ceil(baseline[file]![key] * (1 + PAYLOAD_SLACK));

        return size[key] > allowed
          ? [`${file} ${key}: ${allowed} -> ${size[key]}`]
          : [];
      }),
    );

    expect(grown, `the HTML or RSC payload grew. ${REGEN}`).toEqual([]);
  });

  // The update lowers a number or adds a file. It raises one only in the CI mode.
  it.runIf(UPDATE)("lowers the baseline", async () => {
    const current = await payloadSizes();

    // SAFETY: the file is written by this update.
    const stored = existsSync(PAYLOAD_BASELINE)
      ? (JSON.parse(
          await readFile(PAYLOAD_BASELINE, "utf-8"),
        ) as typeof current)
      : {};

    const previous: typeof current = stored;

    const next: typeof current = {};

    for (const [file, now] of Object.entries(current)) {
      const before = previous[file];

      next[file] =
        before === undefined
          ? now
          : {
              raw: updatedCeiling(
                before.raw,
                now.raw,
                Math.ceil(before.raw * PAYLOAD_SLACK),
                RAISE,
              ),
              gzip: updatedCeiling(
                before.gzip,
                now.gzip,
                Math.ceil(before.gzip * PAYLOAD_SLACK),
                RAISE,
              ),
            };
    }

    await writeFile(
      target(PAYLOAD_BASELINE),
      `${JSON.stringify(next, null, 2)}\n`,
    );
  });
});

describe("serverGrowth", () => {
  const baseline = { "/page": { raw: 3_000_000 } };

  it("allows raw bytes inside the slack", () => {
    expect(serverGrowth({ "/page": { raw: 3_000_512 } }, baseline)).toEqual([]);
  });

  it("fails raw bytes past the slack", () => {
    expect(serverGrowth({ "/page": { raw: 3_000_513 } }, baseline)).toEqual([
      "/page raw: 3000512 -> 3000513",
    ]);
  });
});

describe("keptCeiling", () => {
  it("keeps the committed number inside the slack", () => {
    expect(keptCeiling(1000, 990, 128)).toBe(1000);
  });

  it("lowers a number that fell by more than the slack", () => {
    expect(keptCeiling(1000, 800, 128)).toBe(800);
  });

  it("does not raise a number", () => {
    expect(keptCeiling(1000, 2000, 128)).toBe(1000);
  });
});

describe("updatedCeiling", () => {
  it("keeps the committed number when the measurement grew inside the slack", () => {
    expect(updatedCeiling(1000, 1100, 128, false)).toBe(1000);
    expect(updatedCeiling(1000, 1100, 128, true)).toBe(1000);
  });

  it("raises past the slack only in the CI mode", () => {
    expect(updatedCeiling(1000, 1200, 128, false)).toBe(1000);
    expect(updatedCeiling(1000, 1200, 128, true)).toBe(1200);
  });

  it("lowers a number that fell by more than the slack in both modes", () => {
    expect(updatedCeiling(1000, 800, 128, false)).toBe(800);
    expect(updatedCeiling(1000, 800, 128, true)).toBe(800);
  });
});
