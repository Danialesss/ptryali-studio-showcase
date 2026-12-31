import { createServer } from "node:http";
import { bookingKey } from "./toyyibpay.mjs";
import { verifySandboxPayment } from "./reconcile-sandbox.mjs";

export const callbackPath = "/api/sandbox-payment/callback";

export function sandboxCallbackServer(handle) {
  return createServer({requestTimeout:15000,headersTimeout:10000},(req,res)=>{
    if (req.url!==callbackPath) return res.writeHead(404,{"Cache-Control":"no-store"}).end();
    return handle(req,res,true);
  });
}

export function sandboxStore(pool) {
  const statements = {
    status:"select studio.sandbox_payment_status($1) value",
    claim:"select studio.sandbox_claim_bill($1) value",
    attach:"select studio.sandbox_attach_bill($1,$2) value",
    lookup:"select studio.sandbox_lookup($1,$2,$3) value",
    record:"select studio.sandbox_record_payment($1,$2,$3) value",
    claimReconciliation:"select studio.sandbox_claim_reconciliation() value",
    finishReconciliation:"select studio.sandbox_finish_reconciliation($1,$2) value",
    scheduleSummary:"select studio.sandbox_schedule_summary($1) value",
    claimEmail:"select studio.sandbox_claim_email($1) value",
    prepareEmail:"select studio.sandbox_prepare_email($1,$2,$3) value",
    finishEmail:"select studio.sandbox_finish_email($1,$2) value",
    emailProgress:"select studio.sandbox_email_progress($1) value",
    claimGmail:"select studio.staging_claim_gmail($1,$2) value",
    beginGmail:"select studio.staging_begin_gmail($1,$2,$3) value",
    finishGmail:"select studio.staging_finish_gmail($1,$2) value",
  };
  return paymentStore(pool,statements);
}

export function paymentStore(pool,statements) {
  return async (operation,...parameters) => {
    const client = await pool.connect();
    try {
      await client.query("begin; set local role service_role");
      const {rows} = await client.query(statements[operation],parameters);
      await client.query("commit");
      return rows[0].value;
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }
  };
}

export function paymentApi(store,provider,origin) {
  async function withEmail(status,key) {
    return status?.state==="confirmed" ? {...status,email:await store("emailProgress",key)} : status;
  }

  return async (req,res,callback=false) => {
    function send(code,body={}) {
      res.writeHead(code,{"Content-Type":"application/json","Cache-Control":"no-store",
        "X-Content-Type-Options":"nosniff"});
      res.end(JSON.stringify(body));
    }
    const contentType = req.headers["content-type"] ?? "";
    if (req.method!=="POST" || (!callback && (req.headers.origin!==origin || contentType!=="application/json"))) {
      return send(403);
    }
    try {
      const chunks = [];
      let bytes = 0;
      for await (const part of req.iterator({destroyOnReturn:false})) {
        bytes += part.length;
        if (bytes>8192) { req.resume(); return send(413); }
        chunks.push(part);
      }
      const body = Buffer.concat(chunks);
      if (callback) {
        if (!/^(multipart\/form-data|application\/x-www-form-urlencoded)(?:\s*;|$)/i.test(contentType)) return send(415);
        let form;
        try { form = await new Response(body,{headers:{"Content-Type":contentType}}).formData(); }
        catch { return send(400); }
        const event = provider.callback(form);
        if (!event) return send(403);
        const target = await store("lookup",null,event.order,event.bill);
        if (!target) return send(404);
        if (event.status!=="1") return send(200);
        const {verified} = await verifySandboxPayment(store,provider,target);
        return send(verified ? 200 : 503);
      }
      const input = JSON.parse(body.toString());
      if (!bookingKey(input?.key)) return send(400);
      if (input.action==="start") {
        const hold = await store("claim",input.key);
        if (!hold) return send(409);
        if (!hold.claimed && !hold.bill) return send(202,{state:"creating"});
        const bill = hold.bill ?? await provider.create(hold);
        if (hold.claimed && !await store("attach",hold.order,bill)) return send(503);
        if (!(await store("status",input.key))?.canPay) return send(409);
        return send(200,{url:provider.paymentUrl(bill)});
      }
      if (input.action!=="status" && input.action!=="receipt") return send(400);
      const status = await store("status",input.key);
      if (!status) return send(404);
      // Read the recorded outcome without triggering a provider lookup.
      if (input.action==="receipt") return send(200,await withEmail(status,input.key));
      const target = await store("lookup",input.key,null,null);
      if (!target) return send(200,await withEmail(status,input.key));
      try { await verifySandboxPayment(store,provider,target); }
      catch { return send(200,{...status,verificationPending:true}); }
      return send(200,await withEmail(await store("status",input.key),input.key));
    } catch (error) {
      return send(error instanceof SyntaxError ? 400 : 503);
    }
  };
}

export const sandboxApi = paymentApi;
