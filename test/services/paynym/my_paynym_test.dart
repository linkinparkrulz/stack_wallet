import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/utilities/my_paynym.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';

class _FakeApi extends PaynymIsApi {
  _FakeApi(this.accounts);

  /// Accounts by any code they list.
  final Map<String, PaynymAccount> accounts;
  final List<String> looked = [];

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) async {
    looked.add(code);
    final account = accounts[code];
    return PaynymResponse(account, account == null ? 404 : 200, "");
  }
}

PaynymAccount _account(String id, List<PaynymCode> codes) =>
    PaynymAccount(id, "+$id", true, codes, const [], const []);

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

    test('returns an unclaimed account when nothing is claimed', () async {
      final unclaimed = _account("new", [PaynymCode(false, true, taproot)]);
      final api = _FakeApi({taproot: unclaimed});
      expect(await findPaynymAccount(api, myCodes), same(unclaimed));
    });
  });
}
