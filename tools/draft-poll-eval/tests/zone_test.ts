import { assert, assertEquals } from "jsr:@std/assert@1.0.13";
import {
  formatLocalISO,
  isValidTimeZone,
  localDateTime,
  offsetChanges,
  offsetMinutesAt,
  parseTimestamp,
  zonedInstant,
} from "../../../supabase/functions/draft-poll/zone.ts";

const CHICAGO = "America/Chicago";
const now = new Date("2026-12-02T10:00:00-06:00").getTime();

Deno.test("Chicago is -06:00 in December and -05:00 after DST starts on March 14, 2027", () => {
  assertEquals(offsetMinutesAt(now, CHICAGO), -360);
  assertEquals(offsetMinutesAt(Date.parse("2027-03-15T14:00:00Z"), CHICAGO), -300);
  assertEquals(formatLocalISO(Date.parse("2027-03-15T14:00:00Z"), CHICAGO), "2027-03-15T09:00:00-05:00");
});

Deno.test("offset changes over the next 400 days are found to the minute", () => {
  const changes = offsetChanges(CHICAGO, now, 400);
  assertEquals(changes.map((c) => [c.localAfter, c.offsetBefore, c.offsetAfter]), [
    ["2027-03-14T03:00", "-06:00", "-05:00"],
    ["2027-11-07T01:00", "-05:00", "-06:00"],
  ]);
  assertEquals(offsetChanges("Asia/Tokyo", now, 400), []);
});

Deno.test("local wall times map to instants, with the DST gap and overlap handled", () => {
  assertEquals(zonedInstant(CHICAGO, 2026, 12, 3, 9, 0), Date.parse("2026-12-03T15:00:00Z"));
  assertEquals(zonedInstant(CHICAGO, 2027, 3, 14, 2, 30), null); // skipped hour
  assertEquals(zonedInstant(CHICAGO, 2027, 11, 7, 1, 30), Date.parse("2027-11-07T06:30:00Z")); // first 1:30
});

Deno.test("weekdays match the drill's calendar", () => {
  const weekday = (iso: string) => localDateTime(Date.parse(iso), CHICAGO).weekday;
  assertEquals(weekday("2026-12-02T10:00:00-06:00"), 3); // Wednesday
  assertEquals(weekday("2026-12-09T12:00:00-06:00"), 3); // Dec 9 is a Wednesday (sentence 24)
  assertEquals(weekday("2026-12-12T12:00:00-06:00"), 6); // Saturday the 12th
  assertEquals(weekday("2027-01-05T10:00:00-06:00"), 2); // Tuesday
});

Deno.test("the other zones in the test sentences convert as expected", () => {
  // Sentence 19: 9 AM in London on Tue Dec 8 is 3 AM in Chicago.
  assertEquals(formatLocalISO(zonedInstant("Europe/London", 2026, 12, 8, 9, 0)!, CHICAGO), "2026-12-08T03:00:00-06:00");
  // Sentence 21: 1 PM Pacific on Thu Dec 3 is 3 PM in Chicago.
  assertEquals(
    formatLocalISO(zonedInstant("America/Los_Angeles", 2026, 12, 3, 13, 0)!, CHICAGO),
    "2026-12-03T15:00:00-06:00",
  );
});

Deno.test("parseTimestamp keeps the written offset and flags a missing one", () => {
  assertEquals(parseTimestamp("2026-12-03T09:00:00-06:00"), {
    instantMs: Date.parse("2026-12-03T15:00:00Z"),
    offsetMinutes: -360,
    hasOffset: true,
    minute: 0,
    second: 0,
  });
  assertEquals(parseTimestamp("2026-12-03T09:00:00")?.hasOffset, false);
  assertEquals(parseTimestamp("2026-12-03T09:00:00Z")?.offsetMinutes, 0);
  assertEquals(parseTimestamp("2026-12-03 09:00:00-06:00"), null);
  assertEquals(parseTimestamp("2026-12-03T24:00:00-06:00"), null);
  assertEquals(parseTimestamp("2026-13-03T09:00:00-06:00"), null);
  assertEquals(parseTimestamp("2026-12-03T09:00:00-06:60"), null);
});

Deno.test("only IANA zone names are accepted", () => {
  for (const zone of ["America/Chicago", "UTC", "Europe/London", "America/Argentina/Buenos_Aires", "Etc/GMT+6"]) {
    assert(isValidTimeZone(zone), zone);
  }
  for (const zone of ["", "Mars/Base", "../etc/passwd", "America/Chicago; drop", "CST6CDT ", 123, null]) {
    assert(!isValidTimeZone(zone), String(zone));
  }
});
