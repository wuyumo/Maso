// Masso AI / Pro 后端 — **唯一逻辑源**, 两个入口共用:
//   - Cloudflare Worker : cloudflare-worker/worker.js  (wrangler deploy)
//   - Vercel Edge       : api/index.js  → https://maso-two.vercel.app  (项目 maso, Root Directory = backend)
//
// ⚠️ 为什么要两处部署: `*.workers.dev` 在中国大陆被 DNS 污染 (114 DNS 返回假 IP 64.13.192.76,
//    8.8.8.8 返回真 Cloudflare IP 104.21.x) → 大陆用户手机上 AI 100% 连不上.
//    iOS 端 (AIWorkoutService) 主用一个 endpoint, 失败自动切另一个.
//
// 路由匹配用 endsWith 而不是 ===: Vercel 把所有路径 rewrite 到 /api, 实际 pathname 可能带前缀.
//
// 职责:
//   1. POST /v1/chat/completions  → Claude AI 代理 (对外仍是 OpenAI 形状) (把 API key 从 app binary 里挪出来)
//   2. POST /pro/validate         → Polar license key 校验 (把 Polar org token 藏在这里)
//   3. GET  /pro/return           → Polar 结账成功后的 HTTPS 回跳页
//   4. GET  /region               → 平台已附带的粗粒度国家码 (不回传、不存储 IP)
//
// 部署:
//   wrangler secret put DASHSCOPE_API_KEY   ← 百炼 API key（唯一 AI 上游；不再使用任何其他 provider）
//   wrangler secret put MASO_CLIENT_TOKEN
//   wrangler secret put POLAR_TOKEN       ← Polar Organization Access Token
//   wrangler secret put POLAR_ORG_ID      ← Polar organization UUID
//   wrangler deploy
//
// Pro 变现说明 (2026-07): 账号身份签不了美国 Paid Apps 协议 → 不走 Apple IAP, 改走
//   Polar 网页结账 (merchant of record, 代收税). 仅美区显示购买 (Epic v. Apple 判决后
//   美区 app 内可放外链付费, 0 抽成). Polar 发 license key 当无账号的可携带凭证,
//   app 拿 key 走这个 Worker 校验 (org token 不进 binary).

import { handleDemoRequest } from "../demo/service.mjs";

const AI_PATH = "/v1/chat/completions";
// AI 后端 = 阿里云百炼 通义千问 (DashScope compatible-mode). 2026-11-18 起为**唯一**上游.
// ⚠️ 路由和出入参形状**故意保持 OpenAI/DeepSeek 风格不变** — iOS 端 (AIWorkoutService) 发
// {model, messages, max_tokens, temperature, response_format} 收 {choices[0].message.content},
// 翻译全在这个 Worker 里做. 好处: 已上架的 app 版本 (2.0.4 及更早) 不用更新就直接吃到 Claude.
/// 图片上限 —— 双重防线取代"整个 body 不超 50KB"那条 (它对图片天然不成立).
/// 4 张 / 单张 base64 ≤2MB: 够一次多角度拍摄, 又远低于 Vercel function 的 4.5MB body 上限
/// (Cloudflare Worker 更宽松, 但两边是 failover 对, 必须按更严的那边 clamp).
const MAX_IMAGES = 4;
const MAX_IMAGE_B64 = 2_000_000;

// 文本/推理模型与视觉模型分开：图片请求必须走 VL 模型，否则上游 4xx。
const QWEN_TEXT_MODEL = "qwen3.7-flash";
const QWEN_TEXT_FALLBACK_MODEL = "qwen3.5-plus";
const QWEN_VISION_MODEL = "qwen3-vl-plus";
const QWEN_VISION_FALLBACK_MODEL = "qwen-vl-max";
const CLIENT_TOKEN_HEADER = "X-Maso-Client-Token";
const FEEDBACK_WORKER_URL = "https://maso-ai.wuyumo.workers.dev/feedback";

const POLAR_VALIDATE = "https://api.polar.sh/v1/license-keys/validate";
const POLAR_CHECKOUT = "https://api.polar.sh/v1/checkouts/";
const POLAR_CUSTOMER_SESSION = "https://api.polar.sh/v1/customer-sessions/";
const POLAR_CUSTOMER_LICENSE_KEYS = "https://api.polar.sh/v1/customer-portal/license-keys/";
const ACTIVATION_HOST = "masso-activation.vercel.app";
const ACTIVATION_PATH = "/pro/activate";
const ACTIVATION_URL = `https://${ACTIVATION_HOST}${ACTIVATION_PATH}`;
const ACTIVATION_CODE = /^[a-f0-9]{64}$/;
const POLAR_KEY = /^[A-Za-z0-9_-]{8,128}$/;
const POLAR_ID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
const MINUTE = 60_000;
const DAY = 1_440 * MINUTE;

// ⚠️ 安全: 不要回 `Access-Control-Allow-Origin: *`.
// 原生 iOS 请求不带 Origin, 本来就不需要 CORS 头; 而 client token 必然随 binary 分发
// (可被逆向提取), 再叠一个 `*` 就等于允许任意网页借访问者的浏览器打我们的付费 AI 代理.
// 只有显式列进 ALLOWED_ORIGINS 的来源才放行, 默认不放行任何浏览器来源.
function allowedOrigins(env) {
  return String(env?.ALLOWED_ORIGINS || "")
    .split(",").map(value => value.trim()).filter(Boolean);
}

function corsHeaders(request, env) {
  const headers = {
    "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, X-Maso-Client-Token",
    "Access-Control-Max-Age": "86400",
    Vary: "Origin",
  };
  const origin = request?.headers?.get?.("Origin");
  if (origin && allowedOrigins(env).includes(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
  }
  return headers;
}

/// 定长耗时比较 — 逐字节 XOR 后再判 0, 不提前 return, 避免通过响应时间逐字节试探 token.
/// 长度不同时仍然走完整轮循环, 只把长度差混进结果.
function timingSafeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || !a || !b) return false;
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  let diff = left.length ^ right.length;
  const length = Math.max(left.length, right.length);
  for (let i = 0; i < length; i++) diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  return diff === 0;
}

/// 唯一的 client-token 判定入口. 服务端未配置 token 时一律拒绝 (不能空对空放行).
function authorized(request, env) {
  const expected = env?.MASO_CLIENT_TOKEN;
  if (typeof expected !== "string" || !expected) return false;
  return timingSafeEqual(request.headers.get(CLIENT_TOKEN_HEADER) || "", expected);
}

// ── 限流 ──
// 目的: client token 是公开的, 必须限制单个来源的调用量, 否则等于给全世界开了付费 AI 通道.
// 有 D1 绑定时用 `rate_limits` 表做跨 isolate 计数; 没有 (如 Vercel) 退化为单实例内存计数,
// 仍然能拦住单个实例上的批量脚本. 任何限流层故障都不应阻断正常请求 → 失败即放行到内存层.
const LOCAL_LIMITS = new Map();

function localLimit(key, max, windowMs) {
  const bucket = Math.floor(Date.now() / windowMs);
  const entry = LOCAL_LIMITS.get(key);
  if (!entry || entry.bucket !== bucket) {
    if (LOCAL_LIMITS.size > 4096) LOCAL_LIMITS.clear();
    LOCAL_LIMITS.set(key, { bucket, count: 1 });
    return true;
  }
  entry.count += 1;
  return entry.count <= max;
}

function clientAddress(request) {
  return request.headers.get("cf-connecting-ip")
    || request.headers.get("x-real-ip")
    || (request.headers.get("x-forwarded-for") || "").split(",")[0].trim()
    || "unknown";
}

async function allowRequest(env, request, scope, max, windowMs = 60_000) {
  if (!Number.isFinite(max) || max <= 0) return true;
  const key = `${scope}:${clientAddress(request)}`;
  if (env?.FEEDBACK_DB?.prepare) {
    try {
      const bucket = Math.floor(Date.now() / windowMs);
      const row = await env.FEEDBACK_DB.prepare(
        "INSERT INTO rate_limits(key, bucket, count) VALUES(?, ?, 1) ON CONFLICT(key, bucket) DO UPDATE SET count = count + 1 RETURNING count"
      ).bind(key, bucket).first();
      if (row && Number(row.count) > max) return false;
      return true;
    } catch {
      // 表未迁移或绑定异常: 退到内存计数, 不能因为限流层坏了就拒绝正常用户.
    }
  }
  return localLimit(key, max, windowMs);
}

function limitFrom(env, name, fallback) {
  const value = Number(env?.[name]);
  return Number.isFinite(value) && value > 0 ? value : fallback;
}

export async function handleRequest(request, env) {
  {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders(request, env) });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    if (path.includes('/v1/exercise-demos/')) return handleDemoRequest(request, env);

    if (request.method === "POST" && path.endsWith(AI_PATH)) {
      return handleAI(request, env);
    }
    if (request.method === "POST" && path.endsWith("/pro/validate")) {
      return handleProValidate(request, env);
    }
    if (request.method === "POST" && path === "/pro/redeem") {
      return handleProRedeem(request, env);
    }
    if (request.method === "GET" && path === "/pro/return") {
      return handleProReturn(request, env);
    }
    if (request.method === "GET" && path.endsWith("/region")) {
      return handleRegion(request, env);
    }
    if (path.endsWith("/feedback")) {
      // Vercel is the app's primary endpoint; relay feedback to the Worker, which owns D1.
      if (!env.FEEDBACK_DB) return relayFeedback(request, env);
      if (request.method === "POST") return handleFeedback(request, env);
    }
    return new Response("Not Found", { status: 404 });
  }
}


// Coarse country already attached by our own edge (Cloudflare request.cf or
// Vercel's x-vercel-ip-country). Never reads or returns the client IP.
export function platformCountry(request) {
  const cf = request?.cf;
  if (cf && Object.prototype.hasOwnProperty.call(cf, "country")) {
    return normalizeCountry(cf.country);
  }
  return normalizeCountry(request?.headers?.get?.("x-vercel-ip-country"));
}

function normalizeCountry(value) {
  if (typeof value !== "string") return null;
  const code = value.trim().toUpperCase();
  if (!/^[A-Z]{2}$/.test(code) || code === "XX" || code === "T1") return null;
  return code;
}

function handleRegion(request, env) {
  if (!authorized(request, env)) {
    return new Response("Unauthorized", { status: 401 });
  }
  return new Response(JSON.stringify({ country: platformCountry(request) }), {
    status: 200,
    headers: { ...corsHeaders(request, env), "Content-Type": "application/json", "Cache-Control": "private, no-store" },
  });
}

async function relayFeedback(request, env) {
  if (!authorized(request, env)) return new Response("Unauthorized", { status: 401 });
  if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405 });
  const raw = await request.arrayBuffer();
  if (raw.byteLength > 8192) return new Response("Request too large", { status: 413 });
  try {
    return await fetch(FEEDBACK_WORKER_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", [CLIENT_TOKEN_HEADER]: env.MASO_CLIENT_TOKEN },
      body: raw,
      signal: AbortSignal.timeout(8000),
    });
  } catch {
    return json({ error: "feedback_unavailable" }, 503);
  }
}

async function handleFeedback(request, env) {
  if (!authorized(request, env)) return new Response("Unauthorized", { status: 401 });
  if (!env.FEEDBACK_DB) return json({ error: "feedback_store_unavailable" }, 503);
  const raw = await request.arrayBuffer();
  if (raw.byteLength > 8192) return new Response("Request too large", { status: 413 });
  let report;
  try { report = JSON.parse(new TextDecoder().decode(raw)); }
  catch { return json({ error: "invalid_json" }, 400); }
  const id = typeof report.id === "string" && /^[0-9a-f-]{36}$/i.test(report.id) ? report.id : "";
  const body = typeof report.body === "string" ? report.body.trim() : "";
  if (!id || !body || body.length > 4000) return json({ error: "invalid_report" }, 400);
  const submittedAt = typeof report.submittedAt === "string" && Number.isFinite(Date.parse(report.submittedAt))
    ? new Date(report.submittedAt).toISOString() : new Date().toISOString();
  const appVersion = cleanMeta(report.appVersion, 80);
  const osVersion = cleanMeta(report.osVersion, 80);
  const language = cleanMeta(report.language, 32);
  await env.FEEDBACK_DB.prepare(
    "INSERT OR IGNORE INTO bug_reports (id, submitted_at, body, app_version, os_version, language) VALUES (?, ?, ?, ?, ?, ?)"
  ).bind(id, submittedAt, body, appVersion, osVersion, language).run();
  return json({ accepted: true, id }, 202);
}

function cleanMeta(value, maxLength) {
  return typeof value === "string" ? value.trim().slice(0, maxLength) : "unknown";
}

export async function sendFeedbackDigest(env) {
  const rows = await env.FEEDBACK_DB.prepare(
    "SELECT id, submitted_at, body, app_version, os_version, language FROM bug_reports ORDER BY submitted_at ASC LIMIT 100"
  ).all();
  const reports = rows.results || [];
  if (!reports.length) return { sent: true, count: 0 };
  const sections = reports.map((r, i) =>
    `[${i + 1}] ${r.submitted_at}\n${r.body}\n\nApp: ${r.app_version} · ${r.os_version} · ${r.language}`
  );
  const week = new Date().toISOString().slice(0, 10);
  const form = new URLSearchParams({
    _subject: `[Masso] Weekly bug reports — ${week} (${reports.length})`,
    _template: "box", _captcha: "false", count: String(reports.length),
    feedbacks: sections.join("\n\n────────────────────\n\n"),
  });
  let response;
  try {
    response = await fetch("https://formsubmit.co/ajax/wuyumoawuyumo@gmail.com", {
      method: "POST", headers: {
        "Content-Type": "application/x-www-form-urlencoded",
        Accept: "application/json",
        Origin: "https://ai.replai.sh",
        Referer: "https://ai.replai.sh/",
        "User-Agent": "Masso-Feedback-Digest/1.0",
      },
      body: form, signal: AbortSignal.timeout(15000),
    });
  } catch { return { sent: false, count: reports.length }; }
  if (!response.ok) return { sent: false, count: reports.length };
  const result = await response.json().catch(() => ({}));
  if (result.success !== "true" && result.success !== true) return { sent: false, count: reports.length };
  const ids = reports.map(r => r.id);
  const deletes = ids.map(id => env.FEEDBACK_DB.prepare("DELETE FROM bug_reports WHERE id = ?").bind(id));
  if (env.FEEDBACK_DB.batch) await env.FEEDBACK_DB.batch(deletes);
  else for (const statement of deletes) await statement.run();
  return { sent: true, count: reports.length };
}

// ─────────────────────────────────────────────────────────────
// 1) AI 代理 — 收 OpenAI 形状, 转 Anthropic Claude, 再转回 OpenAI 形状
// ─────────────────────────────────────────────────────────────
export function validateRoutineContract(value, contract) {
  if (!contract) return true; // Older shipped clients remain supported.
  if (contract.version !== 1 || !Array.isArray(contract.catalog) || contract.catalog.length > 500 ||
      !Number.isInteger(contract.steps) || contract.steps < 1 || contract.steps > 8) return false;
  const catalog = new Map(contract.catalog.filter(row => typeof row.id === "string" && typeof row.group === "string")
    .map(row => [row.id, row.group]));
  const routines = contract.single ? [value] : (Array.isArray(value) ? value : value?.routines);
  if (!Array.isArray(routines) || !routines.length || routines.length > 7 ||
      (contract.count != null && routines.length !== contract.count)) return false;
  return routines.every(routine => {
    if (typeof routine?.name !== "string" || !routine.name.trim() ||
        !Array.isArray(routine.steps) || routine.steps.length !== contract.steps) return false;
    const groups = routine.steps.map(step => catalog.get(step?.exercise_id));
    return groups.every(group => group !== undefined) && new Set(groups).size === groups.length;
  });
}

async function handleAI(request, env) {
  if (!authorized(request, env)) {
    return new Response("Unauthorized", { status: 401 });
  }
  // 付费上游: 先限流再解析 body, 让被滥用的请求尽早结束.
  // 阈值给得宽 (600/min ≈ 10/s) 是刻意的: 移动网络大量走运营商级 NAT, 同一出口 IP 后面
  // 可能坐着多个正常用户; 卡太死会误伤真实训练中的连续生成, 而脚本级滥用是上千/min 量级.
  if (!await allowRequest(env, request, "ai", limitFrom(env, "AI_REQUESTS_PER_MINUTE", 600))) {
    return json({ error: { message: "Too many requests" } }, 429);
  }

  let body;
  try {
    body = await request.json();
  } catch (e) {
    return new Response("Invalid JSON", { status: 400 });
  }

  // 体积守卫 —— 只量**文本**部分. 图片 block 的 base64 单张就 20-270KB, 拿整个 body 去比
  // 会让每个带图请求都在到达模型前 413 (一张 200KB JPEG 的 base64 ≈ 273,066 字符, 超旧守卫 5.5 倍).
  // 但守卫本身不能删 —— 它是目前唯一的 DoS 防护, 所以图片改用张数 + 单张字节双重上限.
  const textLen = JSON.stringify(
    (Array.isArray(body.messages) ? body.messages : []).map(m =>
      Array.isArray(m?.content)
        ? m.content.filter(p => p?.type !== "image").map(p => p?.text ?? "")
        : m?.content)
  ).length;
  if (textLen > 50_000) {
    return new Response("Request too large", { status: 413 });
  }
  const images = (Array.isArray(body.messages) ? body.messages : [])
    .flatMap(m => (Array.isArray(m?.content) ? m.content : []))
    .filter(p => p?.type === "image");
  if (images.length > MAX_IMAGES) {
    return new Response(`Too many images (max ${MAX_IMAGES})`, { status: 413 });
  }
  for (const img of images) {
    if ((img?.source?.data?.length ?? 0) > MAX_IMAGE_B64) {
      return new Response("Image too large", { status: 413 });
    }
  }

  // ── OpenAI 形状 → Anthropic Messages API ──
  // 三处不兼容, 逐个搬平:
  //   ① system 在 Anthropic 是**顶层参数**, 不是 messages 里的一条 → 抽出来合并
  //   ② messages 只允许 user/assistant 交替; content 必须是字符串或 block 数组
  //   ③ 没有 response_format:json_object → 靠 system 指令 + 回包剥 markdown 围栏兜底
  const msgs = Array.isArray(body.messages) ? body.messages : [];
  const systemParts = msgs.filter(m => m?.role === "system").map(m => String(m.content ?? ""));
  const convo = msgs
    .filter(m => m?.role === "user" || m?.role === "assistant")
    // content 允许是 block 数组 (Anthropic 原生形状, 图片走这条); 其余一律压成字符串.
    // ⚠️ 向后兼容: 已发布的 2.0.x 客户端全部发字符串, 走 else 分支, 行为一字不变.
    .map(m => ({ role: m.role, content: Array.isArray(m.content) ? m.content : String(m.content ?? "") }));
  if (convo.length === 0) {
    return json({ error: { message: "no user message" } }, 400);
  }
  // iOS 请求带 response_format:json_object 时, 把"只输出 JSON"再钉一遍 (Anthropic 无此参数).
  if (body.response_format?.type === "json_object") {
    systemParts.push("Respond with a single raw JSON object only. No prose, no explanations, no markdown code fences.");
  }

  // ⚠️ 上限 4000 是 DeepSeek 时代留下的, 换 Claude 后成了**头号线上 bug** (2026-08-10 定位):
  //    生成整周 routine 的 JSON 常常 >4000 token → 被截断成半截 JSON → 客户端
  //    "Unexpected end of file" → 一律显示成 "Couldn't reach the AI coach"。
  //    Claude Sonnet 的上限远高于此, 放到 16000; 客户端要多少给多少, 只挡异常大值。
  const maxTokens = typeof body.max_tokens === "number"
    ? Math.min(Math.max(body.max_tokens, 1), 16000)
    : 2000;

  // ── provider（2026-11-18 收敛为单一上游）──
  // 唯一 AI 上游 = 阿里云百炼（通义千问）。ASC 中国大陆 AIGC 声明登记的是 Tongyi Qianwen
  // (ZheJiang-TongYiQianWen-20230901)，因此服务端不保留任何其他 provider 的运行路径：
  // 既没有静默回退，也没有"某个 key 存在就换模型"的隐式分支。MASSO_AI_PROVIDER 只作防误配断言，
  // 写成别的值直接 500，而不是悄悄换一家。
  const declaredProvider = String(env.MASSO_AI_PROVIDER || "qwen").trim().toLowerCase();
  if (declaredProvider !== "qwen") {
    console.error(`[maso:ai] unsupported_provider value=${declaredProvider}`);
    return json({ error: { message: "AI provider misconfigured" } }, 500);
  }
  if (!env.DASHSCOPE_API_KEY) {
    console.error("[maso:ai] provider_misconfigured provider=qwen missing=DASHSCOPE_API_KEY");
    return json({ error: { message: "AI provider misconfigured" } }, 500);
  }
  // 图片必须走视觉模型：qwen3.7-flash 是纯文本，收到 image_url 会被上游 4xx 拒绝。
  const hasImage = convo.some(m => Array.isArray(m.content) && m.content.some(block => block?.type === "image"));
  const qwenMessages = [
    ...(systemParts.length ? [{ role: "system", content: systemParts.join("\n\n") }] : []),
    ...convo.map(message => ({ ...message, content: Array.isArray(message.content)
      ? message.content.map(block => block.type === "image" && block.source?.type === "base64"
        ? { type: "image_url", image_url: { url: `data:${block.source.media_type};base64,${block.source.data}` } }
        : block) : message.content })),
  ];
  let parsed;
  let text;
  const models = [...new Set(hasImage
    ? [env.MASSO_AI_VISION_MODEL || QWEN_VISION_MODEL, env.MASSO_AI_VISION_FALLBACK_MODEL || QWEN_VISION_FALLBACK_MODEL]
    : [env.MASSO_AI_MODEL || QWEN_TEXT_MODEL, env.MASSO_AI_FALLBACK_MODEL || QWEN_TEXT_FALLBACK_MODEL])];
  // Stay within the iOS client's 120s deadline, including the fallback.
  const deadline = Date.now() + 100_000;
  for (let i = 0; i < models.length; i++) {
    try {
      const remaining = deadline - Date.now();
      if (remaining < 1000) throw new Error("AI request timed out");
      const upstreamRes = await fetch("https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${env.DASHSCOPE_API_KEY}`,
        },
        body: JSON.stringify({
          model: models[i], messages: qwenMessages, max_tokens: maxTokens, enable_thinking: false,
          ...(typeof body.temperature === "number" && Number.isFinite(body.temperature) && body.temperature >= 0 && body.temperature <= 2
            ? { temperature: body.temperature } : {}),
          ...(body.response_format?.type === "json_object" ? { response_format: { type: "json_object" } } : {}),
        }),
        signal: AbortSignal.timeout(Math.min(remaining, i === 0 && models.length > 1 ? 60_000 : remaining)),
      });
      const raw = await upstreamRes.text();
      if (!upstreamRes.ok) {
        if (i < models.length - 1 && (upstreamRes.status === 404 || upstreamRes.status === 429 || upstreamRes.status >= 500)) continue;
        // 只把状态码传回去, 不回显上游原始 body (可能含 provider 名、内部错误码、账号信息).
        // iOS 侧只看状态码 + 是否 2xx, 形状保持不变.
        return json({ error: { message: "AI upstream unavailable" } }, upstreamRes.status);
      }
      parsed = JSON.parse(raw);
      {
        const choice = parsed.choices?.[0];
        parsed = { ...parsed, content: [{ type: "text", text: choice?.message?.content || "" }],
          stop_reason: choice?.finish_reason === "length" ? "max_tokens" : choice?.finish_reason,
          usage: { input_tokens: parsed.usage?.prompt_tokens, output_tokens: parsed.usage?.completion_tokens } };
      }
      text = cleanJSONText((parsed.content || [])
        .filter(b => b?.type === "text").map(b => b.text || "").join(""));
      if (!text || parsed.stop_reason === "max_tokens") throw new Error("AI response was empty or truncated");
      if (body.response_format?.type === "json_object") {
        const value = JSON.parse(text);
        if (!value || typeof value !== "object") throw new Error("AI response was not a JSON object");
        if (!validateRoutineContract(value, body.routine_contract)) {
          const repair = `The previous model returned a routine violating the supplied catalog contract. Use ONLY exact exercise_id values from AVAILABLE EXERCISES; never infer IDs from names. Exactly ${body.routine_contract.steps} distinct groups per routine${body.routine_contract.count == null ? "" : `; exactly ${body.routine_contract.count} routines`}. Validate all IDs/counts before responding.`;
          qwenMessages.push({role: "system", content: repair});
          // Never log the athlete payload. A semantically invalid plan must reach the
          // stronger fallback, rather than returning HTTP200 merely for valid JSON.
          throw new Error("AI routine catalog contract rejected");
        }
      }
      break;
    } catch (e) {
      if (i === models.length - 1) return json({ error: { message: "AI returned an unusable response" } }, 502);
      // Metadata only: prompts and athlete data must never enter logs.
      console.warn("[maso:ai] falling back", { model: models[i], reason: e.message === "AI routine catalog contract rejected" ? "routine_contract" : "invalid_response" });
    }
  }

  return json({
    id: parsed.id,
    object: "chat.completion",
    model: parsed.model,
    choices: [{
      index: 0,
      message: { role: "assistant", content: cleanJSONText(text) },
      finish_reason: parsed.stop_reason === "max_tokens" ? "length" : "stop",
    }],
    usage: {
      prompt_tokens: parsed.usage?.input_tokens ?? 0,
      completion_tokens: parsed.usage?.output_tokens ?? 0,
      total_tokens: (parsed.usage?.input_tokens ?? 0) + (parsed.usage?.output_tokens ?? 0),
    },
  });
}

/// 剥掉 markdown 围栏 / 前后闲聊, 只留 JSON 主体 — iOS 侧直接 JSONSerialization 解析,
/// 一旦 Claude 包了 ```json 就会解析失败. 没找到 JSON 边界就原样返回 (交给 app 的 fallback).
function cleanJSONText(s) {
  let t = (s || "").trim();
  if (t.startsWith("```")) {
    t = t.replace(/^```[a-zA-Z]*\s*/, "").replace(/```\s*$/, "").trim();
  }
  if (t.startsWith("{") || t.startsWith("[")) return t;
  // 兜底: 抓第一个 { 到最后一个 } (对象优先, 再试数组).
  const o = t.indexOf("{"), oe = t.lastIndexOf("}");
  if (o !== -1 && oe > o) return t.slice(o, oe + 1);
  const a = t.indexOf("["), ae = t.lastIndexOf("]");
  if (a !== -1 && ae > a) return t.slice(a, ae + 1);
  return t;
}

// ─────────────────────────────────────────────────────────────
// 2) Polar license key 校验
//    收 {key} → 调 Polar validate → 归一化成 {active, status, expiresAt}.
//    active 判定: status=="granted" 且 (expires_at 为空 或 未过期).
//    org token / org id 只在 Worker 里, 不进 app binary.
// ─────────────────────────────────────────────────────────────
async function handleProValidate(request, env) {
  if (!authorized(request, env)) {
    return json({ active: false, error: "unauthorized" }, 401);
  }
  // 未认证的外呼放大器: 每次调用都会带 org token 打 Polar, 必须限流.
  if (!await allowRequest(env, request, "pro-validate", limitFrom(env, "PRO_VALIDATE_PER_MINUTE", 30))) {
    return json({ active: false, error: "rate_limited" }, 429);
  }
  if (!env.POLAR_TOKEN || !env.POLAR_ORG_ID) {
    return json({ active: false, error: "server_not_configured" }, 500);
  }

  let body;
  try {
    body = await request.json();
  } catch (e) {
    return json({ active: false, error: "bad_request" }, 400);
  }
  const key = typeof body?.key === "string" ? body.key.trim() : "";
  if (!key) return json({ active: false, error: "missing_key" }, 400);
  // 形状先挡一层: Polar license key 是定长可见字符, 超长/异常字符没必要花一次外呼.
  if (!POLAR_KEY.test(key)) {
    return json({ active: false, status: "invalid" }, 200);
  }

  const res = await fetch(POLAR_VALIDATE, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${env.POLAR_TOKEN}`,
    },
    body: JSON.stringify({ key, organization_id: env.POLAR_ORG_ID }),
  });

  // Polar 对无效 key 返回 4xx — 视作 not active, 不当服务器错误.
  if (!res.ok) {
    return json({ active: false, status: "invalid" });
  }

  const lk = await res.json().catch(() => ({}));
  const status = lk.status || "unknown";
  const expiresAt = lk.expires_at || null;
  const notExpired = !expiresAt || Date.parse(expiresAt) > Date.now();
  const active = status === "granted" && notExpired;

  return json({ active, status, expiresAt });
}

// ─────────────────────────────────────────────────────────────
// 3) Polar HTTPS return. Only a short-lived one-time ticket reaches the browser.
function hex(bytes) {
  return Array.from(new Uint8Array(bytes), byte => byte.toString(16).padStart(2, "0")).join("");
}

async function digest(value) {
  return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
}

async function handleProReturn(request, env) {
  const params = [...new URL(request.url).searchParams];
  const checkoutId = params.length === 1 && params[0][0] === "checkout_id" ? params[0][1] : "";
  if (!POLAR_ID.test(checkoutId) || !env.FEEDBACK_DB || !env.POLAR_ACTIVATION_TOKEN || !env.POLAR_ORG_ID ||
      !env.POLAR_ACTIVATION_PRODUCTS) return activationPage();
  if (!await allowRequest(env, request, "pro-return", limitFrom(env, "PRO_RETURN_PER_MINUTE", 20))) {
    return activationPage();
  }

  try {
    const auth = { Authorization: `Bearer ${env.POLAR_ACTIVATION_TOKEN}` };
    const response = await fetch(POLAR_CHECKOUT + checkoutId, { headers: auth, redirect: "error" });
    if (!response.ok) return activationPage();
    const checkout = await response.json();
    const product = checkout.product;
    const customer = checkout.customer_id || checkout.customer?.id;
    const benefit = env.POLAR_ACTIVATION_PRODUCTS.split(",").map(pair => pair.trim().split(":"))
      .find(([productID]) => productID === checkout.product_id)?.[1];
    const now = Date.now();
    const created = Date.parse(checkout.created_at);
    const updated = Date.parse(checkout.modified_at);
    if (checkout.id !== checkoutId || checkout.status !== "succeeded" ||
        !POLAR_ID.test(customer || "") || product?.id !== checkout.product_id ||
        product?.organization_id !== env.POLAR_ORG_ID || !POLAR_ID.test(benefit || "") ||
        !product.benefits?.some(entry => entry.id === benefit && !entry.is_deleted) ||
        !(created <= now && created > now - DAY && updated >= created && updated <= now && updated > now - 30 * MINUTE)) {
      return activationPage();
    }

    const ticket = hex(crypto.getRandomValues(new Uint8Array(32)));
    const row = await env.FEEDBACK_DB.prepare(
      "INSERT INTO polar_activation(checkout_hash, ticket_hash, customer_id, benefit_id, expires_at) VALUES (?, ?, ?, ?, ?) ON CONFLICT(checkout_hash) DO NOTHING RETURNING expires_at"
    ).bind(await digest(checkoutId.toLowerCase()), await digest(ticket), customer, benefit, now + 10 * MINUTE).first();
    return activationPage(row ? ticket : null);
  } catch {
    return activationPage();
  }
}

async function handleProRedeem(request, env) {
  if (!authorized(request, env)) return json({ active: false }, 401);
  if (!env.FEEDBACK_DB || !env.POLAR_ACTIVATION_TOKEN || !env.POLAR_ORG_ID) return json({ active: false }, 503);
  if (!await allowRequest(env, request, "pro-redeem", 20)) return json({ active: false }, 429);
  try {
    const { ticket } = await request.json().catch(() => ({})) || {};
    if (typeof ticket !== "string" || !ACTIVATION_CODE.test(ticket)) return json({ active: false }, 400);
    const hash = await digest(ticket);
    const db = env.FEEDBACK_DB;
    const pending = await db.prepare(
      "SELECT customer_id, benefit_id FROM polar_activation WHERE ticket_hash = ? AND expires_at > ?"
    ).bind(hash, Date.now()).first();
    if (!pending) return json({ active: false }, 410);

    // The organization-wide license listing does not contractually filter by customer.
    const sessionResponse = await fetch(POLAR_CUSTOMER_SESSION, {
      method: "POST", redirect: "error",
      headers: { Authorization: `Bearer ${env.POLAR_ACTIVATION_TOKEN}`, "Content-Type": "application/json" },
      body: JSON.stringify({ customer_id: pending.customer_id }),
    });
    if (!sessionResponse.ok) return json({ active: false }, 503);
    const session = await sessionResponse.json();
    if (session.customer_id !== pending.customer_id || typeof session.token !== "string" || !session.token) {
      return json({ active: false }, 503);
    }
    const query = new URLSearchParams({ benefit_id: pending.benefit_id, limit: "100" });
    const response = await fetch(`${POLAR_CUSTOMER_LICENSE_KEYS}?${query}`, {
      headers: { Authorization: `Bearer ${session.token}` }, redirect: "error",
    });
    if (!response.ok) return json({ active: false }, 503);
    const { items, pagination } = await response.json();
    if (pagination?.max_page !== 1) return json({ active: false }, 409);
    const licenses = items?.filter(key => key.customer_id === pending.customer_id &&
      key.benefit_id === pending.benefit_id && key.organization_id === env.POLAR_ORG_ID &&
      key.status === "granted" && (!key.expires_at || Date.parse(key.expires_at) > Date.now()) &&
      typeof key.key === "string" && POLAR_KEY.test(key.key));
    if (licenses?.length !== 1) return json({ active: false }, 409);
    const [license] = licenses;
    // Atomically consume after upstream validation. Concurrent requests can never return two keys.
    const consumed = await db.prepare(
      "UPDATE polar_activation SET ticket_hash = NULL, customer_id = NULL, benefit_id = NULL WHERE ticket_hash = ? AND expires_at > ? RETURNING expires_at"
    ).bind(hash, Date.now()).first();
    if (!consumed) return json({ active: false }, 410);
    return json({ active: true, key: license.key, expiresAt: license.expires_at || null });
  } catch {
    return json({ active: false }, 503);
  }
}

export async function expirePolarActivations(env) {
  if (!env.FEEDBACK_DB) return;
  const now = Date.now();
  await env.FEEDBACK_DB.batch([
    env.FEEDBACK_DB.prepare("DELETE FROM polar_activation WHERE expires_at <= ?").bind(now - DAY),
    env.FEEDBACK_DB.prepare(
      "UPDATE polar_activation SET ticket_hash = NULL, customer_id = NULL, benefit_id = NULL WHERE expires_at <= ? AND ticket_hash IS NOT NULL"
    ).bind(now),
  ]);
}

function activationPage(ticket) {
  const link = ticket ? `<a href="${ACTIVATION_URL}#ticket=${ticket}">Open Masso</a>` : "";
  return new Response(`<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Masso Pro activation</title>
<style>body{font-family:system-ui;background:#121212;color:#fff;margin:0;min-height:100vh;display:grid;place-items:center}
main{max-width:24rem;padding:2rem}a{color:#6ce794}p{line-height:1.5}</style></head>
<body><main><h1>Activate Masso Pro</h1>
${link}
<p>If Masso doesn’t open or the link has expired, use the activation code from your purchase email in Settings → Enter activation code.</p>
<p><a href="https://apps.apple.com/app/id6776689750">View Masso on the App Store</a></p>
</main></body></html>`, { headers: {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "no-store",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
  } });
}

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}
