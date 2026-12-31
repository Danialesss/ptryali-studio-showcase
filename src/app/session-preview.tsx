"use client";

import { useCallback, useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from "react";
import Image from "next/image";
import { currentHold, PracticeStatus, practiceRequest, useInventory, type Offer } from "./practice";
import { examples, ringgit, sampleQuote } from "../booking/preview";
import { packagePrice, paxNotice, type PackageCode, type PackageOffer } from "../booking/pax";
import { bookingOpeningTime, bookingTimeLabel, previewCalendar, previewPeriods } from "../booking/calendar";
import { studio, roomLabel } from "../config/studio";
import { MonthPicker } from "./month-picker";
import { GuestFields } from "./guest-fields";
import { SandboxPayment } from "./sandbox-payment";

const icons = [
  <path key="sunrise" d="M2 17h20M5 21h14M6 17a6 6 0 0 1 12 0M12 3v4M3 8l2.5 2.5M21 8l-2.5 2.5" />,
  <path key="sun" d="M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0ZM12 1v3m0 16v3M1 12h3m16 0h3M4 4l2 2m12 12 2 2M4 20l2-2M18 6l2-2" />,
  <path key="moon" d="M21 15A10 10 0 0 1 9 3a9.5 9.5 0 1 0 12 12Z" />,
];

function subscribeClock(refresh: () => void) {
  const timer = window.setInterval(refresh, 1000);
  document.addEventListener("visibilitychange", refresh);
  return () => {
    window.clearInterval(timer);
    document.removeEventListener("visibilitychange", refresh);
  };
}

function clockSnapshot() {
  // All starts fall on minute boundaries. Preserve the exact cutoff and
  // distinguish the remainder of that minute without advancing the date.
  const now = Date.now();
  const remainder = now % 60000;
  return now - remainder + Math.min(remainder, 1);
}

type Quote = {
  packageCode:PackageCode; rateVersion:string; ruleVersion:string; basePriceSen:number;
  additionalPax:number; paxSurchargeSen:number; totalSen:number; depositSen:number;
  feeSen:number; onlineSen:number; balanceSen:number; physicalCount:number; capacity:number; terms:string;
};

function packageLines({rules}:PackageOffer) {
  const {minNonInfants:min,maxNonInfants:max,includedNonInfants:included,extraPaxSen:extra,maxInfants}=rules;
  const price=ringgit(extra).replace(/\.00$/,"");
  const group = min===max ? `${min} people (age 2+)` :
    min===1 && max===null ? `Up to ${included} people (age 2+)` :
    `${min}${max===null?"+":"–"+max} people (age 2+), ${included} included`;
  const babies = maxInfants===null ? "Babies under 2 years old are free" :
    maxInfants===1 ? "1 baby under 2 years old joins for free" :
    maxInfants===0 ? "Babies cannot join this package" : `Up to ${maxInfants} babies under 2 years old join for free`;
  return [group,max===null || max>included ? `${price} per extra person aged 2+` : "",babies].filter(Boolean);
}

function defaultGuestCount({rules}:PackageOffer,capacity:number) {
  return String(Math.max(rules.minNonInfants,Math.min(rules.includedNonInfants,capacity)));
}

type StudioChoice = Offer | (typeof examples)[number];
const conceptPhoto = "/studio-concept.webp";

function studioCover(room?:StudioChoice) {
  const id = room && "images" in room ? room.images?.[0] : undefined;
  return id ? `/api/studio-image/${id}` : undefined;
}

export function SessionPreview({intro,notice,preview,practice,sandbox,stagingQr=false,publicCheckout=false,checkoutPreviewTime,closedCatalog=false}: {
  intro:ReactNode;notice?:ReactNode;
  preview:boolean;practice:boolean;sandbox:boolean;stagingQr?:boolean;publicCheckout?:boolean;checkoutPreviewTime?:string;closedCatalog?:boolean;
}) {
  const instant = useSyncExternalStore(subscribeClock, clockSnapshot, () => null);
  const hasCatalog = practice || closedCatalog;
  const {offers,error,refresh} = useInventory(hasCatalog,closedCatalog,publicCheckout);
  const [roomName,setRoomName] = useState<string>();
  const rooms = offers ?? examples;
  const room = rooms.find(item=>item.name===roomName) ?? rooms[0];
  const cover = studioCover(room);

  let planner: ReactNode;
  if (hasCatalog && !offers) {
    planner = <p role="status">{error ? "Cannot load sessions. Retrying…" : "Checking studio availability…"}</p>;
  } else if (!room) {
    planner = <p role="status">No rooms available.</p>;
  } else if (instant === null) {
    planner = <p role="status">Loading calendar…</p>;
  } else {
    planner = <Planner preview={preview} sandbox={sandbox} stagingQr={stagingQr} publicCheckout={publicCheckout}
      simulatedCheckout={!!checkoutPreviewTime} calendar={previewCalendar(new Date(checkoutPreviewTime ?? instant))}
      closedCatalog={closedCatalog} offers={offers} error={error} refresh={refresh}
      rooms={rooms} room={room} selectRoom={setRoomName} />;
  }

  return (
    <main className="wrap booking-page">
      <div className="intro">
        {intro}
        <figure>
          <Image src={cover ?? conceptPhoto}
            alt={cover && room ? `${roomLabel(room.name)} studio` : "Sunlit portrait backdrop with a cane chair"}
            fill unoptimized loading="eager" />
        </figure>
      </div>
      <section aria-labelledby="title">
        {notice}
        {planner}
      </section>
    </main>
  );
}

function Planner({calendar,preview,sandbox,stagingQr,publicCheckout,simulatedCheckout,offers,error,refresh,closedCatalog,
  rooms,room,selectRoom}: {
  calendar:ReturnType<typeof previewCalendar>;preview:boolean;sandbox:boolean;stagingQr:boolean;publicCheckout:boolean;simulatedCheckout:boolean;
  closedCatalog:boolean;offers?:Offer[];error:boolean;refresh:()=>void;
  rooms:StudioChoice[];room:StudioChoice;selectRoom:(name:string)=>void;
}) {
  const liveRoom = offers?.find(r=>r.id===room.id);
  const [held,setHeld] = useState(()=>!closedCatalog && !!offers && !!currentHold());
  const [ended,setEnded] = useState(false);
  const finish = useCallback(()=>{setHeld(false);setEnded(true);refresh();},[refresh,setHeld,setEnded]);
  const [editing,setEditing] = useState(false);
  const [date, setDate] = useState<string>(calendar.dates[0]?.date ?? "");
  const [month, setMonth] = useState(date.slice(0,7));
  const [packageCode,setPackageCode] = useState<PackageCode>("couple");
  const selectedPackage:PackageOffer = room.offers.find(item=>item.code===packageCode) ?? room.offers[0]!;
  const [nonInfants,setNonInfants] = useState(()=>defaultGuestCount(selectedPackage,room.capacity));
  const [infants,setInfants] = useState("0");
  const [method, setMethod] = useState<"fpx" | "qr">("fpx");
  const [quoteResult,setQuoteResult] = useState<{key:string;quote?:Quote;error?:string}>();
  const closed = !!liveRoom?.blockedDates?.includes(date);
  const periods = previewPeriods(calendar,date,closed ? {} : liveRoom?.slots);
  const [period, setPeriod] = useState(() => periods.findIndex(p => p.slots.length));
  const [start, setStart] = useState(periods[period]?.slots.find(s=>s.available)?.start);
  const summary = useRef<HTMLDialogElement>(null);
  const current = periods[period];
  const selected = current?.slots.find(s => s.available && s.start === start);
  const day = calendar.dates.find(d => d.date === date);
  const chooseDay = (value: string) => {
    const windows = previewPeriods(calendar,value,liveRoom?.blockedDates?.includes(value) ? {} : liveRoom?.slots);
    const next = windows.findIndex(p => p.slots.length);
    setDate(value);
    setPeriod(next);
    setStart(windows[next]?.slots.find(s=>s.available)?.start);
  };
  const nonInfantCount = nonInfants === "" ? NaN : Number(nonInfants);
  const infantCount = infants === "" ? NaN : Number(infants);
  const participantPrice = packagePrice(selectedPackage,nonInfantCount,infantCount,room.capacity);
  const channelAvailable = !liveRoom?.fees ||
    (method === "fpx" ? liveRoom.fees.fpxSen !== null : liveRoom.fees.qrBasisPoints !== null);
  const quoteRoomId=liveRoom?.id;
  const quoteRateVersion=selectedPackage.rateVersion;
  const quoteRuleVersion=selectedPackage.ruleVersion;
  const quotePackageCode=selectedPackage.code;
  const canRequestQuote=!closedCatalog&&!!quoteRoomId&&!!participantPrice&&channelAvailable&&
    !!quoteRateVersion&&!!quoteRuleVersion;
  const quoteKey=canRequestQuote?JSON.stringify([quoteRoomId,quotePackageCode,quoteRateVersion,
    quoteRuleVersion,nonInfantCount,infantCount,method,liveRoom?.terms,liveRoom?.capacity,liveRoom?.fees]):"";
  const matchingQuote=quoteResult?.key===quoteKey?quoteResult:undefined;
  const serverQuote=matchingQuote?.quote?.terms===liveRoom?.terms ? matchingQuote?.quote : undefined;
  const quoteError=matchingQuote?.error??"";
  const quoteBusy=!!quoteKey&&!serverQuote&&!quoteError;

  useEffect(()=>{
    if (!quoteKey||!quoteRoomId||!quoteRateVersion||!quoteRuleVersion) return;
    let active=true;
    practiceRequest({action:"quote",room:quoteRoomId,packageCode:quotePackageCode,
      rateVersion:quoteRateVersion,ruleVersion:quoteRuleVersion,
      nonInfants:nonInfantCount,infants:infantCount,method},publicCheckout).then((result:Quote)=>{
      if (!active) return;
      if (result.terms!==liveRoom?.terms) {
        setQuoteResult({key:quoteKey,error:"The booking terms changed. Please review the new terms."});
        refresh();
      } else setQuoteResult({key:quoteKey,quote:result});
    }).catch(error=>{
      if (!active) return;
      if (error instanceof Error && error.message==="409") {
        setQuoteResult({key:quoteKey,error:"Package prices or terms changed. Refresh availability before continuing."});
        refresh();
      } else setQuoteResult({key:quoteKey,error:error instanceof Error && error.message==="422"
        ? "DuitNow QR is unavailable for this total. Select FPX to continue."
        : "Cannot verify this package quote. Please try again shortly."});
    });
    return ()=>{active=false;};
  },[quoteKey,quoteRoomId,quotePackageCode,quoteRateVersion,quoteRuleVersion,
    nonInfantCount,infantCount,method,refresh,liveRoom?.terms,publicCheckout]);

  if (held) return sandbox || publicCheckout ? <SandboxPayment publicCheckout={publicCheckout} stagingQr={stagingQr}
    simulatedCheckout={simulatedCheckout} onEnd={finish} /> : <PracticeStatus onEnd={finish} />;
  if (calendar.status === "ended") return <div className="season" role="status"><h2>Bookings have closed</h2></div>;

  const localQuote = participantPrice && channelAvailable
    ? sampleQuote(participantPrice.total,method,liveRoom?.fees) : null;
  const quote = liveRoom && !closedCatalog ? serverQuote ?? null :
    localQuote ? {
      totalSen:participantPrice!.total,basePriceSen:selectedPackage.price,
      additionalPax:participantPrice!.additional,paxSurchargeSen:participantPrice!.surcharge,
      depositSen:localQuote.deposit,feeSen:localQuote.fee,onlineSen:localQuote.online,
      balanceSen:localQuote.balance,
    } : null;
  const quoteReady = !!quote && !quoteBusy && !quoteError && !error;
  const bookingPause = liveRoom?.bookingPause;
  const openingLabel = bookingTimeLabel(bookingOpeningTime);
  const checkoutOpen = !bookingPause && !closedCatalog && !!liveRoom &&
    liveRoom.checkoutEnabled!==false && calendar.status==="open";
  const showPaymentBreakdown = publicCheckout || checkoutOpen;

  return (
    <>
      {offers && !closedCatalog && !publicCheckout && <p className="opening" role="status">{sandbox ? "ToyyibPay sandbox · Use fictional guest details." : `${ended ? "Test hold ended. " : ""}Practice only · Use imaginary details. No payments or emails.`}</p>}
      {error && <p role="alert">Availability may be out of date. Reconnecting…</p>}
      <div role="group" aria-labelledby="studio-label" className="group">
        <h2 id="studio-label">Choose a studio</h2>
        <div className="choices rooms">
          {rooms.map(item => (
              <button key={item.name} aria-pressed={room === item} onClick={() => selectRoom(item.name)}>
                <Image className="room-cover" src={studioCover(item) ?? conceptPhoto} alt="" width={300} height={128} unoptimized />
                <span className="room-title">{roomLabel(item.name)}</span>
                <span className="rate">Up to {item.capacity} people</span>
                {item.theme && <span className="rate">{item.theme}</span>}
                <i aria-hidden="true" />
              </button>
          ))}
        </div>
        {liveRoom?.description && <p className="room-description">{liveRoom.description}</p>}
        {liveRoom?.images && liveRoom.images.length>1 && <div className="room-gallery" aria-label={roomLabel(room.name)+" photos"}>
          {liveRoom.images.slice(1).map((id,index) => <Image key={id} src={`/api/studio-image/${id}`}
            alt={`${roomLabel(room.name)}, photo ${index+2}`} width={480} height={320} unoptimized />)}
        </div>}
      </div>

      <div role="group" aria-labelledby="package-label" className="group">
        <h2 id="package-label">Choose a package <small>Same prices in both studios</small></h2>
        <div className="choices packages">
          {room.offers.map(item=>(
            <button key={item.code} aria-pressed={item.code===packageCode}
              onClick={()=>{
                setPackageCode(item.code);
                setNonInfants(defaultGuestCount(item,room.capacity));
                setInfants("0");
              }}>
              <span className="package-name">{item.name}</span>
              <span className="package-price">{ringgit(item.price)}</span>
              <span className="rate">{studio.sessionMinutes} minutes</span>
              {packageLines(item).map(line=><span className="rate" key={line}>{line}</span>)}
            </button>
          ))}
        </div>
        <p className="notice">Use each person’s age on the session date. This room fits up to {room.capacity} people, including babies.</p>
      </div>

      {bookingPause ? <p className="opening" role="status">Bookings are temporarily disabled. Select Book Session for details.</p> :
        calendar.status === "upcoming" && <p className="opening" role="status">Bookings are closed until {openingLabel}. You can explore all dates and times.</p>}
      <MonthPicker calendar={calendar} month={month} selected={date} onSelect={chooseDay} blockedDates={liveRoom?.blockedDates}
        onMonth={next => { setMonth(next); chooseDay(""); }} />

      <div role="group" aria-labelledby="time-label" className="group">
        <h2 id="time-label">Choose a time <small aria-live="polite">{day?.text ?? "Select a date"}</small></h2>
        <div className="choices periods">
          {periods.map((item,i) => (
            <button key={item.name} aria-pressed={period === i} disabled={!item.slots.length}
              onClick={() => { if (period !== i) { setPeriod(i); setStart(item.slots.find(s=>s.available)?.start); } }}>
              <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor"
                strokeWidth="1.5" strokeLinecap="round" aria-hidden="true">{icons[i]}</svg>
              {item.name}
            </button>
          ))}
        </div>
        <div className="choices slots">
          {current?.slots.map(s => (
            <button key={s.start} disabled={!s.available} aria-pressed={s.available && start === s.start} onClick={() => setStart(s.start)}>
              {s.start} – {s.end}
              {!s.available && <span>Unavailable</span>}
            </button>
          ))}
        </div>
        {!selected && <p role="status" className="notice">
          {closed ? "This studio is closed on this date. Choose another date or studio." :
            !day ? "Select a date on the calendar to see sample times." :
            periods.some(w => w.slots.some(s=>s.available)) ? "Please choose another time." : "No sessions available on this date. Please choose another day."}
        </p>}
      </div>

      <p className="notice">{!closedCatalog && (!publicCheckout || simulatedCheckout) && "Sample availability only. "}Book at least {studio.minimumNoticeMinutes} minutes ahead. Late arrivals still finish at the scheduled end time.</p>
      <button className="primary" disabled={!selected && !bookingPause} aria-haspopup="dialog" onClick={() => {
        if (publicCheckout) refresh();
        setEditing(true);
        summary.current?.showModal();
      }}>
        {checkoutOpen && !publicCheckout ? "Try test checkout" : "Book Session"}
        <svg width="24" height="20" viewBox="0 0 24 20" aria-hidden="true">
          <path d="M1 10h21m-7-7 7 7-7 7" fill="none" stroke="currentColor" strokeWidth="1.5" />
        </svg>
      </button>
      <dialog ref={summary} aria-labelledby="summary-title" onClose={()=>setEditing(false)}>
        <div className="dialog-heading">
          <h2 id="summary-title">{bookingPause ? "Bookings are temporarily disabled" : "Review your session"}</h2>
          <button aria-label="Close session details" onClick={() => summary.current?.close()}>×</button>
        </div>
        {bookingPause ? <>
          <p>Bookings will be back soon.</p>
          <p><strong>Expected reopening</strong><br />
            {bookingTimeLabel(Math.max(Date.parse(bookingPause.until),bookingOpeningTime))}</p>
          <p className="booking-pause-reason"><strong>Reason</strong><br />{bookingPause.reason}</p>
        </> : !selected ? <p role="status">This time is no longer available. Close these details and choose a new time.</p> : <>
        <p>{day?.text}<br />{roomLabel(room.name)} · {selected.start} – {selected.end} MYT</p>
        <p>Maximum {room.capacity} people. Please arrive 15 minutes early. Your session ends at {selected.end}, even if you arrive late.</p>
        {calendar.status === "upcoming" && <p>Bookings open {openingLabel}. You can check prices here. Checkout is closed.</p>}
        <p><strong>{selectedPackage.name}</strong> · {ringgit(selectedPackage.price)}</p>
        <label className="checkout-pax">Age 2 and above
          <input type="number" inputMode="numeric" min={selectedPackage.rules.minNonInfants}
            max={Math.min(room.capacity,selectedPackage.rules.maxNonInfants ?? room.capacity)} step="1"
            value={nonInfants} onChange={event=>setNonInfants(event.target.value)} />
        </label>
        <label className="checkout-pax">Under 2 years old
          <input type="number" inputMode="numeric" min="0"
            max={selectedPackage.rules.maxInfants===null ? room.capacity : selectedPackage.rules.maxInfants}
            step="1" value={infants} onChange={event=>setInfants(event.target.value)} />
        </label>
        <p>Use ages on the session date. Babies count toward the room limit.</p>
        <p>{packageLines(selectedPackage).join(". ")}.</p>
        <p>{paxNotice}</p>
        {checkoutOpen && (sandbox && !stagingQr ? <p>Payment method · FPX bank simulator</p> : <div role="group" aria-label="Payment method" className="choices methods">
          <button aria-pressed={method === "fpx"} disabled={liveRoom?.fees?.fpxSen===null} onClick={() => setMethod("fpx")}>FPX</button>
          <button aria-pressed={method === "qr"} disabled={liveRoom?.fees?.qrBasisPoints===null} onClick={() => setMethod("qr")}>DuitNow QR</button>
        </div>)}
        {checkoutOpen && publicCheckout && method==="qr" && <p>Choose DuitNow QR on the ToyyibPay page. If FPX is also shown, the quoted total is the same.</p>}
        {quoteError && <p role="alert">{quoteError}</p>}
        {quoteBusy && <p role="status" aria-live="polite">Checking the current package total…</p>}
        {!participantPrice ? <p role="status">{nonInfantCount+infantCount>room.capacity ?
          `Choose fewer people. This room fits ${room.capacity} including babies.` :
          selectedPackage.code==="couple" ? "This group does not fit Couple. Check the numbers or choose the Family Package." :
          "Please enter whole numbers within the Family Package limits."}</p>
          : !channelAvailable ? <p role="status">This payment method is unavailable for the selected total.</p>
          : quote ? <dl aria-live="polite">
            <div><dt>Package price</dt><dd>{ringgit(quote.basePriceSen)}</dd></div>
            <div><dt>Extra people aged 2+ ({quote.additionalPax} × {ringgit(selectedPackage.rules.extraPaxSen)})</dt><dd>{ringgit(quote.paxSurchargeSen)}</dd></div>
            {showPaymentBreakdown && <div>
              <dt>{publicCheckout && !simulatedCheckout ? "Payment processing fee" : "Simulated fee"}</dt>
              <dd>{ringgit(quote.feeSen)}</dd>
            </div>}
            <div><dt><strong>{showPaymentBreakdown ? "Total including fee" : "Total"}</strong></dt>
              <dd>{ringgit(quote.totalSen + (showPaymentBreakdown ? quote.feeSen : 0))}</dd></div>
            <div><dt>Deposit (30%)</dt><dd>{ringgit(quote.depositSen)}</dd></div>
            {showPaymentBreakdown && <div><dt>Pay online at booking</dt><dd>{ringgit(quote.onlineSen)}</dd></div>}
            <div><dt>Pay at studio</dt><dd>{ringgit(quote.balanceSen)}</dd></div>
          </dl> : <p role="status">Waiting for the current package quote.</p>}
        <p>{studio.balancePaymentNotice}</p>
        <p>{checkoutOpen && publicCheckout && !simulatedCheckout
          ? "Your slot will be held for 10 minutes once you continue. The booking is confirmed after payment is verified."
          : "No slot has been reserved. No payment will be taken."}</p>
        {(preview || publicCheckout) && checkoutOpen && editing && <GuestFields key={liveRoom.terms}
          canContinue={quoteReady} practice={!!liveRoom} publicCheckout={publicCheckout}
          customer={publicCheckout && !simulatedCheckout} checkout={liveRoom && serverQuote ? {
          room:liveRoom,packageOffer:selectedPackage,date,time:selected.start,method,quote:serverQuote,
          nonInfants:nonInfantCount,infants:infantCount,
          onHold:()=>{summary.current?.close();setEditing(false);setHeld(true);refresh();},
          refresh
        } : undefined} />}
        {!checkoutOpen && <button type="button" className="primary" disabled>Checkout closed</button>}
        </>}
      </dialog>
    </>
  );
}
