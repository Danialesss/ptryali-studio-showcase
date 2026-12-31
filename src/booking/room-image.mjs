export const maxPhotoBytes = 512 * 1024;
export const imageTypes = ["image/jpeg","image/png","image/webp"];
export const imageId = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function photoAsset(payload) {
  if (!imageTypes.includes(payload?.mime) || typeof payload.data !== "string" ||
      payload.data.length > Math.ceil(maxPhotoBytes / 3) * 4) return null;
  const bytes = Buffer.from(payload.data,"base64");
  return bytes.length > 0 && bytes.length <= maxPhotoBytes ? {
    bytes, headers:{"Content-Type":payload.mime,"Content-Length":String(bytes.length),
      "Cache-Control":"private, no-cache","X-Content-Type-Options":"nosniff"},
  } : null;
}

export function sendPhoto(res,payload,head) {
  const asset = photoAsset(payload);
  if (!asset) return res.writeHead(404,{"Cache-Control":"no-store"}).end();
  return res.writeHead(200,asset.headers).end(head ? undefined : asset.bytes);
}
