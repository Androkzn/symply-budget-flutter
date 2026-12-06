// SB-AI-2 / SB-NATIVE-1 seams. No real provider and no image plugin exist in
// pubspec, so both the extractor and the picker are interfaces.
import 'dart:typed_data';

import 'receipt_draft.dart';

/// RN BudgetReceiptScanScreen sources: camera, library and Drive
/// (useAttachmentSources.tsx). Picking needs plugins that are not installed.
enum ReceiptSource { camera, library, files }

class ReceiptImage {
  const ReceiptImage(this.bytes, {this.mimeType = 'image/jpeg'});
  final Uint8List bytes;
  final String mimeType;
}

/// Gap: no camera/gallery plugin in pubspec. A null result means the member
/// dismissed the picker (nothing happens).
abstract interface class ReceiptImagePicker {
  Future<ReceiptImage?> pick(ReceiptSource source);
}

/// RN `generateStructuredByok` (localByokClient.ts:632) behind an interface.
/// Implementations may throw; the session treats any throw as "no draft".
abstract interface class ReceiptExtractor {
  Future<RawReceipt> extract(ReceiptImage image);
}

/// Deterministic fake: the same bytes always give the same receipt. Counts
/// calls so tests can prove a gate denial never reached it.
class FakeReceiptExtractor implements ReceiptExtractor {
  FakeReceiptExtractor({RawReceipt? receipt, this.error})
    : receipt = receipt ?? sampleReceipt;
  final RawReceipt receipt;
  final Object? error;
  int calls = 0;

  static const sampleReceipt = RawReceipt(
    vendor: 'Corner Market',
    purchaseDate: '2026-01-02',
    currency: 'CAD',
    items: [
      RawReceiptItem(
        name: 'MILK 2L',
        amount: 549,
        tax: 0,
        category: 'Groceries',
      ),
      RawReceiptItem(
        name: 'DISH SOAP',
        amount: 399,
        saved: 100,
        tax: 46,
        category: 'Groceries',
      ),
    ],
  );

  @override
  Future<RawReceipt> extract(ReceiptImage image) async {
    calls++;
    if (error != null) throw error!;
    return receipt;
  }
}

/// Returns one fixed image, as a fake of the (absent) camera/gallery plugins.
class FakeReceiptImagePicker implements ReceiptImagePicker {
  FakeReceiptImagePicker([Uint8List? bytes])
    : _image = ReceiptImage(bytes ?? Uint8List.fromList([1, 2, 3]));
  final ReceiptImage _image;
  @override
  Future<ReceiptImage?> pick(ReceiptSource source) async => _image;
}
