import 'package:meta/meta.dart';

/// A message with its signature and signer, as the block of text that Bitcoin
/// wallets exchange:
///
/// ```
/// -----BEGIN BITCOIN SIGNED MESSAGE-----
/// Hello
/// -----BEGIN BITCOIN SIGNATURE-----
/// Version: Bitcoin-qt (1.0)
/// Address: 1JDdmqFLhpzcUwPeinhJbUPw4Co3aWLyzW
///
/// H2r...=
/// -----END BITCOIN SIGNATURE-----
/// ```
@immutable
class SignedMessage {
  const SignedMessage({
    required this.message,
    required this.address,
    required this.signature,
  });

  final String message;

  /// Empty if the block does not say who signed it.
  final String address;

  final String signature;

  static final _block = RegExp(
    r"-----BEGIN [^\n-]*SIGNED MESSAGE-----[ \t]*\r?\n"
    // Greedy: a message can quote another signed message.
    r"([\s\S]*)\r?\n"
    r"-----BEGIN [^\n-]*SIGNATURE-----"
    r"([\s\S]*?)"
    r"-----END [^\n-]*-----",
    caseSensitive: false,
  );

  static final _header = RegExp(r"^([A-Za-z][A-Za-z -]*):\s*(.*)$");

  /// Reads the signed message in [text], or null if there is none.
  static SignedMessage? tryParse(String text) {
    final match = _block.firstMatch(text);
    if (match == null) return null;

    String address = "";
    final List<String> body = [];
    for (final line in match.group(2)!.split("\n").map((e) => e.trim())) {
      if (line.isEmpty) continue;
      final header = _header.firstMatch(line);
      if (header == null) {
        body.add(line);
      } else if (header.group(1)!.toLowerCase() == "address") {
        address = header.group(2)!;
      }
    }
    if (body.isEmpty) return null;

    // Some wallets put the address on a line of its own, above the signature.
    if (address.isEmpty && body.length > 1) address = body.first;

    return SignedMessage(
      message: match.group(1)!,
      address: address,
      signature: body.last,
    );
  }

  /// The texts that may have been signed. Copying between devices and apps can
  /// change line endings and the blank space around a message.
  Set<String> get messageCandidates {
    final unix = message.replaceAll("\r\n", "\n");
    return {message, unix, unix.trim()};
  }

  /// The block for a message signed in a wallet of [coinName].
  String format(String coinName) {
    final name = coinName.toUpperCase();
    return "-----BEGIN $name SIGNED MESSAGE-----\n"
        "$message\n"
        "-----BEGIN $name SIGNATURE-----\n"
        "Version: Bitcoin-qt (1.0)\n"
        "Address: $address\n"
        "\n"
        "$signature\n"
        "-----END $name SIGNATURE-----";
  }
}
