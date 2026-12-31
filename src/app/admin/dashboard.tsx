"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { roomLabel, studio } from "../../config/studio";
import { ringgit } from "../../booking/preview";
import { DashboardError, request } from "./request";
import { MoveDialog } from "./move-dialog";
import type { MoveResult } from "./move-dialog";
import { PaymentDialog } from "./payment-dialog";
import type { PaymentResult, StudioPayment } from "./payment-dialog";
import { ArrivalDialog } from "./arrival-dialog";
import { RoomControls } from "./room-controls";
import { BookingAvailability } from "./booking-availability";
import { SandboxPaymentReview } from "./sandbox-payment-review";
import { SandboxEmails } from "./sandbox-emails";

type PackageDetails = {
  packageCode:string|null;packageName:string;nonInfantCount:number|null;infantCount:number|null;
  legacy:boolean;additionalPax?:number|null;paxSurchargeSen?:number|null;adjustedTotalSen?:number;
  adjustmentNo:number;adjustments?:{number:number;packageCode:string;nonInfantCount:number;infantCount:number;
    additionalPax:number;totalSen?:number;reason:string;recordedAt:string}[];
};
type Booking = {
  reference:string; room:string; start:string; name:string; pax:number;
  package:PackageDetails;
  priceSen?:number; depositSen?:number; quotedBalanceSen?:number; reviewSen?:number; revision?:number;
  additionalPax?:number; paxSurchargeSen?:number;
  studioPaidSen?:number; balanceDueSen?:number; arrivalBalanceSen?:number;
  studioPayments?:StudioPayment[]; paymentReview?:boolean;
};
type Schedule = {role:"owner"|"staff"; canCancel:boolean; date:string; sessions:Booking[]};

const dayLabel = (day:string) => new Intl.DateTimeFormat("en-MY",{
  weekday:"long",day:"numeric",month:"long",year:"numeric",timeZone:"UTC",
}).format(new Date(day+"T12:00:00Z"));
const paymentTime = new Intl.DateTimeFormat("en-MY",{
  dateStyle:"medium",timeStyle:"short",timeZone:"Asia/Kuala_Lumpur",
});

export function Dashboard({demo,sandbox,production=false,hosted=false}:{
  demo:boolean;sandbox:boolean;production?:boolean;hosted?:boolean;
}) {
  const [data,setData] = useState<Schedule|null>(null);
  const [date,setDate] = useState("");
  const [room,setRoom] = useState("");
  const [search,setSearch] = useState("");
  const [busy,setBusy] = useState(true);
  const [error,setError] = useState("");
  const [notification,setNotification] = useState("");
  const [selected,setSelected] = useState<Booking|null>(null);
  const [actionError,setActionError] = useState("");
  const [moving,setMoving] = useState<Booking|null>(null);
  const [recording,setRecording] = useState<Booking|null>(null);
  const [adjusting,setAdjusting] = useState<Booking|null>(null);
  const [view,setView] = useState<"schedule"|"rooms"|"availability"|"payments"|"emails">("schedule");
  const confirmation = useRef<HTMLDialogElement>(null);
  const scheduleHeading = useRef<HTMLHeadingElement>(null);
  const ownerAccessLost = useCallback(()=>{
    setData(null);
    setView("schedule");
    setError("An active owner session is required. Sign in again.");
  },[]);

  function show(schedule:Schedule) { setData(schedule); setDate(schedule.date); }

  useEffect(()=>{
    let active = true;
    request<Schedule>({action:"day"}).then(schedule=>{
      if (active) show(schedule);
    }).catch(error=>{
      if (active && !(error instanceof DashboardError && error.status === 401))
        setError("The dashboard is temporarily unavailable. Refresh to try again.");
    }).finally(()=>{ if (active) setBusy(false); });
    return ()=>{active=false;};
  },[]);

  async function run(work:()=>Promise<void>, failure:string, dialog=false) {
    setBusy(true);
    setError("");
    setActionError("");
    setNotification("");
    try { await work(); }
    catch (error) {
      const status = error instanceof DashboardError ? error.status : undefined;
      if (status === 401) {
        confirmation.current?.close();
        setData(null);
        setError(data ? "Your session ended. Sign in again." : "Sign-in details were rejected.");
      } else if (status === 403) {
        if (dialog) setActionError("You do not have permission to cancel this booking.");
        else { setData(null); setError("This account does not have dashboard access."); }
      } else if (dialog) setActionError(failure);
      else setError(status === 429 ? "Too many sign-in attempts. Try again in a minute." : failure);
    } finally { setBusy(false); }
  }

  function credentials(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const fields = new FormData(event.currentTarget);
    event.currentTarget.reset();
    void signIn({email:fields.get("email"),password:fields.get("password")});
  }

  function signIn(input:Record<string,unknown>) {
    return run(async()=>{
      show(await request<Schedule>({action:"sign-in",...input}));
      setRoom("");
      setSearch("");
      setView("schedule");
    },"Sign-in is temporarily unavailable.");
  }

  function cancel(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!selected || busy) return;
    const channel = new FormData(event.currentTarget).get("channel");
    const {reference} = selected;
    void run(async()=>{
      const result = await request<{cancelled:boolean}>({action:"cancel",reference,channel});
      setData(current=>current && {...current,sessions:current.sessions.filter(b=>b.reference!==reference)});
      confirmation.current?.close();
      scheduleHeading.current?.focus();
      setNotification(result.cancelled ? "Booking cancelled. The slot has been released." : "This booking was already cancelled.");
    },"Could not confirm the cancellation. Check the schedule or try again.",true);
  }

  function moved(result:MoveResult) {
    const reference = moving?.reference;
    setMoving(null);
    setData(current=>current && {...current,sessions:current.sessions.filter(b=>b.reference!==reference)});
    setRoom("");
    setSearch("");
    void run(async()=>{
      try { show(await request<Schedule>({action:"day",date:result.date})); }
      catch { setError("The move was saved. Reload the destination date to see the updated schedule."); }
      setNotification(`Booking moved to ${roomLabel(result.room)} on ${dayLabel(result.date)} at ${result.time}.` +
        ` Studio balance ${ringgit(result.balanceSen)}.` +
        (result.paymentReview ? " Studio payments were carried over. Review this change." : "") +
        (result.reviewSen ? ` Excess payment ${ringgit(result.reviewSen)} requires review.` : ""));
      scheduleHeading.current?.focus();
    },"Booking moved. Reload the schedule to see the new session.");
  }

  function recorded(result:PaymentResult) {
    const reference = recording?.reference;
    setRecording(null);
    setData(current=>current && {...current,sessions:current.sessions.map(b=>b.reference===reference
      ? {...b,studioPaidSen:result.studioPaidSen,balanceDueSen:result.balanceDueSen,
          arrivalBalanceSen:result.balanceDueSen,
          studioPayments:current.role==="owner" ? [...(b.studioPayments??[]).filter(p=>p.id!==result.payment.id),result.payment] : undefined}
      : b)});
    setNotification(`Recorded ${ringgit(result.payment.amountSen)}. Remaining at studio ${ringgit(result.balanceDueSen)}.`);
  }

  if (!data) return (
    <main id="admin-main" tabIndex={-1} className="admin-shell admin-signin">
      <section className="admin-panel" aria-labelledby="signin-title">
        <h1 id="signin-title">Booking management</h1>
        {error && <p role="alert" className="admin-message">{error}</p>}
        {demo ? <>
          <p>Try the owner and staff views with sample bookings.</p>
          <div className="admin-actions">
            <button className="admin-button" disabled={busy} onClick={()=>void signIn({role:"owner"})}>Preview as owner</button>
            <button className="admin-button secondary" disabled={busy} onClick={()=>void signIn({role:"staff"})}>Preview as staff</button>
          </div>
        </> :
          <form method="post" onSubmit={credentials}>
            {hosted && <p className="admin-muted">Use your booking dashboard email and password. Ask the studio owner if you need help signing in.</p>}
            <label>Email <input name="email" type="email" autoComplete="username" maxLength={254} required /></label>
            <label>Password <input name="password" type="password" autoComplete="current-password" maxLength={1024} required /></label>
            <button className="admin-button" disabled={busy}>Sign in</button>
          </form>}
      </section>
    </main>
  );

  const rooms = [...new Set([...studio.rooms.map(item=>item.name),...data.sessions.map(b=>b.room)])];
  const query = search.trim().toLowerCase();
  const visible = data.sessions.filter(b=>
    (!room || b.room===room) && (!query || b.name.toLowerCase().includes(query) || b.reference.includes(query)));

  const controls = view==="rooms" && data.role==="owner";
  const canManageAvailability = (production || demo && !sandbox) && data.role==="owner";
  const availability = view==="availability" && canManageAvailability;
  const canReviewPayments = (demo || sandbox || production) && data.role==="owner";
  const paymentReview = view==="payments" && canReviewPayments;
  const emails = view==="emails" && (demo || sandbox) && data.role==="owner";
  const sections: {key:typeof view;label:string}[] = [
    {key:"schedule",label:"Daily schedule"},
    {key:"rooms",label:"Room controls"},
  ];
  if (canManageAvailability) sections.push({key:"availability",label:"Booking availability"});
  if (canReviewPayments) sections.push({key:"payments",label:"Payment review"});
  if (demo || sandbox) sections.push({key:"emails",label:"Email activity"});
  return (
    <main id="admin-main" tabIndex={-1} className="admin-shell admin-dashboard">
      <div className="admin-account">
        <p className="admin-role">{data.role === "owner" ? "Owner access" : "Staff access"}</p>
        <div className="admin-page-actions">
          {hosted && <a href="/admin/guide" className="admin-guide-link">Ownership guide</a>}
          <button className="admin-button secondary" disabled={busy} onClick={()=>void run(async()=>{
            await request({action:"sign-out"});
            setData(null);
          },"Could not sign out. Try again.")}>Sign out</button>
        </div>
      </div>
      <div className={data.role==="owner" ? "admin-workspace admin-workspace-owner" : "admin-workspace"}>
      {data.role==="owner" && <nav className="admin-view-switch" aria-label="Dashboard sections">
        {sections.map(({key,label})=><button key={key} type="button" aria-pressed={view===key}
          disabled={busy} onClick={()=>setView(key)}>{label}</button>)}
      </nav>}

      <div className="admin-content">
      <div className="admin-page-heading">
        <h1>{sections.find(section=>section.key===view)?.label ?? "Daily schedule"}</h1>
        {view==="schedule" && <p className="admin-muted">Malaysia time · UTC+8</p>}
      </div>
      {error && <p role="alert" className="admin-message">{error}</p>}
      {notification && <p role="status" className="admin-message">{notification}</p>}

      {emails ? <SandboxEmails onAccessLost={ownerAccessLost} /> :
      paymentReview ? <SandboxPaymentReview onAccessLost={ownerAccessLost} production={production} /> :
      availability ? <BookingAvailability onAccessLost={ownerAccessLost} /> :
      controls ? <RoomControls onAccessLost={ownerAccessLost} /> : <>
      <form className="admin-filters" aria-label="Schedule filters" onSubmit={e=>{
        e.preventDefault();
        void run(async()=>show(await request<Schedule>({action:"day",date})),
          "Could not load that date. The previous schedule is still shown.");
      }}>
        <div className="admin-date">
          <label>Session date <input type="date" required value={date} onChange={e=>setDate(e.target.value)} /></label>
          <button className="admin-button" disabled={busy}>{busy ? "Loading…" : "Load schedule"}</button>
        </div>
        <div className="admin-field">
          <label htmlFor="admin-room">Room</label>
          <select id="admin-room" value={room} onChange={e=>setRoom(e.target.value)}>
            <option value="">All rooms</option>
            {rooms.map(name=><option key={name} value={name}>{roomLabel(name)}</option>)}
          </select>
        </div>
        <label>Find a booking <input type="search" value={search}
          onChange={e=>setSearch(e.target.value)} placeholder="Name or booking reference" /></label>
      </form>

      <div className="admin-schedule-heading">
        <h2 ref={scheduleHeading} tabIndex={-1}>{dayLabel(data.date)}</h2>
        <p className="admin-muted" aria-live="polite">
          {visible.length} {visible.length===1?"booking":"bookings"} · {visible.reduce((total,b)=>total+b.pax,0)} guests
        </p>
      </div>
      <div className="admin-rooms" aria-busy={busy}>
        {(room ? [room] : rooms).map(name=>{
          const bookings = visible.filter(b=>b.room===name);
          return (
            <section className="admin-panel admin-room" key={name} aria-label={roomLabel(name)}>
              <div className="admin-room-heading">
                <h3>{roomLabel(name)}</h3>
                <span>{bookings.length} {bookings.length===1 ? "session" : "sessions"}</span>
              </div>
              {!bookings.length && <p className="admin-empty">{query ? "No bookings match your search." :
                "No confirmed bookings for this date."}</p>}
              {bookings.length > 0 && <ul className="admin-bookings">{bookings.map(b=>(
                <li key={b.reference}>
                  <details>
                    <summary>
                      <time dateTime={b.start}>{b.start}</time>
                      <span><strong>{b.name}</strong><small>{b.pax} {b.pax===1?"guest":"guests"} · {b.package.packageName}</small></span>
                    </summary>
                    <div className="admin-booking-details">
                      <p>Booking reference <code>{b.reference}</code></p>
                    {b.package.legacy ?
                      <p>Legacy booking · participant categories are unknown and have not been inferred.</p> :
                      <p>{b.package.nonInfantCount} aged 2+ · {b.package.infantCount} under 2
                        {b.package.adjustmentNo>0 ? ` · ${b.package.adjustmentNo} arrival adjustment(s)` : ""}</p>}
                    {!!b.package.adjustments?.length && <div>
                      <h4>Arrival adjustments</h4>
                      <ul>{b.package.adjustments.map(item=><li key={item.number}>
                        {item.packageCode==="family"?"Family Package":"Couple Package"} · {item.nonInfantCount} aged 2+ +
                        {" "}{item.infantCount} under 2
                        {item.totalSen!==undefined ? ` · ${ringgit(item.totalSen)}` : ""} · {item.reason}
                      </li>)}</ul>
                    </div>}
                      {b.priceSen !== undefined && b.depositSen !== undefined && b.quotedBalanceSen !== undefined &&
                        <dl className="admin-amounts">
                          <div><dt>Total guests</dt><dd>{b.pax}</dd></div>
                          <div><dt>Extra guests</dt><dd>{b.additionalPax??0}</dd></div>
                          <div><dt>Extra charge</dt><dd>{ringgit(b.paxSurchargeSen??0)}</dd></div>
                          <div><dt>Booking total</dt><dd>{ringgit(b.priceSen)}</dd></div>
                          <div><dt>Deposit paid</dt><dd>{ringgit(b.depositSen)}</dd></div>
                          {b.studioPaidSen!==undefined &&
                            <div><dt>Collected at studio</dt><dd>{ringgit(b.studioPaidSen)}</dd></div>}
                          <div className="admin-balance"><dt>Remaining at studio</dt><dd>{ringgit(b.balanceDueSen??b.quotedBalanceSen)}</dd></div>
                        </dl>}
                      {b.balanceDueSen===0 && !b.reviewSen && <p className="admin-paid">Paid in full</p>}
                      {!!b.reviewSen && <p className="admin-message">Excess payment for review · {ringgit(b.reviewSen)}</p>}
                      {b.paymentReview && <p className="admin-message">Rescheduled after a studio payment was recorded. Review the balance.</p>}
                      {!!b.revision && <p>Rescheduled {b.revision} {b.revision===1?"time":"times"}</p>}
                      {!!b.studioPayments?.length && <div className="admin-payment-history">
                        <h4>Studio payments</h4>
                        <ul>{b.studioPayments.map(p=><li key={p.id}>
                          <strong>{ringgit(p.amountSen)}</strong> · {p.method}<br />
                          <time dateTime={p.recordedAt}>{paymentTime.format(new Date(p.recordedAt))} MYT</time>
                        </li>)}</ul>
                      </div>}
                      <div className="admin-actions">
                        {(b.balanceDueSen??b.arrivalBalanceSen??0)>0 &&
                          <button className="admin-button" disabled={busy} onClick={()=>setRecording(b)}>Record payment</button>}
                        {!b.package.legacy && b.revision!==undefined &&
                          <button className="admin-button secondary" disabled={busy} onClick={()=>setAdjusting(b)}>
                            Record arrival adjustment
                          </button>}
                        {data.role==="owner" && b.revision!==undefined &&
                          <button className="admin-button secondary" disabled={busy} onClick={()=>setMoving(b)}>Reschedule</button>}
                        {data.role==="owner" && data.canCancel && <button className="admin-button danger" disabled={busy}
                          onClick={()=>{setActionError("");setSelected(b);confirmation.current?.showModal();}}>Cancel booking</button>}
                      </div>
                    </div>
                  </details>
                </li>
              ))}</ul>}
            </section>
          );
        })}
      </div>

      <dialog ref={confirmation} aria-labelledby="cancel-title" onCancel={e=>{if (busy) e.preventDefault();}}>
        <form key={selected?.reference} className="admin-cancel" onSubmit={cancel}>
          <h2 id="cancel-title">Cancel this booking?</h2>
          {selected && <p>{selected.name} · {roomLabel(selected.room)} · {selected.start}</p>}
          <p>This releases the slot and keeps a record of the cancellation. No refund is issued by this action.</p>
          {!!selected?.studioPaidSen && <p>Studio payments of {ringgit(selected.studioPaidSen)} stay on the booking record for review.</p>}
          <div className="admin-field">
            <label htmlFor="cancel-channel">How did the customer contact you?</label>
            <select id="cancel-channel" name="channel" required defaultValue="">
              <option value="" disabled>Select a channel</option>
              <option value="email">Email</option><option value="phone">Phone</option><option value="text">Text</option>
            </select>
          </div>
          {actionError && <p role="alert" className="admin-message">{actionError}</p>}
          <div className="admin-actions">
            <button className="admin-button secondary" disabled={busy} type="button"
              onClick={()=>confirmation.current?.close()}>Keep booking</button>
            <button className="admin-button danger" disabled={busy}>Confirm cancellation</button>
          </div>
        </form>
      </dialog>
      {moving && <MoveDialog reference={moving.reference} name={moving.name} initialDate={data.date}
        onClose={()=>setMoving(null)} onMoved={moved}
        onExpired={()=>{setMoving(null);setData(null);setError("Your session ended. Sign in again.");}} />}
      {recording && <PaymentDialog reference={recording.reference} name={recording.name}
        packageName={recording.package.packageName} nonInfantCount={recording.package.nonInfantCount}
        infantCount={recording.package.infantCount} legacy={recording.package.legacy}
        revision={recording.revision??0} studioPaidSen={recording.studioPaidSen??0}
        balanceDueSen={recording.balanceDueSen??recording.arrivalBalanceSen??0}
        onClose={()=>setRecording(null)} onRecorded={recorded}
        onExpired={()=>{setRecording(null);setData(null);setError("Your session ended. Sign in again.");}} />}
      {adjusting && <ArrivalDialog reference={adjusting.reference} name={adjusting.name}
        packageDetails={adjusting.package}
        onClose={()=>setAdjusting(null)}
        onSaved={()=> {
          setAdjusting(null);
          void run(async()=>show(await request<Schedule>({action:"day",date:data.date})),
            "The adjustment was saved. Reload the schedule to see the updated balance.");
        }}
        onExpired={()=>{setAdjusting(null);setData(null);setError("Your session ended. Sign in again.");}} />}
      </>}
      </div>
      </div>
    </main>
  );
}
