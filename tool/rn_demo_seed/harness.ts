const FIXED = process.env.TODAY!; // YYYY-MM-DD
const RealDate = Date;
const [y, m, d] = FIXED.split('-').map(Number);
class FakeDate extends RealDate {
  constructor(...a: any[]) { if (a.length === 0) super(y, m - 1, d, 12, 0, 0); else super(...(a as [any])); }
  static now() { return new RealDate(y, m - 1, d, 12).getTime(); }
}
(globalThis as any).Date = FakeDate;
const log: any = { expenses: [], incomes: [], goals: [], caps: [], items: [], recurring: [], loans: [], applied: [], mortgage: [], lines: [], contributions: [], wishes: [], entries: [], wishUpdates: [] };
let n = 0;
const cats = (globalThis as any).CATS as string[];
(globalThis as any).localBudgetApi = {
  getCategories: async () => ({ categories: cats.map((name) => ({ id: 'cat:' + name, name })) }),
  getExpenses: async () => ({ expenses: [] }),
  addExpensesBulk: async (_h: string, rows: any[]) => log.expenses.push(...rows),
  setMonthlyGoal: async (_h: string, year: number, month: number, b: any) => log.goals.push({ year, month, ...b }),
  upsertSubBudget: async (_h: string, b: any) => log.caps.push(b),
  createItem: async (_h: string, b: any) => log.items.push(b),
};
(globalThis as any).localSavingsApi = {
  createIncome: async (_h: string, b: any) => log.incomes.push(b),
  createRecurringPayment: async (_h: string, b: any) => log.recurring.push(b),
  applyRecurringPaymentsToMonths: async (_h: string, b: any) => log.applied.push(...b),
  setMemberLine: async (_h: string, b: any) => log.lines.push(b),
  addMemberContribution: async (_h: string, b: any) => log.contributions.push(b),
};
(globalThis as any).localBudgetLoansApi = { upsert: async (_h: string, id: string, b: any) => log.loans.push({ id, ...b }) };
(globalThis as any).localMortgageApi = { create: async (_h: string, b: any) => log.mortgage.push(b) };
(globalThis as any).localWishesApi = {
  create: async (_h: string, b: any) => { log.wishes.push(b); return { id: 'w' + log.wishes.length }; },
  addEntry: async (_h: string, id: string, b: any) => log.entries.push({ id, ...b }),
  update: async (_h: string, id: string, b: any) => log.wishUpdates.push({ id, ...b }),
};
(globalThis as any).getActiveBudgetHouseholdId = () => 'h1';
(globalThis as any).getLocalMemberId = () => 'me';
(globalThis as any).isBudgetDemoLedger = () => true;
(globalThis as any).newLocalId = (p: string) => p + ++n;
(globalThis as any).reportError = (e: any) => { throw e; };
const mod = await import('./seed.ts');
await mod.seedBudgetDemoLedgerIfEmpty();
console.log(JSON.stringify(log));
