"use client";

import Link from "next/link";
import { useRef, useState } from "react";

import { clearHold, practiceRequest, rememberHold, type Offer } from "./practice";
import type { PackageOffer, PackageCode } from "../booking/pax";

type Checkout = {
  room:Offer; packageOffer:PackageOffer; date:string; time:string; method:"fpx"|"qr";
  quote:{packageCode:PackageCode;rateVersion:string;ruleVersion:string;terms:string;totalSen:number;feeSen:number};
  nonInfants:number; infants:number;
  onHold:()=>void; refresh:()=>void;
};

export function GuestFields({canContinue,practice,customer=false,publicCheckout=false,checkout}: {
  canContinue:boolean;practice:boolean;customer?:boolean;publicCheckout?:boolean;checkout?:Checkout;
}) {
  const fields = useRef<HTMLFieldSetElement>(null);
  const [checked, setChecked] = useState(false);
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const request = useRef<string | null>(null);
  async function validate() {
    const fieldset = fields.current!;
    const inputs = fieldset.querySelectorAll("input");
    if (![...inputs].every(input => input.reportValidity())) return;
    if (!checkout) return setChecked(true);
    const {room,packageOffer,date,time,method,quote,nonInfants,infants} = checkout;
    const field = (name:string) => fieldset.elements.namedItem(name) as HTMLInputElement;
    setBusy(true);
    setError("");
    try {
      const key = request.current ??= crypto.randomUUID();
      try { rememberHold(key); }
      catch { return setError("Please enable browser storage to reserve a session. No hold was requested."); }
      await practiceRequest({action:"hold",key,room:room.id,packageCode:packageOffer.code,
        rateVersion:quote.rateVersion,ruleVersion:quote.ruleVersion,terms:quote.terms,
        date,time,method,total:quote.totalSen,fee:quote.feeSen,accepted:field("accepted").checked,
        name:field("fullName").value,nonInfants,infants,phone:field("phone").value,
        email:field("email").value,notes:field("notes").value},publicCheckout);
      checkout.onHold();
    } catch (e) {
      const code = e instanceof Error ? e.message : "";
      if (code === "423") {
        clearHold();
        setError("Bookings are temporarily disabled. Checking the expected reopening time…");
        checkout.refresh();
      } else if (code === "409" || code === "400") {
        setError(code === "409" ? "The slot or package quote changed. Refresh availability and confirm the current terms." :
          "Check the guest details and participant counts, then try again.");
        checkout.refresh();
      } else setError("Cannot check your hold. Retry here or refresh to check its status.");
    } finally { setBusy(false); }
  }
  return (
    <fieldset ref={fields} disabled={busy} onChange={() => setChecked(false)} className="guests">
      <legend>Guest details</legend>
      {customer && <p>Read our <Link href="/privacy" target="_blank" rel="noopener">privacy notice / <span lang="ms-MY">notis privasi</span></Link> before entering your details.</p>}
      {!customer && <p>{practice ? "Use imaginary details only. This test saves your entries in the test database." : "Practice with sample details only. Nothing is sent or saved."}</p>}
      <label>Full name<input name="fullName" required pattern=".*\S.*" autoComplete="off" /></label>
      <label>Phone number<input name="phone" type="tel" required pattern={"(?=.*[0-9])[0-9+ .\\(\\)\\-]+"} autoComplete="off" /></label>
      <label>Email address<input name="email" type="email" required pattern=".+@.+[.].+" autoComplete="off" /></label>
      <label>Special requests (optional)
        <textarea name="notes" rows={3} aria-describedby="requests" />
      </label>
      <p id="requests">We’ll do our best to accommodate reasonable requests within our team’s capabilities. We can’t guarantee every request.</p>
      {checkout && <><p className="booking-terms">{checkout.room.content}</p>
        <label><input type="checkbox" name="accepted" required /> I accept these {customer ? "booking" : "test"} terms.</label></>}
      {error && <p role="alert">{error}</p>}
      <button className="primary" type="button" disabled={!canContinue || busy} onClick={validate}>{busy ? "Checking…" :
        customer ? "Hold for 10 minutes" : practice ? "Hold for 10 minutes · Test" : "Check sample details"}</button>
      {checked && <p role="status">Details checked. No booking was made.</p>}
    </fieldset>
  );
}
