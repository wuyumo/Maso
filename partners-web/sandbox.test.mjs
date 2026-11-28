import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8');

test('debug referral base aims at staging and release keeps the production relay', () => {
  const referral = read('Maso/Data/SubscriptionManager.swift');
  const relay = read('backend/shared/partner-relay.mjs');
  assert.match(relay, /const origin = 'https:\/\/masso-partners\.wuyumo\.workers\.dev';/);
  assert.match(referral, /https:\/\/ai\.replai\.sh\/partners\/api\/app\//);
  assert.match(referral, /https:\/\/masso-partners-staging\.wuyumo\.workers\.dev\/api\/app\//);
  assert.match(referral, /case \.sandbox, \.xcode:\s*return "Sandbox"/);
  assert.match(referral, /guard offer\.redemptionURL\.scheme == "https", offer\.redemptionURL\.host == "apps\.apple\.com"/);
  assert.match(referral, /offer\.redemptionURL\.path == "\/redeem"/);
  assert.match(referral, /static let yearlyProductID = "com\.yumowu\.maso\.pro\.yearly"/);
  assert.equal(referral.includes('polar.sh'), false);
  const baseFn = referral.slice(referral.indexOf('static var base'), referral.indexOf('static var usesStagingService'));
  assert.match(baseFn, /return stagingBase/);
  assert.match(baseFn, /return productionBase/);
  assert.equal(baseFn.includes('masso-partners.wuyumo.workers.dev/api'), false);
});

test('claim, redemption sheet, and settings entry do not change the price', () => {
  const paywall = read('Maso/Views/Screens/PaywallScreen.swift');
  const settings = read('Maso/Views/Screens/SettingsScreen.swift');
  const sheet = paywall.slice(paywall.indexOf('struct ReferralCodeSheet'));
  assert.match(sheet, /\.offerCodeRedemption\(isPresented: \$redemptionShown\)/);
  assert.match(sheet, /ReferralCheck\.checked/);
  assert.match(sheet, /ReferralCheck\.redeemTapped/);
  assert.match(sheet, /ReferralCheck\.redemptionFinished/);
  assert.match(sheet, /accessibilityIdentifier\("referral\.redeem"\)/);
  assert.equal(sheet.includes('.purchase('), false);
  assert.equal(sheet.includes('product.price'), false);
  assert.match(paywall, /accessibilityIdentifier\("paywall\.referral"\)/);
  assert.match(settings, /Referral code/);
  assert.match(settings, /accessibilityIdentifier\("settings\.referral"\)/);
  assert.match(settings, /PartnerReferral\.debugReferralEntry/);
  const referral = read('Maso/Data/SubscriptionManager.swift');
  assert.match(referral, /enum ReferralCheck/);
  assert.match(referral, /codeEntryChangedPrice: false/);
  assert.match(referral, /presentRedemptionSheet: false/);
  assert.match(referral, /request\("register"/);
  assert.match(referral, /request\("claim"/);
  assert.match(referral, /request\("transaction"/);
});

test('purchase still runs when referral reporting fails', () => {
  const referral = read('Maso/Data/SubscriptionManager.swift');
  const purchase = referral.slice(referral.indexOf('func purchase(_ product: Product)'), referral.indexOf('// MARK: - Restore'));
  assert.match(purchase, /product\.purchase\(options: options\)/);
  assert.equal(purchase.includes('try await PartnerReferral.claim'), false);
  assert.match(purchase, /PartnerReferral\.report\(verification\)/);
  const reportStart = referral.indexOf('static func report(');
  const report = referral.slice(reportStart, referral.indexOf('enum ReferralCheck', reportStart));
  assert.match(report, /catch \{ sent\.remove\(key\) \}/);
  assert.equal(report.includes('throw'), false);
  assert.match(report, /request\("transaction"/);
});
