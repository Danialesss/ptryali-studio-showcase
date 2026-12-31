import { paymentApi } from "./sandbox-api.mjs";
import { liveCallbackPath } from "./toyyibpay.mjs";

export const depositPath = "/api/booking/payment";

export function publicCheckoutApi(store,provider,origin) {
  const handle = paymentApi(store,provider,origin);
  return (req,res) => {
    if (req.url===depositPath) return handle(req,res);
    if (req.url===liveCallbackPath) return handle(req,res,true);
    return res.writeHead(404,{"Cache-Control":"no-store"}).end();
  };
}
