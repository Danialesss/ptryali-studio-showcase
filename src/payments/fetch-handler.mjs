export async function* readChunks(request) {
  if (!request.body) return;
  const reader = request.body.getReader();
  try {
    while (true) {
      const {done,value} = await reader.read();
      if (done) return;
      yield value;
    }
  } finally {
    await reader.cancel().catch(()=>{});
    reader.releaseLock();
  }
}

export async function readBody(request,limit) {
  const chunks = [];
  let length = 0;
  for await (const chunk of readChunks(request)) {
    if ((length+=chunk.length)>limit) throw new RangeError("Request body is too large.");
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

export async function servePayment(handler,request,callback,headers={}) {
  const incoming = {
    method:request.method,url:new URL(request.url).pathname,headers:Object.fromEntries(request.headers),
    iterator:()=>readChunks(request),resume() {/* readChunks cancels an unfinished stream */},
  };
  let response;
  let options;
  await handler(incoming,{
    writeHead(status,fields) { options={status,headers:{...headers,...fields}}; return this; },
    end(body) { response=new Response(body,options); },
  },callback);
  return response;
}
