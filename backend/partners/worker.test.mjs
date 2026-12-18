import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import worker, { parseEmailAllowlist, buildOtpEmail } from './worker.mjs';

const enc = new TextEncoder();
const sha256 = async s => Buffer.from(await crypto.subtle.digest('SHA-256', enc.encode(s))).toString('hex');

function createTestDb() {
 const db = new DatabaseSync(':memory:');
 db.exec(readFileSync(new URL('./migrations/0001_partners.sql', import.meta.url), 'utf8'));
 const DB = {
  prepare(sql) {
   return {
    bind(...args) {
     const st = db.prepare(sql);
     return {
      first: () => st.get(...args),
      all: () => ({ results: st.all(...args) }),
      run: () => st.run(...args)
     };
    }
   };
  }
 };
 return { db, DB };
}

async function limitCount(db, key, ms = 86400000) {
 const bucket = Math.floor(Date.now() / ms);
 const hashed = await sha256(`${key}:${bucket}`);
 const row = db.prepare('SELECT count FROM partner_limits WHERE key=?').get(hashed);
 return row ? row.count : 0;
}

function loginRequest(payload, ip = '203.0.113.10') {
 return new Request('https://partners.example.test/api/login', {
  method: 'POST',
  headers: {
   Origin: 'https://partners.example.test',
   'Content-Type': 'application/json',
   'CF-Connecting-IP': ip
  },
  body: typeof payload === 'string' ? payload : JSON.stringify(payload)
 });
}

test('/api/login rejects invalid emails, closed registration and non-allowlisted emails with zero global-email quota consumed', async () => {
 const { db, DB } = createTestDb();
 const origFetch = globalThis.fetch;
 let resendCalls = 0;
 globalThis.fetch = async () => {
  resendCalls++;
  return Response.json({ id: 'mock-email' }, { status: 200 });
 };
 try {
  const baseEnv = {
   DB,
   RESEND_API_KEY: 'test-resend-key',
   MAIL_FROM: 'Masso Partners <login@mail.massofit.cn>',
   AUTH_SECRET: 'test-auth-secret',
   REGISTRATION_OPEN: 'false',
   CAMPAIGN_READY: 'false',
   PILOT_EMAIL: 'pilot@example.com'
  };

  for (const [idx, badBody] of [{ email: 'not-an-email' }, { email: '' }, null, '{bad-json'].entries()) {
   const res = await worker.fetch(loginRequest(badBody, `203.0.113.${idx + 1}`), baseEnv);
   assert.equal(res.status, 400);
  }

  // Registration closed and default allowlist is empty -> non-pilot rejected without burning quota.
  const closedRes = await worker.fetch(loginRequest({ email: 'creator@example.com' }, '203.0.113.20'), baseEnv);
  assert.equal(closedRes.status, 503);
  assert.deepEqual(await closedRes.json(), { error: 'registration_not_ready' });

  // Registration closed with allowlist populated -> unlisted email still rejected without burning quota.
  const nonAllowlistedRes = await worker.fetch(
   loginRequest({ email: 'stranger@example.com' }, '203.0.113.21'),
   { ...baseEnv, PARTNER_ALLOWLIST_EMAILS: 'invited@example.com' }
  );
  assert.equal(nonAllowlistedRes.status, 503);
  assert.deepEqual(await nonAllowlistedRes.json(), { error: 'registration_not_ready' });

  assert.equal(resendCalls, 0);
  assert.equal(await limitCount(db, 'global-email', 86400000), 0);
  assert.equal(await limitCount(db, 'email:creator@example.com', 3600000), 0);
  assert.equal(await limitCount(db, 'email:stranger@example.com', 3600000), 0);
 } finally {
  globalThis.fetch = origFetch;
  db.close();
 }
});

test('/api/login consumes global-email only for allowed emails; allowlist defaults closed; batch hook isolates pilot', async () => {
 assert.equal(parseEmailAllowlist(undefined).size, 0);
 assert.equal(parseEmailAllowlist('').size, 0);
 assert.equal(parseEmailAllowlist(' , ; \n ').size, 0);
 assert.deepEqual([...parseEmailAllowlist('Alice@Example.com, bob@example.com')], ['alice@example.com', 'bob@example.com']);

 const { db, DB } = createTestDb();
 const origFetch = globalThis.fetch;
 const sentTo = [];
 globalThis.fetch = async (url, init) => {
  assert.equal(url, 'https://api.resend.com/emails');
  sentTo.push(JSON.parse(init.body).to[0]);
  return Response.json({ id: 'mock-email' }, { status: 200 });
 };
 try {
  const baseEnv = {
   DB,
   RESEND_API_KEY: 'test-resend-key',
   MAIL_FROM: 'Masso Partners <login@mail.massofit.cn>',
   AUTH_SECRET: 'test-auth-secret',
   REGISTRATION_OPEN: 'false',
   CAMPAIGN_READY: 'false',
   PILOT_EMAIL: 'pilot@example.com'
  };

  // Pilot email is allowed while registration is closed and consumes 1 global-email.
  const pilotRes = await worker.fetch(loginRequest({ email: 'PILOT@example.com' }, '203.0.113.30'), baseEnv);
  assert.equal(pilotRes.status, 200);
  assert.deepEqual(await pilotRes.json(), { sent: true });
  assert.equal(await limitCount(db, 'global-email', 86400000), 1);
  assert.equal(await limitCount(db, 'email:pilot@example.com', 3600000), 1);

  // Allowlisted creators with optional batch limit = 1: first succeeds, second is batch-limited without burning global-email.
  const stagedEnv = {
   ...baseEnv,
   PARTNER_ALLOWLIST_EMAILS: 'Creator1@Example.com, creator2@example.com',
   EMAIL_BATCH_LIMIT: '1',
   EMAIL_BATCH_WINDOW_MS: '3600000'
  };
  const c1Res = await worker.fetch(loginRequest({ email: 'creator1@example.com' }, '203.0.113.31'), stagedEnv);
  assert.equal(c1Res.status, 200);
  assert.equal(await limitCount(db, 'email-batch', 3600000), 1);
  assert.equal(await limitCount(db, 'global-email', 86400000), 2);

  const c2Res = await worker.fetch(loginRequest({ email: 'creator2@example.com' }, '203.0.113.32'), stagedEnv);
  assert.equal(c2Res.status, 429);
  assert.deepEqual(await c2Res.json(), { error: 'rate_limited' });
  assert.equal(await limitCount(db, 'global-email', 86400000), 2);

  // Pilot email is unaffected by the non-pilot batch hook.
  const pilotRes2 = await worker.fetch(loginRequest({ email: 'pilot@example.com' }, '203.0.113.33'), stagedEnv);
  assert.equal(pilotRes2.status, 200);
  assert.equal(await limitCount(db, 'global-email', 86400000), 3);

  // Per-email limit (3/hr): 3rd pilot call succeeds (global=4), 4th fails 429 without burning global-email (stays 4).
  const pilotRes3 = await worker.fetch(loginRequest({ email: 'pilot@example.com' }, '203.0.113.34'), stagedEnv);
  assert.equal(pilotRes3.status, 200);
  assert.equal(await limitCount(db, 'global-email', 86400000), 4);

  const pilotRes4 = await worker.fetch(loginRequest({ email: 'pilot@example.com' }, '203.0.113.35'), stagedEnv);
  assert.equal(pilotRes4.status, 429);
  assert.equal(await limitCount(db, 'global-email', 86400000), 4);

  // Default EMAIL_DAILY_LIMIT stays at 80 when unset: 80th passes, 81st is rate-limited.
  const globalBucketKey = await sha256(`global-email:${Math.floor(Date.now() / 86400000)}`);
  db.prepare('UPDATE partner_limits SET count=79 WHERE key=?').run(globalBucketKey);
  const openEnv = { ...baseEnv, PARTNER_ALLOWLIST_EMAILS: 'quota80@example.com, quota81@example.com' };
  assert.equal((await worker.fetch(loginRequest({ email: 'quota80@example.com' }, '203.0.113.36'), openEnv)).status, 200);
  assert.equal(await limitCount(db, 'global-email', 86400000), 80);
  assert.equal((await worker.fetch(loginRequest({ email: 'quota81@example.com' }, '203.0.113.37'), openEnv)).status, 429);

  assert.deepEqual(sentTo, ['pilot@example.com', 'creator1@example.com', 'pilot@example.com', 'pilot@example.com', 'quota80@example.com']);
 } finally {
  globalThis.fetch = origFetch;
  db.close();
 }
});

test('merged wrangler.toml, portal HTML and /api/policy preserve support email, $29.99/year offer and closed flags', async () => {
 const wrangler = readFileSync(new URL('./wrangler.toml', import.meta.url), 'utf8');
 const indexHtml = readFileSync(new URL('./public/index.html', import.meta.url), 'utf8');
 const i18nJs = readFileSync(new URL('./public/i18n.js', import.meta.url), 'utf8');

 assert.match(wrangler, /^REGISTRATION_OPEN\s*=\s*"false"/m);
 assert.match(wrangler, /^CAMPAIGN_READY\s*=\s*"false"/m);
 assert.match(wrangler, /^MAIL_FROM\s*=\s*"Masso Partners <login@mail\.replai\.sh>"/m);
 assert.doesNotMatch(wrangler, /^EMAIL_DAILY_LIMIT\s*=/m);
 const offerMatch = wrangler.match(/^OFFER_DESCRIPTION\s*=\s*"([^"]+)"/m);
 assert(offerMatch, 'OFFER_DESCRIPTION must be defined in wrangler.toml');
 assert.equal(
  offerMatch[1],
  'New subscribers: US annual plan $23.99 for the first year, then $29.99/year. Eligible 7-day trial may apply first. Apple confirms local prices and eligibility.'
 );

 assert(indexHtml.includes('mailto:wuyumoawuyumo+partners@gmail.com'));
 assert(!indexHtml.includes('mailto:wuyumoawuyumo@gmail.com'));
 assert(i18nJs.includes('$29.99/year'));

 const policyRes = await worker.fetch(new Request('https://partners.example.test/api/policy'), {
  REGISTRATION_OPEN: 'false',
  CAMPAIGN_READY: 'false',
  COMMISSION_BPS: '2000',
  OFFER_DESCRIPTION: offerMatch[1]
 });
 assert.equal(policyRes.status, 200);
 assert.deepEqual(await policyRes.json(), {
  registrationOpen: false,
  campaignReady: false,
  commissionBps: 2000,
  offer: offerMatch[1],
  maxCodes: 3
 });
});

test('/api/codes retry paginates Apple customCodes links.next across pages', async () => {
 const { db, DB } = createTestDb();
 const keys = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
 const der = await crypto.subtle.exportKey('pkcs8', keys.privateKey);
 const pem = '-----BEGIN PRIVATE KEY-----\n' + Buffer.from(der).toString('base64') + '\n-----END PRIVATE KEY-----';

 const sessionToken = 'test-session-token';
 db.prepare("INSERT INTO partner_partners VALUES('p1','pilot@example.com','Pilot',0)").run();
 db.prepare('INSERT INTO partner_sessions VALUES(?,?,?)').run(await sha256(sessionToken), 'p1', Date.now() + 3600000);
 db.prepare("INSERT INTO partner_acceptances VALUES('p1','2026-11-12',0)").run();
 db.prepare("INSERT INTO partner_codes VALUES('PAGE2CODE','p1','creating',0,NULL)").run();

 const origFetch = globalThis.fetch;
 const visited = [];
 globalThis.fetch = async url => {
  visited.push(String(url));
  if (visited.length === 1) {
   return Response.json({
    data: [{ id: 'apple-1', attributes: { customCode: 'OTHERCODE' } }],
    links: { next: 'https://api.appstoreconnect.apple.com/v1/subscriptionOfferCodes/offer-1/customCodes?limit=200&cursor=page2' }
   });
  }
  return Response.json({
   data: [{ id: 'apple-2', attributes: { customCode: 'PAGE2CODE' } }],
   links: {}
  });
 };

 try {
  const env = {
   DB,
   CAMPAIGN_READY: 'false',
   PILOT_EMAIL: 'pilot@example.com',
   APPLE_OFFER_ID: 'offer-1',
   ASC_PRIVATE_KEY: pem,
   ASC_KEY_ID: 'TESTKEY',
   ASC_ISSUER: 'test-issuer'
  };
  const res = await worker.fetch(new Request('https://partners.example.test/api/codes', {
   method: 'POST',
   headers: {
    Origin: 'https://partners.example.test',
    Cookie: `masso_partner=${sessionToken}`,
    'Content-Type': 'application/json'
   },
   body: JSON.stringify({ code: 'PAGE2CODE' })
  }), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { code: 'PAGE2CODE', status: 'active' });
  assert.equal(visited.length, 2);
  assert(visited[1].includes('cursor=page2'));
  const saved = db.prepare("SELECT apple_id, status FROM partner_codes WHERE code='PAGE2CODE'").get();
  assert.deepEqual({ ...saved }, { apple_id: 'apple-2', status: 'active' });
 } finally {
  globalThis.fetch = origFetch;
  db.close();
 }
});

test('/api/login sends multipart HTML + plain-text OTP email with reply_to and escapes injected markup', async () => {
 // Direct escaping check against HTML/attribute injection
 const injected = buildOtpEmail('<b>123456</b>', { MAIL_REPLY_TO: 'support+"><script>alert(1)</script>@example.com' });
 assert.equal(injected.subject, 'Masso Partners — sign-in code');
 assert(!injected.html.includes('<script>'));
 assert(!injected.html.includes('<b>123456</b>'));
 assert(injected.html.includes('&lt;b&gt;123456&lt;/b&gt;'));
 assert(injected.html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'));

 const { db, DB } = createTestDb();
 const origFetch = globalThis.fetch;
 let payload = null;
 globalThis.fetch = async (url, init) => {
  assert.equal(url, 'https://api.resend.com/emails');
  payload = JSON.parse(init.body);
  return Response.json({ id: 'mock-email' }, { status: 200 });
 };
 try {
  const env = {
   DB,
   RESEND_API_KEY: 'test-resend-key',
   MAIL_FROM: 'Masso Partners <login@mail.massofit.cn>',
   AUTH_SECRET: 'test-auth-secret',
   REGISTRATION_OPEN: 'false',
   CAMPAIGN_READY: 'false',
   PILOT_EMAIL: 'pilot@example.com'
  };
  const res = await worker.fetch(loginRequest({ email: 'pilot@example.com' }, '203.0.113.99'), env);
  assert.equal(res.status, 200);
  assert(payload, 'Resend payload should be captured');
  assert.equal(payload.from, env.MAIL_FROM);
  assert.deepEqual(payload.to, ['pilot@example.com']);
  assert.equal(payload.reply_to, 'wuyumoawuyumo+partners@gmail.com');
  assert.equal(payload.subject, 'Masso Partners — sign-in code');

  const otpMatch = payload.text.match(/\b(\d{6})\b/);
  assert(otpMatch, 'text body must contain a 6-digit OTP');
  const otp = otpMatch[1];

  // Plain-text checks
  assert(payload.text.includes('10 minutes'));
  assert(payload.text.includes('ignore this email'));
  assert(payload.text.includes('wuyumoawuyumo+partners@gmail.com'));

  // HTML checks: multipart parity, clean transactional markup, no trackers/external links/images/scripts
  assert(payload.html.startsWith('<!doctype html>'));
  assert(payload.html.includes('Masso Partners'));
  assert(payload.html.includes(otp));
  assert(payload.html.includes('10 minutes'));
  assert(payload.html.includes('ignore this email'));
  assert(payload.html.includes('mailto:wuyumoawuyumo+partners@gmail.com'));
  assert(payload.html.includes('role="presentation"'));
  assert(payload.html.includes('monospace'));
  assert(!/<img\b/i.test(payload.html), 'must not include tracking pixels or external images');
  assert(!/<script\b/i.test(payload.html), 'must not include scripts');
  assert(!/https?:\/\//i.test(payload.html), 'must not embed external HTTP links in OTP email');
 } finally {
  globalThis.fetch = origFetch;
  db.close();
 }
});
