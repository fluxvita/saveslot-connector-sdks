import { SlotRecord } from "@fluxvita/saveslot-connector-ts";

/** One record of the `taps` table: how one thing the connector collected becomes a row. */
export class DemoRecord extends SlotRecord {
  constructor(
    readonly tapId: string,
    readonly tappedAt: Date,
    readonly device: string,
  ) {
    super();
  }

  table(): string {
    return "taps";
  }

  fields(): Record<string, unknown> {
    return { tap_id: this.tapId, tapped_at: rfc3339(this.tappedAt), device: this.device };
  }
}

/** A time as RFC 3339 text with its UTC offset, to the second: `2026-11-24T15:00:00+08:00`. */
export function rfc3339(t: Date): string {
  const two = (n: number) => String(n).padStart(2, "0");
  const offset = -t.getTimezoneOffset();
  const sign = offset < 0 ? "-" : "+";
  const minutes = Math.abs(offset);
  return (
    `${String(t.getFullYear()).padStart(4, "0")}-${two(t.getMonth() + 1)}-${two(t.getDate())}` +
    `T${two(t.getHours())}:${two(t.getMinutes())}:${two(t.getSeconds())}` +
    `${sign}${two(Math.floor(minutes / 60))}:${two(minutes % 60)}`
  );
}
