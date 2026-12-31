"use client";

import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { ringgit } from "../../booking/preview";
import { DashboardError, request } from "./request";
import { amountInSen } from "./money";

export type StudioPayment = {id:string; amountSen:number; method:string; recordedAt:string};
export type PaymentResult = {payment:StudioPayment; studioPaidSen:number; balanceDueSen:number};

export function PaymentDialog({reference,name,packageName,nonInfantCount,infantCount,legacy,
  revision,studioPaidSen,balanceDueSen,onClose,onRecorded,onExpired}:{
  reference:string;name:string;packageName:string;nonInfantCount:number|null;infantCount:number|null;
  legacy:boolean;revision:number;studioPaidSen:number;balanceDueSen:number;
  onClose:()=>void;onRecorded:(result:PaymentResult)=>void;onExpired:()=>void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const attempt = useRef<{details:string;key:string} | null>(null);
  useEffect(()=>{
    const modal = dialog.current;
    if (!modal?.open) modal?.showModal();
  },[]);

  async function record(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (busy) return;
    const details = new FormData(event.currentTarget);
    const amountSen = amountInSen(String(details.get("amount")??""));
    const method = String(details.get("method")??"").trim();
    if (amountSen<1 || amountSen>balanceDueSen) {
      setError(`Enter an amount between RM0.01 and ${ringgit(balanceDueSen)}, with up to two decimal places.`);
      return;
    }
    if (!method) { setError("Enter the method the customer used."); return; }

    const payload = {action:"record-payment",reference,amountSen,method,revision,studioPaidSen};
    const signature = JSON.stringify(payload);
    if (attempt.current?.details!==signature) attempt.current = {details:signature,key:crypto.randomUUID()};
    setBusy(true);
    setError("");
    try {
      const result = await request<PaymentResult>({...payload,key:attempt.current.key});
      dialog.current?.close();
      onRecorded(result);
    } catch (e) {
      if (e instanceof DashboardError && e.status===401) { onExpired(); return; }
      if (e instanceof DashboardError && e.status===409)
        setError("The booking or balance changed. Close this form and reload the schedule before recording.");
      else if (e instanceof DashboardError && e.status===403)
        setError("Your account cannot record studio payments.");
      else setError("Could not verify the save. Retry with the same details or check the payment history.");
    } finally { setBusy(false); }
  }

  return (
    <dialog ref={dialog} aria-labelledby="record-payment-title" onClose={onClose}
      onCancel={event=>{if(busy) event.preventDefault();}}>
      <form className="admin-cancel" onSubmit={record}>
        <h2 id="record-payment-title">Record studio payment</h2>
        <p>{name} · {packageName}</p>
        <p>{legacy ? "Participant categories are not recorded for this legacy booking." :
          `${nonInfantCount} aged 2+ and ${infantCount} under 2`}</p>
        <p>{ringgit(balanceDueSen)} remaining at the studio</p>
        <p>Enter an amount you already received at the studio.</p>
        <label>Amount collected (RM)
          <input name="amount" inputMode="decimal" placeholder="0.00" maxLength={11} disabled={busy} required />
        </label>
        <label>Payment method
          <input name="method" maxLength={40} placeholder="e.g. Cash or DuitNow QR" disabled={busy} required />
        </label>
        {error && <p role="alert" className="admin-message">{error}</p>}
        <div className="admin-actions">
          <button type="button" className="admin-button secondary" disabled={busy}
            onClick={()=>dialog.current?.close()}>Close</button>
          <button className="admin-button" disabled={busy}>Save payment</button>
        </div>
      </form>
    </dialog>
  );
}
