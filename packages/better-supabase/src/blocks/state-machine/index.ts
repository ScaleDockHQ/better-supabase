export {
  attachActions,
  createStateMachine,
  toStateMachineError,
  type RecordAction,
  type RunActionInput,
  type RunActionResult,
  type StateMachine,
  type StateMachineError,
  type StateMachineOptions,
  type StatusChange,
  type StatusStage,
  type StatusState,
  type TransitionActor,
  type TransitionOptions,
} from "./state-machine.ts";

export { stateMachineBlock } from "./manifest.ts";

export { defineMachineEvents, stateMachineEvents } from "./events.ts";

export type {
  StateMachineEvents,
  StatusChangedEventData,
  StatusEventData,
  StatusFlaggedEventData,
  StatusPausedEventData,
} from "./events.ts";
