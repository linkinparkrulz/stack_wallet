import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/utilities/signed_message.dart';

void main() {
  const signature =
      "H3hQ0mV0c2lnbmF0dXJlLXdpdGgtc2l4dHktZml2ZS1ieXRlcy1pbi1iYXNlNjQtZm9y"
      "bWF0LTEyMzQ1Njc4OTA=";
  const signed = SignedMessage(
    message: "Hello from +alice\n\nSecond paragraph: yes",
    address: "1JDdmqFLhpzcUwPeinhJbUPw4Co3aWLyzW",
    signature: signature,
  );

  void expectSigned(SignedMessage? actual, [String? message]) {
    expect(actual, isNotNull);
    expect(actual!.message, message ?? signed.message);
    expect(actual.address, signed.address);
    expect(actual.signature, signature);
  }

  test("writes the block that Samourai and paymentcode.io read", () {
    expect(
      signed.format("Bitcoin"),
      "-----BEGIN BITCOIN SIGNED MESSAGE-----\n"
      "Hello from +alice\n\nSecond paragraph: yes\n"
      "-----BEGIN BITCOIN SIGNATURE-----\n"
      "Version: Bitcoin-qt (1.0)\n"
      "Address: 1JDdmqFLhpzcUwPeinhJbUPw4Co3aWLyzW\n"
      "\n"
      "$signature\n"
      "-----END BITCOIN SIGNATURE-----",
    );
  });

  test("reads back what it writes, with other text around it", () {
    final text = signed.format("Bitcoin");
    expectSigned(SignedMessage.tryParse(text));
    expectSigned(SignedMessage.tryParse("see below:\n\n$text\n\nthanks"));
  });

  test("reads a block without headers", () {
    expectSigned(
      SignedMessage.tryParse(
        "-----BEGIN BITCOIN SIGNED MESSAGE-----\n"
        "hi\n"
        "-----BEGIN SIGNATURE-----\n"
        "${signed.address}\n"
        "$signature\n"
        "-----END BITCOIN SIGNED MESSAGE-----",
      ),
      "hi",
    );
  });

  test("a message can quote another signed message", () {
    final outer = SignedMessage(
      message: "I agree with\n${signed.format("Bitcoin")}\nof yesterday",
      address: signed.address,
      signature: signature,
    );
    expectSigned(
      SignedMessage.tryParse(outer.format("Bitcoin")),
      outer.message,
    );
  });

  test("offers the message as it was before a Windows clipboard", () {
    final parsed = SignedMessage.tryParse(
      signed.format("Bitcoin").replaceAll("\n", "\r\n"),
    )!;
    expect(parsed.address, signed.address);
    expect(parsed.signature, signature);
    expect(parsed.messageCandidates, contains(signed.message));
  });

  test("other text is not a signed message", () {
    for (final text in [
      "",
      "hello",
      signature,
      "-----BEGIN BITCOIN SIGNED MESSAGE-----\nhello",
      "-----BEGIN BITCOIN SIGNED MESSAGE-----\nhello\n"
          "-----BEGIN BITCOIN SIGNATURE-----\nVersion: 1\n"
          "-----END BITCOIN SIGNATURE-----",
    ]) {
      expect(SignedMessage.tryParse(text), isNull, reason: text);
    }
  });
}
