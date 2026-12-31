import { studio } from "../config/studio.ts";
import { samplePackages } from "./pax.ts";

// Synthetic examples only. SQL is authoritative for reservations and amounts.
export const examples = studio.rooms.map((room,index) => ({
  ...room,id:"preview-studio-"+index,offers:samplePackages,
}));

export function sampleQuote(price: number, method: "fpx" | "qr",
  fees: { fpxSen: number | null; qrBasisPoints: number | null } = {fpxSen:100,qrBasisPoints:100}) {
  if (!Number.isSafeInteger(price) || price < 1 || price > 2147483647) {
    throw new RangeError("Expected a positive integer price in sen");
  }
  if (method !== "fpx" && method !== "qr") throw new RangeError("Unknown payment method");
  const deposit = Number((BigInt(price) * 30n + 50n) / 100n);
  const fee = method === "fpx" ? (fees.fpxSen ?? 0) :
    Number((BigInt(deposit) * BigInt(fees.qrBasisPoints ?? 0) + 5000n) / 10000n);
  return { deposit, fee, online: deposit + fee, balance: price - deposit };
}

export function ringgit(sen: number) {
  if (!Number.isSafeInteger(sen) || sen < 0) throw new RangeError("Invalid sen");
  const digits = String(sen).padStart(3, "0");
  return `RM${digits.slice(0, -2)}.${digits.slice(-2)}`;
}

// Draw an example local day. Never use browser output to authorize a reservation.
function minutes(value: string) {
  return Number(value.slice(0, 2)) * 60 + Number(value.slice(3));
}

function clock(minute: number) {
  return [Math.floor(minute / 60), minute % 60].map(n => String(n).padStart(2, "0")).join(":");
}

export const sampleWindows = studio.windows.map(({ name, start, end }) => {
  const occupied = studio.sessionMinutes + studio.cleaningMinutes;
  const slots = [];
  for (let time = minutes(start); time + occupied <= minutes(end); time += occupied) {
    slots.push({ start: clock(time), end: clock(time + studio.sessionMinutes) });
  }
  return { name, slots };
});
