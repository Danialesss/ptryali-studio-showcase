import { readFileSync, readdirSync } from "node:fs";
import { cluster } from "./cluster.mjs";

export async function practiceDatabase(t) {
  const pool = await cluster(t);
  for (const file of readdirSync("supabase/migrations").filter(f => f.endsWith(".sql")).sort()) {
    await pool.query(readFileSync("supabase/migrations/" + file, "utf8"));
  }
  await pool.query("begin; set local studio.test_fixture='on';" +
    readFileSync("supabase/fixtures/development.sql","utf8") +
    "update studio.policy set booking_opens='2000-01-01'; commit;");
  return pool;
}

export async function installProductionCheckout(pool) {
  for (const file of ["public-fees","public-payments","public-reconciliation","public-mail","public-runtime",
    "public-catalog","booking-availability"]) {
    await pool.query(readFileSync("supabase/production/"+file+".sql","utf8"));
  }
}
