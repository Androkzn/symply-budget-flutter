/// Exact money, compatible with Ionic TR-MONEY-1..3, including on Dart Web.
class Money {
  const Money(this.minor, {this.currency = 'CAD'});

  int get minorUnits => minor;
  Money get absolute {
    validate();
    return _checked(BigInt.from(minor).abs(), currency);
  }

  void validate() {
    if (!exponents.containsKey(currency)) {
      throw ArgumentError('money.unknown_currency');
    }
    if (minor < -maxMinor || minor > maxMinor) {
      throw RangeError('money.overflow');
    }
  }

  static const maxMinor = 9007199254740991;
  static const exponents = {
    'CAD': 2,
    'USD': 2,
    'EUR': 2,
    'GBP': 2,
    'MXN': 2,
    'CHF': 2,
    'JPY': 0,
  };
  final int minor;
  final String currency;

  factory Money.fromJson(Object? input) {
    if (input is! Map ||
        input.length != 2 ||
        input['minor'] is! int ||
        input['currency'] is! String) {
      throw ArgumentError('money.not_integer');
    }
    final value = Money(
      input['minor'] as int,
      currency: input['currency'] as String,
    );
    value.validate();
    return value;
  }

  factory Money.parse(
    String input,
    String currency, {
    String decimalSeparator = '.',
  }) {
    final exponent = exponents[currency];
    if (exponent == null) throw ArgumentError('money.unknown_currency');
    if (decimalSeparator != '.' && decimalSeparator != ',') {
      throw ArgumentError('money.invalid_format');
    }
    final decimal = RegExp.escape(decimalSeparator);
    final group = decimalSeparator == '.' ? ',' : r'\.';
    final match = RegExp(
      '^([+-])?(\\d{1,3}(?:[$group\\s\\u00a0\\u202f]\\d{3})+|\\d+)(?:$decimal(\\d+))?\$',
    ).firstMatch(input.trim());
    if (match == null) throw FormatException('money.invalid_format');
    final fraction = match[3] ?? '';
    if (fraction.length > exponent) {
      throw FormatException('money.too_many_decimals');
    }
    final whole = match[2]!.replaceAll(RegExp('[^0-9]'), '');
    var value = BigInt.parse('$whole${fraction.padRight(exponent, '0')}');
    if (match[1] == '-') value = -value;
    return _checked(value, currency);
  }

  static Money _checked(BigInt value, String currency) {
    if (value.abs() > BigInt.from(maxMinor)) throw RangeError('money.overflow');
    return Money(value.toInt(), currency: currency);
  }

  void _same(Money other) {
    validate();
    other.validate();
    if (currency != other.currency) {
      throw ArgumentError('money.currency_mismatch');
    }
  }

  Money operator +(Money other) {
    _same(other);
    return _checked(BigInt.from(minor) + BigInt.from(other.minor), currency);
  }

  Money operator -(Money other) {
    _same(other);
    return _checked(BigInt.from(minor) - BigInt.from(other.minor), currency);
  }

  /// Display only. Never persist rounded allowances as financial truth.
  Money divideHalfEven(int divisor) {
    validate();
    if (divisor <= 0 || divisor > maxMinor) {
      throw ArgumentError('money.invalid_divisor');
    }
    final value = BigInt.from(minor).abs();
    final denominator = BigInt.from(divisor);
    var quotient = value ~/ denominator;
    final twiceRemainder = (value % denominator) * BigInt.two;
    if (twiceRemainder > denominator ||
        (twiceRemainder == denominator && quotient.isOdd)) {
      quotient += BigInt.one;
    }
    return _checked(minor < 0 ? -quotient : quotient, currency);
  }

  String toDecimalString() {
    validate();
    final exponent = exponents[currency]!;
    final digits = minor.abs().toString().padLeft(exponent + 1, '0');
    final split = digits.length - exponent;
    return '${minor < 0 ? '-' : ''}${digits.substring(0, split)}'
        '${exponent == 0 ? '' : '.${digits.substring(split)}'}';
  }

  Map<String, Object> toJson() {
    validate();
    return {'minor': minor, 'currency': currency};
  }

  @override
  bool operator ==(Object other) =>
      other is Money && minor == other.minor && currency == other.currency;
  @override
  int get hashCode => Object.hash(minor, currency);
  @override
  String toString() => '$currency ${toDecimalString()}';
}
