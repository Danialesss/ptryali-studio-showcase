"use client";

import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { ringgit } from "../../booking/preview";
import { DashboardError, request } from "./request";

type PackageDetails = {
  packageCode:string|null;packageName:string;nonInfantCount:number|null;infantCount:number|null;
  legacy:boolean;adjustmentNo:number;
};
type ArrivalQuote = {
  packageCode:"couple"|"family";basePriceSen:number;additionalPax:number;paxSurchargeSen:number;
  totalSen:number;depositSen:number;studioPaidSen:number;balanceSen:number;
  nonInfantCount:number;infantCount:number;adjustmentNo:number;revision:number;
};

export function ArrivalDialog({reference,name,packageDetails,onClose,onSaved,onExpired}:{
  reference:string;name:string;packageDetails:PackageDetails;
  onClose:()=>void;onSaved:()=>void;onExpired:()=>void;
}) {
  const dialog=useRef<HTMLDialogElement>(null);
  const attempt=useRef<{signature:string;key:string}|null>(null);
  const initialCode=packageDetails.packageCode==="couple"?"couple":"family";
  const [packageCode,setPackageCode]=useState<"couple"|"family">(initialCode);
  const [nonInfants,setNonInfants]=useState(String(packageDetails.nonInfantCount??""));
  const [infants,setInfants]=useState(String(packageDetails.infantCount??""));
  const [reason,setReason]=useState("");
  const [quoteResult,setQuoteResult]=useState<{signature:string;quote?:ArrivalQuote;error?:string}>();
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState("");
  const nonInfantCount=nonInfants===""?NaN:Number(nonInfants);
  const infantCount=infants===""?NaN:Number(infants);
  const validCounts=Number.isSafeInteger(nonInfantCount)&&Number.isSafeInteger(infantCount)&&
    nonInfantCount>=1&&infantCount>=0&&nonInfantCount+infantCount<=20;
  const quoteSignature=JSON.stringify([reference,packageCode,nonInfantCount,infantCount]);
  const quote=quoteResult?.signature===quoteSignature?quoteResult.quote:undefined;
  const quoteError=quoteResult?.signature===quoteSignature?quoteResult.error:"";
  const quoteBusy=validCounts&&!quote&&!quoteError;

  useEffect(()=>{
    const modal=dialog.current;
    if (!modal?.open) modal?.showModal();
  },[]);

  useEffect(()=>{
    if (!validCounts) return;
    let active=true;
    request<ArrivalQuote>({action:"arrival-quote",reference,packageCode,
      nonInfants:nonInfantCount,infants:infantCount}).then(value=>{
      if (active) setQuoteResult({signature:quoteSignature,quote:value});
    }).catch(failure=>{
      if (!active) return;
      if (failure instanceof DashboardError && failure.status===401) {
        onExpired();
        return;
      }
      if (failure instanceof DashboardError && failure.reason==="arrival-review")
        setQuoteResult({signature:quoteSignature,error:"This change needs owner review."});
      else if (failure instanceof DashboardError && failure.status===409)
        setQuoteResult({signature:quoteSignature,error:"The booking changed. Close this form and reload the schedule."});
      else setQuoteResult({signature:quoteSignature,error:"These counts do not fit the booking-time package rules or room capacity."});
    });
    return ()=>{active=false;};
  },[reference,packageCode,nonInfantCount,infantCount,validCounts,quoteSignature,onExpired]);

  async function save(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!quote || busy || reason.trim().length<1) return;
    const payload={action:"arrival-adjustment",reference,packageCode,nonInfants:nonInfantCount,
      infants:infantCount,reason:reason.trim(),revision:quote.revision,
      adjustmentNo:quote.adjustmentNo,totalSen:quote.totalSen};
    const signature=JSON.stringify(payload);
    if (attempt.current?.signature!==signature)
      attempt.current={signature,key:crypto.randomUUID()};
    setBusy(true);
    setError("");
    try {
      await request({...payload,key:attempt.current.key});
      dialog.current?.close();
      onSaved();
    } catch (failure) {
      if (failure instanceof DashboardError && failure.status===401) {
        onExpired();
        return;
      }
      if (failure instanceof DashboardError && failure.reason==="arrival-review")
        setError("This legacy booking needs owner review before arrival changes.");
      else if (failure instanceof DashboardError && failure.status===409)
        setError("The booking or arrival quote changed. Close this form and reload the schedule.");
      else if (failure instanceof DashboardError && failure.status===403)
        setError("Your account cannot record arrival adjustments.");
      else setError("Could not verify the adjustment. Retry with the same details or reload the booking.");
    } finally {setBusy(false);}
  }

  const changed=!!quote && (packageCode!==packageDetails.packageCode ||
    nonInfantCount!==packageDetails.nonInfantCount || infantCount!==packageDetails.infantCount);
  return (
    <dialog ref={dialog} aria-labelledby="arrival-title" className="admin-move" onClose={onClose}
      onCancel={event=>{if(busy) event.preventDefault();}}>
      <h2 id="arrival-title">Record arrival adjustment</h2>
      <p>{name} · {packageDetails.packageName}</p>
      <p>Booking-time rates and rules apply. Original deposit and recorded studio payments are credited; no second deposit is collected. Participant counts cannot be reduced.</p>
      <form className="admin-cancel" onSubmit={save}>
        <label>Package
          <select value={packageCode} disabled={busy || packageDetails.packageCode!=="couple"}
            onChange={event=>{setPackageCode(event.target.value as "couple"|"family");setError("");}}>
            {packageDetails.packageCode==="couple" && <option value="couple">Couple Package</option>}
            <option value="family">Family Package</option>
          </select>
        </label>
        <label>Age 2 and above
          <input type="number" min="1" max="20" step="1" value={nonInfants} disabled={busy}
            onChange={event=>{setNonInfants(event.target.value);setError("");}} />
        </label>
        <label>Under 2 years old
          <input type="number" min="0" max="20" step="1" value={infants} disabled={busy}
            onChange={event=>{setInfants(event.target.value);setError("");}} />
        </label>
        <label>Reason for adjustment
          <input value={reason} maxLength={240} required disabled={busy}
            onChange={event=>setReason(event.target.value)} />
        </label>
        {quoteBusy && <p role="status">Checking the booking-time package quote…</p>}
        {quoteError && <p role="alert" className="admin-message">{quoteError}</p>}
        {quote && <dl className="admin-amounts">
          <div><dt>New package total</dt><dd>{ringgit(quote.totalSen)}</dd></div>
          <div><dt>Original verified deposit credited</dt><dd>{ringgit(quote.depositSen)}</dd></div>
          {quote.studioPaidSen>0 && <div><dt>Studio payments credited</dt><dd>{ringgit(quote.studioPaidSen)}</dd></div>}
          <div><dt>Remaining balance</dt><dd>{ringgit(quote.balanceSen)}</dd></div>
        </dl>}
        {error && <p role="alert" className="admin-message">{error}</p>}
        <div className="admin-actions">
          <button type="button" className="admin-button secondary" disabled={busy}
            onClick={()=>dialog.current?.close()}>Close</button>
          <button className="admin-button" disabled={busy || quoteBusy || !quote || !changed || !reason.trim()}>
            Save adjustment
          </button>
        </div>
      </form>
    </dialog>
  );
}
