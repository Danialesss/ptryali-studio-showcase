"use client";

import { useEffect, useRef, useState } from "react";
import { ringgit } from "../../booking/preview";
import { roomLabel } from "../../config/studio";
import { DashboardError, request } from "./request";

const reasons = {
  "expired-hold":"Payment verified after hold expired",
  "duplicate-payment":"Multiple successful payments",
  "quote-mismatch":"Payment details differ from booking",
  "unlinked-bill":"Bill creation could not be verified",
  "lookup-failed":"Payment verification retries exhausted",
  "provider-pending":"ToyyibPay still reports a pending payment",
};

type Issue = {
  reason:keyof typeof reasons; reference:string; room:string; startsAt:string; expectedSen:number;
  amountSen:number|null; currency:string|null; channel:string|null; bill:string|null; invoice:string|null;
};
type Review = {total:number;items:Issue[]};
const malaysiaTime = new Intl.DateTimeFormat("en-MY",{
  dateStyle:"medium",timeStyle:"short",timeZone:"Asia/Kuala_Lumpur",
});

export function SandboxPaymentReview({onAccessLost,production=false}:{onAccessLost:()=>void;production?:boolean}) {
  const [page,setPage] = useState(0);
  const [refresh,setRefresh] = useState(0);
  const [data,setData] = useState<Review>();
  const [busy,setBusy] = useState(true);
  const [error,setError] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);

  useEffect(()=>{heading.current?.focus();},[]);
  useEffect(()=>{
    let active=true;
    request<Review>({action:"payment-review",page}).then(review=>{
      if (active) setData(review);
    }).catch(failure=>{
      if (!active) return;
      if (failure instanceof DashboardError && [401,403].includes(failure.status)) onAccessLost();
      else setError(true);
    }).finally(()=>{if (active) setBusy(false);});
    return ()=>{active=false;};
  },[page,refresh,onAccessLost]);

  function load(nextPage:number) {
    setBusy(true);
    setError(false);
    setPage(nextPage);
    setRefresh(value=>value+1);
  }

  return <div className="admin-settings">
    <section className="admin-panel" aria-label="Payments needing review" aria-busy={busy}>
      <h2 ref={heading} tabIndex={-1}>Needs review</h2>
      <p>Compare flagged payments with {production ? "your ToyyibPay dashboard" : "the ToyyibPay sandbox"} before deciding what to do.</p>
      {busy && <p role="status">Loading payment review…</p>}
      {error && <p role="alert" className="admin-message">Payment review is temporarily unavailable.</p>}
      {!busy && !error && data && <>
        <p role="status">{data.total===0 ? "No payments need review." :
          `${data.total} ${data.total===1?"item needs":"items need"} review`}</p>
        {data.total>0 && !data.items.length && <p>No items on this page.</p>}
        <ul className="admin-closures">{data.items.map(item=><li key={item.invoice ?? item.reference}>
          <h3>{reasons[item.reason]}</h3>
          <p>{roomLabel(item.room)} · {malaysiaTime.format(new Date(item.startsAt))} MYT</p>
          <p>Booking reference <code>{item.reference}</code></p>
          <p>Expected online total {ringgit(item.expectedSen)}</p>
          {item.amountSen!==null && <p>Provider amount {item.currency==="MYR" ? ringgit(item.amountSen) :
            `${item.currency} ${(item.amountSen/100).toFixed(2)}`} · {item.channel}</p>}
          {item.bill && <p>ToyyibPay bill <code>{item.bill}</code></p>}
          {item.invoice && <p>Transaction <code>{item.invoice}</code></p>}
        </li>)}</ul>
      </>}
      <div className="admin-actions">
        <button className="admin-button secondary" disabled={busy} onClick={()=>load(page)}>Refresh</button>
        {page>0 && <button className="admin-button secondary" disabled={busy} onClick={()=>load(page-1)}>Previous page</button>}
        {!!data && (page+1)*25<data.total && <button className="admin-button secondary" disabled={busy}
          onClick={()=>load(page+1)}>Next page</button>}
      </div>
    </section>
  </div>;
}
