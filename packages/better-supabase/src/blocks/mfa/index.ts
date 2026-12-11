export {
  createMfaController,
  createStepUpController,
  needsStepUp,
  type MfaActions,
  type MfaApi,
  type MfaAssurance,
  type MfaController,
  type MfaControllerOptions,
  type MfaEnrollment,
  type MfaFactor,
  type PasskeyOptions,
  type MfaSnapshot,
  type RawMfaFactor,
  type RecoveryCodesApi,
  type RecoveryCodesStatus,
  type StepUpActions,
  type StepUpController,
  type StepUpControllerOptions,
  type StepUpSnapshot,
  type WebAuthnApi,
} from "./client.ts";

export {
  createPasskeyController,
  type Passkey,
  type PasskeyActions,
  type PasskeyApi,
  type PasskeyController,
  type PasskeyControllerOptions,
  type PasskeySnapshot,
  type RawPasskey,
} from "./passkey-controller.ts";

export {
  type AuthenticatorRequirement,
  type AuthenticatorSubject,
  requireAuthenticator,
} from "./authenticator.ts";

export { authErrorKey } from "../auth-reply.ts";

export { mfaBlock } from "./manifest.ts";
