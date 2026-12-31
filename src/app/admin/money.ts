export function amountInSen(text:string) {
  const parts = /^(\d{1,8})(?:\.(\d{1,2}))?$/.exec(text.trim());
  if (!parts) return 0;
  return Number(parts[1])*100+Number((parts[2]??"").padEnd(2,"0"));
}
