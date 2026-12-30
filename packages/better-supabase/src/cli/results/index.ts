import type * as v from "valibot";

import * as catalog from "./catalog.ts";
import * as contract from "./contract.ts";
import * as database from "./database.ts";
import * as generate from "./generate.ts";
import * as local from "./local.ts";
import * as policy from "./policy.ts";
import * as setup from "./setup.ts";
import { fileChange } from "./shared.ts";

export { publishedFile } from "./shared.ts";

/** The schemas a rendered file keeps once, under this name in `$defs`. */
export const NAMED: Readonly<Record<string, v.GenericSchema>> = {
  fileChange,
  shareCheck: setup.shareCheck,
  task: generate.task,
};

/**
 * The schema of each command's `data`, by command path. `mcp` is absent: it
 * prints no result document. `COMMANDS_WITHOUT_DATA` lists it, and a test holds
 * the two against the command tree.
 */
export const COMMAND_DATA: Readonly<Record<string, v.GenericSchema>> = {
  login: setup.login,
  logout: setup.logout,
  whoami: setup.whoami,
  init: setup.init,
  add: setup.add,
  remove: setup.remove,
  upgrade: setup.upgrade,
  table: setup.table,
  "migrate schema-first": setup.migrateSchemaFirst,
  gen: generate.gen,
  "gen api": generate.genApi,
  "contract emit": generate.gen,
  "contract show": contract.show,
  "contract diff": contract.diff,
  "contract verify": contract.verify,
  "contract sign": contract.sign,
  "contract stamp": contract.stamp,
  "contract pending": contract.pending,
  doctor: generate.doctor,
  codes: catalog.codes,
  "db query": database.dbQuery,
  "db diff": database.dbDiff,
  "db seed": database.dbSeed,
  "db backfill": database.dbBackfill,
  "db verify": database.dbVerify,
  "db policy show": policy.show,
  "db policy set": policy.set,
  "db partition": database.dbPartition,
  "db rows": database.dbRows,
  "db squash": database.dbSquash,
  "db reset": database.dbReset,
  "db template save": database.templateSave,
  "db template ls": database.templateLs,
  "db template drop": database.templateDrop,
  "db test": database.dbTest,
  "baseline build": database.baselineBuild,
  "baseline apply": database.baselineApply,
  "baseline verify": database.baselineVerify,
  "workflows prune": database.workflowsPrune,
  dev: generate.gen,
  "dev env": local.devEnv,
  "dev run": local.devRun,
  "dev keys": local.devKeys,
  "dev stack ls": local.stackLs,
  "dev stack prune": local.stackPrune,
  "automations list": catalog.automationsList,
  "blocks list": catalog.blocksList,
  "blocks view": catalog.blocksView,
  "blocks search": catalog.blocksSearch,
  "powersync streams": generate.powersyncStreams,
  "spec emit": generate.spec,
  "spec validate": generate.spec,
  "skills list": catalog.skillsList,
  "skills install": catalog.skillsInstall,
  "skills steps": catalog.skillsSteps,
  "codemod adopt-names": setup.codemod,
  "codemod expire-tags": setup.codemod,
  "codemod read-many": setup.codemod,
  "codemod audit-statement": setup.codemod,
  completion: catalog.completion,
  "cache purge": catalog.cachePurge,
  config: setup.config,
  "config actions": setup.configActions,
  "config operations": setup.configOperations,
  "config functions": setup.configFunctions,
  "config policies": setup.configPolicies,
};
