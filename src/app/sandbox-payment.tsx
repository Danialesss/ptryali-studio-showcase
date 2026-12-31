"use client";

import { useEffect, useRef, useState } from "react";
import { ringgit } from "../booking/preview";
import { clearHold, currentHold } from "./practice";
import { roomLabel } from "../config/studio";
import { paxNotice } from "../booking/pax";

type Status = {
  state:"held"|"creating"|"pending"|"confirmed"|"review"|"expired"|"cancelled";
  reference:string;room:string;start:string;online:number;balance:number;seconds:number;verificationPending?:boolean;
  packageCode?:string|null;packageName?:string;legacy?:boolean;
  adjustedTotalSen?:number;priceSen?:number;depositSen?:number;surchargeSen?:number;pax?:number;
  nonInfantCount?:number|null;infantCount?:number|null;additionalPax?:number;paxSurchargeSen?:number;
  method?:"qr"|"fpx";
  email?:{state:"queued"|"sending"|"accepted"|"captured"|"review";estimatedDay:string|null}|null;
};


async function paymentRequest(action:"start"|"status",publicCheckout:boolean) {
  const response = await fetch(publicCheckout ? "/api/booking/payment" : "/api/sandbox-payment",{
    method:"POST",headers:{"Content-Type":"application/json"},redirect:"error",
    signal:AbortSignal.timeout(10000),body:JSON.stringify({action,key:currentHold()}),
  });
  if (!response.ok) throw Error(String(response.status));
  return response.json();
}

export function SandboxPayment({onEnd,publicCheckout=false,simulatedCheckout=false,stagingQr=false}: {
  onEnd:()=>void;publicCheckout?:boolean;simulatedCheckout?:boolean;stagingQr?:boolean;
}) {
  const test = !publicCheckout || simulatedCheckout;
  const panel = useRef<HTMLDivElement>(null);
  const [status,setStatus] = useState<Status>();
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const [revision,refresh] = useState(0);

  useEffect(()=>{panel.current?.focus();},[]);
  useEffect(()=>{
    let active = true;
    let timer:number;
    async function check() {
      try {
        const data:Status = await paymentRequest("status",publicCheckout);
        if (!active) return;
        setStatus(data);
        if (!["held","creating","pending"].includes(data.state) &&
          !["queued","sending"].includes(data.email?.state ?? "")) return;
      } catch (failure) {
        if (!active) return;
        if (failure instanceof Error && ["404","400"].includes(failure.message)) {
          clearHold();onEnd();return;
        }
        setError("Payment status is temporarily unavailable. Checking again…");
      }
      timer=window.setTimeout(check,6000);
    }
    void check();
    return ()=>{active=false;clearTimeout(timer);};
  },[onEnd,revision,publicCheckout]);

  async function start() {
    setBusy(true);
    setError("");
    try {
      const data = await paymentRequest("start",publicCheckout);
      const allowed = simulatedCheckout ? /^\/__payment-simulator\/[A-Za-z0-9]{6,32}$/ :
        stagingQr && status?.method==="qr" ? /^\/__staging-qr\/QrSim[0-9a-f]{27}$/ :
        publicCheckout ? /^https:\/\/toyyibpay\.com\/[A-Za-z0-9]{6,32}$/ : /^https:\/\/dev\.toyyibpay\.com\/[A-Za-z0-9]{6,32}$/;
      if (typeof data.url==="string" && allowed.test(data.url)) {
        window.location.assign(data.url);
        return;
      }
      setError("Waiting for ToyyibPay to issue the bill.");
    } catch {
      setError("Could not open the bill. Check its status before trying again.");
    }
    refresh(value=>value+1);
    setBusy(false);
  }

  return <div id="active-test-hold" className="opening" ref={panel} tabIndex={-1} aria-label="Payment status" role="region">
    <h2>{status?.state==="confirmed" ? (test ? "Test booking confirmed" : "Booking confirmed") : test ? "Test deposit" : "Booking deposit"}</h2>
    {status ? <>
      <p>{roomLabel(status.room)} · {status.start} MYT</p>
      {status.packageName && <p>{status.packageName}{status.legacy ? " · legacy record" : ""}</p>}
      {status.priceSen!==undefined && status.depositSen!==undefined && status.surchargeSen!==undefined &&
        <dl>
          <div><dt>Total guests</dt><dd>{status.pax}</dd></div>
          {status.legacy ? <div><dt>Participant categories</dt><dd>Not recorded for this legacy booking</dd></div> : <>
            <div><dt>Age 2 and above</dt><dd>{status.nonInfantCount}</dd></div>
            <div><dt>Under 2 years old</dt><dd>{status.infantCount}</dd></div>
          </>}
          <div><dt>Extra guests</dt><dd>{status.additionalPax}</dd></div>
          <div><dt>Extra charge</dt><dd>{ringgit(status.paxSurchargeSen??0)}</dd></div>
          <div><dt>{test ? "Simulated fee" : "Payment processing fee"}</dt><dd>{ringgit(status.surchargeSen)}</dd></div>
          <div><dt>Total including fee</dt><dd>{ringgit((status.adjustedTotalSen??status.priceSen)+status.surchargeSen)}</dd></div>
          <div><dt>{status.state==="confirmed" ? "Deposit paid" : "Deposit (30%)"}</dt><dd>{ringgit(status.depositSen)}</dd></div>
        </dl>}
      <p>{status.state==="confirmed" ? "Paid online" : "Pay now"} {ringgit(status.online)} · Pay at studio {ringgit(status.balance)}</p>
      <p role="status">{status.verificationPending ? "Checking the payment with ToyyibPay. Please wait before paying again." : {
        confirmed:`Booking reference ${status.reference}`,
        pending:"Waiting for ToyyibPay to verify payment. If you already paid, check status before reopening the bill.",
        creating:"ToyyibPay has not returned the bill yet. Check status before starting another booking.",
        held:stagingQr && status.method==="qr" ? "The slot is on hold. Use the DuitNow QR simulator." :
          publicCheckout ? `The slot is on hold. Choose ${status.method==="qr" ? "DuitNow QR" : "FPX"} on the ToyyibPay payment page.` : "The slot is on hold. Use the ToyyibPay FPX bank simulator.",
        expired:"The hold has expired. A payment received now needs review.",
        review:`Payment needs studio review. Keep this reference ${status.reference}.`,
        cancelled:"This booking was cancelled.",
      }[status.state]}</p>
      {status.state==="confirmed" && <p>{paxNotice}</p>}
      {status.state==="confirmed" && <p>View sample confirmation emails under Email activity in the Owner dashboard.</p>}
      {["held","pending","creating"].includes(status.state) && <p role="timer">About {Math.ceil(status.seconds/60)} min left on this hold</p>}
      {(status.state==="held" || status.state==="pending") && !status.verificationPending &&
        <button className="primary" disabled={busy} onClick={start}>{busy ? "Opening…" :
          stagingQr && status.method==="qr" ? "Open DuitNow QR simulator" :
          publicCheckout ? `Open ${status.method==="qr" ? "DuitNow QR" : "FPX"}${simulatedCheckout ? " simulator" : " on ToyyibPay"}` : "Open FPX sandbox"}</button>}
      {status.state!=="confirmed" && <button type="button" disabled={busy} onClick={()=>{setError("");refresh(value=>value+1);}}>Check status</button>}
      {["confirmed","expired","cancelled","review"].includes(status.state) &&
        <button type="button" onClick={()=>{clearHold();onEnd();}}>Back to the calendar</button>}
    </> : <p role="status">Checking deposit…</p>}
    {error && <p role="alert">{error}</p>}
  </div>;
}
