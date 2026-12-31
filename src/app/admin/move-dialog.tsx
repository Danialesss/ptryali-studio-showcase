"use client";

import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { roomLabel } from "../../config/studio";
import { ringgit } from "../../booking/preview";
import { DashboardError, request } from "./request";

type Options = {
  rooms:{id:string;name:string;priceSen:number;times:string[]}[];
  depositSen:number; studioPaidSen:number; revision:number; currentRoom:string; currentStart:string; approvalRequired:boolean;
};
export type MoveResult = {date:string;room:string;time:string;balanceSen:number;reviewSen:number;paymentReview:boolean};

export function MoveDialog({reference,initialDate,name,onClose,onMoved,onExpired}:{
  reference:string;initialDate:string;name:string;onClose:()=>void;
  onMoved:(move:MoveResult)=>void;onExpired:()=>void;
}) {
  const [date,setDate] = useState(initialDate);
  const [options,setOptions] = useState<Options>();
  const [roomId,setRoom] = useState("");
  const [time,setTime] = useState("");
  const [needsApproval,setNeedsApproval] = useState(false);
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const dialog = useRef<HTMLDialogElement>(null);
  const attempt = useRef<{details:string;key:string} | null>(null);
  const room = options?.rooms.find(r=>r.id===roomId);

  useEffect(()=>{
    const modal = dialog.current;
    if (!modal?.open) modal?.showModal();
  },[]);

  async function load(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setOptions(undefined);
    setError("");
    setBusy(true);
    try {
      const next = await request<Options>({action:"move-options",reference,date});
      setOptions(next);
      setRoom(next.rooms.find(r=>r.name===next.currentRoom)?.id ?? next.rooms[0]?.id ?? "");
      setTime("");
      setNeedsApproval(next.approvalRequired);
    } catch (e) {
      if (e instanceof DashboardError && e.status===401) onExpired();
      else setError("Could not load available times. Check that the booking is still confirmed and try again.");
    } finally { setBusy(false); }
  }

  async function save(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!room || !options || !time || busy) return;
    const fields = new FormData(event.currentTarget);
    const payload = {action:"move",reference,date,room:room.id,time,priceSen:room.priceSen,
      revision:options.revision,channel:fields.get("channel"),approved:fields.get("approved")==="on",
      studioPaidSen:options.studioPaidSen,paymentAcknowledged:fields.get("payment-reviewed")==="on"};
    const details = JSON.stringify(payload);
    if (attempt.current?.details!==details) attempt.current = {details,key:crypto.randomUUID()};
    setBusy(true);
    setError("");
    try {
      const result = await request<MoveResult>({...payload,key:attempt.current.key});
      dialog.current?.close();
      onMoved(result);
    } catch (e) {
      if (e instanceof DashboardError) {
        if (e.status===401) { onExpired(); return; }
        if (e.reason==="management-approval") {
          setNeedsApproval(true);
          setError("The booking now requires management approval. Review it before confirming.");
          return;
        }
        if (e.status===409) {
          const message = e.reason==="payments-changed" ? "Studio payments changed. Find available times again and review the balance."
            : e.reason==="payment-review" ? "Review the amount already paid before confirming."
            : e.reason==="slot-taken" ? "That slot has been taken. Find available times again."
            : "The booking, price or availability changed. Find available times again.";
          setError(message);
          return;
        }
        if (e.status===403) { setError("Your account does not have permission to move this booking."); return; }
      }
      setError("Could not verify the move. You can retry with the same details or check the schedule.");
    } finally { setBusy(false); }
  }

  const difference = options && room ? room.priceSen-options.depositSen-options.studioPaidSen : 0;

  return (
    <dialog ref={dialog} aria-labelledby="move-title" className="admin-move" onClose={onClose}
      onCancel={event=>{if(busy) event.preventDefault();}}>
      <h2 id="move-title">Reschedule booking</h2>
      <p>{name}</p>
      {options && <p>Current session · {roomLabel(options.currentRoom)} · {options.currentStart} MYT</p>}
      <form className="admin-cancel" onSubmit={load}>
        <label>New session date
          <input type="date" value={date} required disabled={busy}
            onChange={e=>{setDate(e.target.value);setOptions(undefined);}} />
        </label>
        <button className="admin-button secondary" disabled={busy}>Find available times</button>
      </form>
      {error && <p className="admin-message" role="alert">{error}</p>}
      {options && !options.rooms.length && <p role="status">No active rooms fit this group.</p>}
      {options && room && (
        <form className="admin-cancel" onSubmit={save}>
          <div className="admin-field">
            <label htmlFor="move-room">Destination room</label>
            <select id="move-room" value={roomId} disabled={busy} onChange={e=>{setRoom(e.target.value);setTime("");}}>
              {options.rooms.map(r=><option value={r.id} key={r.id}>{roomLabel(r.name)}</option>)}
            </select>
          </div>
          <div className="admin-field">
            <label htmlFor="move-time">New session time (Malaysia time)</label>
            <select id="move-time" value={time} disabled={busy} required onChange={e=>setTime(e.target.value)}>
              <option value="">{room.times.length?"Select a time":"No available times"}</option>
              {room.times.map(start=><option key={start}>{start}</option>)}
            </select>
          </div>
          <dl className="admin-amounts">
            <div><dt>Session price</dt><dd>{ringgit(room.priceSen)}</dd></div>
            <div><dt>Original deposit carried over</dt><dd>{ringgit(options.depositSen)}</dd></div>
            {!!options.studioPaidSen && <div><dt>Studio payments carried over</dt><dd>{ringgit(options.studioPaidSen)}</dd></div>}
            <div><dt>Balance at studio</dt><dd>{ringgit(Math.max(0,difference))}</dd></div>
          </dl>
          {difference<0 && <p role="status">Review required. Total payments exceed the new price by {ringgit(-difference)}. This move issues no refund.</p>}
          {!!options.studioPaidSen && <label className="admin-approval">
            <input type="checkbox" name="payment-reviewed" required disabled={busy} />
            I reviewed the studio payments already collected and the revised balance.
          </label>}
          <div className="admin-field">
            <label htmlFor="move-channel">Customer request channel</label>
            <select id="move-channel" name="channel" required defaultValue="" disabled={busy}>
              <option value="">Select a channel</option>
              <option value="email">Email</option><option value="phone">Phone</option><option value="text">Text</option>
            </select>
          </div>
          {needsApproval && <label className="admin-approval">
            <input type="checkbox" name="approved" required disabled={busy} />
            I approve this late or repeat change as the owner.
          </label>}
          <button className="admin-button" disabled={busy || !time}>Confirm reschedule</button>
        </form>
      )}
      <button type="button" className="admin-button secondary admin-move-close" disabled={busy}
        onClick={()=>dialog.current?.close()}>Close</button>
    </dialog>
  );
}
