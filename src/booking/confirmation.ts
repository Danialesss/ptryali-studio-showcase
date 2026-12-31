import { studio, roomLabel } from "../config/studio.ts";
import { confirmationDirections } from "./location.ts";
import { ringgit } from "./preview.ts";
import { paxNotice } from "./pax.ts";

type ConfirmedSession = {
  status: "confirmed";
  paymentStatus: "verified_paid";
  reference: string;
  fullName: string;
  pax: number;
  room: string;
  packageName?:string;
  packageCode?:string|null;
  nonInfantCount?:number|null;
  infantCount?:number|null;
  legacy?:boolean;
  start: Date;
  method: "fpx" | "qr";
  priceSen: number;
  additionalPax?: number;
  paxSurchargeSen?: number;
  depositSen: number;
  surchargeSen: number;
  balanceSen?: number;
  contact: string;
  instructions: string;
  acceptedPolicy: string;
};

export function customerConfirmation(
  booking: ConfirmedSession,
  location: Parameters<typeof confirmationDirections>[0] = studio.location,
  sandbox = false,
) {
  if (booking.status !== "confirmed" || booking.paymentStatus !== "verified_paid") {
    throw new Error("Verified payment and a confirmed booking are required.");
  }
  const directions = sandbox && (!location.address || !location.mapsUrl)
    ? "Studio address and Google Maps directions will be added after the location is confirmed."
    : confirmationDirections(location);
  const end = new Date(booking.start.getTime() + studio.sessionMinutes * 60000);
  const time = new Intl.DateTimeFormat("en-GB",{timeZone:studio.timeZone,timeStyle:"short"});
  const date = booking.start.toLocaleDateString("en-GB",{timeZone:studio.timeZone,dateStyle:"full"});
  return {
    subject: studio.name + " booking confirmed · " + booking.reference,
    text: [
      "Hello " + booking.fullName + ",",
      "Your self-photography session is confirmed. Reference " + booking.reference + ".",
      roomLabel(booking.room) + " · " + booking.pax + " guest(s)",
      booking.legacy || booking.nonInfantCount == null || booking.infantCount == null
        ? (booking.packageName ?? "Legacy package") + " · participant categories were not recorded for this booking."
        : (booking.packageName ?? "Package") + " · " +
          "Age 2 and above " + booking.nonInfantCount + " · Under 2 years old " + booking.infantCount,
      date + " · " + time.format(booking.start) + " – " + time.format(end) + " Malaysia time (30 minutes)",
      "Please arrive 15 minutes early. The scheduled end time stays the same if you arrive late.",
      directions,
      "WhatsApp the studio\n" + studio.location.whatsappUrl,
      "Extra guests " + (booking.additionalPax ?? 0) + " · Extra charge " + ringgit(booking.paxSurchargeSen ?? 0),
      "Booking total " + ringgit(booking.priceSen),
      "Deposit paid " + ringgit(booking.depositSen),
      booking.surchargeSen ? (sandbox ? "Simulated fee " : "Processing fee ") + ringgit(booking.surchargeSen) : "",
      "Paid online via " + (booking.method === "fpx" ? "FPX" : "DuitNow QR") + " " +
        ringgit(booking.depositSen + booking.surchargeSen),
      "Balance at the studio " + ringgit(booking.balanceSen ?? booking.priceSen - booking.depositSen),
      studio.balancePaymentNotice,
      paxNotice,
      booking.instructions, booking.acceptedPolicy, booking.contact, studio.name,
    ].filter(Boolean).join("\n\n"),
  };
}
