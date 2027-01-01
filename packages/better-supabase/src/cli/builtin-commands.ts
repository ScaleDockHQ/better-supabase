import type { HelpLoader, Loader } from "./core/parse.ts";
import type { CommandTreeInit } from "./core/run.ts";

import { COMMANDS } from "./core/manifest.ts";

/**
 * The module behind each built-in command, by its path in the manifest. Each
 * loads on demand, so `--version` and `--help` import no command.
 */
const LOADERS: readonly (readonly [string, Loader])[] = [
  ["login", () => import("./commands/account.ts").then((m) => m.loginCommand)],
  [
    "logout",
    () => import("./commands/account.ts").then((m) => m.logoutCommand),
  ],
  [
    "whoami",
    () => import("./commands/account.ts").then((m) => m.whoamiCommand),
  ],
  ["init", () => import("./commands/init.ts").then((m) => m.initCommand)],
  ["add", () => import("./commands/add.ts").then((m) => m.addCommand)],
  ["remove", () => import("./commands/remove.ts").then((m) => m.removeCommand)],
  [
    "upgrade",
    () => import("./commands/upgrade.ts").then((m) => m.upgradeCommand),
  ],
  ["table", () => import("./commands/table.ts").then((m) => m.tableCommand)],
  [
    "migrate schema-first",
    () =>
      import("./commands/migrate.ts").then((m) => m.migrateSchemaFirstCommand),
  ],
  ["gen", () => import("./commands/gen.ts").then((m) => m.genCommand)],
  [
    "gen api",
    () => import("./commands/gen-api.ts").then((m) => m.genApiCommand),
  ],
  ["doctor", () => import("./commands/doctor.ts").then((m) => m.doctorCommand)],
  ["codes", () => import("./commands/codes.ts").then((m) => m.codesCommand)],
  ["db query", () => import("./commands/db.ts").then((m) => m.dbQueryCommand)],
  ["db diff", () => import("./commands/db.ts").then((m) => m.dbDiffCommand)],
  ["db seed", () => import("./commands/seed.ts").then((m) => m.seedCommand)],
  [
    "db backfill",
    () => import("./commands/backfill.ts").then((m) => m.dbBackfillCommand),
  ],
  [
    "db verify",
    () => import("./commands/verify.ts").then((m) => m.dbVerifyCommand),
  ],
  [
    "db partition",
    () => import("./commands/partition.ts").then((m) => m.dbPartitionCommand),
  ],
  ["db rows", () => import("./commands/rows.ts").then((m) => m.dbRowsCommand)],
  [
    "db squash",
    () => import("./commands/squash.ts").then((m) => m.dbSquashCommand),
  ],
  [
    "db reset",
    () => import("./commands/reset.ts").then((m) => m.dbResetCommand),
  ],
  [
    "db policy show",
    () => import("./commands/policy.ts").then((m) => m.dbPolicyShowCommand),
  ],
  [
    "db policy set",
    () => import("./commands/policy.ts").then((m) => m.dbPolicySetCommand),
  ],
  [
    "db template save",
    () => import("./commands/reset.ts").then((m) => m.dbTemplateSaveCommand),
  ],
  [
    "db template ls",
    () => import("./commands/reset.ts").then((m) => m.dbTemplateLsCommand),
  ],
  [
    "db template drop",
    () => import("./commands/reset.ts").then((m) => m.dbTemplateDropCommand),
  ],
  ["db test", () => import("./commands/pgtap.ts").then((m) => m.dbTestCommand)],
  [
    "baseline build",
    () => import("./commands/baseline.ts").then((m) => m.baselineBuildCommand),
  ],
  [
    "baseline apply",
    () => import("./commands/baseline.ts").then((m) => m.baselineApplyCommand),
  ],
  [
    "baseline verify",
    () => import("./commands/baseline.ts").then((m) => m.baselineVerifyCommand),
  ],
  [
    "workflows prune",
    () =>
      import("./commands/prune-workflows.ts").then(
        (m) => m.workflowsPruneCommand,
      ),
  ],
  ["dev", () => import("./commands/dev.ts").then((m) => m.devCommand)],
  ["dev env", () => import("./commands/env.ts").then((m) => m.envCommand)],
  ["dev run", () => import("./commands/run.ts").then((m) => m.runCommand)],
  ["dev keys", () => import("./commands/keys.ts").then((m) => m.keysCommand)],
  [
    "dev stack ls",
    () => import("./commands/stack.ts").then((m) => m.stackLsCommand),
  ],
  [
    "dev stack prune",
    () => import("./commands/stack.ts").then((m) => m.stackPruneCommand),
  ],
  [
    "automations list",
    () =>
      import("./commands/automations.ts").then((m) => m.automationsListCommand),
  ],
  [
    "blocks list",
    () => import("./commands/blocks.ts").then((m) => m.blocksListCommand),
  ],
  [
    "blocks view",
    () => import("./commands/blocks.ts").then((m) => m.blocksViewCommand),
  ],
  [
    "blocks search",
    () => import("./commands/blocks.ts").then((m) => m.blocksSearchCommand),
  ],
  [
    "contract emit",
    () => import("./commands/contract.ts").then((m) => m.contractEmitCommand),
  ],
  [
    "contract show",
    () => import("./commands/contract.ts").then((m) => m.contractShowCommand),
  ],
  [
    "contract diff",
    () => import("./commands/contract.ts").then((m) => m.contractDiffCommand),
  ],
  [
    "contract stamp",
    () =>
      import("./commands/contract-signature.ts").then(
        (m) => m.contractStampCommand,
      ),
  ],
  [
    "contract sign",
    () =>
      import("./commands/contract-signature.ts").then(
        (m) => m.contractSignCommand,
      ),
  ],
  [
    "contract verify",
    () =>
      import("./commands/contract-signature.ts").then(
        (m) => m.contractVerifyCommand,
      ),
  ],
  [
    "contract pending",
    () =>
      import("./commands/contract-signature.ts").then(
        (m) => m.contractPendingCommand,
      ),
  ],
  [
    "powersync streams",
    () =>
      import("./commands/powersync.ts").then((m) => m.powersyncStreamsCommand),
  ],
  [
    "spec emit",
    () => import("./commands/spec.ts").then((m) => m.specEmitCommand),
  ],
  [
    "spec validate",
    () => import("./commands/spec.ts").then((m) => m.specValidateCommand),
  ],
  ["mcp", () => import("./commands/mcp.ts").then((m) => m.mcpCommand)],
  [
    "skills list",
    () => import("./commands/skills.ts").then((m) => m.skillsListCommand),
  ],
  [
    "skills install",
    () => import("./commands/skills.ts").then((m) => m.skillsInstallCommand),
  ],
  [
    "skills steps",
    () => import("./commands/skills.ts").then((m) => m.skillsStepsCommand),
  ],
  [
    "codemod adopt-names",
    () =>
      import("./commands/codemod.ts").then((m) =>
        m.codemodCommand("adopt-names"),
      ),
  ],
  [
    "codemod expire-tags",
    () =>
      import("./commands/codemod.ts").then((m) =>
        m.codemodCommand("expire-tags"),
      ),
  ],
  [
    "codemod read-many",
    () =>
      import("./commands/codemod.ts").then((m) =>
        m.codemodCommand("read-many"),
      ),
  ],
  [
    "codemod audit-statement",
    () =>
      import("./commands/codemod.ts").then((m) =>
        m.codemodCommand("audit-statement"),
      ),
  ],
  [
    "completion",
    () => import("./commands/completion.ts").then((m) => m.completionCommand),
  ],
  [
    "cache purge",
    () => import("./commands/cache.ts").then((m) => m.cachePurgeCommand),
  ],
  ["config", () => import("./commands/config.ts").then((m) => m.configCommand)],
  [
    "config actions",
    () =>
      import("./commands/config-listings.ts").then(
        (m) => m.configActionsCommand,
      ),
  ],
  [
    "config operations",
    () =>
      import("./commands/config-listings.ts").then(
        (m) => m.configOperationsCommand,
      ),
  ],
  [
    "config functions",
    () =>
      import("./commands/config-listings.ts").then(
        (m) => m.configFunctionsCommand,
      ),
  ],
  [
    "config policies",
    () =>
      import("./commands/config-listings.ts").then(
        (m) => m.configPoliciesCommand,
      ),
  ],
];

/**
 * Lightweight help-metadata modules for commands whose implementation pulls in
 * SQL templates or native parsers, so `<cmd> --help` stays near startup speed.
 */
const HELP_LOADERS: readonly (readonly [string, HelpLoader])[] = [
  ["gen", () => import("./commands/gen-help.ts").then((m) => m.genHelp)],
  [
    "doctor",
    () => import("./commands/doctor-help.ts").then((m) => m.doctorHelp),
  ],
];

/** The built-in commands, for `createCli`. */
export function builtinCommands(): CommandTreeInit {
  return {
    commands: COMMANDS,
    loaders: new Map(LOADERS),
    helpLoaders: new Map(HELP_LOADERS),
  };
}
