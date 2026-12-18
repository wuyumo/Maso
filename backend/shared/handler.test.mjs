import { test } from "node:test";
import assert from "node:assert/strict";
import { handleRequest, sendFeedbackDigest, validateRoutineContract } from "./handler.mjs";

const env = { MASO_CLIENT_TOKEN: "test-client", DASHSCOPE_API_KEY: "test-ds-key", MASSO_AI_PROVIDER: "qwen" };
const body = {
  messages: [{ role: "system", content: "Strict JSON" }, { role: "user", content: "Create a workout" }],
  response_format: { type: "json_object" }, max_tokens: 8192,
};
function request(token = env.MASO_CLIENT_TOKEN, payload = body) {
  return new Request("https://example.test/v1/chat/completions", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": token },
    body: JSON.stringify(payload),
  });
}
// DashScope compatible-mode 形状（OpenAI 风格）
function completion(text, finish_reason = "stop", model = "qwen3.7-flash") {
  return Response.json({ model, id: "test",
    choices: [{ index: 0, message: { role: "assistant", content: text }, finish_reason }],
    usage: { prompt_tokens: 100, completion_tokens: 200 } });
}

test("text requests go to the cheap Qwen text model and keep the iOS response shape", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url, options) => {
    calls.push({ url: String(url), body: JSON.parse(options.body) });
    return completion('{"routines":[]}');
  });
  const res = await handleRequest(request(), env);
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.deepEqual(JSON.parse(data.choices[0].message.content), { routines: [] });
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /dashscope\.aliyuncs\.com/);
  assert.equal(calls[0].body.model, "qwen3.7-flash");
  assert.equal(calls[0].body.max_tokens, 8192);
  assert.equal(calls[0].body.enable_thinking, false);
  assert.equal(data.usage.total_tokens, 300);
});

test("image requests switch to the Qwen vision model", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url, options) => {
    calls.push(JSON.parse(options.body));
    return completion('{"ok":true}');
  });
  const withImage = {
    ...body,
    messages: [{ role: "user", content: [
      { type: "text", text: "what is this" },
      { type: "image", source: { type: "base64", media_type: "image/png", data: "AAAA" } },
    ] }],
  };
  const res = await handleRequest(request(env.MASO_CLIENT_TOKEN, withImage), env);
  assert.equal(res.status, 200);
  assert.equal(calls[0].model, "qwen3-vl-plus");
  const blocks = calls[0].messages.at(-1).content;
  assert.equal(blocks.some(b => b.type === "image_url"), true);
});

for (const failure of ["invalid-json", "truncated", "rate-limit", "network"]) {
  test(`${failure} retries the Qwen fallback model and returns a complete JSON response`, async t => {
    const calls = [];
    t.mock.method(globalThis, "fetch", async (_, options) => {
      calls.push(JSON.parse(options.body).model);
      if (calls.length === 1) {
        if (failure === "network") throw new Error("offline");
        if (failure === "rate-limit") return Response.json({ error: "rate limited" }, { status: 429 });
        return completion(failure === "truncated" ? '{"routines":[' : "unusable", failure === "truncated" ? "length" : "stop");
      }
      return completion('{"routines":[]}', "stop", "qwen3.5-plus");
    });
    const res = await handleRequest(request(), env);
    assert.equal(res.status, 200);
    assert.equal((await res.json()).model, "qwen3.5-plus");
    assert.deepEqual(calls, ["qwen3.7-flash", "qwen3.5-plus"]);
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


function regionRequest(headers = {}) {
  return new Request("https://example.test/region", {
    method: "GET",
    headers: { "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN, "x-forwarded-for": "203.0.113.8", ...headers },
  });
}

test("region returns Cloudflare country and never the client IP", async () => {
  const request = regionRequest({ "x-vercel-ip-country": "US" });
  Object.defineProperty(request, "cf", { value: { country: "CN" } });
  const res = await handleRequest(request, env);
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("cache-control"), "private, no-store");
  const body = await res.text();
  assert.deepEqual(JSON.parse(body), { country: "CN" });
  assert.equal(body.includes("203.0.113.8"), false);
});

test("region ignores a spoofed header when Cloudflare already marked the country unknown", async () => {
  const request = regionRequest({ "x-vercel-ip-country": "US" });
  Object.defineProperty(request, "cf", { value: { country: "XX" } });
  const res = await handleRequest(request, env);
  assert.deepEqual(await res.json(), { country: null });
});

test("region uses the Vercel country header only when Cloudflare geo is absent", async () => {
  const res = await handleRequest(regionRequest({ "x-vercel-ip-country": "GB" }), env);
  assert.deepEqual(await res.json(), { country: "GB" });
});

test("region rejects a missing client token", async () => {
  const request = new Request("https://example.test/region");
  assert.equal((await handleRequest(request, env)).status, 401);
});

test("both unusable outputs fail visibly instead of returning truncated JSON", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":', "max_tokens"));
  assert.equal((await handleRequest(request(), env)).status, 502);
});

test("body photo blocks reach vision unchanged and return structured analysis", async t => {
  const image = { type: "image", source: { type: "base64", media_type: "image/jpeg", data: "dGVzdA==" } };
  const result = { summary: "Photo is unclear", focusNote: "", canSuggestPlan: false };
  t.mock.method(globalThis, "fetch", async (_, options) => {
    const forwarded = JSON.parse(options.body);
    // 图片块由 Anthropic 形状转换为 DashScope 兼容的 image_url；像素内容不得被改写。
    assert.equal(forwarded.model, "qwen3-vl-plus");
    // messages[0] 是 response_format 注入的 system 消息，图片在最后一条 user 消息里。
    assert.deepEqual(forwarded.messages.at(-1).content[0],
      { type: "image_url", image_url: { url: "data:image/jpeg;base64,dGVzdA==" } });
    return completion(JSON.stringify(result));
  });
  const req = new Request("https://example.test/v1/chat/completions", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN },
    body: JSON.stringify({ messages: [{ role: "user", content: [image, { type: "text", text: "Review photo" }] }], response_format: { type: "json_object" } }),
  });
  const res = await handleRequest(req, env);
  assert.equal(res.status, 200);
  assert.deepEqual(JSON.parse((await res.json()).choices[0].message.content), result);
});

test("feedback intake validates and stores a minimal report idempotently", async () => {
  const inserted = [];
  const db = { prepare(sql) { return { bind(...values) { return { run: async () => inserted.push({ sql, values }) }; } }; } };
  const req = new Request("https://example.test/feedback", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN },
    body: JSON.stringify({ id: "123e4567-e89b-12d3-a456-426614174000", body: "Button is stuck", appVersion: "1.2", osVersion: "iOS 18", language: "en" }),
  });
  const res = await handleRequest(req, { ...env, FEEDBACK_DB: db });
  assert.equal(res.status, 202);
  assert.equal(inserted.length, 1);
  assert.match(inserted[0].sql, /INSERT OR IGNORE/);
  assert.equal(inserted[0].values[2], "Button is stuck");
});

test("feedback intake rejects invalid credentials and oversized report text", async () => {
  const db = { prepare() { throw new Error("should not store"); } };
  const req = (token, text) => new Request("https://example.test/feedback", {
    method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": token },
    body: JSON.stringify({ id: "123e4567-e89b-12d3-a456-426614174000", body: text }),
  });
  assert.equal((await handleRequest(req("wrong", "bug"), { ...env, FEEDBACK_DB: db })).status, 401);
  assert.equal((await handleRequest(req(env.MASO_CLIENT_TOKEN, "x".repeat(4001)), { ...env, FEEDBACK_DB: db })).status, 400);
});

test("weekly digest retains reports unless email accepts the digest", async t => {
  const calls = [];
  const db = {
    prepare(sql) {
      return {
        bind(id) { return { run: async () => calls.push(["delete", id]) }; },
        all: async () => ({ results: [{ id: "report-1", submitted_at: "2026-10-01T10:00:00.000Z", body: "Broken control", app_version: "1", os_version: "iOS", language: "en" }] }),
      };
    },
    batch: async statements => Promise.all(statements.map(s => s.run())),
  };
  const email = t.mock.method(globalThis, "fetch", async (_url, options) => {
    assert.equal(options.headers.Origin, "https://ai.replai.sh");
    assert.equal(options.headers.Referer, "https://ai.replai.sh/");
    calls.push(["email", new URLSearchParams(options.body).get("feedbacks")]);
    return Response.json({ success: "true" }, { status: 200 });
  });
  const result = await sendFeedbackDigest({ FEEDBACK_DB: db });
  assert.deepEqual(result, { sent: true, count: 1 });
  assert.equal(email.mock.callCount(), 1);
  assert.ok(calls.some(c => c[0] === "delete" && c[1] === "report-1"));
});

test("failed weekly delivery leaves reports queued", async t => {
  let deleteCount = 0;
  const db = {
    prepare(sql) {
      return {
        bind() { return { run: async () => { deleteCount++; } }; },
        all: async () => ({ results: [{ id: "report-2", submitted_at: "2026-10-01", body: "Still broken", app_version: "1", os_version: "iOS", language: "en" }] }),
      };
    },
    batch: async statements => Promise.all(statements.map(s => s.run())),
  };
  t.mock.method(globalThis, "fetch", async () => Response.json({ success: "false" }, { status: 200 }));
  const result = await sendFeedbackDigest({ FEEDBACK_DB: db });
  assert.deepEqual(result, { sent: false, count: 1 });
  assert.equal(deleteCount, 0);
});

test("Qwen converts image blocks and falls back to the vision fallback model on invalid JSON", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url, options) => {
    const payload = JSON.parse(options.body); calls.push(payload);
    assert.equal(url, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions");
    assert.equal(payload.enable_thinking, false);
    assert.equal(options.headers.Authorization, "Bearer qwen-test");
    assert.equal(payload.messages[1].content[0].image_url.url, "data:image/png;base64,dGVzdA==");
    return Response.json({ model: payload.model, choices: [{ message: { content: calls.length === 1 ? 'bad' : '{"ok":true}' }, finish_reason: "stop" }], usage: { prompt_tokens: 12, completion_tokens: 4 } });
  });
  const req = new Request("https://example.test/v1/chat/completions", { method: "POST", headers: { "X-Maso-Client-Token": "test-client", "Content-Type": "application/json" }, body: JSON.stringify({ ...body, messages: [body.messages[0], { role: "user", content: [{ type: "image", source: { type: "base64", media_type: "image/png", data: "dGVzdA==" } }] }] }) });
  const res = await handleRequest(req, { ...env, DASHSCOPE_API_KEY: "qwen-test" });
  const result = await res.json();
  assert.equal(res.status, 200);
  assert.equal(result.model, "qwen-vl-max");
  assert.equal(result.usage.total_tokens, 16);
  assert.deepEqual(calls.map(c => c.model), ["qwen3-vl-plus", "qwen-vl-max"]);
});

test("Qwen forwards zero temperature but ignores invalid values", async t => {
  const temperatures = [0, 0.3, -1, 3, "0"];
  const calls = [];
  t.mock.method(globalThis, "fetch", async (_url, options) => {
    const payload = JSON.parse(options.body); calls.push(payload);
    return Response.json({ model: payload.model, choices: [{ message: { content: '{"ok":true}' }, finish_reason: "stop" }], usage: { prompt_tokens: 1, completion_tokens: 1 } });
  });
  for (const temperature of temperatures) {
    const req = new Request("https://example.test/v1/chat/completions", {
      method: "POST", headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN },
      body: JSON.stringify({ ...body, temperature }),
    });
    assert.equal((await handleRequest(req, { ...env, DASHSCOPE_API_KEY: "test" })).status, 200);
  }
  assert.deepEqual(calls.map(payload => payload.temperature), [0, 0.3, undefined, undefined, undefined]);
});

// The same filtered ID/group snapshot is sent by the native prompt/validator.
test("semantic routine failure invokes stronger model instead of returning a valid JSON failure", async t => {
  const contract = {version:1,count:1,steps:2,single:false,catalog:[{id:'bench',group:'press'},{id:'db_bench',group:'press'},{id:'row',group:'pull'}]};
  const invalid = {routines:[{name:'A',steps:[{exercise_id:'bench'},{exercise_id:'db_bench'}]}]};
  const valid = {routines:[{name:'A',steps:[{exercise_id:'bench'},{exercise_id:'row'}]}]};
  let calls=0;
  t.mock.method(globalThis,'fetch',async()=>completion(JSON.stringify(++calls===1?invalid:valid)));
  const res=await handleRequest(new Request('https://example.test/v1/chat/completions',{method:'POST',headers:{'Content-Type':'application/json','X-Maso-Client-Token':env.MASO_CLIENT_TOKEN},body:JSON.stringify({...body,routine_contract:contract})}),env);
  assert.equal(res.status,200);assert.equal(calls,2);
  assert.deepEqual(JSON.parse((await res.json()).choices[0].message.content),valid);
});

for (const bad of [
 {routines:[{name:'A',steps:[{exercise_id:'missing'},{exercise_id:'row'}]}]},
 {routines:[{name:'A',steps:[{exercise_id:'bench'},{exercise_id:'db_bench'}]}]},
 {routines:[]},
 {routines:[{name:'A',steps:[{exercise_id:'bench'}]}]},
]) test('catalog contract rejects '+JSON.stringify(bad),()=>{
 assert.equal(validateRoutineContract(bad,{version:1,count:1,steps:2,catalog:[{id:'bench',group:'press'},{id:'db_bench',group:'press'},{id:'row',group:'pull'}]}),false);
});

test('both invalid models fail closed without inventing a replacement',async t=>{
 let calls=0;t.mock.method(globalThis,'fetch',async()=>{calls++;return completion(JSON.stringify({routines:[{name:'A',steps:[{exercise_id:'invented'}]}]}));});
 const req=new Request('https://example.test/v1/chat/completions',{method:'POST',headers:{'Content-Type':'application/json','X-Maso-Client-Token':env.MASO_CLIENT_TOKEN},body:JSON.stringify({...body,routine_contract:{version:1,count:1,steps:1,catalog:[{id:'row',group:'pull'}]}})});
 const res=await handleRequest(req,env);assert.equal(res.status,502);assert.equal(calls,2);assert.equal((await res.json()).choices,undefined);
});

// ── 安全回归 ─────────────────────────────────────────────────────────────
// 以下用例锁住 2026-11 审计的修复点: 不接受空 token, 不给浏览器跨域授权,
// 不把上游错误原文回显, 并对付费端点限流.

test("an unconfigured server token never authorizes a request", async () => {
  const bare = { ANTHROPIC_API_KEY: "test-key" };
  const noHeader = new Request("https://example.test/v1/chat/completions", { method: "POST", body: "{}" });
  assert.equal((await handleRequest(noHeader, bare)).status, 401);
  const emptyHeader = new Request("https://example.test/v1/chat/completions", {
    method: "POST", headers: { "X-Maso-Client-Token": "" }, body: "{}",
  });
  assert.equal((await handleRequest(emptyHeader, bare)).status, 401);
});

test("browser origins are not granted cross-origin access by default", async () => {
  const preflight = new Request("https://example.test/v1/chat/completions", {
    method: "OPTIONS", headers: { Origin: "https://evil.example" },
  });
  const res = await handleRequest(preflight, env);
  assert.equal(res.status, 204);
  assert.equal(res.headers.get("access-control-allow-origin"), null);
  assert.equal(res.headers.get("vary"), "Origin");

  const allowed = await handleRequest(
    new Request("https://example.test/v1/chat/completions", { method: "OPTIONS", headers: { Origin: "https://masso.app" } }),
    { ...env, ALLOWED_ORIGINS: "https://masso.app" },
  );
  assert.equal(allowed.headers.get("access-control-allow-origin"), "https://masso.app");
});

test("ai responses never echo the upstream provider error body", async t => {
  t.mock.method(globalThis, "fetch", async () => Response.json({ error: "invalid key for org_123" }, { status: 401 }));
  const res = await handleRequest(request(), env);
  assert.equal(res.status, 401);
  assert.equal((await res.text()).includes("org_123"), false);
});

test("the paid proxy throttles a single source instead of trusting the client token", async t => {
  t.mock.method(globalThis, "fetch", async () => completion('{"routines":[]}'));
  const limited = { ...env, AI_REQUESTS_PER_MINUTE: "2" };
  const from = () => new Request("https://example.test/v1/chat/completions", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN, "cf-connecting-ip": "198.51.100.9" },
    body: JSON.stringify(body),
  });
  assert.equal((await handleRequest(from(), limited)).status, 200);
  assert.equal((await handleRequest(from(), limited)).status, 200);
  assert.equal((await handleRequest(from(), limited)).status, 429);
});

test("license return rejects a malformed checkout id before calling Polar", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => { throw new Error("must not call"); });
  const res = await handleRequest(new Request("https://example.test/pro/return?checkout_id=../../etc/passwd"), {
    MASO_CLIENT_TOKEN: env.MASO_CLIENT_TOKEN, POLAR_TOKEN: "polar", POLAR_ORG_ID: "org",
  });
  assert.equal(res.status, 200);
  assert.equal(mock.mock.callCount(), 0);
  assert.equal(res.headers.get("cache-control"), "no-store");
  assert.equal(res.headers.get("referrer-policy"), "no-referrer");
});

test("license validation rejects impossible key shapes without an upstream call", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => { throw new Error("must not call"); });
  const res = await handleRequest(new Request("https://example.test/pro/validate", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN },
    body: JSON.stringify({ key: "x".repeat(400) }),
  }), { ...env, POLAR_TOKEN: "polar", POLAR_ORG_ID: "org" });
  assert.equal(res.status, 200);
  assert.equal((await res.json()).active, false);
  assert.equal(mock.mock.callCount(), 0);
});

// ---- 2026-11-18 收敛为通义单上游 + fail closed ----

test("声明非 qwen 的 provider 直接 fail closed，不调用任何上游", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => { throw new Error("must not call"); });
  const res = await handleRequest(request(), { ...env, MASSO_AI_PROVIDER: "claude" });
  assert.equal(res.status, 500);
  assert.equal(mock.mock.callCount(), 0);
});

test("缺 DASHSCOPE_API_KEY 时 fail closed，不会换一家模型顶上", async t => {
  const mock = t.mock.method(globalThis, "fetch", async () => { throw new Error("must not call"); });
  const res = await handleRequest(request(), { MASO_CLIENT_TOKEN: "test-client", MASSO_AI_PROVIDER: "qwen" });
  assert.equal(res.status, 500);
  assert.equal(mock.mock.callCount(), 0);
});

test("未声明 MASSO_AI_PROVIDER 时默认就是 qwen", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (_, options) => { calls.push(JSON.parse(options.body).model); return completion('{"routines":[]}'); });
  const res = await handleRequest(request(), { MASO_CLIENT_TOKEN: "test-client", DASHSCOPE_API_KEY: "k" });
  assert.equal(res.status, 200);
  assert.equal(calls[0], "qwen3.7-flash");
});

test("Vercel relay path forwards to the worker with the real client token", async t => {
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url, options) => {
    calls.push({ url: String(url), headers: options.headers });
    return Response.json({ ok: true }, { status: 202 });
  });
  // Vercel 没有 D1 绑定 → 走 relayFeedback 转发到 Worker
  const req = new Request("https://example.test/feedback", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-Maso-Client-Token": env.MASO_CLIENT_TOKEN },
    body: JSON.stringify({ id: "123e4567-e89b-12d3-a456-426614174000", body: "Button is stuck" }),
  });
  const res = await handleRequest(req, { MASO_CLIENT_TOKEN: env.MASO_CLIENT_TOKEN });
  assert.equal(res.status, 202);
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /workers\.dev\/feedback$/);
  // 回归点：这里必须转发真实 token，曾经引用未定义变量导致每条反馈都 503
  assert.equal(calls[0].headers["X-Maso-Client-Token"], env.MASO_CLIENT_TOKEN);
});

test("HTTPS activation issues once and atomically exchanges only a valid, unexpired ticket", async t => {
  const { DatabaseSync } = await import("node:sqlite");
  const { readFileSync } = await import("node:fs");
  const db = new DatabaseSync(":memory:");
  t.after(() => db.close());
  for (const name of ["0003_rate_limits.sql", "0004_polar_activation.sql"]) {
    db.exec(readFileSync(new URL(`../cloudflare-worker/migrations/${name}`, import.meta.url), "utf8"));
  }
  const binding = {
    prepare(sql) {
      return { bind(...parameters) { return { first: async () => db.prepare(sql).get(...parameters) }; } };
    },
  };
  const org = "fixture-org";
  const customer = "088c7f11-1201-4000-8000-9a7f19e2f111";
  const product = "088c7f11-1201-4000-8000-9a7f19e2f222";
  const benefit = "088c7f11-1201-4000-8000-9a7f19e2f333";
  const checkout = "088c7f11-1201-4000-8000-9a7f19e2f444";
  const activationEnv = { ...env, FEEDBACK_DB: binding, POLAR_ACTIVATION_TOKEN: "fixture-token", POLAR_ORG_ID: org,
    POLAR_ACTIVATION_PRODUCTS: `${product}:${benefit}` };
  const longLicense = "fixture_long_license";
  let checkoutStatus = "confirmed", listStatus = 200, licenseBenefit = benefit;
  t.mock.method(globalThis, "fetch", async (url, options) => {
    const requested = new URL(url);
    assert.equal(requested.hostname, "api.polar.sh");
    assert.equal(options.redirect, "error");
    if (requested.pathname.startsWith("/v1/checkouts/")) {
      return Response.json({ id: checkout, status: checkoutStatus, customer_id: customer,
        product_id: product, product: { id: product, organization_id: org, benefits: [{ id: benefit }] },
        created_at: new Date(Date.now() - 1000).toISOString(), modified_at: new Date().toISOString() });
    }
    if (requested.pathname === "/v1/customer-sessions/") {
      assert.equal(options.method, "POST");
      assert.deepEqual(JSON.parse(options.body), { customer_id: customer });
      return Response.json({ customer_id: customer, token: "fixture-customer-session" }, { status: 201 });
    }
    assert.equal(requested.pathname, "/v1/customer-portal/license-keys/");
    assert.equal(options.headers.Authorization, "Bearer fixture-customer-session");
    assert.equal(requested.searchParams.get("benefit_id"), benefit);
    return Response.json({ items: [{ organization_id: org, customer_id: customer, benefit_id: licenseBenefit,
      key: longLicense, status: "granted", expires_at: null }], pagination: { max_page: 1 } }, { status: listStatus });
  });

  const landing = () => handleRequest(new Request(`https://maso-ai.wuyumo.workers.dev/pro/return?checkout_id=${checkout}`), activationEnv);
  const redeem = (ticket, token = activationEnv.MASO_CLIENT_TOKEN) => handleRequest(
    new Request("https://maso-ai.wuyumo.workers.dev/pro/redeem", { method: "POST",
      headers: { "X-Maso-Client-Token": token }, body: JSON.stringify({ ticket }) }), activationEnv);
  assert.doesNotMatch(await (await landing()).text(), /#ticket=/);
  checkoutStatus = "succeeded";
  const [first, second] = await Promise.all([landing(), landing()]);
  const pages = await Promise.all([first.text(), second.text()]);
  assert.ok(pages.every(page => !page.includes(longLicense) && !page.includes("maso://") && !page.includes("<script")));
  const [ticket] = pages.flatMap(page => Array.from(page.matchAll(/#ticket=([a-f0-9]{64})/g), match => match[1]));
  assert.equal(pages.filter(page => page.includes("#ticket=")).length, 1);
  assert.ok(ticket);
  const sourcePage = pages.find(page => page.includes("#ticket="));
  assert.ok(sourcePage.includes(`href="https://masso-activation.vercel.app/pro/activate#ticket=${ticket}"`));
  assert.doesNotMatch(sourcePage, /maso-two\.vercel\.app|\?ticket=/);
  const row = db.prepare("SELECT * FROM polar_activation").get();
  assert.notEqual(row.ticket_hash, ticket);
  assert.notEqual(row.checkout_hash, checkout);

  assert.equal((await redeem(ticket, "wrong")).status, 401);
  assert.equal((await redeem("0".repeat(64))).status, 410);
  assert.equal((await redeem("bad")).status, 400);
  listStatus = 503;
  assert.equal((await redeem(ticket)).status, 503);
  listStatus = 200;
  licenseBenefit = "wrong-benefit";
  assert.equal((await redeem(ticket)).status, 409);
  licenseBenefit = benefit;
  db.prepare("UPDATE polar_activation SET expires_at = ?").run(Date.now() - 1);
  assert.equal((await redeem(ticket)).status, 410);
  db.prepare("UPDATE polar_activation SET expires_at = ?").run(Date.now() + 1000);

  const [a, b] = await Promise.all([redeem(ticket), redeem(ticket)]);
  assert.deepEqual([a.status, b.status].sort(), [200, 410]);
  const granted = a.ok ? a : b;
  assert.equal(granted.headers.get("cache-control"), "no-store");
  assert.deepEqual(await granted.json(), { active: true, key: longLicense, expiresAt: null });
  assert.equal((await redeem(ticket)).status, 410);
  assert.equal(db.prepare("SELECT customer_id FROM polar_activation").get().customer_id, null);
  assert.doesNotMatch(await (await landing()).text(), /#ticket=/);
});

test("shared API keeps its legacy recovery path and leaves static activation routes to the new project", async () => {
  const host = "https://maso-two.vercel.app";
  const get = path => handleRequest(new Request(host + path), {});
  assert.equal((await get("/.well-known/apple-app-site-association")).status, 404);
  assert.equal((await get("/pro/activate")).status, 404);

  const fallback = await get("/pro/return");
  assert.equal(fallback.status, 200);
  assert.equal(fallback.headers.get("referrer-policy"), "no-referrer");
  assert.equal(fallback.headers.get("cache-control"), "no-store");
  const body = await fallback.text();
  assert.match(body, /Settings → Enter activation code/);
  assert.doesNotMatch(body, /maso:\/\/|#ticket=|<script/);
});
