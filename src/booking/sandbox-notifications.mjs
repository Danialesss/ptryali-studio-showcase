import { customerConfirmation } from "./confirmation.ts";
import { ringgit } from "./preview.ts";
import { studio, roomLabel } from "../config/studio.ts";

const summaryTime = studio.summaryTime;
const sessionDate = new Intl.DateTimeFormat("en-GB",{timeZone:studio.timeZone,dateStyle:"medium"});
const clock = new Intl.DateTimeFormat("en-GB",{timeZone:studio.timeZone,timeStyle:"short"});
function sessionTime(value) {
  const start = new Date(value);
  const end = new Date(start.getTime()+studio.sessionMinutes*60000);
  return sessionDate.format(start)+" · "+clock.format(start)+" – "+clock.format(end)+" MYT";
}
const dateLabel = new Intl.DateTimeFormat("en-MY",{timeZone:"UTC",dateStyle:"long"});

function packageLine(details) {
  if (!details) return "Legacy booking · package category and participant ages were not recorded.";
  if (details.legacy) return `${details.packageName} · legacy booking; participant categories were not recorded.`;
  return `${details.packageName} · Age 2 and above ${details.nonInfantCount} · Under 2 years old ${details.infantCount}`;
}

export function messageFor(job,{sandbox=true,summaryInbox="studio@example.invalid"}={}) {
  const label = sandbox ? "[Sandbox] " : "";
  if (job.summaryDay) {
    const date = dateLabel.format(new Date(job.summaryDay+"T00:00:00Z"));
    return {
      to:summaryInbox,
      subject:`${label}${studio.name} daily booking summary · ${date}`,
      text:[
        `Deposits confirmed on ${date} (Malaysia time) · ${job.snapshot.length}`,
        ...job.snapshot.map(item=>[
          `${roomLabel(item.room)} · ${sessionTime(item.start)} · ${item.state==="confirmed" ? "Confirmed" : "Cancelled"}`,
          `${item.guest} · ${item.pax} guest(s) · ${item.reference}`,
          packageLine(item.package),
          `${item.email} · ${item.phone}`,
          `Extra guests ${item.additionalPax ?? 0} · Extra charge ${ringgit(item.paxSurchargeSen ?? 0)}`,
          Number.isSafeInteger(item.priceSen) ? `Booking total ${ringgit(item.priceSen)}` : "",
          `Deposit paid ${ringgit(item.depositSen)} · Fee ${ringgit(item.surchargeSen)} · ${item.method==="fpx" ? "FPX" : "DuitNow QR"} total ${ringgit(item.onlineSen)}`,
          item.state==="confirmed" ? `Balance at the studio ${ringgit(item.balanceSen)}` : "",
        ].filter(Boolean).join("\n")),
      ].join("\n\n"),
    };
  }
  const booking = job.snapshot;
  const packageDetails = booking.package;
  const template = customerConfirmation({
    ...booking,start:new Date(booking.start),status:"confirmed",paymentStatus:"verified_paid",
    packageName:packageDetails?.packageName,packageCode:packageDetails?.packageCode,
    nonInfantCount:packageDetails?.nonInfantCount,infantCount:packageDetails?.infantCount,
    legacy:packageDetails?.legacy ?? true,
    contact:"",instructions:"",
  },studio.location,sandbox);
  return {to:booking.email,subject:label+template.subject,text:template.text};
}

// In this launcher, accepting a message means capturing its body in the local outbox.
export async function runSandboxEmailBatch(store,{dailyLimit=100,sendTime=summaryTime,capture}={}) {
  await store("scheduleSummary",sendTime);
  for (let count=0;count<5;count++) {
    const job = await store("claimEmail",dailyLimit);
    if (!job) return;
    let message;
    try { message = job.payload ?? messageFor(job); }
    catch {
      await store("finishEmail",job.token,"template");
      continue;
    }
    const payload = await store("prepareEmail",job.token,job.snapshot?.revision ?? null,JSON.stringify(message));
    if (!payload) continue;
    let result = "captured";
    try { await capture?.(payload,job.id); }
    catch { result = "retry"; }
    await store("finishEmail",job.token,result);
  }
}

export function startSandboxEmails(store) {
  let stopping = false;
  let timer;
  let running;
  function tick() {
    running = runSandboxEmailBatch(store).catch(()=>{
      console.error("Sandbox email dispatch could not finish. The worker will retry.");
    }).finally(()=>{
      if (!stopping) timer=setTimeout(tick,15000);
    });
  }
  tick();
  return async ()=>{
    stopping=true;
    clearTimeout(timer);
    await running;
  };
}
