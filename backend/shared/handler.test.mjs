import { test } from "node:test";
import assert from "node:assert/strict";
import { handleRequest } from "./handler.mjs";

const env = { MASO_CLIENT_TOKEN: "test-client", ANTHROPIC_API_KEY: "test-key" };
const body = {
  messages: [{ role: "system", content: "Strict JSON" }, { role: "user", content: "Create a workout" }],
  response_format: { type: "json_object" }, max_tokens: 8192,
};
function request(token = env.MASO_CLIENT_TOKEN, headers = {}) {
  return new Request("https://example.test/v1/chat/completions", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": token, ...headers },
    body: JSON.stringify(body),
  });
}
function budgetEnv(overrides = {}) {
  return {
    ...env,
    MASO_AI_IP_LIMIT: "2",
    MASO_AI_IP_WINDOW_MS: "60000",
    MASO_AI_GLOBAL_LIMIT: "100",
    MASO_AI_GLOBAL_WINDOW_MS: "60000",
    MASO_AI_GLOBAL_DAILY_LIMIT: "1000",
    MASO_AI_GLOBAL_DAILY_WINDOW_MS: "86400000",
    ...overrides,
  };
}
function budgetDeps(now = () => 1_700_000_000_000) {
  return { buckets: new Map(), now };
}
function completion(text, stop_reason = "end_turn", model = "claude-haiku-5-5") {
  return Response.json({ model, id: "test", content: [{ type: "text", text }], stop_reason,
    usage: { input_tokens: 100, output_tokens: 200 } });
}

test("cheap model returns the existing iOS response shape without calling Sonnet", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (_, options) => {
    calls.push(JSON.parse(options.body)); return completion('{"routines":[]}');
  });
  const res = await handleRequest(request(), env);
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.deepEqual(JSON.parse(data.choices[0].message.content), { routines: [] });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].model, "claude-haiku-5-5");
  assert.equal(calls[0].max_tokens, 8192);
  assert.equal(calls[0].thinking.type, "disabled");
  assert.equal(data.usage.total_tokens, 300);
});

for (const failure of ["invalid-json", "truncated", "rate-limit", "network"]) {
  test(`${failure} retries Sonnet and returns a complete JSON response`, async t => {
    const calls = [];
    t.mock.method(globalThis, "fetch", async (_, options) => {
      calls.push(JSON.parse(options.body).model);
      if (calls.length === 1) {
        if (failure === "network") throw new Error("offline");
        if (failure === "rate-limit") return Response.json({ error: "rate limited" }, { status: 429 });
        return completion(failure === "truncated" ? '{"routines":[' : "unusable", failure === "truncated" ? "max_tokens" : "end_turn");
      }
      return completion('{"routines":[]}', "end_turn", "claude-sonnet-5");
    });
    const res = await handleRequest(request(), env);
    assert.equal(res.status, 200);
    assert.equal((await res.json()).model, "claude-sonnet-5");
    assert.deepEqual(calls, ["claude-haiku-5-5", "claude-sonnet-5"]);
  });
}

test("bad client credentials never reach a paid model", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => { throw new Error("must not call"); });
  assert.equal((await handleRequest(request("wrong"), env)).status, 401);
  assert.equal(mock.mock.callCount(), 0);
});

test("upstream auth errors are returned without retrying a second paid model", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => Response.json({ error: "invalid key" }, { status: 401 }));
  assert.equal((await handleRequest(request(), env)).status, 401);
  assert.equal(mock.mock.callCount(), 1);
});

test("both unusable outputs fail visibly instead of returning truncated JSON", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":', "max_tokens"));
  assert.equal((await handleRequest(request(), env)).status, 502);
});

test("one IP cannot call the model past its budget", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async () => {
    calls.push(1);
    return completion('{"routines":[]}');
  });
  const deps = budgetDeps(() => 1_700_000_040_000);
  const limited = budgetEnv();
  const send = () => handleRequest(request(env.MASO_CLIENT_TOKEN, { "x-real-ip": "203.0.113.10" }), limited, deps);
  const first = await send();
  assert.equal(first.status, 200);
  assert.deepEqual(JSON.parse((await first.json()).choices[0].message.content), { routines: [] });
  assert.equal((await send()).status, 200);
  const blocked = await send();
  assert.equal(blocked.status, 429);
  assert.equal(blocked.headers.get("retry-after"), "60");
  assert.equal((await blocked.json()).error.message, "Too many requests");
  assert.equal(calls.length, 2);
});

test("another IP keeps its own model budget", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1" });
  const send = (ip) => handleRequest(request(env.MASO_CLIENT_TOKEN, { "x-real-ip": ip }), limited, deps);
  assert.equal((await send("203.0.113.10")).status, 200);
  assert.equal((await send("203.0.113.10")).status, 429);
  assert.equal((await send("203.0.113.11")).status, 200);
});

test("the same IP can call the model again after its window", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  let now = 1_700_000_000_000;
  const deps = budgetDeps(() => now);
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1", MASO_AI_IP_WINDOW_MS: "1000" });
  const send = () => handleRequest(request(env.MASO_CLIENT_TOKEN, { "x-real-ip": "203.0.113.10" }), limited, deps);
  assert.equal((await send()).status, 200);
  assert.equal((await send()).status, 429);
  now += 1000;
  assert.equal((await send()).status, 200);
});

test("rotating platform IPs still stops at the shared token ceiling", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async () => {
    calls.push(1);
    return completion('{"routines":[]}');
  });
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "10", MASO_AI_GLOBAL_LIMIT: "2" });
  const send = (ip) => handleRequest(request(env.MASO_CLIENT_TOKEN, { "x-real-ip": ip }), limited, deps);
  assert.equal((await send("203.0.113.1")).status, 200);
  assert.equal((await send("203.0.113.2")).status, 200);
  assert.equal((await send("203.0.113.3")).status, 429);
  assert.equal(calls.length, 2);
});

test("the daily ceiling holds after the short window resets", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  let now = 5_000_000_000;
  const deps = budgetDeps(() => now);
  const limited = budgetEnv({
    MASO_AI_IP_LIMIT: "10",
    MASO_AI_GLOBAL_LIMIT: "100",
    MASO_AI_GLOBAL_WINDOW_MS: "1000",
    MASO_AI_GLOBAL_DAILY_LIMIT: "2",
    MASO_AI_GLOBAL_DAILY_WINDOW_MS: "100000",
  });
  const send = (ip) => handleRequest(request(env.MASO_CLIENT_TOKEN, { "x-real-ip": ip }), limited, deps);
  assert.equal((await send("203.0.113.1")).status, 200);
  assert.equal((await send("203.0.113.2")).status, 200);
  now = 5_000_005_000;
  assert.equal((await send("203.0.113.3")).status, 429);
  now = 5_000_100_000;
  assert.equal((await send("203.0.113.4")).status, 200);
});

test("a forged forwarding header does not mint a new budget", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1" });
  const send = (headers) => handleRequest(request(env.MASO_CLIENT_TOKEN, headers), limited, deps);
  assert.equal((await send({ "x-real-ip": "203.0.113.10", "x-forwarded-for": "1.1.1.1", "cf-connecting-ip": "198.51.100.1" })).status, 200);
  assert.equal((await send({ "x-real-ip": "203.0.113.10", "x-forwarded-for": "2.2.2.2", "cf-connecting-ip": "198.51.100.2" })).status, 429);
  assert.equal((await send({ "x-forwarded-for": "8.8.8.8", "cf-connecting-ip": "198.51.100.8" })).status, 200);
  assert.equal((await send({ "x-forwarded-for": "7.7.7.7", "cf-connecting-ip": "198.51.100.7" })).status, 429);
});

test("Cloudflare counts the connecting IP rather than x-real-ip", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1" });
  const send = (cfIp, realIp) => {
    const req = request(env.MASO_CLIENT_TOKEN, { "cf-connecting-ip": cfIp, "x-real-ip": realIp });
    Object.defineProperty(req, "cf", { value: { colo: "HKG" } });
    return handleRequest(req, limited, deps);
  };
  assert.equal((await send("203.0.113.8", "198.51.100.1")).status, 200);
  assert.equal((await send("203.0.113.8", "198.51.100.2")).status, 429);
  assert.equal((await send("203.0.113.9", "198.51.100.1")).status, 200);
});

test("wrong client credentials do not spend the model budget", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async () => {
    calls.push(1);
    return completion('{"routines":[]}');
  });
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1" });
  const headers = { "x-real-ip": "203.0.113.10" };
  assert.equal((await handleRequest(request("wrong", headers), limited, deps)).status, 401);
  assert.equal((await handleRequest(request("wrong", headers), limited, deps)).status, 401);
  assert.equal((await handleRequest(request(env.MASO_CLIENT_TOKEN, headers), limited, deps)).status, 200);
  assert.equal(calls.length, 1);
});

test("license checks are not charged against the model budget", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async () => {
    calls.push(1);
    return completion('{"routines":[]}');
  });
  const deps = budgetDeps();
  const limited = budgetEnv({ MASO_AI_IP_LIMIT: "1" });
  const headers = { "x-real-ip": "203.0.113.10" };
  assert.equal((await handleRequest(request(env.MASO_CLIENT_TOKEN, headers), limited, deps)).status, 200);
  assert.equal((await handleRequest(request(env.MASO_CLIENT_TOKEN, headers), limited, deps)).status, 429);
  const pro = await handleRequest(new Request("https://example.test/pro/validate", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN, ...headers },
    body: JSON.stringify({ key: "not-a-license" }),
  }), limited, deps);
  assert.notEqual(pro.status, 429);
  assert.equal(calls.length, 1);
});

test("the built-in per-IP ceiling applies when no limit is configured", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const headers = { "x-real-ip": "203.0.113.40" };
  for (let i = 0; i < 40; i++) {
    assert.equal((await handleRequest(request(env.MASO_CLIENT_TOKEN, headers), env, deps)).status, 200);
  }
  assert.equal((await handleRequest(request(env.MASO_CLIENT_TOKEN, headers), env, deps)).status, 429);
});

test("the built-in shared-token ceiling applies when no global limit is configured", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const perIpOpen = { ...env, MASO_AI_IP_LIMIT: "10000" };
  for (let i = 0; i < 120; i++) {
    assert.equal((await handleRequest(
      request(env.MASO_CLIENT_TOKEN, { "x-real-ip": `198.51.100.${i}` }),
      perIpOpen,
      deps,
    )).status, 200);
  }
  assert.equal((await handleRequest(
    request(env.MASO_CLIENT_TOKEN, { "x-real-ip": "198.51.100.200" }),
    perIpOpen,
    deps,
  )).status, 429);
});

test("the built-in daily ceiling stops a shared token when no daily limit is configured", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const deps = budgetDeps();
  const openBurst = { ...env, MASO_AI_IP_LIMIT: "10000", MASO_AI_GLOBAL_LIMIT: "10000" };
  for (let i = 0; i < 1000; i++) {
    assert.equal((await handleRequest(
      request(env.MASO_CLIENT_TOKEN, { "x-real-ip": `203.0.113.${i % 250}` }),
      openBurst,
      deps,
    )).status, 200);
  }
  assert.equal((await handleRequest(
    request(env.MASO_CLIENT_TOKEN, { "x-real-ip": "198.51.100.9" }),
    openBurst,
    deps,
  )).status, 429);
});
