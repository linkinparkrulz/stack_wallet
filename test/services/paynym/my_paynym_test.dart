import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;
import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_account_lite.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_follow.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/utilities/my_paynym.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';

class _FakeApi extends PaynymIsApi {
  _FakeApi(this.accounts, {this.statusCode = 404});

  /// Accounts by any code they list.
  final Map<String, PaynymAccount> accounts;
  final List<String> looked = [];

  /// Status of a lookup that finds nothing.
  final int statusCode;

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) async {
    looked.add(code);
    final account = accounts[code];
    return PaynymResponse(account, account == null ? statusCode : 200, "");
  }
}

PaynymAccount _account(String id, List<PaynymCode> codes) =>
    PaynymAccount(id, "+$id", true, codes, const [], const []);

/// Answers [followAnswers] in turn to follow requests.
class _FollowApi extends _FakeApi {
  _FollowApi(super.accounts, this.followAnswers, {super.statusCode});

  final List<int> followAnswers;
  final List<(String, String, String)> requests = [];

  @override
  Future<PaynymResponse<String>> token(String code) async =>
      PaynymResponse("token${requests.length} of $code", 200, "");

  @override
  Future<PaynymResponse<PaynymFollow>> follow(
    String token,
    String signature,
    String target,
  ) async {
    requests.add((token, signature, target));
    return PaynymResponse(null, followAnswers.removeAt(0), "");
  }
}

class _Wallet extends Fake implements PaynymInterface {
  @override
  Future<String> signStringWithNotificationKey(String data) async =>
      "signed $data";
}

void main() {
  const v1 = "PM8Tv1";
  const segwit = "PM8Tsegwit";
  const taproot = "PM8Ttaproot";
  const myCodes = [v1, segwit, taproot];

  group('PaynymAccount', () {
    test('primaryPaymentCode prefers the v1 code', () {
      final account = _account("a", [
        PaynymCode(true, true, segwit),
        PaynymCode(true, false, v1),
      ]);
      expect(account.primaryPaymentCode.code, v1);
    });

    test('primaryPaymentCode falls back when only segwit codes exist', () {
      final account = _account("a", [PaynymCode(true, true, taproot)]);
      expect(account.primaryPaymentCode.code, taproot);
    });

    test('isClaimedBy needs one of my codes to be claimed', () {
      final account = _account("a", [
        PaynymCode(false, false, v1),
        PaynymCode(true, true, "PM8Tsomeoneelse"),
      ]);
      expect(account.isClaimedBy(myCodes), isFalse);
      expect(
        _account("b", [PaynymCode(true, true, taproot)]).isClaimedBy(myCodes),
        isTrue,
      );
    });

    test('missingCodes lists my codes the account lacks', () {
      final account = _account("a", [PaynymCode(true, true, taproot)]);
      expect(account.missingCodes(myCodes), [v1, segwit]);
    });
  });

  group('findPaynymAccount', () {
    test('returns null when no code is registered', () async {
      expect(await findPaynymAccount(_FakeApi({}), myCodes), isNull);
    });

    test('finds a taproot-only account by its taproot code', () async {
      final stack = _account("stack", [PaynymCode(true, true, taproot)]);
      final api = _FakeApi({taproot: stack});
      expect(await findPaynymAccount(api, myCodes), same(stack));
      expect(api.looked, myCodes);
    });

    test('a claimed account wins over an unclaimed one', () async {
      final unclaimed = _account("new", [PaynymCode(false, false, v1)]);
      final claimed = _account("old", [PaynymCode(true, true, taproot)]);
      final api = _FakeApi({v1: unclaimed, taproot: claimed});
      expect(await findPaynymAccount(api, myCodes), same(claimed));
    });

    test('stops at the first claimed account', () async {
      final claimed = _account("old", [
        PaynymCode(true, false, v1),
        PaynymCode(true, true, segwit),
      ]);
      final api = _FakeApi({v1: claimed, segwit: claimed});
      expect(await findPaynymAccount(api, myCodes), same(claimed));
      expect(api.looked, [v1]);
    });

    test('throws when paynym.rs did not answer', () async {
      final api = _FakeApi({}, statusCode: -1);
      await expectLater(findPaynymAccount(api, myCodes), throwsException);
      final claimed = _account("old", [PaynymCode(true, true, taproot)]);
      expect(
        await findPaynymAccount(
          _FakeApi({taproot: claimed}, statusCode: -1),
          myCodes,
        ),
        same(claimed),
      );
    });

    test('returns an unclaimed account when nothing is claimed', () async {
      final unclaimed = _account("new", [PaynymCode(false, true, taproot)]);
      final api = _FakeApi({taproot: unclaimed});
      expect(await findPaynymAccount(api, myCodes), same(unclaimed));
    });
  });

  group('resolvePaymentCodes', () {
    test('names known codes and keeps unknown ones only when asked', () async {
      final bob = _account("bob", [PaynymCode(true, false, "PM8Tbob1")]);
      final api = _FakeApi({"PM8Tbob1": bob});
      final contacts = await resolvePaymentCodes(api, [
        "PM8Tbob1",
        "PM8Tsentunknown",
        "PM8Tjunk",
      ], keepUnknown: (code) => code == "PM8Tsentunknown");

      expect(contacts.map((e) => (e.nymId, e.nymName, e.code)), [
        ("bob", "+bob", "PM8Tbob1"),
        ("PM8Tsentunknown", kUnnamedPaymentCode, "PM8Tsentunknown"),
      ]);
    });

    test('retries a lookup that failed', () async {
      final api = _FakeApi({}, statusCode: 503);
      await resolvePaymentCodes(api, ["PM8Tdown"], keepUnknown: (_) => false);
      await resolvePaymentCodes(api, ["PM8Tdown"], keepUnknown: (_) => false);
      expect(api.looked, ["PM8Tdown", "PM8Tdown"]);
    });

    test('asks paynym.rs once per code', () async {
      final api = _FakeApi({});
      await resolvePaymentCodes(api, ["PM8Tonce"], keepUnknown: (_) => true);
      await resolvePaymentCodes(api, ["PM8Tonce"], keepUnknown: (_) => true);
      expect(api.looked, ["PM8Tonce"]);
    });
  });

  group('mergeContacts', () {
    PaynymAccountLite lite(String id, String code) =>
        PaynymAccountLite(id, "+$id", code, false);

    test('one contact per nym, connected ones first', () {
      final merged = mergeContacts(
        [lite("carol", "PM8Tcarol"), lite("bob", "PM8Tbob1")],
        [lite("dave", "PM8Tdave"), lite("bob", "PM8Tbob2")],
      );
      expect(merged.map((e) => e.nymId), ["dave", "bob", "carol"]);
    });

    test('a connected code gets the name of the PayNym it belongs to', () {
      final merged = mergeContacts(
        [lite("bob", "PM8Tbob1")],
        [unnamedContact("PM8Tdave"), unnamedContact("PM8Tbob1")],
      );
      expect(merged.map((e) => e.nymName), [kUnnamedPaymentCode, "+bob"]);
    });

    test('works with either list empty', () {
      expect(
        mergeContacts([], [lite("dave", "PM8Tdave")]).single.nymId,
        "dave",
      );
      expect(mergeContacts([lite("bob", "PM8Tbob1")], []).single.nymId, "bob");
    });
  });

  group('raw payment codes', () {
    const code =
        "PM8TJYkuSdYXJnwDBq8ChfinfXv3srxhQrx3eoEwbSw51wMjdo9JJ2DsycwT3gt3zHQ7c"
        "V1grvabMmmf1Btj6fY7tgkgSz9B8MZuR3kjYfgMLMURJCXN";

    test('isPaymentCode accepts a BIP47 code only', () {
      expect(isPaymentCode(code, bitcoindart.bitcoin), isTrue);
      expect(isPaymentCode("+somenym", bitcoindart.bitcoin), isFalse);
      expect(isPaymentCode(code.substring(1), bitcoindart.bitcoin), isFalse);
      expect(isPaymentCode("${code}x", bitcoindart.bitcoin), isFalse);
    });

    test('an unnamed contact has no PayNym', () {
      final contact = unnamedContact(code);
      expect(contact.hasPaynym, isFalse);
      expect(contact.nymName, kUnnamedPaymentCode);
      expect(PaynymAccountLite("n1", "+bob", code, false).hasPaynym, isTrue);
    });
  });

  group('setFollowing', () {
    final me = _account("me", [
      PaynymCode(false, false, v1),
      PaynymCode(true, true, segwit),
    ]);
    final alice = _account("alice", [PaynymCode(true, false, "PM8Talice")]);

    test(
      'signs again with a new token when the signature is refused',
      () async {
        final api = _FollowApi({"PM8Talice": alice}, [401, 200]);
        final followed = await setFollowing(
          api,
          _Wallet(),
          me,
          "PM8Talice",
          follow: true,
        );
        expect(followed!.nymName, "+alice");
        // With the claimed code, which is not the first.
        expect(api.requests, [
          for (final i in [0, 1])
            ("token$i of $segwit", "signed token$i of $segwit", "PM8Talice"),
        ]);
        final after = me.withFollowing(followed, follow: true);
        expect(isFollowing(after, "PM8Talice"), isTrue);
        expect(isFollowing(me, "PM8Talice"), isFalse);
        expect(
          isFollowing(
            after.withFollowing(followed, follow: false),
            "PM8Talice",
          ),
          isFalse,
        );
      },
    );

    test('is null without a PayNym and throws when it failed', () async {
      Future<Object?> follow(_FollowApi api) =>
          setFollowing(api, _Wallet(), me, "PM8Talice", follow: true);
      expect(await follow(_FollowApi({}, [])), isNull);
      await expectLater(
        follow(_FollowApi({}, [], statusCode: -1)),
        throwsException,
      );
      await expectLater(
        follow(_FollowApi({"PM8Talice": alice}, [500])),
        throwsException,
      );
    });
  });
}
