import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { notices as localizedNotices } from './src/i18n/notices.mjs';
import { createPreviewServer, publicPolicySnapshot } from './preview-server.mjs';
import {
  routes, gaps, summaryFields, settlementFields, localDemo, emptyDemo, notices,
  validateEmail, validateName, validateOtp, validateCode, loginDisabled, createDisabled,
  countText, ratioText, settlementReady, knownStatus, shareLink, tabs, tabLabels, tabFromHash, tabLabel,
  clearPrivateSession, statementPreview, commissionConfig, reviewRoute
} from './src/lib/contract.mjs';
import { partnerApiURL, assertPartnerOriginAllowed, isProductionPartnerHost } from './src/lib/staging.mjs';

const dir = path.dirname(fileURLToPath(import.meta.url));
const read = name => fs.readFileSync(path.join(dir, name), 'utf8');

test('public policy snapshot stays closed', () => {
  assert.equal(publicPolicySnapshot.registrationOpen, false);
  assert.equal(publicPolicySnapshot.campaignReady, false);
});

test('preview server never calls the production partner host', () => {
  const source = read('preview-server.mjs') + read('src/App.tsx');
  assert.equal(source.includes('workers.dev'), false);
  assert.equal(source.includes('ai.replai.sh'), false);
  assert.equal(source.includes('fetch('), true);
  assert.equal(read('preview-server.mjs').includes('fetch('), false);
});

test('uses official shadcn components and keeps the brand green', () => {
  const button = read('src/components/ui/button.tsx');
  assert.match(button, /@radix-ui\/react-slot/);
  assert.match(button, /class-variance-authority/);
  assert.match(read('src/components/ui/card.tsx'), /CardHeader/);
  assert.match(read('src/components/ui/table.tsx'), /TableHeader/);
  assert.match(read('src/index.css'), /#1ED760/);
  assert.match(read('THIRD_PARTY_NOTICES.md'), /MIT License/);
  const en = read('src/i18n/strings.mjs');
  assert.equal(en.includes('Partner enrollment is not open yet.'), true);
  assert.equal(en.includes('No lifetime commission.'), true);
  assert.equal(en.includes('permanently free'), false);
  assert.equal(en.includes('free forever'), false);
});

test('local routes keep the closed contract and reject writes', async () => {
  const server = createPreviewServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const {port} = server.address();
  const base = `http://127.0.0.1:${port}`;
  try {
    const policy = await (await fetch(base + '/api/policy')).json();
    assert.deepEqual(policy, publicPolicySnapshot);
    const dashboard = await fetch(base + '/api/dashboard');
    assert.equal(dashboard.status, 401);
    assert.deepEqual(await dashboard.json(), {error: 'sign_in_required'});
    for (const [path, error] of [['/api/login', 'registration_not_ready'], ['/api/login/verify', 'registration_not_ready'], ['/api/codes', 'campaign_not_ready'], ['/api/codes/status', 'campaign_not_ready']]) {
      const res = await fetch(base + path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{}'});
      assert.equal(res.status, 403, path);
      assert.deepEqual(await res.json(), {error});
    }
    const page = await (await fetch(base + '/')).text();
    assert.match(page, /id="root"/);
    const referral = await (await fetch(base + '/r/DEMOFIT')).text();
    assert.match(referral, /id="root"/);
    const qr = await (await fetch(base + '/qr/LOCALONLY.svg')).text();
    assert.match(qr, /NOT A SCANNABLE CODE/);
    assert.match(qr, /LOCAL MOCK/);
    assert.doesNotMatch(qr, /apps\.apple\.com/);
    assert.doesNotMatch(qr, /<path/);
    const pilot = await (await fetch(base + '/api/policy?pilot=1')).json();
    assert.equal(pilot.registrationOpen, false);
    assert.equal((await fetch(base + '/api/login')).status, 404);
    const invented = await fetch(base + '/api/payout', {method: 'POST', body: '{}'});
    assert.equal(invented.status, 404);
    const terms = await (await fetch(base + '/terms')).text();
    assert.match(terms, /There is no lifetime renewal commission/);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('commercial sentences stay unchanged and are still marked pending', () => {
  const en = read('src/i18n/strings.mjs');
  assert.equal(en.includes('No lifetime commission.'), true);
  assert.equal(en.includes('Partner enrollment is not open yet.'), true);
  assert.equal(en.includes('permanently free'), false);
  assert.match(notices.pendingFigures, /not an approved commercial term/);
  assert.match(read('src/i18n/notices.mjs'), /待确认/);
  assert.equal(read('src/App.tsx').includes('commissionBps'), false);
  assert.equal(createHash('sha256').update(en).digest('hex').length, 64);
});

test('step: instagram invite has no client field and the share link is only a relative path', () => {
  assert.equal(gaps.some(gap => gap.id === 'instagram-invite'), true);
  assert.equal(shareLink('http://127.0.0.1:4173', 'LOCALONLY'), 'http://127.0.0.1:4173/r/LOCALONLY');
  assert.equal(routes.some(route => route.path.includes('instagram')), false);
});

test('step: registration stays closed and input boundaries are rejected before a request', () => {
  assert.equal(loginDisabled({registrationOpen: false}, false), true);
  assert.equal(loginDisabled({registrationOpen: false}, true), false);
  assert.equal(loginDisabled({registrationOpen: true}, false), false);
  assert.equal(validateEmail(''), 'email');
  assert.equal(validateEmail('a@b'), 'email');
  assert.equal(validateEmail('person@example.com'), '');
  assert.equal(validateEmail('  person@example.com  '), '');
  assert.equal(validateEmail('a'.repeat(250) + '@b.co'), 'email');
  assert.equal(validateName(''), 'name');
  assert.equal(validateName('   '), 'name');
  assert.equal(validateName('A'.repeat(81)), 'name');
  assert.equal(validateName('Alex'), '');
  assert.equal(validateOtp('12345'), 'otp');
  assert.equal(validateOtp('1234567'), 'otp');
  assert.equal(validateOtp('12 456'), 'otp');
  assert.equal(validateOtp('123456'), '');
});

test('step: code boundaries and campaign gate do not invent a created code', () => {
  assert.equal(createDisabled({campaignReady: false}, false), true);
  assert.equal(createDisabled({campaignReady: false}, true), false);
  assert.equal(validateCode('abc'), 'code');
  assert.equal(validateCode('1ABCD'), 'code');
  assert.equal(validateCode('abcd'), '');
  assert.equal(validateCode('A'.repeat(21)), 'code');
  assert.equal(localDemo.codes.some(code => code.code === 'LOCALONLY'), true);
  assert.equal(localDemo.settlements.length, 0);
  assert.equal(emptyDemo.codes.length, 0);
});

test('step: private stats and statements use only returned fields and refuse mock money', () => {
  for (const field of summaryFields) assert.equal(localDemo.summary[field], null);
  for (const field of settlementFields) assert.equal(Object.hasOwn(localDemo, field), false);
  assert.equal(countText(null, 'en'), '—');
  assert.equal(countText(undefined, 'en'), '—');
  assert.equal(countText(0, 'en'), '0');
  assert.equal(ratioText(null, 3, 'en'), '—');
  assert.equal(ratioText(1, 0, 'en'), '—');
  assert.equal(settlementReady({created: '2026-11-01', currency: 'USD', status: 'eligible'}), false);
  assert.equal(settlementReady({created: '2026-11-01', commission_minor: 0, currency: 'USD', status: 'eligible'}), true);
  assert.equal(knownStatus('active'), 'active');
  assert.equal(knownStatus('paid'), '');
  assert.equal(localDemo.mock, true);
  assert.equal(gaps.some(gap => gap.id === 'apple-net'), true);
  assert.equal(gaps.some(gap => gap.id === 'manual-confirm'), true);
  assert.equal(gaps.some(gap => gap.id === 'apple-redeem'), true);
  assert.equal(gaps.some(gap => gap.id === 'refund-detail'), true);
  assert.equal(gaps.some(gap => gap.id === 'session'), true);
  const source = read('src/App.tsx');
  for (const path of ['/api/payout', '/api/instagram', '/api/redeem', '/api/confirm']) {
    assert.equal(source.includes(path), false, path);
  }
  assert.match(source, /settlementReady/);
  assert.match(notices.localDemo, /not Apple-reconciled revenue/);
  assert.match(notices.notScannable, /Not a scannable code/);
  assert.match(notices.settlementReadonly, /cannot confirm or send a payout/);
});

test('tabs split the private page and do not add a write route', () => {
  assert.deepEqual(tabs, ['overview', 'codes', 'statements', 'account']);
  assert.equal(tabFromHash('#codes'), 'codes');
  assert.equal(tabFromHash('#nope'), 'overview');
  assert.equal(tabFromHash(''), 'overview');
  for (const lang of ['en', 'zh-Hans', 'zh-Hant', 'ja', 'ko', 'de', 'es', 'fr', 'it', 'pt', 'ru', 'ar']) {
    for (const key of ['nav', 'overview', 'codes', 'statements', 'account']) {
      assert.equal(tabLabel(lang, key).length > 0, true, lang + key);
    }
  }
  const html = read('src/App.tsx');
  assert.match(html, /id="panel-overview"/);
  assert.match(html, /id="panel-codes"/);
  assert.match(html, /id="panel-statements"/);
  assert.match(html, /id="panel-account"/);
  assert.match(html, /lg:hidden/);
  const source = read('src/App.tsx');
  const showTab = source.slice(source.indexOf('function applyTab'), source.indexOf('async function onLogin'));
  assert.equal(showTab.includes('api('), false);
  assert.equal(showTab.includes('fetch('), false);
  assert.match(source, /clearSession/);
  assert.match(source, /safe-area-inset-bottom/);
  assert.match(source, /h-11/);
  const logout = source.slice(source.indexOf('async function logout'), source.indexOf('const closedLogin'));
  assert.match(logout, /catch[\s\S]*clearSession/);
  const keys = Object.keys(localizedNotices.en);
  for (const lang of Object.keys(localizedNotices)) {
    assert.deepEqual(Object.keys(localizedNotices[lang]), keys, lang);
  }
  assert.equal(Object.keys(localizedNotices).length, 12);
});

test('statements review records a look and never pays out', async () => {
  assert.equal(reviewRoute.path, '/api/statements/review');
  assert.equal(reviewRoute.payout, false);
  assert.equal(reviewRoute.path.includes('payout'), false);
  const server = createPreviewServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const {port} = server.address();
  const base = `http://127.0.0.1:${port}`;
  const original = globalThis.fetch;
  globalThis.fetch = (url, init) => {
    const value = String(url);
    if (value.includes('workers.dev') || value.includes('ai.replai.sh')) throw new Error('preview tried to reach ' + value);
    return original(url, init);
  };
  try {
    const body = JSON.stringify({created: '2026-11-01T00:00:00.000Z', currency: 'USD', commission_minor: 480, status: 'eligible'});
    const first = await (await fetch(base + '/api/statements/review', {method: 'POST', headers: {'Content-Type': 'application/json'}, body})).json();
    const second = await (await fetch(base + '/api/statements/review', {method: 'POST', headers: {'Content-Type': 'application/json'}, body})).json();
    assert.equal(first.reviewed, true);
    assert.equal(first.payout, false);
    assert.equal(first.commissionApproved, false);
    assert.equal(first.status, 'eligible');
    assert.equal(second.reviewedAt, first.reviewedAt);
    const listed = await (await fetch(base + '/api/statements/review')).json();
    assert.equal(listed.payout, false);
    assert.equal(listed.reviews.length, 1);
    const payoutIntent = await fetch(base + '/api/statements/review', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({created: '2026-11-02', currency: 'USD', commission_minor: 1, payout: true})});
    assert.equal(payoutIntent.status, 403);
    assert.equal((await payoutIntent.json()).payout, false);
    const invented = await fetch(base + '/api/payout', {method: 'POST', body: '{}'});
    assert.equal(invented.status, 404);
    assert.equal((await fetch(base + '/api/statements/review')).headers.get('x-masso-preview'), 'local-only');
  } finally {
    globalThis.fetch = original;
    await new Promise(resolve => server.close(resolve));
  }
});

test('preview refuses a production partner origin and keeps relative staging calls local', () => {
  assert.throws(() => createPreviewServer({origin: 'https://ai.replai.sh'}), /preview_refuses_production_partner_origin/);
  assert.throws(() => createPreviewServer({origin: 'https://masso-partners.wuyumo.workers.dev'}), /preview_refuses_production_partner_origin/);
  assert.equal(isProductionPartnerHost('masso-partners-staging.example'), false);
  assert.equal(partnerApiURL('policy', ''), '/api/policy');
  assert.equal(partnerApiURL('statements/review', 'https://masso-partners-staging.example'), 'https://masso-partners-staging.example/api/statements/review');
  assert.throws(() => partnerApiURL('statements/review', 'https://ai.replai.sh/partners/api/app'), /preview_refuses_production_partner_origin/);
  assert.throws(() => assertPartnerOriginAllowed('https://masso-partners.wuyumo.workers.dev/api'), /preview_refuses_production_partner_origin/);
  const server = createPreviewServer({origin: 'https://masso-partners-staging.example'});
  assert.equal(typeof server.close, 'function');
  const source = read('preview-server.mjs') + read('src/App.tsx');
  assert.equal(source.includes('workers.dev'), false);
  assert.equal(source.includes('ai.replai.sh'), false);
});

test('failed logout drops private partner views', () => {
  const cleared = clearPrivateSession();
  assert.equal(cleared.mode, 'public');
  assert.equal(cleared.data, null);
  assert.equal(cleared.email, '');
  assert.equal(cleared.name, '');
  assert.equal(cleared.privateVisible, false);
  const source = read('src/App.tsx');
  const logout = source.slice(source.indexOf('async function logout'), source.indexOf('const closedLogin'));
  assert.match(logout, /catch[\s\S]*clearSession/);
  assert.match(source, /clearPrivateSession/);
  assert.equal(source.includes('id="panel-overview"'), true);
  assert.match(source, /if \(mode !== 'private' \|\| !data\)/);
});

test('statement review copy stays unpaid and commission is not an approved term', () => {
  assert.equal(commissionConfig.approved, false);
  assert.equal(commissionConfig.basisPointsApproved, false);
  assert.equal(commissionConfig.configurable, true);
  assert.equal(localDemo.settlements.length, 0);
  assert.equal(statementPreview.settlements.length, 1);
  assert.equal(statementPreview.mock, true);
  assert.match(localizedNotices.en.reviewNote, /does not confirm or send a payout/);
  assert.match(notices.settlementReadonly, /cannot confirm or send a payout/);
  const source = read('src/App.tsx');
  assert.match(source, /mark-reviewed/);
  assert.match(source, /statements\/review/);
  assert.equal(source.includes('/api/payout'), false);
  assert.equal(source.includes('commissionBps'), false);
});
