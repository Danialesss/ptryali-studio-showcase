"use client";

import { useEffect, useRef, useState } from "react";
import { DashboardError, request } from "./request";

type Email = {
  id:string; state:"preview"|"queued"|"captured"|"review"|"skipped"; reason:string|null;
  summaryDay:string|null; reference:string|null; payload:{to:string;subject:string;text:string}|null;
};

const status = {preview:"Offline sample · No message sent",queued:"Queued",captured:"Captured locally",review:"Needs review",skipped:"Skipped"};
const reasons:Record<string,string> = {
  "booking-cancelled":"Booking cancelled before delivery could be confirmed.",
  "booking-changed":"Booking changed during an email attempt. Check the current session details.",
  "session-started":"The session started before the confirmation could be sent.",
  "delivery-unverified":"Delivery could not be verified after retries.",
  "retrying":"Delivery is temporarily unavailable. A retry is scheduled.",
  "template-unavailable":"The confirmation could not be prepared.",
  "at-risk":"This confirmation may arrive after the session starts.",
};

export function SandboxEmails({onAccessLost}:{onAccessLost:()=>void}) {
  const [data,setData] = useState<Email[]>();
  const [revision,refresh] = useState(0);
  const [loading,setLoading] = useState(true);
  const [error,setError] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(()=>{heading.current?.focus();},[]);
  useEffect(()=>{
    let active = true;
    request<Email[]>({action:"sandbox-emails"}).then(items=>{
      if (active) setData(items);
    }).catch(failure=>{
      if (!active) return;
      if (failure instanceof DashboardError && [401,403].includes(failure.status)) onAccessLost();
      else setError(true);
    }).finally(()=>{if (active) setLoading(false);});
    return ()=>{active=false;};
  },[onAccessLost,revision]);

  return <div className="admin-settings">
    <section className="admin-panel" aria-label="Sandbox email outbox" aria-busy={loading}>
      <h2 ref={heading} tabIndex={-1}>Sandbox email outbox</h2>
      <p>Preview customer confirmations and the daily summary. Messages are captured on this computer.</p>
      {loading && <p role="status">Loading email activity…</p>}
      {error && <p role="alert" className="admin-message">Email activity is temporarily unavailable.</p>}
      {!loading && !error && data && (data.length===0 ? <p role="status">No emails yet.</p> :
        <ul className="admin-closures">{data.map(item=><li key={item.id}>
          <h3>{item.summaryDay ? `Daily summary · ${item.summaryDay}` : "Customer confirmation"}</h3>
          <p>{status[item.state]}{item.reason ? ` · ${reasons[item.reason] ?? "Check this email."}` : ""}</p>
          {item.reference && <p>Booking <code>{item.reference}</code></p>}
          {item.payload && <details>
            <summary>Read email</summary>
            <p>To {item.payload.to}</p><p>{item.payload.subject}</p>
            <pre className="admin-email-body">{item.payload.text}</pre>
          </details>}
        </li>)}</ul>)}
      <button className="admin-button secondary" disabled={loading} onClick={()=>{
        setLoading(true);setError(false);refresh(value=>value+1);
      }}>Refresh</button>
    </section>
  </div>;
}
