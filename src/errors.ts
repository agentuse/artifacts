export type ErrorCode =
  | "GENERIC"
  | "INVALID_INPUT"
  | "NEEDS_CHOICE"
  | "LOCK_TIMEOUT"
  | "IO_ERROR";

const EXIT: Record<ErrorCode, number> = {
  GENERIC: 1,
  INVALID_INPUT: 2,
  NEEDS_CHOICE: 3,
  LOCK_TIMEOUT: 5,
  IO_ERROR: 7,
};

export class CliError extends Error {
  code: ErrorCode;
  detail?: Record<string, unknown>;
  constructor(code: ErrorCode, message: string, detail?: Record<string, unknown>) {
    super(message);
    this.code = code;
    this.detail = detail;
  }
}

export function exitCodeFor(code: ErrorCode): number {
  return EXIT[code];
}

export interface ErrorEnvelope {
  error: { code: ErrorCode; message: string; detail?: Record<string, unknown> };
}

export function envelope(err: unknown): ErrorEnvelope {
  if (err instanceof CliError) {
    return { error: { code: err.code, message: err.message, detail: err.detail } };
  }
  const message = err instanceof Error ? err.message : String(err);
  return { error: { code: "GENERIC", message } };
}
