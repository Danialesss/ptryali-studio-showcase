import { studio } from "../config/studio.ts";
import { sampleWindows } from "./preview.ts";

const malaysia = new Intl.DateTimeFormat("en-GB", {
  timeZone: studio.timeZone, year: "numeric", month: "2-digit", day: "2-digit",
});
const label = new Intl.DateTimeFormat("en-GB", {
  timeZone: "UTC", weekday: "short", day: "numeric", month: "short", year: "numeric",
});
const bookingDate = new Intl.DateTimeFormat("en-GB", {
  timeZone: studio.timeZone, day: "numeric", month: "long", year: "numeric",
});
const bookingTime = new Intl.DateTimeFormat("en-MY", {
  timeZone: studio.timeZone, hour: "numeric", minute: "2-digit", hour12: true,
});
export const bookingOpeningTime = Date.parse(`${studio.bookingOpens}T${studio.bookingOpensTime}:00+08:00`);

export function bookingTimeLabel(timestamp: number) {
  return `${bookingDate.format(timestamp)} at ${bookingTime.format(timestamp)} MYT`;
}

// Add calendar days to the Malaysian date, independent of the device's local timezone.
export function previewCalendar(now: Date) {
  const parts = Object.fromEntries(malaysia.formatToParts(now).map(p => [p.type,p.value]));
  const today = `${parts.year}-${parts.month}-${parts.day}`;
  const earliestStart = now.getTime() + studio.minimumNoticeMinutes * 60000;
  const cursor = new Date(studio.firstSession + "T00:00:00Z");
  const dates = [];
  while (cursor.toISOString().slice(0,10) <= studio.lastSession) {
    const date = cursor.toISOString().slice(0,10);
    const i = (cursor.getTime() - Date.parse(today)) / 86400000;
    const text = label.format(cursor);
    cursor.setUTCDate(cursor.getUTCDate() + 1);
    dates.push({date, text: (i === 0 ? "Today · " : i === 1 ? "Tomorrow · " : "") + text});
  }
  const upcoming = now.getTime() < bookingOpeningTime;
  const eligible = dates.filter(d =>
    sampleWindows.some(w => w.slots.some(s =>
      Date.parse(d.date + "T" + s.start + ":00+08:00") >= earliestStart)));
  const status = upcoming ? "upcoming" : eligible.length ? "open" : "ended";
  return { today, earliestStart, dates: eligible, status };
}

export function previewPeriods(calendar: ReturnType<typeof previewCalendar>, date: string, inventory?:Record<string,string[]>) {
  const allowed = calendar.dates.some(d => d.date === date);
  return sampleWindows.map(w => ({
    ...w,
    slots: w.slots.filter(s => allowed &&
      Date.parse(date + "T" + s.start + ":00+08:00") >= calendar.earliestStart)
      .map(s => ({...s, available: !inventory || !!inventory[date]?.includes(s.start)})),
  }));
}

export function monthGrid(month: string) {
  const date = new Date(month + "-01T00:00:00Z");
  const title = date.toLocaleDateString("en-GB", {month:"long",year:"numeric",timeZone:"UTC"});
  const offset = (date.getUTCDay() + 6) % 7;
  const days = [];
  while (date.toISOString().startsWith(month)) {
    days.push({ date: date.toISOString().slice(0,10), number: date.getUTCDate() });
    date.setUTCDate(date.getUTCDate()+1);
  }
  return { title, offset, days };
}
