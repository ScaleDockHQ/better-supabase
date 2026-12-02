"use client";

import { useExtracted } from "next-intl";
import { useId, useState } from "react";

import { Button } from "@/components/ui/button";
import { Field, FieldError, FieldLabel } from "@/components/ui/field";
import {
  InputOTP,
  InputOTPGroup,
  InputOTPSlot,
} from "@/components/ui/input-otp";

/** The six-digit code field; disabled until the browser client loads. */
export function CodeForm({
  pending = true,
  error = null,
  onVerify,
}: {
  readonly pending?: boolean;
  readonly error?: string | null;
  readonly onVerify?: (code: string) => void;
}) {
  const t = useExtracted("auth");
  const fieldId = useId();
  const [code, setCode] = useState("");

  return (
    <form
      className="flex w-full flex-col items-center gap-6"
      onSubmit={(event) => {
        event.preventDefault();
        onVerify?.(code);
      }}
    >
      <Field data-invalid={error ? true : undefined} className="items-center">
        <FieldLabel htmlFor={`${fieldId}-mfa-code`} className="sr-only">
          {t("Code")}
        </FieldLabel>
        <InputOTP
          id={`${fieldId}-mfa-code`}
          maxLength={6}
          value={code}
          onChange={setCode}
        >
          <InputOTPGroup>
            {Array.from({ length: 6 }, (_, index) => (
              <InputOTPSlot key={index} index={index} />
            ))}
          </InputOTPGroup>
        </InputOTP>
        {error ? <FieldError>{error}</FieldError> : null}
      </Field>
      <Button
        type="submit"
        className="w-full"
        disabled={pending || onVerify === undefined || code.length !== 6}
      >
        {t("Verify")}
      </Button>
    </form>
  );
}
