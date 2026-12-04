import 'dart:math';

/// RFC-4122 UUID v4 generator without external package dependencies.
class UuidGenerator {
  static final Random _random = Random.secure();

  /// Generates a lowercase hyphenated UUID v4 string.
  static String v4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    // Set version to 4 (0100xxxx)
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    // Set variant to RFC-4122 (10xxxxxx)
    bytes[8] = (bytes[8] & 0x3F) | 0x80;

    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }
}
