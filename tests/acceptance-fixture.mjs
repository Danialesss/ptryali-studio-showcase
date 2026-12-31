// A read-only demonstration. No queue inserts, provider or transport.
import { samplePackages, packagePrice } from "../src/booking/pax.ts";
import { sampleQuote } from "../src/booking/preview.ts";
import { studio } from "../src/config/studio.ts";
import { messageFor } from "../src/booking/sandbox-notifications.mjs";

export function acceptanceMessages() {
  const bookings = samplePackages.map((offer,index)=>{
    const couple=offer.code==="couple";
    const nonInfantCount=couple ? 2 : 9;
    const infantCount=couple ? 1 : 2;
    const {total,additional,surcharge,physicalCount}=packagePrice(offer,nonInfantCount,infantCount,20);
    // Illustrate only the deposit. No unapproved fee in the owner review.
    const {deposit,online,balance}=sampleQuote(total,"fpx",{fpxSen:0,qrBasisPoints:null});
    return {
      reference:couple?"DEMO-COUPLE":"DEMO-FAMILY",room:couple?"Studio A":"Studio B",
      fullName:couple?"Noor Example":"Rani Example",guest:couple?"Noor Example":"Rani Example",
      start:studio.firstSession + (couple ? "T09:00:00+08:00" : "T14:30:00+08:00"),
      email:"guest"+(index+1)+"@example.invalid",phone:"0000000000",
      package:{packageName:offer.name,packageCode:offer.code,nonInfantCount,infantCount,legacy:false},
      state:"confirmed",pax:physicalCount,additionalPax:additional,paxSurchargeSen:surcharge,
      priceSen:total,depositSen:deposit,balanceSen:balance,surchargeSen:0,onlineSen:online,
      method:"fpx",acceptedPolicy:"Use ages on the session date. Everyone, including babies, counts toward the room limit of 20."
    };
  });
  return [...bookings.map(snapshot=>({snapshot})),{summaryDay:studio.bookingOpens,snapshot:bookings}]
    .map((job,index)=>({
      id:"offline-"+index,state:"preview",reference:job.snapshot.reference??null,
      summaryDay:job.summaryDay??null,payload:messageFor(job)
    }));
}
