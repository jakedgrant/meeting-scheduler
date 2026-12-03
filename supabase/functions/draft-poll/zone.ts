// Time zone helpers built on Intl, so every offset comes from the zone's rules
// for that exact instant. Nothing here assumes a fixed offset such as -06:00.

export interface LocalDateTime {
  year: number;
  month: number; // 1-12
  day: number;
  hour: number; // 0-23
  minute: number;
  second: number;
  weekday: number; // 0 = Sunday
}

const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const WEEKDAY_NAMES = [
  "Sunday",
  "Monday",
  "Tuesday",
  "Wednesday",
  "Thursday",
  "Friday",
  "Saturday",
];
const ZONE_NAME =
  /^(UTC|[A-Za-z][A-Za-z_-]*(\/[A-Za-z0-9][A-Za-z0-9_+-]*){1,2})$/;
const MINUTE = 60_000;

// One formatter per zone. Zones are checked against ZONE_NAME and Intl first,
// so this map is bounded by the IANA list.
const formatters = new Map<string, Intl.DateTimeFormat>();

function formatter(timeZone: string): Intl.DateTimeFormat {
  let value = formatters.get(timeZone);
  if (!value) {
    value = new Intl.DateTimeFormat("en-US", {
      timeZone,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      weekday: "short",
      timeZoneName: "longOffset",
    });
    formatters.set(timeZone, value);
  }
  return value;
}

/** True for an IANA zone name such as "America/Chicago" (or "UTC"). Raw offsets are refused. */
export function isValidTimeZone(timeZone: unknown): timeZone is string {
  if (
    typeof timeZone !== "string" || timeZone.length > 64 ||
    !ZONE_NAME.test(timeZone)
  ) {
    return false;
  }
  try {
    formatter(timeZone);
    return true;
  } catch {
    return false;
  }
}

function parts(
  instantMs: number,
  timeZone: string,
): { local: LocalDateTime; offsetMinutes: number } {
  const fields: Record<string, string> = {};
  for (const part of formatter(timeZone).formatToParts(new Date(instantMs))) {
    fields[part.type] = part.value;
  }
  const local: LocalDateTime = {
    year: Number(fields.year),
    month: Number(fields.month),
    day: Number(fields.day),
    hour: Number(fields.hour),
    minute: Number(fields.minute),
    second: Number(fields.second),
    weekday: WEEKDAYS.indexOf(fields.weekday),
  };
  // "GMT-06:00", "GMT+05:30" or plain "GMT" for a zero offset.
  const match = /^GMT(?:([+-])(\d{2}):(\d{2}))?$/.exec(
    fields.timeZoneName ?? "",
  );
  if (!match) throw new Error("Unexpected offset format");
  const offsetMinutes = match[1]
    ? (match[1] === "-" ? -1 : 1) * (Number(match[2]) * 60 + Number(match[3]))
    : 0;
  return { local, offsetMinutes };
}

export function localDateTime(
  instantMs: number,
  timeZone: string,
): LocalDateTime {
  return parts(instantMs, timeZone).local;
}

/** The zone's UTC offset in minutes at that instant (Chicago in December: -360). */
export function offsetMinutesAt(instantMs: number, timeZone: string): number {
  return parts(instantMs, timeZone).offsetMinutes;
}

export function formatOffset(offsetMinutes: number): string {
  const sign = offsetMinutes < 0 ? "-" : "+";
  const absolute = Math.abs(offsetMinutes);
  return `${sign}${pad(Math.floor(absolute / 60))}:${pad(absolute % 60)}`;
}

function pad(value: number, width = 2): string {
  return String(value).padStart(width, "0");
}

/**
 * The instant at which the wall clock in `timeZone` reads the given time, or null
 * when that wall time doesn't exist (the hour skipped at the start of DST). For a
 * repeated hour at the end of DST, the earlier instant is returned.
 */
export function zonedInstant(
  timeZone: string,
  year: number,
  month: number,
  day: number,
  hour = 0,
  minute = 0,
): number | null {
  const wall = Date.UTC(year, month - 1, day, hour, minute);
  const candidates = new Set<number>();
  for (
    const probe of [wall - 14 * 60 * MINUTE, wall, wall + 14 * 60 * MINUTE]
  ) {
    candidates.add(wall - offsetMinutesAt(probe, timeZone) * MINUTE);
  }
  const matches = [...candidates]
    .filter((instant) => {
      const local = localDateTime(instant, timeZone);
      return local.year === year && local.month === month &&
        local.day === day &&
        local.hour === hour && local.minute === minute;
    })
    .sort((a, b) => a - b);
  return matches[0] ?? null;
}

/** "2026-12-03T09:00:00-06:00": local wall time with the zone's offset for that instant. */
export function formatLocalISO(instantMs: number, timeZone: string): string {
  const { local, offsetMinutes } = parts(instantMs, timeZone);
  return `${pad(local.year, 4)}-${pad(local.month)}-${pad(local.day)}T${
    pad(local.hour)
  }:` +
    `${pad(local.minute)}:${pad(local.second)}${formatOffset(offsetMinutes)}`;
}

export function weekdayName(weekday: number): string {
  return WEEKDAY_NAMES[weekday];
}

export function weekdayShort(weekday: number): string {
  return WEEKDAYS[weekday];
}

export interface ParsedTimestamp {
  instantMs: number;
  offsetMinutes: number;
  hasOffset: boolean;
  minute: number;
  second: number;
}

const TIMESTAMP =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|([+-])(\d{2}):(\d{2}))?$/;

/**
 * Parses an ISO 8601 local date-time. Returns null when the text isn't one, or when
 * a field is out of range (Feb 30, 25:00). A string with no offset parses with
 * hasOffset false so the caller can say why it's rejected.
 */
export function parseTimestamp(value: string): ParsedTimestamp | null {
  const match = TIMESTAMP.exec(value);
  if (!match) return null;
  const [, y, mo, d, h, mi, s, fraction, zone, sign, oh, om] = match;
  if (s === undefined || (fraction !== undefined && /[1-9]/.test(fraction))) {
    return null;
  }
  const year = Number(y), month = Number(mo), day = Number(d);
  const hour = Number(h), minute = Number(mi), second = Number(s);
  if (hour > 23 || minute > 59 || second > 59) return null;
  const wall = Date.UTC(year, month - 1, day, hour, minute, second);
  const check = new Date(wall);
  if (
    check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 ||
    check.getUTCDate() !== day
  ) return null;
  if (zone === undefined) {
    return {
      instantMs: wall,
      offsetMinutes: 0,
      hasOffset: false,
      minute,
      second,
    };
  }
  if (Number(om) > 59 || Number(oh) > 18) return null;
  const offsetMinutes = zone === "Z"
    ? 0
    : (sign === "-" ? -1 : 1) * (Number(oh) * 60 + Number(om));
  return {
    instantMs: wall - offsetMinutes * MINUTE,
    offsetMinutes,
    hasOffset: true,
    minute,
    second,
  };
}

export interface OffsetChange {
  /** Local wall time just after the change, e.g. "2027-03-14T03:00". */
  localAfter: string;
  offsetBefore: string;
  offsetAfter: string;
}

/** Offset changes (DST starts and ends) in the zone between `fromMs` and `fromMs + days`. */
export function offsetChanges(
  timeZone: string,
  fromMs: number,
  days: number,
): OffsetChange[] {
  const changes: OffsetChange[] = [];
  const step = 6 * 60 * MINUTE;
  let previous = offsetMinutesAt(fromMs, timeZone);
  for (
    let t = fromMs + step;
    t <= fromMs + days * 24 * 60 * MINUTE;
    t += step
  ) {
    const current = offsetMinutesAt(t, timeZone);
    if (current === previous) continue;
    // Narrow the change down to the minute.
    let low = t - step, high = t;
    while (high - low > MINUTE) {
      const middle = low + Math.floor((high - low) / 2 / MINUTE) * MINUTE;
      if (offsetMinutesAt(middle, timeZone) === previous) low = middle;
      else high = middle;
    }
    const local = localDateTime(high, timeZone);
    changes.push({
      localAfter:
        `${pad(local.year, 4)}-${pad(local.month)}-${pad(local.day)}T${
          pad(local.hour)
        }:` +
        pad(local.minute),
      offsetBefore: formatOffset(previous),
      offsetAfter: formatOffset(current),
    });
    previous = current;
  }
  return changes;
}

/** Calendar date arithmetic on a local date, independent of any zone. */
export function addDays(
  date: { year: number; month: number; day: number },
  days: number,
): { year: number; month: number; day: number; weekday: number } {
  const value = new Date(Date.UTC(date.year, date.month - 1, date.day + days));
  return {
    year: value.getUTCFullYear(),
    month: value.getUTCMonth() + 1,
    day: value.getUTCDate(),
    weekday: value.getUTCDay(),
  };
}

export function formatDate(
  date: { year: number; month: number; day: number },
): string {
  return `${pad(date.year, 4)}-${pad(date.month)}-${pad(date.day)}`;
}
