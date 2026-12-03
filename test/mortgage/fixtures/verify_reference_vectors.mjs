// Test-only fixture regeneration. No sibling repository is needed to run Dart tests.
// Usage: node test/mortgage/fixtures/verify_reference_vectors.mjs IONIC_ROOT RN_ROOT
// It reads both engines, requires identical results, and writes this fixture only.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';

const [ionic, rn] = process.argv.slice(2);
if (!ionic || !rn) throw Error('Supply Ionic and RN roots');
const sources = [];
function load(root, relative, engine) {
  const source = fs.readFileSync(path.join(root, relative), 'utf8');
  sources.push({ repository: root === ionic ? 'Ionic' : 'React Native', file: relative,
    sha256: crypto.createHash('sha256').update(source).digest('hex') });
  let code = stripTypeScriptTypes(source);
  code = code.replace(/import[\s\S]*?from\s*['"][^'"]+['"];?/g, '');
  const names = [...code.matchAll(/export (?:function|const) (\w+)/g)].map(m => m[1]);
  code = code.replace(/export /g, '');
  const exports = {};
  vm.runInNewContext(code + '\nObject.assign(exports, {' + names.join(',') + '});', { exports, ...engine });
  return exports;
}
const a = load(ionic, 'app/src/app/features/mortgage/logic/amortization.ts');
const b = load(rn, 'src/features/mortgage/amortization.ts');
const sa = load(ionic, 'app/src/app/features/mortgage/logic/mortgageScenario.ts', a);
const sb = load(rn, 'src/screens/budget/mortgage/mortgageScenario.ts', b);
const ra = load(ionic, 'app/src/app/features/mortgage/logic/localMortgageReconciliation.ts', a);
const rb = load(rn, 'src/features/budget/local/mortgage/localMortgageReconciliation.ts', b);
const vectors = [];
function add(id, operation, args, execute = (e, s, r) => (e[operation] ?? s[operation] ?? r[operation])(...args)) {
  const expected = execute(a, sa, ra);
  const other = execute(b, sb, rb);
  if (JSON.stringify(expected) !== JSON.stringify(other)) throw Error(`Reference mismatch: ${id}`);
  vectors.push({ id, operation, args, expected });
}
for (const [compounding, rate] of [['semi_annual', .05], ['monthly', .0409], ['semi_annual', 0]]) {
  for (const frequency of Object.keys(a.PAYMENTS_PER_YEAR)) {
    const n = a.paymentsPerYear(frequency);
    const i = a.periodicRate(rate, n, compounding);
    const N = 25 * n;
    const pmt = a.levelPayment(500000, i, N);
    const prefix = `${compounding}-${rate}-${frequency}`;
    add(`${prefix}-rate`, 'periodicRate', [rate, n, compounding]);
    add(`${prefix}-payment`, 'levelPayment', [500000, i, N]);
    add(`${prefix}-balance60`, 'balanceAfter', [500000, i, a.roundCents(pmt), 60]);
    add(`${prefix}-remaining`, 'remainingPeriods', [500000, i, a.roundCents(pmt)]);
    add(`${prefix}-schedule`, 'scheduleSnapshot', [{principal:500000, nominalAnnual:rate, frequency, compounding, amortizationMonths:300}], (e) => {
      const rows = e.buildSchedule({principal:500000, nominalAnnual:rate, frequency, compounding, amortizationMonths:300});
      return {length:rows.length, rows:[rows[0], rows[59], rows.at(-1)]};
    });
  }
}
const monthly = a.roundCents(a.levelPayment(500000, a.periodicRate(.05,12,'semi_annual'),300));
for (const [frequency, divisor] of [['accel_biweekly',2], ['accel_weekly',4]]) {
  const pmt = a.roundCents(monthly / divisor);
  add(`${frequency}-payment`, 'roundCents', [monthly / divisor]);
  add(`${frequency}-payoff`, 'remainingPeriods', [500000,a.periodicRate(.05,a.paymentsPerYear(frequency),'semi_annual'),pmt]);
  const args = {principal:500000, nominalAnnual:.05, frequency, compounding:'semi_annual', amortizationMonths:300,paymentOverride:pmt};
  add(`${frequency}-override-schedule`, 'scheduleSnapshot', [args], e => {
    const rows=e.buildSchedule(args);return {length:rows.length,rows:[rows[0],rows[59],rows.at(-1)]};
  });
}
for (const [balance, rate, days] of [[976000,.0409,14],[100000,.05,30],[100000,.05,366],[100000,.05,0],[100000,0,14],[976000,.0409,7]]) {
  add(`actual365-${balance}-${rate}-${days}`,'dailySimpleInterest',[balance,rate,days]);
}
const i = a.periodicRate(.05,12,'semi_annual');
const afterLump = a.balanceAfter(500000,i,monthly,60)-50000;
const actualRemaining = a.remainingPeriods(afterLump,i,monthly);
add('renewal-after-lump-remaining','remainingPeriods',[afterLump,i,monthly]);
add('renewal-after-lump-payment','reAmortizePayment',[afterLump,.06,actualRemaining,12,'semi_annual']);
add('renewal-frequency-change','reAmortizePayment',[afterLump,.06,actualRemaining/12*26,26,'semi_annual']);
add('renewal-zero','reAmortizePayment',[afterLump,0,actualRemaining,12,'semi_annual']);
for (const pmt of [999,1000,1001]) add(`trigger-${pmt}`,'remainingPeriods',[100000,.01,pmt]);
for (const comp of ['semi_annual','monthly']) {
  const target=a.levelPayment(400000,a.periodicRate(.0525,12,comp),300);
  add(`solve-${comp}`,'solveNominalRate',[400000,target,12,300,comp]);
  add(`effective-${comp}`,'effectiveAnnualRate',[.05,12,comp]);
}
add('solve-zero','solveNominalRate',[120000,1000,12,120,'semi_annual']);
for(const value of [1.0051,1.0049,-1.125,1.125]) add(`round-${value}`,'roundCents',[value]);
for(const rate of [0,.03,.05,.07,.3]) {
  const seed={currentBalance:500000,currentEquity:100000,currentPayment:monthly,currentNominal:.05,frequency:'monthly',compounding:'semi_annual',remainingAmortizationMonths:300,paymentsToMaturity:60};
  add(`scenario-${rate}`,'computeRateScenario',[seed,rate]);
}
for(const rate of [.005,.05,.25]) add(`ladder-${rate}`,'buildRateLadder',[rate,300,25]);
const steps=[{kind:'payments',i:.04/26,payment:1200,count:10},{kind:'payments',i:.05/26,payment:1200,count:8},{kind:'lump',amount:10000},{kind:'payments',i:.06/26,payment:1200,count:4},{kind:'anchor',balance:185000},{kind:'payments',i:.045/26,payment:1200,count:5}];
add('event-variable-path','walkReconciled',[200000,steps]);
const recon={originalPrincipal:500000,i,payment:monthly,termStartDate:'2025-01-01',statements:[{statementDate:'2025-02-01',closingBalance:499000},{statementDate:'2025-03-01',closingBalance:498000},{statementDate:'2026-01-01',closingBalance:450000}],lumpEvents:[{eventDate:'2025-03-01',amount:3000},{eventDate:'2025-03-15',amount:10000},{eventDate:'2025-05-01',amount:20000}],paymentsPerYearN:12,asOf:'2025-04-01'};
add('statement-anchor-tail','reconcileCurrentBalance',[recon]);
add('statement-confirmed','reconcileCurrentBalance',[{...recon,asOf:'2025-03-01'}]);
add('no-anchor','reconcileCurrentBalance',[{...recon,statements:[]}]);
add('same-date-last-wins','reconcileCurrentBalance',[{...recon,asOf:'2025-03-01',statements:[{statementDate:'2025-03-01',closingBalance:498000},{statementDate:'2025-03-01',closingBalance:497000}]}]);
for(const input of [
  {price:500000,downPayment:25000,originalPrincipal:494000,currentValue:550000,balance:490000},
  {originalPrincipal:500000,balance:490000},
  {originalPrincipal:500000,currentValue:450000,balance:490000}
]) add('equity-'+vectors.length,'equityBreakdown',[input]);
const fixture={
  acceptance:'AC-MORT-01',
  provenance:'Results executed and compared against both checked reference source engines; not copied from the historical design table.',
  sources,
  gaps:[
    'No shared mortgage-golden-vectors.ts exists in either supplied checkout; RN acceptance matrix marks shared evidence MISSING.',
    'Historical GV-1/GV-2/GV-4/GV-10 prose numbers are not authoritative: some disagree with executable formulas.',
    'Reference buildSchedule does not derive accelerated payments automatically; an explicit monthly/2 or monthly/4 override is required.',
    'Actual/365 is a simple-interest primitive. No dated variable schedule or automatic rate-event segmentation is implemented by these clients.',
    'Reference schedules force a final principal true-up even for non-amortizing overrides; remainingPeriods independently reports the trigger.',
    'Reference aggregate forecasts count full payments beyond payoff; dated reconciliation subtracts lump sums after projection without interest adjustment.'
  ],vectors};
fs.writeFileSync(fileURLToPath(new URL('./reference_vectors.json',import.meta.url)),JSON.stringify(fixture,null,2)+'\n');
console.log(`Verified ${vectors.length} vectors against both reference engines.`);
