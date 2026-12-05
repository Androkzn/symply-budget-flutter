// AC-BUD-03 / SB-BUD-1 / SB-BUD-3: seeded randomized minor-unit properties.
// Reproduce a failure with: MONEY_SEED=<seed> flutter test test/domain/money_property_test.dart
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';

import 'core_test.dart' show Fixture, account, category, target, uuid;

const cases = 10000;
final seed = int.tryParse(Platform.environment['MONEY_SEED'] ?? '') ?? 20261205;
final currencies = Money.exponents.keys.toList();
final max = Money.maxMinor;

/// Runs [body] [n] times with a per-property deterministic Random; prints the
/// seed, property and case index on the first failure.
void property(
  String name,
  void Function(Random r, int i) body, {
  int n = cases,
}) {
  test('$name ($n cases, seed $seed)', () {
    final r = Random(Object.hash(seed, name));
    var i = 0;
    try {
      for (; i < n; i++) {
        body(r, i);
      }
    } catch (_) {
      // ignore: avoid_print
      print('FAILED property "$name" case $i; rerun with MONEY_SEED=$seed');
      rethrow;
    }
  });
}

/// Random int with magnitude spread across many orders up to [limit].
int anyMinor(Random r, [int limit = Money.maxMinor]) {
  final bits = 1 + r.nextInt(53);
  final v =
      r.nextInt(1 << min(bits, 32)) +
      (bits > 32 ? r.nextInt(1 << (bits - 32)) * 4294967296 : 0);
  final m = v > limit ? v % (limit + 1) : v;
  return r.nextBool() ? -m : m;
}

String groupDigits(String digits, String sep) {
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(sep);
    out.write(digits[i]);
  }
  return out.toString();
}

void main() {
  group('AC-BUD-03 parse/format', () {
    property('toDecimalString -> parse roundtrip, all currencies', (r, _) {
      final c = currencies[r.nextInt(currencies.length)];
      final m = Money(anyMinor(r), currency: c);
      expect(Money.parse(m.toDecimalString(), c), m);
      expect(Money.parse(m.toDecimalString(), c).minor, m.minor);
    });

    property('parse of grouped / comma-decimal renderings roundtrips', (r, _) {
      final c = currencies[r.nextInt(currencies.length)];
      final m = Money(anyMinor(r), currency: c);
      final exp = Money.exponents[c]!;
      final digits = m.minor.abs().toString().padLeft(exp + 1, '0');
      final whole = digits.substring(0, digits.length - exp);
      final frac = digits.substring(digits.length - exp);
      final sign = m.minor < 0 ? '-' : '';
      // en style: 1,234.56
      final en = '$sign${groupDigits(whole, ',')}${exp > 0 ? '.$frac' : ''}';
      expect(Money.parse(en, c), m, reason: en);
      // fr/de style: 1.234,56 and 1 234,56
      for (final g in ['.', ' ', ' ', ' ']) {
        final eu = '$sign${groupDigits(whole, g)}${exp > 0 ? ',$frac' : ''}';
        expect(Money.parse(eu, c, decimalSeparator: ','), m, reason: eu);
      }
    });

    property('fewer fraction digits is equivalent to zero padding', (r, _) {
      final whole = anyMinor(r, 1000000000).abs();
      final c = r.nextBool() ? 'CAD' : 'USD';
      expect(Money.parse('$whole.5', c).minor, whole * 100 + 50);
      expect(Money.parse('$whole', c).minor, whole * 100);
      expect(Money.parse('$whole', 'JPY').minor, whole);
    });

    property('too many decimals rejected', (r, _) {
      final c = currencies[r.nextInt(currencies.length)];
      final exp = Money.exponents[c]!;
      final extra = 1 + r.nextInt(4);
      final frac = List.generate(exp + extra, (_) => r.nextInt(10)).join();
      expect(
        () => Money.parse('${r.nextInt(100000)}.$frac', c),
        throwsA(isA<FormatException>()),
      );
    });

    property('non-numeric / malformed input rejected', (r, _) {
      const junk = [
        'abc',
        '1e3',
        '1.2.3',
        '--1',
        '+-1',
        '1 2',
        '.5',
        '5.',
        '1,23.45',
        r'$1',
        '1_000',
        '0x10',
        'NaN',
        'Infinity',
        '1,2,3',
        '',
        ' ',
        '1.-5',
      ];
      final s = junk[r.nextInt(junk.length)];
      expect(
        () => Money.parse(s, 'CAD'),
        throwsA(isA<FormatException>()),
        reason: s,
      );
    });

    property('overflow beyond 2^53-1 minor units rejected', (r, _) {
      final over =
          BigInt.from(max) + BigInt.one + BigInt.from(r.nextInt(1 << 30));
      final s =
          '${over ~/ BigInt.from(100)}.${(over % BigInt.from(100)).toString().padLeft(2, '0')}';
      expect(() => Money.parse(s, 'CAD'), throwsRangeError);
      expect(() => Money.parse('-$s', 'CAD'), throwsRangeError);
      expect(Money.parse(Money(max).toDecimalString(), 'CAD').minor, max);
    });

    test('unknown currency / bad separator rejected', () {
      expect(() => Money.parse('1', 'XXX'), throwsArgumentError);
      expect(
        () => Money.parse('1', 'CAD', decimalSeparator: ';'),
        throwsArgumentError,
      );
    });
  });

  group('AC-BUD-03 add/subtract', () {
    int small(Random r) => anyMinor(r, max ~/ 4);
    property('commutative, associative, inverse == integer arithmetic', (r, _) {
      final a = small(r), b = small(r), c = small(r);
      final x = Money(a), y = Money(b), z = Money(c);
      expect((x + y).minor, a + b);
      expect((x - y).minor, a - b);
      expect(x + y, y + x);
      expect((x + y) + z, x + (y + z));
      expect(((x + y) + z).minor, a + b + c);
      expect((x + y) - y, x);
      expect(x - y, Money(0) - (y - x));
    });

    property('overflow past +-(2^53-1) is rejected, never wrapped', (r, _) {
      final a = max - r.nextInt(1000);
      final over = 1001 + r.nextInt(1000);
      expect(() => Money(a) + Money(over), throwsRangeError);
      expect(() => Money(-a) - Money(over), throwsRangeError);
      expect((Money(a) + Money(max - a)).minor, max);
    });

    property('sum of many entries equals exact integer sum, no drift', (r, _) {
      final n = 20 + r.nextInt(80);
      var acc = Money(0);
      var ref = BigInt.zero;
      // Mix of near-2^53 magnitudes with offsetting entries keeps partial sums
      // legal while exercising values where doubles lose integer precision.
      for (var k = 0; k < n; k++) {
        final v = k.isEven
            ? max ~/ 3 - r.nextInt(1000)
            : -(max ~/ 3) + r.nextInt(1000);
        acc += Money(v);
        ref += BigInt.from(v);
        expect(BigInt.from(acc.minor), ref);
      }
      // cents-sized entries, the classic 0.1+0.2 drift case
      var cents = Money(0);
      var refCents = 0;
      for (var k = 0; k < n; k++) {
        final v = r.nextInt(20001) - 10000;
        cents += Money.parse(Money(v).toDecimalString(), 'CAD');
        refCents += v;
      }
      expect(cents.minor, refCents);
    }, n: cases);

    test('0.10 + 0.20 is exactly 0.30', () {
      expect(
        Money.parse('0.10', 'CAD') + Money.parse('0.20', 'CAD'),
        Money.parse('0.30', 'CAD'),
      );
    });

    property('currency mismatch rejected', (r, _) {
      final i = r.nextInt(currencies.length);
      final j = (i + 1 + r.nextInt(currencies.length - 1)) % currencies.length;
      expect(
        () =>
            Money(1, currency: currencies[i]) +
            Money(1, currency: currencies[j]),
        throwsArgumentError,
      );
    });
  });

  group('AC-BUD-03 division (half-even)', () {
    property('result is nearest integer to m/d; ties go to even; sign kept', (
      r,
      _,
    ) {
      final m = anyMinor(r);
      final d = r.nextInt(4) == 0
          ? 1 + r.nextInt(12)
          : 1 + anyMinor(r).abs() % max;
      final got = Money(m).divideHalfEven(d).minor;
      // Independent check: |2*q*d - 2*|m|| <= d, equality only for a tie.
      final bm = BigInt.from(m).abs(),
          bd = BigInt.from(d),
          bq = BigInt.from(got).abs();
      final dist = (BigInt.two * bq * bd - BigInt.two * bm).abs();
      expect(dist <= bd, isTrue, reason: 'm=$m d=$d got=$got');
      if (dist == bd) {
        expect(got.isEven, isTrue, reason: 'tie m=$m d=$d got=$got');
      }
      if (m != 0 && got != 0) expect(got.isNegative, m.isNegative);
      // symmetry for negatives
      expect(Money(-m).divideHalfEven(d).minor, -got);
      // exact multiples divide exactly
      expect(
        Money(m.sign * (m.abs() ~/ d) * d).divideHalfEven(d).minor,
        m.sign * (m.abs() ~/ d),
      );
    });

    property('forced ties round to even, incl. negatives', (r, _) {
      final q = r.nextInt(1 << 30);
      final d =
          2 * (1 + r.nextInt(1 << 20)); // even divisor so q*d + d/2 is a tie
      final m = q * d + d ~/ 2;
      final want = q.isEven ? q : q + 1;
      expect(Money(m).divideHalfEven(d).minor, want);
      expect(Money(-m).divideHalfEven(d).minor, -want);
    });

    property('invalid divisors rejected', (r, _) {
      for (final d in [0, -1 - r.nextInt(1000), max + 1 + r.nextInt(1000)]) {
        expect(() => Money(5).divideHalfEven(d), throwsArgumentError);
      }
    });

    // No allocation API exists in lib/domain (divideHalfEven is display-only),
    // so there is no parts-sum-back property to assert.
  });

  group('AC-BUD-03 / SB-BUD-3 ledger', () {
    const kinds = ['expense', 'income', 'transfer'];

    property('projectActuals equals integer reference; transfers inert', (
      r,
      _,
    ) {
      final n = r.nextInt(60);
      final entries = <({String kind, Money amount})>[];
      var spent = 0, income = 0, transfers = 0;
      for (var k = 0; k < n; k++) {
        final kind = kinds[r.nextInt(3)];
        final v = r.nextInt(5000000);
        entries.add((kind: kind, amount: Money(v)));
        switch (kind) {
          case 'expense':
            spent += v;
          case 'income':
            income += v;
          default:
            transfers += v;
        }
      }
      final got = projectActuals(entries, 'CAD');
      expect(got.spent.minor, spent);
      expect(got.income.minor, income);
      expect(got.transfers.minor, transfers);
      final without = projectActuals(
        entries.where((e) => e.kind != 'transfer'),
        'CAD',
      );
      expect(got.spent, without.spent);
      expect(got.income, without.income);
    });

    property('projectAccountBalance equals integer model; transfers conserve', (
      r,
      _,
    ) {
      const ids = ['a', 'b', 'c'];
      final opening = {for (final id in ids) id: r.nextInt(1000000)};
      final entries =
          <
            ({String kind, Money amount, String accountId, String? toAccountId})
          >[];
      final model = Map.of(opening);
      for (var k = 0, n = r.nextInt(50); k < n; k++) {
        final kind = kinds[r.nextInt(3)];
        final from = ids[r.nextInt(3)];
        final to = ids[(ids.indexOf(from) + 1 + r.nextInt(2)) % 3];
        final v = r.nextInt(300000);
        entries.add((
          kind: kind,
          amount: Money(v),
          accountId: from,
          toAccountId: kind == 'transfer' ? to : null,
        ));
        switch (kind) {
          case 'income':
            model[from] = model[from]! + v;
          case 'expense':
            model[from] = model[from]! - v;
          default:
            model[from] = model[from]! - v;
            model[to] = model[to]! + v;
        }
      }
      var total = 0;
      for (final id in ids) {
        final b = projectAccountBalance(
          accountId: id,
          openingBalance: Money(opening[id]!),
          entries: entries,
        );
        expect(b.minor, model[id], reason: id);
        total += b.minor;
      }
      // Transfers conserve the sum: total == openings + income - expense.
      var expected = opening.values.fold(0, (a, b) => a + b);
      for (final e in entries) {
        if (e.kind == 'income') expected += e.amount.minor;
        if (e.kind == 'expense') expected -= e.amount.minor;
      }
      expect(total, expected);
    });

    property('folded op-log: monthSummary and balances match model', (r, i) {
      final f = Fixture()..household();
      var spent = 0, income = 0, transfers = 0;
      var chequing = 100000, savings = 50000;
      for (var k = 0, n = 1 + r.nextInt(12); k < n; k++) {
        final kind = kinds[r.nextInt(3)];
        final v = 1 + r.nextInt(200000);
        final fromChequing = r.nextBool();
        f.transaction(
          uuid(1000 + k),
          kind,
          v,
          source: fromChequing ? account : target,
          destination: fromChequing ? target : account,
          categoryId: category,
        );
        final bal = fromChequing ? 1 : -1;
        switch (kind) {
          case 'expense':
            spent += v;
            if (fromChequing) {
              chequing -= v;
            } else {
              savings -= v;
            }
          case 'income':
            income += v;
            if (fromChequing) {
              chequing += v;
            } else {
              savings += v;
            }
          default:
            transfers += v;
            chequing -= bal * v;
            savings += bal * v;
        }
      }
      final view = f.view;
      final s = monthSummary(view, '2026-11');
      expect(s.totals.spent.minor, spent);
      expect(s.totals.income.minor, income);
      expect(s.transfers.minor, transfers);
      expect(s.totals.remaining.minor, 40000 - spent);
      expect(accountBalance(view, account).minor, chequing);
      expect(accountBalance(view, target).minor, savings);

      // Adding a transfer never changes spending/income/remaining.
      f.transaction(uuid(5000), 'transfer', 1 + r.nextInt(100000));
      final s2 = monthSummary(f.view, '2026-11');
      expect(s2.totals.spent, s.totals.spent);
      expect(s2.totals.income, s.totals.income);
      expect(s2.totals.remaining, s.totals.remaining);
    }, n: cases);
  });
}
