import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import test from "node:test";
import { fileURLToPath } from "node:url";
import worker from "./worker.mjs";
const at = (path) => fileURLToPath(new URL(path, import.meta.url));

test("only fixed, empty, same-origin POSTs reach the private counters", async () => {
  const origin = "https://spokn.nheer.io";
  const calls = [];
  const limits = [];
  const env = {
    COUNTERS: { record: async (action) => calls.push(action) > 0 },
    EVENT_LIMIT: { limit: async ({ key }) => ({ success: limits.push(key) > 0 }) },
  };
  const send = async (action, headers = {}, options = {}) =>
    (
      await worker.fetch(
        new Request((options.origin ?? origin) + "/_events/" + action, {
          method: "POST",
          headers: { Origin: origin, "Sec-Fetch-Site": "same-origin", "X-Site-Event": "1", ...headers },
          ...options,
        }),
        env,
      )
    ).status;
  for (const headers of [
    { DNT: "1" },
    { "Sec-GPC": "1" },
    { Origin: "https://example.org" },
    { "Sec-Fetch-Site": "same-site" },
    { "User-Agent": "HeadlessChrome" },
    { "User-Agent": "Googlebot/2.1" },
    { "X-Site-Event": "0" },
  ])
    assert.equal(await send("view", headers), 204);
  assert.equal(await send("play", {}, { body: "private text" }), 204);
  assert.equal(await send("view", {}, { origin: "https://spokn.example.workers.dev" }), 204);
  assert.equal(await send("view?task=test"), 404);
  for (const action of ["other", "edit/1", "", "constructor"]) assert.equal(await send(action), 404);
  assert.equal(await send("view", {}, { method: "GET" }), 405);
  assert.deepEqual([calls, limits], [[], []]);
  const actions = ["view", "play", "seek", "speed", "docs", "install", "github"];
  for (const action of actions) assert.equal(await send(action), 204);
  assert.deepEqual([calls, limits], [actions, actions]);
  env.EVENT_LIMIT.limit = async () => ({ success: false });
  assert.equal(await send("view"), 204);
  assert.deepEqual(calls, actions);
  env.EVENT_LIMIT.limit = async () => {
    throw Error("unavailable");
  };
  assert.equal(await send("view"), 503);
});

test("the production configuration needs a Worker name and keeps it out of Git", () => {
  const file = at(".wrangler/production.json");
  const kept = existsSync(file) ? readFileSync(file) : null;
  const configure = (name) => spawnSync(process.execPath, [at("config.mjs")], { env: { ...process.env, COUNTER_SERVICE: name } }).status;
  try {
    assert.notEqual(configure(""), 0);
    assert.notEqual(configure("https://example.org"), 0);
    assert.equal(configure("example-counters"), 0);
    const config = JSON.parse(readFileSync(file, "utf8"));
    assert.deepEqual(config.services, [{ binding: "COUNTERS", service: "example-counters", entrypoint: "SpoknMetrics" }]);
    assert.equal(config.name, "spokn");
    assert.equal(config.main, "../worker.mjs");
    assert.equal(config.assets.directory, "../dist");
    assert.equal(config.assets.binding, "ASSETS");
    assert.ok(config.assets.run_worker_first.includes("/june.m4a"));
    assert.ok(config.assets.run_worker_first.includes("/voices/*"));
    assert.deepEqual(config.ratelimits, [{ name: "EVENT_LIMIT", namespace_id: "16122081", simple: { limit: 120, period: 60 } }]);
    assert.deepEqual([config.workers_dev, config.preview_urls], [false, false]);
    assert.deepEqual(config.routes, [{ pattern: "spokn.nheer.io", custom_domain: true }]);
    assert.equal(spawnSync("git", ["check-ignore", "-q", file], { cwd: at("..") }).status, 0);
  } finally {
    if (kept) writeFileSync(file, kept, { mode: 0o600 });
    else rmSync(file, { force: true });
  }
});

test("the player can probe, seek and replay the recording without counters", async () => {
  const url = "https://spokn.nheer.io/voices/mara.m4a";
  const ASSETS = { fetch: async (target) => {
    assert.equal(target, url);
    return new Response("0123456789", { headers: { "Content-Type": "audio/mp4" } });
  } };
  const get = (range, method = "GET") => worker.fetch(
    new Request(url, { method, headers: range ? { Range: range } : {} }), { ASSETS },
  );
  for (const [range, slice, text] of [
    ["0-1", "0-1", "01"], ["2-4", "2-4", "234"], ["7-", "7-9", "789"],
    ["-3", "7-9", "789"], ["8-99", "8-9", "89"],
  ]) {
    const res = await get("bytes=" + range);
    assert.equal(res.status, 206);
    assert.equal(res.headers.get("Content-Range"), "bytes " + slice + "/10");
    assert.equal(res.headers.get("Content-Length"), String(text.length));
    assert.equal(await res.text(), text);
  }
  assert.equal((await get("bytes=10-")).status, 416);
  assert.equal((await get("bytes=3-1")).status, 416);
  assert.equal((await get(null, "HEAD")).headers.get("Accept-Ranges"), "bytes");
  assert.equal((await get(null, "POST")).status, 405);
  assert.equal(await (await get()).text(), "0123456789");
});
