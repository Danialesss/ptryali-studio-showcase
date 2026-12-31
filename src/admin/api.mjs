import { randomBytes } from "node:crypto";
import { imageTypes, maxPhotoBytes, sendPhoto } from "../booking/room-image.mjs";

const cookie = "studio_admin";
const reference = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const validSen = value=>Number.isInteger(value) && value>=0 && value<=2147483647;
const validCount = value=>Number.isSafeInteger(value) && value>=0 && value<=20;
const nullableCount = value=>value===null || validCount(value);
const isId = value=>typeof value==="string" && reference.test(value);
const validTime = value=>typeof value==="string" && /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value);

function validDay(day) {
  if (typeof day !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return false;
  const time = new Date(day + "T00:00:00Z");
  return Number.isFinite(+time) && time.toISOString().slice(0,10) === day && day >= "0001-01-01";
}

export function adminSessionId(header) {
  return header?.match(/(?:^|;\s*)studio_admin=([0-9a-f]{64})(?:;|$)/)?.[1];
}

export function adminApi(provider, origin, {sessions=new Map(),loginAllowed}={}) {
  let loginWindow = 0;
  let loginAttempts = 0;
  const cookieValue = (key,ttl) =>
    `${cookie}=${key}; Path=/admin; HttpOnly; SameSite=Strict; Max-Age=${ttl}${origin.startsWith("https:") ? "; Secure" : ""}`;

  return async (req,res) => {
    function send(status,body,setCookie) {
      res.writeHead(status,{
        "Cache-Control":"no-store",
        "Content-Type":"application/json",
        "X-Content-Type-Options":"nosniff",
        ...(setCookie && {"Set-Cookie":setCookie}),
      });
      res.end(JSON.stringify(body));
    }
    const preview = req.url?.startsWith("/admin/api/room-image/");
    const upload = req.url === "/admin/api/room-image";
    if ((!preview && (req.method !== "POST" || req.headers.origin !== origin ||
      req.headers["content-type"] !== "application/json")) ||
      (preview && !["GET","HEAD"].includes(req.method))) return send(403,{});
    const now = Date.now();
    if (sessions instanceof Map)
      for (const [key,session] of sessions) if (session.until <= now) sessions.delete(key);
    const id = adminSessionId(req.headers.cookie);
    try {
      const session = id && await sessions.get(id);
      if (preview) {
        const image = req.url.slice("/admin/api/room-image/".length);
        if (!session || !isId(image)) return send(404,{});
        return sendPhoto(res,await provider.roomImage(session,image),req.method==="HEAD");
      }
      const maxBody = upload ? Math.ceil(maxPhotoBytes/3)*4+2048 : 4096;
      if (upload) {
        if (!session) return send(401,{});
        // Check the current owner permission before accepting the larger body.
        await provider.rooms(session);
      }
      const chunks = [];
      let size = 0;
      for await (const chunk of req.iterator({destroyOnReturn:false})) {
        size += chunk.length;
        if (size > maxBody) { req.resume(); return send(413,{}); }
        chunks.push(chunk);
      }
      const input = JSON.parse(Buffer.concat(chunks).toString());
      if (upload) {
        const {room,replaces,key,mime,data} = input ?? {};
        if (input?.action!=="save-room-image" || !isId(room) || !isId(key) ||
            (replaces!==null && !isId(replaces)) || !imageTypes.includes(mime) ||
            typeof data!=="string" || data.length>Math.ceil(maxPhotoBytes/3)*4) return send(400,{});
        return send(200,{id:await provider.saveRoomImage(session,{
          p_room:room,p_replaces:replaces,p_image:key,p_mime:mime,p_data:data,
        })});
      }
      if (input?.action === "sign-out") {
        if (id) await sessions.delete(id);
        return send(200,{},cookieValue("",0));
      }
      if (input?.action === "sign-in") {
        if (loginAllowed) {
          if (!(await loginAllowed(req.headers))) return send(429,{});
        } else {
          if (now >= loginWindow) { loginWindow = now + 60000; loginAttempts = 0; }
          if (++loginAttempts > 12) return send(429,{});
        }
        const identity = await provider.signIn(input);
        if (!identity) return send(401,{});
        const date = provider.defaultDay;
        const schedule = await provider.day(identity,date);
        const ttl = Math.min(3600,Math.floor(identity.lifetime));
        if (!Number.isFinite(ttl) || ttl < 1 || sessions.size >= 64) return send(503,{});
        const key = randomBytes(32).toString("hex");
        if (id) await sessions.delete(id);
        await sessions.set(key,{...identity,until:now+ttl*1000},ttl);
        return send(200,{date,...schedule},cookieValue(key,ttl));
      }
      if (!session) return send(401,{});
      if (input?.action==="booking-availability" && provider.bookingAvailability) {
        const {operation,version,minutes,reason}=input;
        if (!["status","pause","resume"].includes(operation) || (operation!=="status" && !isId(version)) ||
            (operation==="pause" && (!validSen(minutes) || minutes===0 || typeof reason!=="string" ||
              !reason.trim() || reason.length>240 || reason.includes("\0")))) return send(400,{});
        return send(200,await provider.bookingAvailability(session,{
          p_action:operation,p_expected:operation==="status" ? null : version,
          p_minutes:operation==="pause" ? minutes : null,p_reason:operation==="pause" ? reason.trim() : null,
        }));
      }
      if (input?.action === "payment-review" && provider.paymentReview) {
        if (!Number.isInteger(input.page) || input.page<0 || input.page>10000) return send(400,{});
        return send(200,await provider.paymentReview(session,input.page));
      }
      if (input?.action === "sandbox-emails" && provider.sandboxEmails) return send(200,await provider.sandboxEmails(session));
      if (input?.action === "rooms") return send(200,await provider.rooms(session));
      if (input?.action === "room-description") {
        const {room,previous,description}=input;
        if (!isId(room) || ![previous,description].every(s=>typeof s==="string" && s.length<=700)) return send(400,{});
        return send(200,{updated:await provider.roomDescription(session,{
          p_room:room,p_previous:previous,p_description:description,
        })});
      }
      if (input?.action === "delete-room-image") {
        if (!isId(input.room) || !isId(input.image)) return send(400,{});
        return send(200,{deleted:await provider.deleteRoomImage(session,input.room,input.image)});
      }
      if (input?.action === "update-room") {
        return send(400,{});
      }
      if (input?.action === "update-package-rate") {
        const {packageCode,expectedRateVersion,expectedTerms,priceSen,key}=input;
        if (!["couple","family"].includes(packageCode) || !isId(expectedRateVersion) ||
            !isId(expectedTerms) || !isId(key) || !validSen(priceSen) || priceSen===0) return send(400,{});
        return send(200,await provider.updatePackageRate(session,{
          p_package_code:packageCode,p_expected_rate_version:expectedRateVersion,
          p_price_sen:priceSen,p_expected_terms_id:expectedTerms,p_request:key,
        }));
      }
      if (input?.action === "update-package-rules") {
        const {packageCode,expectedRuleVersion,expectedTerms,rules,key}=input;
        if (!["couple","family"].includes(packageCode) || !isId(expectedRuleVersion) ||
            !isId(expectedTerms) || !isId(key) || !rules ||
            !validCount(rules.minNonInfants) || !nullableCount(rules.maxNonInfants) ||
            !validCount(rules.includedNonInfants) || !validSen(rules.extraPaxSen) ||
            !nullableCount(rules.maxInfants) || !Number.isSafeInteger(rules.infantAgeMonths) ||
            rules.infantAgeMonths!==24) return send(400,{});
        return send(200,await provider.updatePackageRules(session,{
          p_package_code:packageCode,p_expected_rule_version:expectedRuleVersion,
          p_min_non_infants:rules.minNonInfants,p_max_non_infants:rules.maxNonInfants,
          p_included_non_infants:rules.includedNonInfants,p_extra_pax_sen:rules.extraPaxSen,
          p_max_infants:rules.maxInfants,p_infant_age_months:rules.infantAgeMonths,
          p_expected_terms_id:expectedTerms,p_request:key,
        }));
      }
      if (input?.action === "update-room-capacity") {
        const {room,expectedCapacity,capacity,key}=input;
        if (!isId(room) || !isId(key) || !Number.isSafeInteger(expectedCapacity) ||
            expectedCapacity<1 || expectedCapacity>20 || !Number.isSafeInteger(capacity) ||
            capacity<1 || capacity>20) return send(400,{});
        return send(200,{updated:await provider.updateRoomCapacity(session,{
          p_room:room,p_expected_capacity:expectedCapacity,p_capacity:capacity,p_request:key,
        })});
      }
      if (input?.action === "arrival-quote") {
        if (typeof input.reference!=="string" || !reference.test(input.reference) ||
            !["couple","family"].includes(input.packageCode) ||
            !validCount(input.nonInfants) || !validCount(input.infants)) return send(400,{});
        return send(200,await provider.arrivalQuote(session,{
          p_reference:input.reference,p_package_code:input.packageCode,
          p_non_infants:input.nonInfants,p_infants:input.infants,
        }));
      }
      if (input?.action === "arrival-adjustment") {
        const {reference:booking,packageCode,nonInfants,infants,reason,revision,adjustmentNo,totalSen,key}=input;
        if (typeof booking!=="string" || !reference.test(booking) || !["couple","family"].includes(packageCode) ||
            !validCount(nonInfants) || !validCount(infants) || typeof reason!=="string" ||
            reason.trim().length<1 || reason.trim().length>240 || !validSen(revision) ||
            !validSen(adjustmentNo) || !validSen(totalSen) || totalSen===0 || !isId(key)) return send(400,{});
        return send(200,await provider.adjustArrival(session,{
          p_reference:booking,p_package_code:packageCode,p_non_infants:nonInfants,p_infants:infants,
          p_reason:reason,p_expected_revision:revision,p_expected_adjustment_no:adjustmentNo,
          p_expected_total:totalSen,p_request:key,
        }));
      }
      if (input?.action === "close-rooms") {
        const {rooms,date,from,until,reason,key}=input;
        if (!Array.isArray(rooms) || !rooms.length || !rooms.every(isId) ||
            !validDay(date) || !isId(key) || typeof reason!=="string" || reason.length>120 ||
            !((from===null && until===null) || (validTime(from) && validTime(until) && from<until))) return send(400,{});
        const id=await provider.closeRooms(session,{
          p_rooms:rooms,p_day:date,p_from:from,p_until:until,p_reason:reason,p_request:key,
        });
        return send(200,{id});
      }
      if (input?.action === "reopen-rooms") {
        if (!isId(input.closure)) return send(400,{});
        return send(200,{reopened:await provider.reopenRooms(session,input.closure)});
      }
      if (input?.action === "day") {
        const date = input.date ?? provider.defaultDay;
        if (!validDay(date)) return send(400,{});
        return send(200,{date,...await provider.day(session,date)});
      }
      if (input?.action === "cancel") {
        if (typeof input.reference !== "string" || !reference.test(input.reference) ||
            !["email","phone","text"].includes(input.channel)) return send(400,{});
        const cancelled = await provider.cancel(session,input.reference,input.channel);
        return send(200,{cancelled});
      }
      if (input?.action === "record-payment") {
        const {reference:booking,amountSen,method,revision,studioPaidSen,key} = input;
        if (typeof booking !== "string" || !reference.test(booking) ||
            typeof key !== "string" || !reference.test(key) ||
            !validSen(amountSen) || amountSen===0 || !validSen(revision) || !validSen(studioPaidSen) ||
            typeof method !== "string" || method.trim().length<1 || method.trim().length>40) return send(400,{});
        return send(200,await provider.recordPayment(session,{
          p_reference:booking,p_amount_sen:amountSen,p_method:method.trim(),
          p_expected_revision:revision,p_expected_paid_sen:studioPaidSen,p_request:key,
        }));
      }
      if (input?.action === "move-options" || input?.action === "move") {
        if (typeof input.reference !== "string" || !reference.test(input.reference) || !validDay(input.date))
          return send(400,{});
        if (input.action === "move-options")
          return send(200,await provider.moveOptions(session,input.reference,input.date));
        const {room,time,priceSen,revision,key,channel,approved,studioPaidSen,paymentAcknowledged} = input;
        if (typeof room !== "string" || !reference.test(room) || typeof key !== "string" || !reference.test(key) ||
            !validTime(time) ||
            !Number.isInteger(priceSen) || priceSen<1 || priceSen>2147483647 ||
            !Number.isInteger(revision) || revision<0 || revision>=2147483647 ||
            !["email","phone","text"].includes(channel) || typeof approved !== "boolean" ||
            !validSen(studioPaidSen) || typeof paymentAcknowledged !== "boolean") return send(400,{});
        return send(200,await provider.move(session,{
          p_reference:input.reference,p_room:room,p_start:input.date+"T"+time+":00+08:00",
          p_expected_price:priceSen,p_expected_revision:revision,p_request:key,p_channel:channel,p_approved:approved,
          p_expected_paid_sen:studioPaidSen,p_payment_acknowledged:paymentAcknowledged,
        }));
      }
      return send(400,{});
    } catch (error) {
      if (error.status === 401) {
        if (id) {
          try { await sessions.delete(id); }
          catch { /* Clear the browser cookie even if the session store is unavailable. */ }
        }
        return send(401,{},cookieValue("",0));
      }
      if (error.status === 429) return send(429,{});
      if (error.code === "42501") return send(403,{});
      if (error.code === "P0001") return send(409,{reason:"management-approval"});
      if (error.code === "P0401") return send(409,{reason:"payment-review"});
      if (error.code === "P0409") return send(409,{reason:"payments-changed"});
      if (error.code === "P0410") return send(409,{reason:"settings-changed"});
      if (error.code === "P0411") return send(409,{reason:"photo-limit"});
      if (error.code === "P0412") return send(409,{reason:"arrival-review"});
      if (error.code === "23P01") return send(409,{reason:"slot-taken"});
      if (error.code === "22023") return send(409,{});
      if (error instanceof SyntaxError) return send(400,{});
      return send(503,{});
    }
  };
}
