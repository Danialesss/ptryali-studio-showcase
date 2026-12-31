import { createHash, timingSafeEqual } from "node:crypto";

export const sandboxOrigin = "https://dev.toyyibpay.com";
export const billCode = value => typeof value === "string" && /^[A-Za-z0-9]{6,32}$/.test(value);
const invoiceCode = value => typeof value === "string" && /^[A-Za-z0-9_-]{1,96}$/.test(value);
export const bookingKey = value => typeof value === "string" &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value);

function amountInSen(text) {
  if (typeof text !== "string" || !/^\d{1,8}\.\d{2}$/.test(text)) return null;
  const [ringgit,sen] = text.split(".");
  const total = Number(ringgit)*100+Number(sen);
  return total<=2147483647 ? total : null;
}

export const liveCallbackPath = "/api/toyyibpay/callback";
const liveOrigin = "https://payment-provider.example.invalid";
const bookingOrigin = "https://checkout.example.invalid";

export function toyyibPayBooking({key,category,fetcher}) {
  if (typeof fetcher !== "function") throw Error("A local simulator is required.");
  if (typeof key !== "string" || !/^[-a-zA-Z0-9_]{16,160}$/.test(key) || !billCode(category)) {
    throw Error("Live merchant settings are unavailable.");
  }
  const client = toyyibPayClient({key,category,fetcher,providerOrigin:liveOrigin,
    returnUrl:bookingOrigin+"/",callbackUrl:bookingOrigin+liveCallbackPath,
    billFields:{billName:"Ptryali Studio Deposit",billDescription:"Studio booking deposit",
      billChargeToCustomer:"",enableFPXB2B:"0",enableEwallet:"0"},
  });
  return {
    ...client,
    create(quote) {
      if (!bookingKey(quote.order) || !Number.isInteger(quote.amount) ||
          quote.amount<101 || quote.amount>2147483647 ||
          !["fpx","qr"].includes(quote.method) ||
          !/^\d{2}-\d{2}-\d{4} \d{2}:\d{2}:\d{2}$/.test(quote.expires)) throw Error("Invalid booking deposit quote.");
      return client.create(quote, quote.method==="qr"
        ? {enableDuitNowQR:"1",chargeDuitNowQR:"0"}
        : {enableDuitNowQR:"0"});
    },
  };
}

function toyyibPayClient({key,category,returnUrl,callbackUrl,fetcher,providerOrigin,billFields}) {
  async function post(path,fields) {
    const form = new FormData();
    for (const [name,value] of Object.entries({userSecretKey:key,...fields})) form.set(name,value);
    const response = await fetcher(`${providerOrigin}/index.php/api/${path}`,{
      method:"POST",body:form,redirect:"error",cache:"no-store",signal:AbortSignal.timeout(6000),
    });
    if (!response.ok) throw Error("ToyyibPay unavailable.");
    return response.json();
  }

  return {
    paymentUrl: bill => `${providerOrigin}/${bill}`,
    async create({order,amount,expires},channelFields={}) {
      const result = await post("createBill",{
        categoryCode:category,billName:"Ptryali Studio Test Deposit",billDescription:"Sandbox booking deposit",
        billPriceSetting:"1",billPayorInfo:"0",billAmount:String(amount),billReturnUrl:returnUrl,
        billExternalReferenceNo:order,billPaymentChannel:"0",billExpiryDate:expires,
        ...(callbackUrl && {billCallbackUrl:callbackUrl}),
        ...billFields,
        ...channelFields,
      });
      if (!Array.isArray(result) || result.length!==1 || !billCode(result[0]?.BillCode)) {
        throw Error("ToyyibPay bill creation could not be verified.");
      }
      return result[0].BillCode;
    },
    async transactions({order,bill},includePending=false) {
      const result = await post("getBillTransactions",{billCode:bill,...(!includePending && {billpaymentStatus:"1"})});
      if (!Array.isArray(result) || result.length>5000) throw Error("Invalid ToyyibPay transaction response.");
      const payments = new Map();
      let pending = false;
      for (const row of result) {
        if (row?.billpaymentStatus!=="1") {
          if (includePending && !["2","3","4"].includes(row?.billpaymentStatus)) throw Error("Invalid ToyyibPay payment status.");
          pending ||= ["2","4"].includes(row?.billpaymentStatus);
          continue;
        }
        // The Malaysian endpoint returns RM amounts. Check any explicit currency as well.
        const {billExternalReferenceNo:reference,billpaymentInvoiceNo:invoice,billpaymentChannel:channel,
          billpaymentCurrency, currency:reportedCurrency} = row;
        const amount = amountInSen(row.billpaymentAmount);
        const currency = billpaymentCurrency ?? reportedCurrency ?? "MYR";
        if (reference!==order || (row.billCode!==undefined && row.billCode!==bill) ||
          !invoiceCode(invoice) || amount===null || typeof channel!=="string" || channel.length<1 || channel.length>40 ||
          typeof currency!=="string" || !/^[A-Z]{3}$/.test(currency) ||
          (reportedCurrency!==undefined && reportedCurrency!==currency)) throw Error("Invalid ToyyibPay payment details.");
        const prior = payments.get(invoice);
        if (prior && (prior.amount!==amount || prior.channel!==channel || prior.currency!==currency)) {
          throw Error("Conflicting ToyyibPay payment details.");
        }
        payments.set(invoice,{invoice,amount,channel,currency});
      }
      return {paid:[...payments.values()],pending};
    },
    callback(form) {
      const fields = ["status","order_id","billcode","refno","hash"];
      if (fields.some(field=>form.getAll(field).length!==1)) return null;
      const [status,order,bill,reference,received] = fields.map(field=>form.get(field));
      if (!["1","2","3"].includes(status) || !bookingKey(order) || !billCode(bill) ||
          !invoiceCode(reference) || typeof received!=="string" || !/^[a-fA-F0-9]{32}$/.test(received)) return null;
      const expected = createHash("md5").update(key+status+order+reference+"ok").digest();
      return timingSafeEqual(expected,Buffer.from(received,"hex")) ? {status,order,bill} : null;
    },
  };
}
