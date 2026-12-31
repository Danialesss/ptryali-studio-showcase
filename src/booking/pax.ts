export type PackageCode = "couple" | "family";
export type PackageRules = {
  minNonInfants:number; maxNonInfants:number|null; includedNonInfants:number;
  extraPaxSen:number; maxInfants:number|null; infantAgeMonths:number;
};
export type PackageOffer = {
  code:PackageCode; name:string; rateVersion:string|null; ruleVersion:string|null;
  price:number; rules:PackageRules;
};

export const infantAgeMonths = 24;
export const paxNotice = "Once your booking is confirmed, you cannot reduce the number of people. If more people will join, tell our staff when you arrive. Extra charges are due at the studio using the prices and rules from your booking. Your deposit and any payments already made count toward the total. No second deposit is needed.";

export const samplePackages:PackageOffer[] = [
  {code:"couple",name:"Couple Package",rateVersion:null,ruleVersion:null,price:9000,
    rules:{minNonInfants:2,maxNonInfants:2,includedNonInfants:2,extraPaxSen:0,maxInfants:1,infantAgeMonths}},
  {code:"family",name:"Family Package",rateVersion:null,ruleVersion:null,price:15000,
    rules:{minNonInfants:1,maxNonInfants:null,includedNonInfants:8,extraPaxSen:1000,maxInfants:null,infantAgeMonths}},
];

export function packagePrice(offer:Pick<PackageOffer,"price"|"rules">,nonInfants:number,infants:number,capacity:number) {
  if (!Number.isInteger(nonInfants) || !Number.isInteger(infants) ||
      nonInfants<1 || nonInfants>20 || infants<0 || infants>20 ||
      nonInfants+infants>capacity || capacity<1 || capacity>20) return null;
  const {rules}=offer;
  if (nonInfants<rules.minNonInfants ||
      (rules.maxNonInfants!==null && nonInfants>rules.maxNonInfants) ||
      (rules.maxInfants!==null && infants>rules.maxInfants)) return null;
  const additional=Math.max(0,nonInfants-rules.includedNonInfants);
  const surcharge=additional*rules.extraPaxSen;
  const total=offer.price+surcharge;
  return Number.isSafeInteger(total) && total<=2147483647
    ? {additional,surcharge,total,physicalCount:nonInfants+infants} : null;
}
