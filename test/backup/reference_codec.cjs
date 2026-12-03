// Exact pinned RN modules, transpiled in memory; no RN checkout mutations.
// Generate public synthetic fixtures:
//   node test/backup/reference_codec.cjs /path/to/RN > test/backup/fixtures/rn.json
// Verify Dart output: same command with --verify-stdin and JSON on stdin.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { execFileSync } = require('node:child_process');
const { createRequire } = require('node:module');
const repo = path.resolve(process.argv[2]);
const revision = 'e11279787b4a7374e44593defee3878df426bc6d';
const rootRequire = createRequire(path.join(repo, 'packages/local-first/package.json'));
const ts = rootRequire('typescript');
const cache = new Map();
function load(name) {
  if (cache.has(name)) return cache.get(name).exports;
  const source = execFileSync('git', ['show', `${revision}:${name}`], { cwd: repo, encoding: 'utf8' });
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const module = { exports: {} };
  cache.set(name, module);
  const requireSource = (id) => id.startsWith('.')
    ? load(path.posix.normalize(path.posix.join(path.posix.dirname(name), `${id}.ts`)))
    : rootRequire(id);
  vm.runInThisContext(`(function(require,module,exports){${compiled}\n})`, { filename: name })(
    requireSource, module, module.exports,
  );
  return module.exports;
}
const archive = load('packages/local-first/src/backup/archive.ts');
const bundle = load('packages/local-first/src/backup/bundle.ts');
const phraseModule = load('packages/local-first/src/backup/phrase.ts');
if (process.argv.includes('--verify-stdin')) {
  const input = JSON.parse(fs.readFileSync(0, 'utf8'));
  const openedArchive = archive.verifyBackupArchive(input.archive, input.phrase);
  const openedBundle = bundle.verifyBackupBundle(input.bundle, input.phrase);
  if (openedArchive.status !== 'ok' || openedBundle.status !== 'ok' ||
      openedArchive.payload.snapshotJson !== input.snapshotJson ||
      openedBundle.households[0].payload.attachmentsJson !== input.attachmentsJson) {
    throw new Error('Dart -> pinned RN interoperability failed');
  }
  process.stdout.write('Pinned RN verified Dart archive and bundle.\n');
} else {
  const phrase = phraseModule.recoveryPhraseFromEntropyHex('00112233445566778899aabbccddeeff');
  const payload = {
    snapshotJson: JSON.stringify({ schemaVersion: 1, ops: [] }),
    householdId: 'hh_public_fixture_a', deviceId: 'dev_public_fixture', keyEpoch: 1,
    createdAt: '2026-12-03T12:00:00.000Z',
  };
  const sections = [
    { ...payload, householdName: 'Synthetic household A', attachmentsJson: '{"synthetic":"AA=="}' },
    { ...payload, householdId: 'hh_public_fixture_b', householdName: 'Synthetic household B' },
  ];
  const salt = Uint8Array.from({ length: 16 }, (_, i) => i);
  const mobile = archive.createBackupArchive(payload, { phrase, salt }).archive;
  const malformedPayload = archive.createBackupArchive({ ...payload, snapshotJson: 7 }, { phrase, salt }).archive;
  const legacy = archive.createBackupArchive(payload, {
    phrase, salt, kdf: { t: 3, m: 65536, p: 1, dkLen: 32 },
  }).archive;
  // Exercise exact legacy fallback behavior, not just explicit legacy metadata.
  delete legacy.meta.kdf;
  const multi = bundle.createBackupBundle(sections, {
    phrase, salt, createdAt: payload.createdAt, deviceId: payload.deviceId,
  }).bundle;
  process.stdout.write(JSON.stringify({
    provenance: { repository: 'Androkzn/symply-budget', revision,
      generator: 'test/backup/reference_codec.cjs', synthetic: true },
    phrase, payload, sections, mobile, legacy, malformedPayload, bundle: multi,
  }, null, 2) + '\n');
}
