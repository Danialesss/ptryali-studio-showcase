"use client";

import { useEffect, useRef, useState, type FormEvent } from "react";
import { bookingTimeLabel } from "../../booking/calendar";
import { DashboardError, request } from "./request";

type Availability = {
  version:string;
  opensAt:string;
  pause:{until:string;reason:string}|null;
};

export function BookingAvailability({onAccessLost}:{onAccessLost:()=>void}) {
  const [data,setData] = useState<Availability>();
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState("");
  const [message,setMessage] = useState("");
  const [refresh,refreshStatus] = useState(0);
  const dialog = useRef<HTMLDialogElement>(null);
  const form = useRef<HTMLFormElement>(null);
  const pausedUntil = data?.pause?.until;

  useEffect(()=>{
    let active=true;
    request<Availability>({action:"booking-availability",operation:"status"}).then(status=>{
      if (active) setData(status);
    }).catch(err=>{
      if (!active) return;
      if (err instanceof DashboardError && [401,403].includes(err.status)) onAccessLost();
      else setError("Could not load booking availability. Please reload and try again.");
    });
    return ()=>{ active=false; };
  },[refresh,onAccessLost]);

  useEffect(()=>{
    if (!pausedUntil) return;
    const duration = Math.min(2147483647,Math.max(5000,Date.parse(pausedUntil)-Date.now()));
    const timer = window.setTimeout(()=>refreshStatus(value=>value+1),duration);
    return ()=>window.clearTimeout(timer);
  },[pausedUntil,refresh]);

  async function change(operation:"pause"|"resume", fields?:{minutes:number;reason:string}) {
    if (!data || busy) return;
    setBusy(true);
    setError("");
    setMessage("");
    try {
      const state=await request<Availability>({action:"booking-availability",operation,version:data.version,...fields});
      setData(state);
      dialog.current?.close();
      setMessage(operation==="pause" ? "New bookings are temporarily disabled." : "The booking pause has been cleared.");
    } catch (err) {
      if (err instanceof DashboardError && [401,403].includes(err.status)) onAccessLost();
      else if (err instanceof DashboardError && err.status===409) {
        dialog.current?.close();
        setError("Booking availability changed in another session. Review the current status and try again.");
        refreshStatus(value=>value+1);
      } else setError("Could not verify this change. Reload booking availability before trying again.");
    } finally { setBusy(false); }
  }

  function pause(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const fields=new FormData(event.currentTarget);
    const reason=String(fields.get("reason")??"").trim();
    const minutes=Number(fields.get("duration"))*Number(fields.get("unit"));
    if (!reason || !Number.isInteger(minutes) || minutes<1 || minutes>2147483647) {
      setError("Enter a whole number for the duration and a reason for customers.");
      return;
    }
    void change("pause",{minutes,reason});
  }

  return <div className="admin-settings">
    <section className="admin-panel" aria-label="Public booking status" aria-busy={busy}>
      <h2>Public booking status</h2>
      {message && <p role="status" className="admin-message">{message}</p>}
      {error && <p role="alert" className="admin-message">{error}</p>}
      {!data && !error && <p role="status">Loading booking availability…</p>}
      {data && <>
        {data.pause ? <>
          <p><strong>New bookings are temporarily disabled.</strong></p>
          <p>Pause ends {bookingTimeLabel(Date.parse(data.pause.until))}.</p>
          <p className="booking-pause-reason">Reason shown to customers. {data.pause.reason}</p>
        </> : <p><strong>No booking pause is active.</strong></p>}
        <p className="admin-muted">Scheduled opening is {bookingTimeLabel(Date.parse(data.opensAt))}. A pause stops new reservations for both studios. Existing holds and payments can continue.</p>
        <div className="admin-actions">
          <button type="button" className="admin-button" disabled={busy} onClick={()=>{
            setError("");
            form.current?.reset();
            dialog.current?.showModal();
          }}>{data.pause ? "Edit booking pause" : "Disable bookings"}</button>
          {data.pause && <button type="button" className="admin-button secondary" disabled={busy}
            onClick={()=>void change("resume")}>Enable bookings</button>}
          <button type="button" className="admin-button secondary" disabled={busy} onClick={()=>{
            setError("");
            refreshStatus(value=>value+1);
          }}>Reload booking availability</button>
        </div>
      </>}
      {!data && error && <button type="button" className="admin-button secondary"
        onClick={()=>{setError("");refreshStatus(value=>value+1);}}>Reload booking availability</button>}
    </section>
    <dialog ref={dialog} aria-labelledby="pause-title" className="admin-move"
      onCancel={event=>{if(busy) event.preventDefault();}}>
      <h2 id="pause-title">{data?.pause ? "Edit booking pause" : "Disable new bookings"}</h2>
      <p>The pause starts when you confirm. New bookings resume automatically when it ends, subject to the normal schedule.</p>
      <form className="admin-cancel" ref={form} onSubmit={pause}>
        <div className="admin-time-range">
          <label>Duration <input name="duration" type="number" min={1} step={1} defaultValue={30} required disabled={busy}/></label>
          <label>Unit <select name="unit" defaultValue="1" disabled={busy}>
            <option value="1">Minutes</option><option value="60">Hours</option><option value="1440">Days</option>
          </select></label>
        </div>
        <label>Public reason <textarea name="reason" rows={3} maxLength={240} required disabled={busy}
          defaultValue={data?.pause?.reason ?? "Maintenance work"} /></label>
        {error && <p role="alert" className="admin-message">{error}</p>}
        <div className="admin-actions">
          <button type="button" className="admin-button secondary" disabled={busy}
            onClick={()=>{setError("");dialog.current?.close();}}>Cancel</button>
          <button className="admin-button" disabled={busy}>{busy ? "Saving…" : "Confirm booking pause"}</button>
        </div>
      </form>
    </dialog>
  </div>;
}
