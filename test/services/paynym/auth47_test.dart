import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/utilities/auth47.dart';

void main() {
  group('Auth47Request.tryParse', () {
    test('reads a request with an unencoded callback', () {
      final request = Auth47Request.tryParse(
        "auth47://n0nce?c=https://example.com/callback&e=1900000000"
        "&r=https://example.com/callback",
      )!;
      expect(request.nonce, "n0nce");
      expect(request.callback, Uri.parse("https://example.com/callback"));
      expect(request.domain, "example.com");
      expect(request.expiry, 1900000000);
      expect(
        request.challenge,
        "auth47://n0nce?r=https://example.com/callback&e=1900000000",
      );
    });

    test('signs the callback as resource when r is missing', () {
      final request = Auth47Request.tryParse(
        "  AUTH47://abc?c=https://example.com/cb  ",
      )!;
      expect(request.expiry, isNull);
      expect(request.challenge, "auth47://abc?r=https://example.com/cb");
    });

    test('keeps a resource that is not a URL', () {
      final request = Auth47Request.tryParse(
        "auth47://abc?r=srbn&c=https://example.com/cb",
      )!;
      expect(request.challenge, "auth47://abc?r=srbn");
    });

    test('rejects anything else', () {
      for (final uri in [
        "",
        "PM8TJYkuSdYXJnwDBq8Chfinf",
        "https://example.com",
        "auth47://abc",
        "auth47://?c=https://example.com/cb",
        "auth47://abc?r=srbn",
        "auth47://abc?c=http://example.com/cb",
        "auth47://abc?c=not a url",
        "auth47://abc?c=https://example.com/cb&e=soon",
      ]) {
        expect(Auth47Request.tryParse(uri), isNull, reason: uri);
      }
    });
  });

  test('isExpired', () {
    final request = Auth47Request.tryParse(
      "auth47://abc?c=https://example.com/cb&e=1000",
    )!;
    DateTime at(int seconds) =>
        DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    expect(request.isExpired(at(1000)), isFalse);
    expect(request.isExpired(at(1001)), isTrue);
    expect(
      Auth47Request.tryParse("auth47://abc?c=https://e.com/cb")!.isExpired(),
      isFalse,
    );
  });

  test('response carries the challenge, signature and payment code', () {
    final request = Auth47Request.tryParse(
      "auth47://abc?c=https://example.com/cb&e=1000",
    )!;
    expect(
      jsonEncode(request.response(signature: "sig", paymentCode: "PM8T")),
      jsonEncode({
        "auth47_response": "1.0",
        "challenge": "auth47://abc?r=https://example.com/cb&e=1000",
        "signature": "sig",
        "nym": "PM8T",
      }),
    );
  });
}
