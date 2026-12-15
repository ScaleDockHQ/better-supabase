/**
 * The part of `better-supabase/workflow-sdk` that a `"use workflow"` function
 * may import: it loads only `workflow`, so `next build` bundles it into the
 * workflow sandbox without Node-only modules.
 */
export {
  approvalWaiter,
  type ApprovalHandle,
  type ApprovalWaitCheckedOptions,
  type ApprovalWaitCheckedResult,
  type ApprovalWaitInvalid,
  type ApprovalWaitOptions,
  type ApprovalWaitResult,
  type WorkflowApprovalWaiter,
} from "../approval-wait.ts";
