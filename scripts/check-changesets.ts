// Fails when a changeset names a package that Changesets does not version: a
// private package while `privatePackages.version` is false, or an ignored one.
// `changeset version` refuses a changeset that mixes such a package with a
// published one, which breaks the Release workflow on `main`, and it never
// consumes a changeset that names only such packages. Name the published
// package instead and mention the private one in the text.
// It also builds the release plan, so any other changeset that
// `changeset version` would refuse fails here too. It writes nothing.
// Run with `node scripts/check-changesets.ts`.
import { assembleReleasePlan } from "@changesets/assemble-release-plan";
import { readConfig } from "@changesets/config";
import { readPreState } from "@changesets/pre";
import { readChangesets } from "@changesets/read";
import { getPackages } from "@manypkg/get-packages";
import { cwd, exit } from "node:process";

export interface ChangesetNames {
  readonly id: string;
  readonly releases: readonly { readonly name: string }[];
}

/** One problem per changeset that names a package outside `versioned`. */
export const unversionedReleases = (
  changesets: readonly ChangesetNames[],
  versioned: ReadonlySet<string>,
): string[] =>
  changesets.flatMap(({ id, releases }) => {
    const names = releases
      .map((release) => release.name)
      .filter((name) => !versioned.has(name));

    return names.length === 0
      ? []
      : [
          `.changeset/${id}.md names ${names.join(", ")}, which Changesets does not version. Name a published package and mention the private one in the text.`,
        ];
  });

const main = async (): Promise<void> => {
  const root = cwd();
  const packages = await getPackages(root);
  const { config, errors } = await readConfig(root, packages);

  if (config === undefined) {
    console.error(
      `check-changesets: invalid .changeset/config.json\n${errors.join("\n")}`,
    );
    exit(1);
  }

  const versioned = new Set(
    packages.packages
      .filter(
        ({ packageJson }) =>
          (config.privatePackages.version || packageJson.private !== true) &&
          !config.ignore.includes(packageJson.name),
      )
      .map(({ packageJson }) => packageJson.name),
  );

  const changesets = await readChangesets(root);
  const problems = unversionedReleases(changesets, versioned);

  if (problems.length > 0) {
    console.error(problems.join("\n"));
    exit(1);
  }

  const plan = assembleReleasePlan(
    changesets,
    packages,
    config,
    await readPreState(root),
  );

  // The plan also lists every private dependent, at its own unchanged version.
  const releases = plan.releases
    .filter((release) => versioned.has(release.name))
    .map((release) => `${release.name} ${release.newVersion}`);

  console.log(
    `${changesets.length} changesets release ${releases.join(", ") || "nothing"}.`,
  );
};

if (import.meta.main) {
  await main();
}
