// Local visual preview of the existing Masso partner pages.
// Serves the public client and a frozen read of the public policy.
// Write routes answer locally and never call the production partner service.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { assertPartnerOriginAllowed } from './src/lib/staging.mjs';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), 'dist');
const types = {'.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.svg': 'image/svg+xml', '.woff2': 'font/woff2'};

// Snapshot of the public GET /api/policy response observed 2026-11-13.
// Flags stay closed. commissionBps is copied from that snapshot and is not an approved term.
// This server does not flip registration or campaign switches.
export const publicPolicySnapshot = {
  registrationOpen: false,
  campaignReady: false,
  commissionBps: 2000,
  offer: 'New subscribers: US annual plan $23.99 for the first year, then standard pricing. Eligible introductory trial may apply first. Local prices and availability are confirmed by Apple.',
  maxCodes: 3
};

const writeErrors = {
  'login': 'registration_not_ready',
  'login/verify': 'registration_not_ready',
  'logout': 'sign_in_required',
  'codes': 'campaign_not_ready',
  'codes/status': 'campaign_not_ready'
};

function send(res, status, body, type = 'application/json; charset=utf-8') {
  const buf = Buffer.isBuffer(body) ? body : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
  res.writeHead(status, {
    'Content-Type': type,
    'Cache-Control': 'no-store',
    'Content-Length': buf.length,
    'X-Masso-Preview': 'local-only'
  });
  res.end(buf);
}

function readBody(req, limit = 8000) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', chunk => {
      size += chunk.length;
      if (size > limit) {
        reject(Object.assign(new Error('too_large'), {status: 413}));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

function demoQr(code) {
  const safe = String(code).replace(/[^A-Za-z0-9]/g, '').slice(0, 20) || 'LOCAL';
  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="180" height="180" viewBox="0 0 180 180" role="img" aria-label="Not a scannable code">
  <rect width="180" height="180" fill="#121212"/>
  <text x="90" y="78" text-anchor="middle" font-family="ui-sans-serif,system-ui" font-size="13" font-weight="700" fill="#1ED760">NOT A SCANNABLE CODE</text>
  <text x="90" y="104" text-anchor="middle" font-family="ui-sans-serif,system-ui" font-size="12" fill="#FFFFFF">LOCAL MOCK ${safe}</text>
</svg>`;
}

export function createPreviewServer(options = {}) {
  const origin = options.origin ?? process.env.PARTNER_API_ORIGIN ?? '';
  assertPartnerOriginAllowed(origin);
  const reviews = new Map();
  return http.createServer((req, res) => {
    const url = new URL(req.url || '/', 'http://127.0.0.1');
    if (url.pathname === '/api/policy' && req.method === 'GET') return send(res, 200, publicPolicySnapshot);
    if (url.pathname === '/api/dashboard' && req.method === 'GET') return send(res, 401, {error: 'sign_in_required'});
    if (url.pathname === '/api/statements/review' && req.method === 'GET') {
      return send(res, 200, {reviews: [...reviews.values()], payout: false, commissionApproved: false});
    }
    if (url.pathname === '/api/statements/review' && req.method === 'POST') {
      readBody(req).then(raw => {
        let body = {};
        try { body = raw ? JSON.parse(raw) : {}; } catch { return send(res, 400, {error: 'invalid_json', payout: false}); }
        if (!body || typeof body !== 'object' || Array.isArray(body)) return send(res, 400, {error: 'invalid_json', payout: false});
        if (body.payout === true || body.action === 'payout') return send(res, 403, {error: 'review_is_not_a_payout', payout: false});
        if (typeof body.created !== 'string' || !body.created || typeof body.currency !== 'string' || !body.currency || !Number.isFinite(body.commission_minor)) {
          return send(res, 400, {error: 'invalid_statement', payout: false});
        }
        const key = `${body.created}|${body.currency}|${body.commission_minor}`;
        const row = reviews.get(key) || {
          reviewed: true,
          payout: false,
          commissionApproved: false,
          created: body.created,
          currency: body.currency,
          commission_minor: body.commission_minor,
          status: typeof body.status === 'string' ? body.status : '',
          reviewedAt: new Date().toISOString()
        };
        reviews.set(key, row);
        send(res, 200, row);
      }).catch(error => {
        if (!res.headersSent) send(res, error.status || 400, {error: 'invalid_json', payout: false});
      });
      return;
    }
    if (url.pathname.startsWith('/api/')) {
      const action = url.pathname.slice('/api/'.length);
      if (req.method === 'POST' && action in writeErrors) return send(res, action === 'logout' ? 401 : 403, {error: writeErrors[action]});
      return send(res, 404, {error: 'not_found'});
    }
    const qr = url.pathname.match(/^\/qr\/([A-Za-z0-9]+)\.svg$/);
    if (qr && req.method === 'GET') return send(res, 200, demoQr(qr[1]), 'image/svg+xml');
    let file = url.pathname;
    if (file === '/' || file.startsWith('/r/')) file = '/index.html';
    else if (file === '/terms' || file === '/terms.html') file = '/terms.html';
    const full = path.normalize(path.join(root, file));
    if (!full.startsWith(root) || !fs.existsSync(full) || !fs.statSync(full).isFile()) return send(res, 404, 'Not found', 'text/plain; charset=utf-8');
    send(res, 200, fs.readFileSync(full), types[path.extname(full)] || 'application/octet-stream');
  });
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const port = Number(process.env.PORT || 4173);
  createPreviewServer().listen(port, '127.0.0.1', () => {
    console.log(`Local partner preview http://127.0.0.1:${port}/`);
    console.log('Closed landing, ?preview=verify, ?preview=dashboard, ?preview=statements, ?preview=error, /r/DEMOFIT');
  });
}
