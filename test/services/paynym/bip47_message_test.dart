import 'dart:convert';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bip47/bip47.dart';
import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;
import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;
import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/utilities/my_paynym.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';

// BIP47 test vectors, as used by the bip47 package and Sparrow.
const kSeedAlice =
    "response seminar brave tip suit recall often sound stick owner lottery "
    "motion";
const kPaymentCodeAlice =
    "PM8TJTLJbPRGxSbc8EJi42Wrr6QbNSaSSVJ5Y3E4pbCYiTHUskHg13935Ubb7q8tx9GVbh2UuR"
    "nBc3WSyJHhUrw8KhprKnn9eDznYGieTzFcwQRya4GA";
const kNotificationAddressAlice = "1JDdmqFLhpzcUwPeinhJbUPw4Co3aWLyzW";
const kPaymentCodeBob =
    "PM8TJS2JxQ5ztXUpBBRnpTbcUXbUHy2T1abfrb3KkAAtMEGNbey4oumH7Hc578WgQJhPjBxteQ"
    "5GHHToTYHE3A1w6p7tU6KSoFmWBVbFGjKPisZDbP97";
const kNotificationAddressBob = "1ChvUUvht2hUQufHBXF8NgLhW8SwE2ecGV";

const kPrefix = "Bitcoin Signed Message:\n";

void main() {
  group('notificationAddressOf', () {
    test('gives the BIP47 notification address of a payment code', () {
      expect(
        notificationAddressOf(kPaymentCodeAlice, bitcoindart.bitcoin),
        kNotificationAddressAlice,
      );
      expect(
        notificationAddressOf(kPaymentCodeBob, bitcoindart.bitcoin),
        kNotificationAddressBob,
      );
    });

    test('is the same for the segwit code of the same key', () {
      final node = bip32.BIP32
          .fromSeed(bip39.mnemonicToSeed(kSeedAlice))
          .derivePath("m/47'/0'/0'");
      final segwit = PaymentCode.fromBip32Node(
        node,
        networkType: bitcoindart.bitcoin,
        shouldSetSegwitBit: true,
      ).toString();
      expect(segwit, isNot(kPaymentCodeAlice));
      expect(
        notificationAddressOf(segwit, bitcoindart.bitcoin),
        kNotificationAddressAlice,
      );
    });

    test('is null for an address or other text', () {
      for (final text in [kNotificationAddressAlice, "", "+somenym"]) {
        expect(notificationAddressOf(text, bitcoindart.bitcoin), isNull);
      }
    });
  });

  group('couldBeLogin', () {
    test('is true for an Auth47 challenge, even inside other text', () {
      expect(couldBeLogin("auth47://nonce?r=example.com"), isTrue);
      expect(couldBeLogin("please sign\nAUTH47://nonce?r=example.com"), isTrue);
    });

    test('is true for a single word, which could be a paynym.rs token', () {
      expect(couldBeLogin("IlBNOFRKVEVMVU4zcTJ0YmV5SGFwcCI.X9"), isTrue);
      expect(couldBeLogin(" token\n"), isTrue);
    });

    test('is false for an ordinary message', () {
      expect(couldBeLogin("Hello from +alice"), isFalse);
      expect(couldBeLogin("Hello\nworld"), isFalse);
    });
  });

  group('a message signed with a payment code', () {
    setUpAll(() => coinlib.loadCoinlib());

    // What PaynymInterface.signStringWithNotificationKey returns.
    String signAsAlice(String message) {
      final key = coinlib.HDPrivateKey.fromSeed(
        bip39.mnemonicToSeed(kSeedAlice),
      ).derivePath("m/47'/0'/0'/0").privateKey;
      return base64Encode(
        coinlib.MessageSignature.sign(
          key: key,
          message: message,
          prefix: kPrefix,
        ).signature.compact,
      );
    }

    // What ElectrumXInterface.verifyMessage does with the address that
    // PaynymInterface.verifyMessage puts in place of a payment code.
    bool verify(String message, String paymentCode, String signature) =>
        coinlib.MessageSignature.fromBase64(signature).verifyAddress(
          address: coinlib.Address.fromString(
            notificationAddressOf(paymentCode, bitcoindart.bitcoin)!,
            Bitcoin(CryptoCurrencyNetwork.main).networkParams,
          ),
          message: message,
          prefix: kPrefix,
        );

    test('verifies against the payment code that signed it', () {
      final signature = signAsAlice("Hello from +alice");
      expect(verify("Hello from +alice", kPaymentCodeAlice, signature), isTrue);
    });

    test('fails for another message or another payment code', () {
      final signature = signAsAlice("Hello from +alice");
      expect(
        verify("Hello from +alicf", kPaymentCodeAlice, signature),
        isFalse,
      );
      expect(verify("Hello from +alice", kPaymentCodeBob, signature), isFalse);
    });
  });
}
