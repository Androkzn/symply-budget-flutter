import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'english_words.dart';

/// RN phrase.ts: generation uses 128-bit entropy (12 English BIP39 words).
/// Reading also accepts the other checksum-valid BIP39 lengths, as RN does.
class RecoveryPhrase {
  static final _indices = {
    for (var i = 0; i < bip39EnglishWords.length; i++) bip39EnglishWords[i]: i,
  };

  static String normalize(String phrase) => phrase
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .join(' ');

  static Future<String> generate() async {
    final random = Random.secure();
    final entropy = Uint8List.fromList(
      List.generate(16, (_) => random.nextInt(256)),
    );
    try {
      return await fromEntropy(entropy);
    } finally {
      entropy.fillRange(0, entropy.length, 0);
    }
  }

  static Future<String> fromEntropy(List<int> entropy) async {
    if (![16, 20, 24, 28, 32].contains(entropy.length) ||
        entropy.any((byte) => byte < 0 || byte > 255)) {
      throw const FormatException('invalid_bip39_entropy');
    }
    final checksum = (await Sha256().hash(entropy)).bytes;
    final entropyBits = entropy.length * 8;
    final checksumBits = entropyBits ~/ 32;
    int bit(int i) => i < entropyBits
        ? (entropy[i ~/ 8] >> (7 - i % 8)) & 1
        : (checksum[0] >> (7 - (i - entropyBits))) & 1;
    final words = <String>[];
    for (var offset = 0; offset < entropyBits + checksumBits; offset += 11) {
      var index = 0;
      for (var i = 0; i < 11; i++) {
        index = (index << 1) | bit(offset + i);
      }
      words.add(bip39EnglishWords[index]);
    }
    return words.join(' ');
  }

  static Future<Uint8List> toEntropy(String phrase) async {
    final words = normalize(phrase).split(' ');
    if (![12, 15, 18, 21, 24].contains(words.length)) {
      throw const FormatException('invalid_recovery_phrase');
    }
    final indices = words.map((word) => _indices[word]).toList();
    if (indices.any((index) => index == null)) {
      throw const FormatException('invalid_recovery_phrase');
    }
    final entropyBits = words.length * 11 * 32 ~/ 33;
    final entropy = Uint8List(entropyBits ~/ 8);
    for (var i = 0; i < entropyBits; i++) {
      final bit = (indices[i ~/ 11]! >> (10 - i % 11)) & 1;
      entropy[i ~/ 8] |= bit << (7 - i % 8);
    }
    // Re-encoding checks every checksum bit; word-list membership alone is unsafe.
    if (await fromEntropy(entropy) != words.join(' ')) {
      entropy.fillRange(0, entropy.length, 0);
      throw const FormatException('invalid_recovery_phrase');
    }
    return entropy;
  }

  static Future<bool> isValid(String phrase) async {
    try {
      final entropy = await toEntropy(phrase);
      entropy.fillRange(0, entropy.length, 0);
      return true;
    } on FormatException {
      return false;
    }
  }
}
