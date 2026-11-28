// Staging selection for the partner portal.
// Relative /api is the default so local preview and a same-origin staging
// Worker stay on the host that served the page. An explicit origin is allowed
// only when it is not the production relay or the production partner Worker.
// This module does not call those hosts.

const productionHosts = new Set([
  'ai.replai.sh',
  'masso-partners.wuyumo.workers.dev',
])

export function isProductionPartnerHost(hostname) {
  return productionHosts.has(String(hostname || '').toLowerCase())
}

export function assertPartnerOriginAllowed(origin) {
  if (!origin) return ''
  let url
  try { url = new URL(origin) } catch { throw new Error('preview_refuses_production_partner_origin') }
  if (url.protocol !== 'https:' || isProductionPartnerHost(url.hostname)) {
    throw new Error('preview_refuses_production_partner_origin')
  }
  return url.origin
}

export function configuredPartnerOrigin() {
  const env = typeof import.meta !== 'undefined' ? import.meta.env : undefined
  const value = env && env.VITE_PARTNER_API_ORIGIN
  return typeof value === 'string' ? value : ''
}

export function partnerApiURL(path, origin = configuredPartnerOrigin()) {
  const suffix = '/api/' + String(path || '').replace(/^\/+/, '')
  const allowed = assertPartnerOriginAllowed(origin)
  return allowed ? allowed + suffix : suffix
}
