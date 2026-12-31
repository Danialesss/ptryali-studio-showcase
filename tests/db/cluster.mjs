import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import pg from "pg";
import { authStub } from "./admin-fixture.mjs";

async function freePort() {
  const socket = createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

// Never connect to an existing project, or rely on DATABASE_URL / PG* variables.
export async function cluster(t) {
  const port = await freePort();
  const root = mkdtempSync(join(tmpdir(), "studio-test-"));
  const data = join(root, "data");
  const pwfile = join(root, "password");
  const log = join(root, "server.log");
  const password = randomBytes(32).toString("hex");
  const windows = process.platform === "win32";
  const system = windows ? "windows" : process.platform;
  const binary = name => resolve("node_modules/@embedded-postgres",
    system + "-" + process.arch, "native/bin", windows ? name + ".exe" : name);
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^PG/i.test(key)));
  function run(name, args) {
    // Windows server children must not inherit pipes that keep pg_ctl open.
    return execFileSync(binary(name), args, { windowsHide: true, env, timeout: 30000, stdio: "ignore" });
  }
  let started = false;
  let pool;
  t.after(async () => {
    await pool?.end();
    if (started || existsSync(join(data, "postmaster.pid"))) {
      run("pg_ctl", ["-D", data, "stop", "-m", "fast", "-w"]);
    }
    rmSync(root, { recursive: true, force: true, maxRetries: 5 });
  });
  writeFileSync(pwfile, password);
  run("initdb", ["-D", data, "-U", "postgres", "--pwfile", pwfile, "--auth=scram-sha-256",
    "--encoding=UTF8", "--locale=C", "--no-sync"]);
  rmSync(pwfile);
  try {
    run("pg_ctl", ["-D", data, "-l", log, "-o", `-h 127.0.0.1 -p ${port} -c timezone=UTC`, "start", "-w"]);
    started = true;
  } catch (error) {
    console.error(readFileSync(log, "utf8"));
    throw error;
  }
  pool = new pg.Pool({
    host: "127.0.0.1", port, user: "postgres", database: "postgres", password,
    ssl: false, statement_timeout: 10000, connectionTimeoutMillis: 5000,
  });
  await pool.query("create role anon; create role authenticated; create role service_role bypassrls");
  await pool.query(authStub);
  return pool;
}
