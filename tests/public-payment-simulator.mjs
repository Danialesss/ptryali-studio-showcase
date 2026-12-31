import { createHash } from "node:crypto";
import { toyyibPayBooking, liveCallbackPath } from "../src/payments/toyyibpay.mjs";

export function paymentSimulator(inspect=()=>{}) {
  const key = "fictional_public_checkout_key";
  const bills = new Map();
  const provider = toyyibPayBooking({key,category:"sample123",fetcher:async (url,options)=>{
    inspect(url,options);
    if (url==="https://payment-provider.example.invalid/index.php/api/createBill") {
      const bill = "localbill"+(bills.size+1);
      bills.set(bill,{order:options.body.get("billExternalReferenceNo"), amount:Number(options.body.get("billAmount")),
        channel:options.body.get("enableDuitNowQR")==="1" ? "DuitNow QR" : "FPX B2C", payments:[]});
      return Response.json([{BillCode:bill}]);
    }
    if (url==="https://payment-provider.example.invalid/index.php/api/getBillTransactions") {
      const data = bills.get(options.body.get("billCode"));
      return data ? Response.json(data.payments) : new Response(null,{status:404});
    }
    throw Error("The payment simulator does not use the network.");
  }});
  function paid(bill,overrides={}) {
    const {order,amount,channel,payments} = bills.get(bill);
    payments.push({billpaymentStatus:"1",billpaymentChannel:channel,billpaymentAmount:(amount/100).toFixed(2),
      billpaymentInvoiceNo:"invoice-"+bill,billExternalReferenceNo:order, ...overrides});
  }
  function callback(bill,overrides={}) {
    const {order,channel} = bills.get(bill);
    const refno = "sim-"+bill;
    const hash = createHash("md5").update(key+"1"+order+refno+"ok").digest("hex");
    return new URLSearchParams({status:"1",order_id:order,billcode:bill,refno,hash,amount:"0.01",
      transaction_id:"invoice-"+bill,...(channel==="DuitNow QR" && {dnqr_transaction_id:"qr-"+bill}),...overrides});
  }
  async function serve(req,res,origin) {
    const bill = req.url.match(/^\/__payment-simulator\/(localbill\d+)$/)?.[1];
    const data = bills.get(bill);
    if (!data) return res.writeHead(404).end();
    const headers = {"Cache-Control":"no-store","Content-Type":"text/html; charset=utf-8","X-Content-Type-Options":"nosniff"};
    if (req.method==="GET") return res.writeHead(200,headers).end(`<!doctype html><html lang="en"><meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1"><title>Local payment simulator</title>
      <h1>${data.channel} simulator</h1><p>RM${(data.amount/100).toFixed(2)} simulated. No money is collected.</p>
      <form method="post"><button>Simulate successful payment</button></form><p><a href="/">Return to booking</a></p></html>`);
    if (req.method!=="POST" || req.headers.origin!==origin) return res.writeHead(403).end();
    if (!data.payments.length) paid(bill);
    const result = await fetch(origin+liveCallbackPath,{method:"POST",body:callback(bill),signal:AbortSignal.timeout(8000)});
    return res.writeHead(result.ok ? 303 : 503,{...headers,Location:"/"}).end(result.ok ? "" : "Payment verification failed. Check the booking status.");
  }
  return {provider,paid,callback,serve};
}
