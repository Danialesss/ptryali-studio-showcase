"use client";

import { roomLabel } from "../../config/studio";

import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { amountInSen } from "./money";
import { DashboardError, request } from "./request";
import { RoomContent } from "./room-content";

type Rules = {
  minNonInfants:number;maxNonInfants:number|null;includedNonInfants:number;
  extraPaxSen:number;maxInfants:number|null;infantAgeMonths:number;
};
type Package = {
  code:"couple"|"family";name:string;priceSen:number;rateVersion:string;ruleVersion:string;rules:Rules;
};
type Room = {id:string;name:string;capacity:number;description?:string;images?:string[];offers:string[]};
type Closure = {id:string;startsAt:string;endsAt:string;reason:string;fullDay:boolean;rooms:string[]};
type Controls = {rooms:Room[];packages:Package[];closures:Closure[];terms:string;firstDay:string|null;lastDay:string|null;today:string};
const malaysiaDate = new Intl.DateTimeFormat("en-MY",{dateStyle:"medium",timeZone:"Asia/Kuala_Lumpur"});
const malaysiaTime = new Intl.DateTimeFormat("en-GB",{hour:"2-digit",minute:"2-digit",hourCycle:"h23",timeZone:"Asia/Kuala_Lumpur"});

function controlError(e:unknown,action:string) {
  if (e instanceof DashboardError) {
    if (e.reason==="slot-taken") return "Closure overlaps a confirmed booking, active hold or another closure. Existing reservations are still in place.";
    if (e.reason==="settings-changed") return "Someone updated this room. Reload the settings before saving.";
    if (e.reason==="photo-limit") return "This studio already has five photos. Replace or delete one before adding another.";
    if (action==="save-room-image" && [400,409,413].includes(e.status)) return "Choose another image or try a smaller copy.";
    if (e.status===400 || e.status===409) return action==="close-rooms"
      ? "Check the closure date and time range, then try again."
      : "These settings are no longer valid. Reload and try again.";
  }
  return "Could not verify the change. Retry with the same details or reload the settings.";
}

export function RoomControls({onAccessLost}:{onAccessLost:()=>void}) {
  const [data,setData] = useState<Controls>();
  const [busy,setBusy] = useState(true);
  const [error,setError] = useState("");
  const [saved,setSaved] = useState("");
  const [fullDay,setFullDay] = useState(true);
  const [reopening,setReopening] = useState<string|null>(null);
  const attempt = useRef<{payload:string;key:string}|null>(null);

  useEffect(()=>{
    let active = true;
    request<Controls>({action:"rooms"}).then(value=>{if(active) setData(value);})
      .catch(e=>{
        if (!active) return;
        if (e instanceof DashboardError && [401,403].includes(e.status)) onAccessLost();
        else setError("Could not load room controls. Reload to try again.");
      }).finally(()=>{if(active) setBusy(false);});
    return ()=>{active=false;};
  },[onAccessLost]);

  async function reload() {
    setBusy(true);
    setError("");
    try { setData(await request<Controls>({action:"rooms"})); }
    catch (e) {
      if (e instanceof DashboardError && [401,403].includes(e.status)) onAccessLost();
      else setError("Could not reload the room settings.");
    } finally { setBusy(false); }
  }

  async function save(payload:Record<string,unknown>,message:string) {
    if (busy) return;
    const signature = JSON.stringify(payload);
    if (attempt.current?.payload!==signature) attempt.current={payload:signature,key:crypto.randomUUID()};
    setBusy(true);
    setError("");
    setSaved("");
    try {
      const result = await request<{updated?:boolean;reopened?:boolean}>(
        {...payload,key:attempt.current.key},payload.action==="save-room-image");
      setSaved(result.updated===false ? "The room settings were already up to date." :
        result.reopened===false ? "These rooms were already reopened." : message);
      setReopening(null);
      attempt.current=null;
      try { setData(await request<Controls>({action:"rooms"})); }
      catch (e) {
        if (e instanceof DashboardError && [401,403].includes(e.status)) onAccessLost();
        else setError("The change was saved. Reload to see the current settings.");
      }
    } catch (e) {
      if (e instanceof DashboardError && [401,403].includes(e.status)) onAccessLost();
      else setError(controlError(e,String(payload.action)));
    } finally { setBusy(false); }
  }

  function updateCapacity(event:FormEvent<HTMLFormElement>,room:Room) {
    event.preventDefault();
    const fields=new FormData(event.currentTarget);
    const capacity=Number(fields.get("capacity"));
    if (!Number.isInteger(capacity) || capacity<1 || capacity>20) {
      setSaved("");
      setError("Enter a whole-number physical capacity from 1 to 20 people.");
      return;
    }
    void save({action:"update-room-capacity",room:room.id,expectedCapacity:room.capacity,capacity},
      `${room.name} physical capacity saved for future bookings.`);
  }

  function updatePackageRate(event:FormEvent<HTMLFormElement>,item:Package) {
    event.preventDefault();
    const priceSen=amountInSen(String(new FormData(event.currentTarget).get("price")??""));
    if (priceSen<1 || priceSen>2147483647) {
      setSaved("");
      setError("Enter a positive package price in RM with up to two decimals.");
      return;
    }
    void save({action:"update-package-rate",packageCode:item.code,expectedRateVersion:item.rateVersion,
      expectedTerms:data!.terms,priceSen},
    `${item.name} shared price saved for both studios and future bookings.`);
  }

  function updatePackageRules(event:FormEvent<HTMLFormElement>,item:Package) {
    event.preventDefault();
    const fields=new FormData(event.currentTarget);
    const optionalInteger=(name:string)=> {
      const value=String(fields.get(name)??"").trim();
      return value===""?null:Number(value);
    };
    const rules={
      minNonInfants:Number(fields.get("minNonInfants")),
      maxNonInfants:optionalInteger("maxNonInfants"),
      includedNonInfants:Number(fields.get("includedNonInfants")),
      extraPaxSen:amountInSen(String(fields.get("extraPax")??"")),
      maxInfants:optionalInteger("maxInfants"),
      infantAgeMonths:Number(fields.get("infantAgeMonths")),
    };
    if (![rules.minNonInfants,rules.includedNonInfants,rules.infantAgeMonths].every(Number.isSafeInteger) ||
        (rules.maxNonInfants!==null && !Number.isSafeInteger(rules.maxNonInfants)) ||
        (rules.maxInfants!==null && !Number.isSafeInteger(rules.maxInfants)) ||
        rules.minNonInfants<1 || rules.minNonInfants>20 ||
        (rules.maxNonInfants!==null && (rules.maxNonInfants<rules.minNonInfants || rules.maxNonInfants>20)) ||
        rules.includedNonInfants<1 || rules.includedNonInfants>20 ||
        rules.extraPaxSen<0 || rules.extraPaxSen>2147483647 ||
        (rules.maxInfants!==null && (rules.maxInfants<0 || rules.maxInfants>20)) ||
        rules.infantAgeMonths!==24) {
      setSaved("");
      setError("Check the eligibility limits. Use a blank maximum for no separate limit.");
      return;
    }
    void save({action:"update-package-rules",packageCode:item.code,expectedRuleVersion:item.ruleVersion,
      expectedTerms:data!.terms,rules},`${item.name} eligibility rules saved. Customers must accept the updated terms.`);
  }

  function closeRooms(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const fields=new FormData(event.currentTarget);
    const rooms=fields.getAll("rooms");
    const from=fullDay?null:fields.get("from");
    const until=fullDay?null:fields.get("until");
    if (!rooms.length || (typeof from==="string" && typeof until==="string" && from>=until)) {
      setSaved("");
      setError("Select at least one room and a time range that ends after it starts.");
      return;
    }
    void save({action:"close-rooms",rooms,date:fields.get("date"),from,until,reason:fields.get("reason")},
      "Closure saved. The affected times are unavailable.");
  }

  const firstDay=data?.firstDay && data.today>data.firstDay ? data.today : data?.firstDay;

  return (
    <div className="admin-settings" aria-busy={busy}>
      <div className="admin-settings-status">
        {saved && <p role="status" className="admin-message">{saved}</p>}
        {error && <p role="alert" className="admin-message">{error}</p>}
        {busy && !data && <p role="status">Loading room settings…</p>}
        <button className="admin-button secondary" disabled={busy} onClick={()=>void reload()}>Reload settings</button>
      </div>

      {data && <>
        <section aria-labelledby="shared-packages-heading">
          <h2 id="shared-packages-heading">Shared package prices and eligibility</h2>
          <p className="admin-muted">Each package applies to both studios. Changes affect new holds only; confirmed bookings keep their saved rates and rules. Price or eligibility changes publish new terms that customers must accept.</p>
          <div className="admin-rooms">
            {data.packages.map(item=><section className="admin-panel admin-cancel"
              key={item.code+":"+item.rateVersion+":"+item.ruleVersion+":"+data.terms}>
              <h3>{item.name}</h3>
              <form onSubmit={event=>updatePackageRate(event,item)}>
                <label>Shared price (RM)
                  <input name="price" inputMode="decimal" maxLength={11} required disabled={busy}
                    defaultValue={(item.priceSen/100).toFixed(2)} />
                </label>
                <button className="admin-button" disabled={busy}>Save shared price</button>
              </form>
              <form onSubmit={event=>updatePackageRules(event,item)}>
                <h4>Eligibility rules</h4>
                <label>Minimum people aged 2+
                  <input name="minNonInfants" type="number" min="1" max="20" step="1" required disabled={busy}
                    defaultValue={item.rules.minNonInfants} />
                </label>
                <label>Maximum people aged 2+ <small>Blank means no separate limit</small>
                  <input name="maxNonInfants" type="number" min="1" max="20" step="1" disabled={busy}
                    defaultValue={item.rules.maxNonInfants??""} />
                </label>
                <label>Included people aged 2+
                  <input name="includedNonInfants" type="number" min="1" max="20" step="1" required disabled={busy}
                    defaultValue={item.rules.includedNonInfants} />
                </label>
                <label>Charge per extra person aged 2+ (RM)
                  <input name="extraPax" inputMode="decimal" maxLength={11} required disabled={busy}
                    defaultValue={(item.rules.extraPaxSen/100).toFixed(2)} />
                </label>
                <label>Maximum babies under 2 <small>Blank means no separate limit</small>
                  <input name="maxInfants" type="number" min="0" max="20" step="1" disabled={busy}
                    defaultValue={item.rules.maxInfants??""} />
                </label>
                <label>Under 2 years old (months)
                  <input name="infantAgeMonths" type="number" readOnly step="1" required disabled={busy}
                    defaultValue={item.rules.infantAgeMonths} />
                </label>
                <button className="admin-button secondary" disabled={busy}>Save eligibility rules</button>
              </form>
            </section>)}
          </div>
        </section>
        <section aria-labelledby="room-capacity-heading">
          <h2 id="room-capacity-heading">Physical room capacity</h2>
          <p className="admin-muted">Capacity counts every participant, including infants. Package prices are shared and are not set per room.</p>
          <div className="admin-rooms">
            {data.rooms.map(room=><form className="admin-panel admin-cancel" aria-label={room.name+" capacity"}
              key={room.id+":"+room.capacity} onSubmit={event=>updateCapacity(event,room)}>
              <h3>{roomLabel(room.name)}</h3>
              <label>Maximum physical participants
                <input name="capacity" type="number" min="1" max="20" step="1" required disabled={busy}
                  defaultValue={room.capacity} />
              </label>
              <button className="admin-button" disabled={busy}>Save {room.name} capacity</button>
            </form>)}
            {!data.rooms.length && <p className="admin-muted">No active rooms to configure.</p>}
          </div>
        </section>
        <section aria-labelledby="room-content-heading">
          <h2 id="room-content-heading">Studio descriptions and photos</h2>
          <div className="admin-rooms">
            {data.rooms.map(room=><RoomContent key={room.id} room={room} busy={busy} save={save} />)}
          </div>
        </section>
        <section aria-labelledby="closures-heading">
          <h2 id="closures-heading">Closures</h2>
          <p className="admin-muted">Close one or both rooms for a day or a time range. Closures protect existing bookings and live holds.</p>
          <div className="admin-rooms">
            {firstDay && data.lastDay && firstDay<=data.lastDay && data.rooms.length>0 ?
              <form className="admin-panel admin-cancel" onSubmit={closeRooms}>
                <h3>Add a closure</h3>
                <fieldset>
                  <legend>Rooms to close</legend>
                  {data.rooms.map(room=><label key={room.id} className="admin-checkbox">
                    <input type="checkbox" name="rooms" value={room.id} disabled={busy} /> {roomLabel(room.name)}
                  </label>)}
                </fieldset>
                <label>Closure date
                  <input name="date" type="date" required min={firstDay} max={data.lastDay} disabled={busy} />
                </label>
                <label className="admin-checkbox">
                  <input type="checkbox" checked={fullDay} disabled={busy} onChange={e=>setFullDay(e.target.checked)} /> Full day
                </label>
                {!fullDay && <div className="admin-time-range">
                  <label>From <input name="from" type="time" required disabled={busy} /></label>
                  <label>Until <input name="until" type="time" required disabled={busy} /></label>
                </div>}
                <label>Reason (optional)
                  <input name="reason" maxLength={120} disabled={busy} />
                </label>
                <button className="admin-button" disabled={busy}>Close selected rooms</button>
              </form> :
              <p className="admin-panel admin-muted">There are no remaining dates open for closures.</p>}
            <div className="admin-panel">
              <h3>Active and upcoming closures</h3>
              {data.closures.length===0 && <p className="admin-muted">No active or upcoming closures.</p>}
              <ul className="admin-closures">{data.closures.map(closure=>{
                const start=new Date(closure.startsAt);
                return <li key={closure.id}>
                  <strong>{closure.rooms.map(roomLabel).join(", ")}</strong>
                  <p>{malaysiaDate.format(start)} · {closure.fullDay ? "Full day" :
                    `${malaysiaTime.format(start)}–${malaysiaTime.format(new Date(closure.endsAt))} MYT`}</p>
                  <p className="admin-muted">{closure.reason}</p>
                  {reopening===closure.id ?
                    <div className="admin-actions">
                      <button className="admin-button secondary" disabled={busy}
                        onClick={()=>setReopening(null)}>Keep closure</button>
                      <button className="admin-button" disabled={busy}
                        onClick={()=>void save({action:"reopen-rooms",closure:closure.id},"Closure removed. Eligible times are available again.")}>
                        Confirm reopen
                      </button>
                    </div> :
                    <button className="admin-button secondary" disabled={busy}
                      onClick={()=>setReopening(closure.id)}>Reopen</button>}
                </li>;
              })}</ul>
            </div>
          </div>
        </section>
      </>}
    </div>
  );
}
