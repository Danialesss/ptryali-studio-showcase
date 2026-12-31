const dayMs = 86_400_000;
const malaysiaDay = Math.floor((Date.now() + 8 * 3_600_000) / dayMs);
const demoDay = (offset: number) => new Date((malaysiaDay + offset) * dayMs).toISOString().slice(0, 10);
export const studio = {
  name: "Ptryali Studio",
  seasonName: "Studio Raya Aidilfitri",
  bookingOpens: demoDay(-1),
  bookingOpensTime: "08:00",
  firstSession: demoDay(3),
  lastSession: demoDay(34),
  summaryTime: "09:00",
  balancePaymentNotice: "At the studio, we accept DuitNow QR and cash only.",
  location: {
    region: "Perak, Malaysia",
    address: "",
    mapsUrl: "",
    whatsappUrl: "",
  },
  rooms: [
    { name: "Studio A", title: "Sekampung", capacity: 20, theme: "" },
    { name: "Studio B", title: "Ruma kita", capacity: 20, theme: "" },
  ],
  minimumNoticeMinutes: 30,
  holdMinutes: 10,
  timeZone: "Asia/Kuala_Lumpur",
  sessionMinutes: 30,
  cleaningMinutes: 10,
  roomCount: 2,
  windows: [
    { name: "Morning", start: "09:00", end: "13:00" },
    { name: "Afternoon", start: "14:30", end: "18:00" },
    { name: "Night", start: "20:00", end: "23:00" },
  ],
} as const;

export const demoDateRange = new Intl.DateTimeFormat("en-GB",{
  day: "numeric", month: "short", year: "numeric", timeZone: "UTC",
}).formatRange(new Date(studio.firstSession), new Date(studio.lastSession)).replace(/\s+/gu, " ");

// Keep the existing room identity in inventory and historical transactions.
export function roomLabel(name: string) {
  return studio.rooms.find(item => item.name === name)?.title ?? name;
}
