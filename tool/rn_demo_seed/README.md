# RN demo seed fixtures (AC-DEMO-01)

`test/demo/fixtures/rn_demo_seed_<today>.json` are what RN e112797
`src/features/budget/local/demoSeed.ts` writes when "today" is fixed. They are
generated from the RN source itself, so the Flutter port is checked against
RN, not against a transcription. To regenerate (Bun required, RN repo read-only):

```sh
mkdir -p /tmp/rnseed && cp tool/rn_demo_seed/*.ts /tmp/rnseed/ && cd /tmp/rnseed
git -C ~/Desktop/"Symply Budget" show e112797:src/features/budget/local/demoSeed.ts \
  | sed -E '/^import /d' > seed.ts
TODAY=2026-12-06 bun run.ts > d1206.json   # raw API calls; reshape as in the fixture
```

The fixture is the raw call log reshaped into rows: expenses
`[date, cents, category, vendor, title]`, incomes `[date, cents, source, label]`,
and so on (see the keys of an existing fixture).
