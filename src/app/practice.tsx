"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { roomLabel } from "../config/studio";
import { ringgit } from "../booking/preview";
import type { PackageOffer } from "../booking/pax";

export type Offer = {
  name:string; id:string; capacity:number; theme:string|null; offers:PackageOffer[];
  terms:string; content:string; slots:Record<string,string[]>;
  description?:string; images?:string[]; blockedDates?:string[];
  fees?:{fpxSen:number|null;qrBasisPoints:number|null};
  checkoutEnabled?:boolean;
  bookingPause?:{until:string;reason:string};
};
type Receipt = {
  reference:string; room:string; start:string; online:number; balance:number; seconds:number;
};

export async function practiceRequest(input:object,publicCheckout=false) {
  const response = await fetch(publicCheckout ? "/api/booking" : "/api/practice", {
    method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify(input),
    signal:AbortSignal.timeout(10000), redirect:"error",
  });
  if (!response.ok) throw new Error(String(response.status));
  return response.json();
}

export function useInventory(enabled:boolean,closedCatalog=false,publicCheckout=false) {
  const [offers,setOffers] = useState<Offer[]>();
  const [error,setError] = useState(false);
  const [version,setVersion] = useState(0);
  useEffect(() => {
    if (!enabled) return;
    let active = true;
    let busy = false;
    async function refresh() {
      if (busy) return;
      busy = true;
      try {
        const data = closedCatalog ? await fetch("/api/catalog", {
          redirect:"error",signal:AbortSignal.timeout(10000),
        }).then(response => {
          if (!response.ok) throw Error("Catalog unavailable");
          return response.json();
        }) : await practiceRequest({action:"catalog"},publicCheckout);
        if (active) { setOffers(data); setError(false); }
      } catch {
        if (active) setError(true);
      } finally { busy = false; }
    }
    void refresh();
    const visibleRefresh = () => { if (!document.hidden && !document.getElementById("active-test-hold")) void refresh(); };
    const timer = setInterval(visibleRefresh,closedCatalog ? 60000 : 10000);
    document.addEventListener("visibilitychange",visibleRefresh);
    window.addEventListener("focus",visibleRefresh);
    return () => {
      active = false;
      clearInterval(timer);
      document.removeEventListener("visibilitychange",visibleRefresh);
      window.removeEventListener("focus",visibleRefresh);
    };
  },[enabled,closedCatalog,publicCheckout,version]);
  const refresh = useCallback(()=>setVersion(v=>v+1),[]);
  return {offers,error,refresh};
}

const storage = "studio-test-hold";
export function rememberHold(key:string) {
  sessionStorage.setItem(storage,key);
}

export function clearHold() {
  sessionStorage.removeItem(storage);
}

export function PracticeStatus({onEnd}:{onEnd:()=>void}) {
  const panel = useRef<HTMLDivElement>(null);
  const [receipt,setReceipt] = useState<Receipt>();
  const [error,setError] = useState(false);
  useEffect(() => {
    panel.current?.focus();
    const key = currentHold();
    if (!key) return;
    let active = true;
    let timer:number;
    async function update() {
      let delay = 5000;
      try {
        const data:Receipt = await practiceRequest({action:"status",key});
        delay = Math.min(30000, data.seconds * 1000);
        if (!active) return;
        setReceipt(data);
        setError(false);
        if (!data.seconds) {
          clearHold();
          onEnd();
          return;
        }
      } catch (e) {
        if (!active) return;
        if (e instanceof Error && e.message === "400") {
          clearHold();
          onEnd();
          return;
        }
        setError(true);
      }
      timer = window.setTimeout(update,delay);
    }
    void update();
    const tick = setInterval(()=>setReceipt(r => r && {...r,seconds:Math.max(0,r.seconds-1)}),1000);
    return ()=>{active=false;clearInterval(tick);clearTimeout(timer);};
  },[onEnd]);
  return <div id="active-test-hold" className="opening" ref={panel} tabIndex={-1} aria-label="Test hold status" role="region">
    {error ? <p role="alert">Reconnecting to check the test hold…</p> : !receipt ?
      <p role="status">Checking test hold…</p> :
      <>
        <h2>Test hold · <span role="timer">{Math.floor(receipt.seconds/60)}:{String(receipt.seconds%60).padStart(2,"0")}</span></h2>
        <p>{roomLabel(receipt.room)} · {receipt.start} MYT</p>
        <p>Online total {ringgit(receipt.online)} · At studio {ringgit(receipt.balance)}</p>
        <p>No payment or confirmation. This slot reopens when the timer ends.</p>
      </>}
  </div>;
}

export function currentHold() {
  try { return sessionStorage.getItem(storage); }
  catch { return null; }
}
