// The CLI's errors. A usage error (a wrong argument or answer) exits with 2, any other with 1.

export class CliError extends Error {
  override readonly name = "CliError";
  /** The process exit code. */
  readonly exitCode: number;
  /** Already shown to the user, in the flow it ended. */
  shown = false;
  constructor(message: string, exitCode = 1) {
    super(message);
    this.exitCode = exitCode;
  }
}

/** A wrong argument, a missing answer, a value that fails validation. */
export function usage(message: string): CliError {
  return new CliError(message, 2);
}
