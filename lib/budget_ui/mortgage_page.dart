import 'package:material_ui/material_ui.dart';

import '../domain/money.dart';
import '../mortgage/mortgage.dart';
import '../ui_kit/format.dart';

/// Standalone, unsaved mortgage estimate. The parent owns navigation and locking.
class MortgagePage extends StatefulWidget {
  const MortgagePage({this.onLock, super.key});

  final VoidCallback? onLock;

  @override
  State<MortgagePage> createState() => _MortgagePageState();
}

class _MortgagePageState extends State<MortgagePage> {
  final _form = GlobalKey<FormState>();
  final _principal = TextEditingController();
  final _rate = TextEditingController(text: '5');
  final _amortization = TextEditingController(text: '25');
  final _term = TextEditingController(text: '5');
  PaymentFrequency _frequency = PaymentFrequency.monthly;
  Compounding _compounding = Compounding.semiAnnual;
  _Estimate? _estimate;
  String? _error;
  bool _durationInMonths = false;

  // UI resource guard, not a mortgage/business limit: buildSchedule in
  // lib/mortgage/amortization.dart synchronously allocates one row per payment.
  static const _maxScheduleRows = 100000;

  static const _frequencies = {
    PaymentFrequency.monthly: 'Monthly',
    PaymentFrequency.semiMonthly: 'Semi-monthly',
    PaymentFrequency.biweekly: 'Biweekly',
    PaymentFrequency.weekly: 'Weekly',
    PaymentFrequency.accelBiweekly: 'Accelerated biweekly',
    PaymentFrequency.accelWeekly: 'Accelerated weekly',
  };

  @override
  void dispose() {
    for (final field in [_principal, _rate, _amortization, _term]) {
      field.dispose();
    }
    super.dispose();
  }

  void _changed() => setState(() {
    _estimate = null;
    _error = null;
  });

  String? _principalError(String? text) {
    try {
      final money = Money.parse(text ?? '', 'CAD');
      if (money.minor <= 0) return 'Enter a principal greater than 0.';
    } on RangeError {
      return 'Principal exceeds the exact-money limit of CAD '
          '${const Money(Money.maxMinor).toDecimalString()}.';
    } catch (_) {
      return 'Enter a CAD amount with at most 2 decimal places.';
    }
    return null;
  }

  String? _rateError(String? text) {
    final value = double.tryParse(text?.trim() ?? '');
    return value == null || !value.isFinite || value < 0
        ? 'Enter a finite interest rate of 0% or greater.'
        : null;
  }

  // Matches the reference ui durationToMonths: positive years/months,
  // rounded to whole months. Guard conversion before calling round().
  int? _months(String? text) {
    final value = double.tryParse(text?.trim() ?? '');
    if (value == null || !value.isFinite || value <= 0) return null;
    final months = value * (_durationInMonths ? 1 : 12);
    if (!months.isFinite || months < 0.5 || months > Money.maxMinor) {
      return null;
    }
    return months.round();
  }

  String? _durationError(String? text) => _months(text) == null
      ? 'Enter a positive duration that rounds to at least 1 month, '
            'within ${Money.maxMinor} months.'
      : null;

  String? _amortizationError(String? text) {
    final error = _durationError(text);
    if (error != null) return error;
    final count = (_months(text)! / 12 * paymentsPerYear(_frequency)).round();
    return count > _maxScheduleRows
        ? 'This calculator can build at most 100,000 scheduled payments. '
              'Shorten amortization or choose a less frequent payment schedule.'
        : null;
  }

  void _setDurationUnit(bool months) {
    if (months == _durationInMonths) return;
    for (final field in [_amortization, _term]) {
      final canonical = _months(field.text);
      if (canonical != null) {
        field.text = months ? '$canonical' : '${canonical / 12}';
      }
    }
    _durationInMonths = months;
    _changed();
  }

  void _calculate() {
    setState(() {
      _estimate = null;
      _error = null;
    });
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    try {
      // Parse exact user money first; the existing mortgage engine's explicit
      // dollar-double API is the only conversion boundary (unlike the ledger).
      final principal = double.parse(
        Money.parse(_principal.text, 'CAD').toDecimalString(),
      );
      final nominal = double.parse(_rate.text.trim()) / 100;
      final amortizationMonths = _months(_amortization.text)!;
      final n = paymentsPerYear(_frequency);
      final monthlyPayment = levelPayment(
        principal,
        periodicRate(nominal, 12, _compounding),
        amortizationMonths,
      );
      final payment = roundCents(switch (_frequency) {
        PaymentFrequency.accelBiweekly => monthlyPayment / 2,
        PaymentFrequency.accelWeekly => monthlyPayment / 4,
        _ => levelPayment(
          principal,
          periodicRate(nominal, n, _compounding),
          (amortizationMonths / 12 * n).round(),
        ),
      });
      if (payment <= 0 || !payment.isFinite) {
        setState(
          () =>
              _error = 'The payment rounds to zero. Enter a larger principal.',
        );
        return;
      }
      if (remainingPeriods(
            principal,
            periodicRate(nominal, n, _compounding),
            payment,
          ) ==
          null) {
        setState(
          () => _error =
              'The rounded payment does not cover interest. '
              'Enter a larger principal or choose a different payment frequency.',
        );
        return;
      }
      final rows = buildSchedule(
        principal: principal,
        nominalAnnual: nominal,
        frequency: _frequency,
        compounding: _compounding,
        amortizationMonths: amortizationMonths,
        paymentOverride: payment,
      );
      final termMonths = _months(_term.text)!;
      final termPayments = termMonths >= amortizationMonths
          ? rows.length
          : (termMonths / 12 * n).round();
      final termRows = rows.take(termPayments).toList();
      setState(
        () => _estimate = _Estimate(
          payment: payment,
          balance: termRows.last.balance,
          termPrincipal: roundCents(principal - termRows.last.balance),
          termInterest: roundCents(
            termRows.fold(0.0, (sum, row) => sum + row.interest),
          ),
          lifetimeInterest: roundCents(
            rows.fold(0.0, (sum, row) => sum + row.interest),
          ),
          rows: rows,
          termPayments: termRows.length,
          frequency: _frequency,
          termMonths: termMonths,
        ),
      );
    } catch (_) {
      setState(
        () => _error = 'Could not calculate this estimate. Check your inputs and try again.',
      );
    }
  }

  Widget _field(
    String id,
    String label,
    TextEditingController controller,
    String? Function(String?) validator, {
    bool decimal = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ValueKey('mortgage-$id'),
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        helperText: hint,
        border: const OutlineInputBorder(),
      ),
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      validator: validator,
      onChanged: (_) => _changed(),
      textInputAction: TextInputAction.next,
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Mortgage calculator'),
      actions: [
        if (widget.onLock != null)
          IconButton(
            tooltip: 'Sign out',
            onPressed: widget.onLock,
            icon: const Icon(Icons.logout),
          ),
      ],
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Explore your mortgage',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Estimate payments and your balance at the end of a term. Amounts are in CAD.',
                ),
                const SizedBox(height: 16),
                _card(
                  Form(
                    key: _form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _field(
                          'principal',
                          'Mortgage principal (CAD)',
                          _principal,
                          _principalError,
                          decimal: true,
                        ),
                        _field(
                          'rate',
                          'Annual nominal interest rate (%)',
                          _rate,
                          _rateError,
                          decimal: true,
                        ),
                        DropdownButtonFormField<bool>(
                          key: const Key('mortgage-duration-unit'),
                          initialValue: _durationInMonths,
                          decoration: const InputDecoration(
                            labelText: 'Duration unit',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: false,
                              child: Text('Years'),
                            ),
                            DropdownMenuItem(
                              value: true,
                              child: Text('Months'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) _setDurationUnit(value);
                          },
                        ),
                        const SizedBox(height: 16),
                        _field(
                          'amortization',
                          'Amortization (${_durationInMonths ? 'months' : 'years'})',
                          _amortization,
                          _amortizationError,
                          decimal: true,
                          hint: 'Durations are rounded to whole months.',
                        ),
                        _field(
                          'term',
                          'Term (${_durationInMonths ? 'months' : 'years'})',
                          _term,
                          _durationError,
                          decimal: true,
                        ),
                        DropdownButtonFormField<PaymentFrequency>(
                          key: const Key('mortgage-frequency'),
                          initialValue: _frequency,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Payment frequency',
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            for (final entry in _frequencies.entries)
                              DropdownMenuItem(
                                value: entry.key,
                                child: Text(entry.value),
                              ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              _frequency = value;
                              _changed();
                            }
                          },
                        ),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<Compounding>(
                          key: const Key('mortgage-compounding'),
                          initialValue: _compounding,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Compounding convention',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: Compounding.semiAnnual,
                              child: Text('Semi-annual (Canadian fixed)'),
                            ),
                            DropdownMenuItem(
                              value: Compounding.monthly,
                              child: Text('Monthly (contract dependent)'),
                            ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              _compounding = value;
                              _changed();
                            }
                          },
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _frequency.isAccelerated
                              ? 'Accelerated payments use half the monthly payment every two weeks, or a quarter every week.'
                              : 'Regular payments use ${paymentsPerYear(_frequency)} payments per year.',
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _calculate,
                          icon: const Icon(Icons.calculate_outlined),
                          label: const Text('Calculate'),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                if (_estimate == null && _error == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'Enter your loan details and calculate to see an estimate.',
                    ),
                  ),
                if (_estimate case final result?) ..._summary(result),
                const SizedBox(height: 16),
                const Text(
                  'Calculator estimate only · Not saved to your budget. '
                  'The rate and payment frequency are held constant. Interest beyond the term assumes the same rate at renewal. '
                  'Taxes, insurance, fees, prepayments and future rate changes are excluded. '
                  'Match the compounding convention to your mortgage contract.',
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  List<Widget> _summary(_Estimate result) => [
    const SizedBox(height: 16),
    Semantics(
      header: true,
      liveRegion: true,
      child: Text(
        'Your estimate · ${_frequencies[result.frequency]}',
        style: Theme.of(context).textTheme.titleLarge,
      ),
    ),
    const SizedBox(height: 8),
    LayoutBuilder(
      builder: (context, constraints) => Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final stat in [
            ('payment', 'Scheduled payment', _money(result.payment)),
            (
              'balance',
              'Balance after ${_monthDuration(result.termMonths)}',
              _money(result.balance),
            ),
            (
              'principal-paid',
              'Principal repaid in term',
              _money(result.termPrincipal),
            ),
            ('term-interest', 'Interest in term', _money(result.termInterest)),
            (
              'lifetime-interest',
              'Interest to payoff at this rate',
              _money(result.lifetimeInterest),
            ),
            (
              'amortization-summary',
              'Estimated amortization',
              '${result.rows.length} payments · ${_duration(result.rows.length, result.frequency)}',
            ),
          ])
            SizedBox(
              width: constraints.maxWidth >= 600
                  ? (constraints.maxWidth - 12) / 2
                  : constraints.maxWidth,
              child: _card(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(stat.$2),
                    const SizedBox(height: 8),
                    Text(
                      stat.$3,
                      key: ValueKey('mortgage-result-${stat.$1}'),
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
    const SizedBox(height: 12),
    _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Payment breakdown',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'First payment · Principal ${_money(result.rows.first.principal)} · Interest ${_money(result.rows.first.interest)}',
            key: const Key('mortgage-first-split'),
          ),
          const SizedBox(height: 8),
          Text(
            '${result.termPayments} payments in this term. Final payment at payoff may differ due to rounding.',
          ),
          const SizedBox(height: 8),
          Text(
            'Final payment · ${_money(roundCents(result.rows.last.principal + result.rows.last.interest))} · Balance ${_money(result.rows.last.balance)}',
          ),
        ],
      ),
    ),
  ];

  Widget _card(Widget child) => Card(
    elevation: 0,
    color: Theme.of(context).brightness == Brightness.light
        ? const Color(0xfff0faf8)
        : null,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    margin: EdgeInsets.zero,
    child: Padding(padding: const EdgeInsets.all(20), child: child),
  );

  // RN mortgageFormat.ts fmtDollarsPrecise/formatMoney: grouped symbol, 2
  // decimals (this calculator's figures are per-payment/per-term, not the
  // six-figure headline stats that drop cents).
  String _money(double value) =>
      formatMinor((roundCents(value) * 100).round(), 'CAD', decimals: 2);

  String _monthDuration(int months) =>
      months % 12 == 0 ? '${months ~/ 12} years' : '$months months';

  String _duration(int payments, PaymentFrequency frequency) {
    final months = (payments / paymentsPerYear(frequency) * 12).ceil();
    return '${months ~/ 12} years ${months % 12} months';
  }
}

class _Estimate {
  const _Estimate({
    required this.payment,
    required this.balance,
    required this.termPrincipal,
    required this.termInterest,
    required this.lifetimeInterest,
    required this.rows,
    required this.termPayments,
    required this.frequency,
    required this.termMonths,
  });
  final double payment, balance, termPrincipal, termInterest, lifetimeInterest;
  final List<ScheduleRow> rows;
  final int termPayments, termMonths;
  final PaymentFrequency frequency;
}
