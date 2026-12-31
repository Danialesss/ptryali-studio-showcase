type Location = {region:string; address:string; mapsUrl:string};

export function directions(location: Location) {
  const address = location.address.trim();
  if (!address) return { address: location.region + " · Exact address to be confirmed", mapsUrl: "" };
  if (!location.mapsUrl) return { address, mapsUrl: "" };
  const pin = new URL(location.mapsUrl);
  if (pin.protocol !== "https:" || !["maps.app.goo.gl","maps.google.com","www.google.com","google.com"].includes(pin.hostname)
    || (pin.hostname.endsWith("google.com") && pin.hostname !== "maps.google.com" && !pin.pathname.startsWith("/maps/"))) {
    throw new Error("Use a verified Google Maps location link.");
  }
  return { address, mapsUrl: pin.href };
}

// Plain-text section for the customer confirmation. Never send an approximate pin.
export function confirmationDirections(location: Location) {
  const {address,mapsUrl} = directions(location);
  if (!mapsUrl) throw new Error("Confirmation requires the exact address and verified Google Maps pin.");
  return ["Studio address",address,"Get directions on Google Maps",mapsUrl].join("\n");
}
