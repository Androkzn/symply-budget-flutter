// Real Node/OpenSSL reference provider for the opt-in isolated relay gate.
// Private fixture keys remain in this subprocess; no fixture key files/logs.
const crypto = require('node:crypto');
const readline = require('node:readline');
const accounts = new Map();
const enc = bytes => Buffer.from(bytes).toString('base64url');
const dec = value => Buffer.from(value, 'base64url');
const publicKey = key => enc(key.export({type: 'spki', format: 'der'}));
function perform(q) {
  if (q.method === 'create') {
    if (accounts.has(q.account)) throw Error();
    const signing = crypto.generateKeyPairSync('ec', {namedCurve: 'prime256v1'});
    const agreement = crypto.generateKeyPairSync('ec', {namedCurve: 'prime256v1'});
    accounts.set(q.account, {signing, agreement});
    return {signing: publicKey(signing.publicKey), agreement: publicKey(agreement.publicKey)};
  }
  if (q.method === 'verify') {
    return crypto.verify('sha256', dec(q.message), {
      key: crypto.createPublicKey({key: dec(q.publicKey), type: 'spki', format: 'der'}),
      dsaEncoding: 'ieee-p1363',
    }, dec(q.signature));
  }
  const account = accounts.get(q.account);
  if (!account) throw Error();
  if (q.method === 'sign') return enc(crypto.sign('sha256', dec(q.message), {
    key: account.signing.privateKey, dsaEncoding: 'ieee-p1363',
  }));
  if (q.method === 'agree') return enc(crypto.diffieHellman({
    privateKey: account.agreement.privateKey,
    publicKey: crypto.createPublicKey({key: dec(q.publicKey), type: 'spki', format: 'der'}),
  }));
  throw Error();
}
readline.createInterface({input: process.stdin}).on('line', line => {
  let q;
  try {
    q = JSON.parse(line);
    const value = perform(q);
    process.stdout.write(JSON.stringify({id: q.id, ok: true, value}) + '\n');
  } catch (_) {
    process.stdout.write(JSON.stringify({id: q?.id, ok: false}) + '\n');
  }
});
