import { createServer } from "node:http";
import { once } from "node:events";
import next from "next";
import { adminApi } from "./src/admin/api.mjs";
import { imageId, sendPhoto } from "./src/booking/room-image.mjs";
import { studio } from "./src/config/studio.ts";
import { depositPath, publicCheckoutApi } from "./src/payments/public-checkout.mjs";
import { liveCallbackPath } from "./src/payments/toyyibpay.mjs";
import { acceptanceMessages } from "./tests/acceptance-fixture.mjs";
import { adminFixture } from "./tests/db/admin-fixture.mjs";
import { installProductionCheckout, practiceDatabase } from "./tests/db/practice.mjs";
import { paymentSimulator } from "./tests/public-payment-simulator.mjs";

process.env.NODE_ENV = "development";
process.env.NEXT_TELEMETRY_DISABLED = "1";

const hostname = "127.0.0.1";
const port = 3700;
const origin = `http://${hostname}:${port}`;
const app = next({ dev: true, hostname, port });
let cleanup;
let server;

async function stop(code) {
  server?.close();
  server?.closeAllConnections();
  try {
    await cleanup?.();
    await app.close();
  } finally {
    process.exitCode = code;
  }
}

async function booking(request, response, gateway) {
  function send(code, result = {}) {
    response.writeHead(code, { "Content-Type": "application/json", "Cache-Control": "no-store" });
    response.end(JSON.stringify(result));
  }

  if (request.method !== "POST" || request.headers.origin !== origin ||
      request.headers["content-type"] !== "application/json") return send(403);
  try {
    const chunks = [];
    let bytes = 0;
    for await (const chunk of request.iterator({ destroyOnReturn: false })) {
      if ((bytes += chunk.length) > 8192) {
        request.resume();
        return send(413);
      }
      chunks.push(chunk);
    }
    const input = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    if (!["catalog", "quote", "hold"].includes(input?.action)) return send(400);
    if (input.action === "hold" && !/^[^@\s]+@example\.test$/i.test(input.email ?? "")) return send(400);
    const result = await gateway(input.action, input.action === "catalog" ? [] : input);
    return result == null ? send(409) : send(200, result);
  } catch (error) {
    if (error.code === "P0414") return send(423, { reason: "bookings-paused" });
    if (["23P01", "P0409", "P0410", "P0412"].includes(error.code)) return send(409);
    if (error.code === "P0413") return send(422);
    if (error.code === "42501") return send(403);
    if (error instanceof SyntaxError || error.code?.startsWith("22")) return send(400);
    return send(503);
  }
}

try {
  const pool = await practiceDatabase({ after: callback => { cleanup = callback; } });
  await pool.query("update studio.policy set booking_opens=$1,first_session=$2,last_session=$3",
    [studio.bookingOpens, studio.firstSession, studio.lastSession]);
  const fixture = await adminFixture(pool);
  await installProductionCheckout(pool);

  const token = "1".repeat(64);
  await pool.query("update studio.policy set qr_minimum_sen=100");
  await pool.query("update studio.public_checkout_config set accepting=true,checkout_hash=sha256(convert_to($1,'UTF8'))", [token]);
  const gateway = async (action, values) => (await pool.query(
    "select public.studio_checkout_gateway($1,$2,$3) as result", [token, action, JSON.stringify(values)])).rows[0].result;

  const readEmails = fixture.sandboxEmails;
  fixture.sandboxEmails = async session => {
    await readEmails(session);
    return acceptanceMessages();
  };

  const manage = adminApi(fixture, origin);
  const simulator = paymentSimulator();
  const provider = { ...simulator.provider, paymentUrl: bill => "/__payment-simulator/" + bill };
  const payment = publicCheckoutApi((action, ...values) => gateway(action, values), provider, origin);

  await app.prepare();
  const render = app.getRequestHandler();
  server = createServer((request, response) => {
    if (request.headers.host !== `${hostname}:${port}`) return response.writeHead(403).end();
    const path = request.url ?? "/";
    if (path === "/api/booking") return booking(request, response, gateway);
    if (path === depositPath || path === liveCallbackPath) return payment(request, response);
    if (path.startsWith("/__payment-simulator/")) {
      return simulator.serve(request, response, origin).catch(() => response.writeHead(503).end());
    }
    if (path === "/admin/api" || path.startsWith("/admin/api/room-image")) return manage(request, response);
    if (path.startsWith("/api/studio-image/") && ["GET", "HEAD"].includes(request.method)) {
      const id = path.slice("/api/studio-image/".length);
      if (!imageId.test(id)) return response.writeHead(404).end();
      return pool.query("select studio.room_image($1) as photo", [id]).then(
        ({ rows }) => sendPhoto(response, rows[0].photo, request.method === "HEAD"),
        () => response.writeHead(503).end());
    }
    return render(request, response);
  });
  server.listen(port, hostname);
  await once(server, "listening");
  for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => void stop(0));
  console.log(`Ptryali Studio demo at ${origin} · Press Ctrl+C to stop.`);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  await stop(1);
}
