import 'dart:io';

import 'package:bip47/bip47.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/models/isar/models/blockchain_data/address.dart';
import 'package:stackwallet/models/isar/stack_theme.dart';
import 'package:stackwallet/models/paynym/created_paynym.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_claim.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/pages/paynym/paynym_claim_view.dart';
import 'package:stackwallet/pages/paynym/paynym_home_view.dart';
import 'package:stackwallet/providers/global/paynym_api_provider.dart';
import 'package:stackwallet/providers/global/wallets_provider.dart';
import 'package:stackwallet/services/wallets.dart';
import 'package:stackwallet/themes/stack_colors.dart';
import 'package:stackwallet/themes/theme_providers.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
import 'package:stackwallet/wallets/wallet/wallet.dart';
import 'package:stackwallet/wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';

import '../../sample_data/theme_json.dart';

const _code = "PM8Tmine";

class _Code extends Fake implements PaymentCode {
  @override
  String toString() => _code;
}

class _Wallet extends Fake implements PaynymInterface {
  bool usesSegwit = false;
  AddressType addressType = AddressType.p2wpkh;

  @override
  WalletInfo get info => WalletInfo.createNew(
    coin: Bitcoin(CryptoCurrencyNetwork.main),
    name: "id",
    walletIdOverride: "id",
    overrideAddressType: addressType,
  );

  @override
  Future<PaymentCode> getPaymentCode({
    required bool isSegwit,
    bool isTaproot = false,
  }) async {
    expect(isTaproot, isFalse);
    return _Code();
  }

  @override
  Future<List<String>> getMyPaymentCodeStrings() async => [_code];

  @override
  Future<String> signStringWithNotificationKey(String data) async =>
      "signed $data";

  @override
  Future<bool> useSegwitForPaynym() async => usesSegwit = true;

  @override
  Future<void> refresh() async {}
}

class _Wallets extends Fake implements Wallets {
  final wallet = _Wallet();

  @override
  Wallet getWallet(String walletId) => wallet;
}

/// paynym.rs, which can be offline or refuse a claim.
class _Api extends PaynymIsApi {
  bool online = true;
  int claimStatus = 200;
  bool claimed = false;
  String? signature;

  void _connect() {
    if (!online) throw const SocketException("offline");
  }

  @override
  Future<PaynymResponse<CreatedPaynym>> create(String code) async {
    _connect();
    return PaynymResponse(
      CreatedPaynym(false, null, "id", "+me", null),
      200,
      "",
    );
  }

  @override
  Future<PaynymResponse<String>> token(String code) async {
    _connect();
    return PaynymResponse("token", 200, "");
  }

  @override
  Future<PaynymResponse<PaynymClaim>> claim(
    String token,
    String signature,
  ) async {
    _connect();
    this.signature = signature;
    claimed = claimStatus == 200;
    return PaynymResponse(null, claimStatus, "");
  }

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) async => PaynymResponse(
    PaynymAccount(
      "id",
      "+me",
      true,
      [PaynymCode(claimed, true, _code)],
      const [],
      const [],
    ),
    200,
    "",
  );
}

void main() {
  const error = "Could not claim your PayNym";

  late _Wallets wallets;
  setUp(() => wallets = _Wallets());

  /// Opens the claim screen on top of another page, in the smallest window
  /// Stack opens on desktop.
  Future<void> open(WidgetTester tester, _Api api) async {
    tester.view.physicalSize = const Size(1220, 712);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final theme = StackTheme.fromJson(json: lightThemeJsonMap);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          themeProvider.overrideWithValue(StateController(theme)),
          pWallets.overrideWithValue(wallets),
          paynymAPIProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          theme: ThemeData(
            extensions: [StackColors.fromStackColorTheme(theme)],
          ),
          home: const Text("wallet"),
          onGenerateRoute: (settings) => MaterialPageRoute(
            settings: settings,
            builder: (_) => settings.name == PaynymHomeView.routeName
                ? const Text("PayNym home")
                : const PaynymClaimView(walletId: "id"),
          ),
        ),
      ),
    );
    Navigator.of(tester.element(find.text("wallet")))
        .pushNamed(PaynymClaimView.routeName);
    await tester.pumpAndSettle();
  }

  /// The spinner never settles, so pump a fixed time.
  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets("claims after paynym.rs was offline", (tester) async {
    final api = _Api()..online = false;
    await open(tester, api);

    await tap(tester, "Claim");
    expect(find.text("Claiming PayNym"), findsNothing);
    expect(find.text(error), findsOneWidget);

    await tap(tester, "OK");
    expect(find.text(error), findsNothing);

    expect(wallets.wallet.usesSegwit, isFalse);

    api.online = true;
    await tap(tester, "Claim");
    expect(api.signature, "signed token");
    expect(wallets.wallet.usesSegwit, isTrue);
    expect(find.text("PayNym home"), findsOneWidget);
  });

  testWidgets("shows an error when paynym.rs refuses the claim", (
    tester,
  ) async {
    await open(tester, _Api()..claimStatus = 400);

    await tap(tester, "Claim");
    expect(find.text("Claiming PayNym"), findsNothing);
    expect(find.text(error), findsOneWidget);
    expect(find.text("PayNym home"), findsNothing);
    expect(wallets.wallet.usesSegwit, isFalse);
  });

  testWidgets("only a Taproot wallet is told that it switches", (tester) async {
    final notice = find.textContaining("instead of Taproot");
    await open(tester, _Api());
    expect(find.text("+me"), findsOneWidget);
    expect(notice, findsNothing);

    await tester.pumpWidget(const SizedBox());
    wallets.wallet.addressType = AddressType.p2tr;
    await open(tester, _Api());
    expect(notice, findsOneWidget);
  });

  testWidgets("a PayNym claimed with another code is not claimed again", (
    tester,
  ) async {
    final api = _Api()..claimed = true;
    await open(tester, api);

    await tap(tester, "Claim");
    expect(api.signature, isNull);
    expect(wallets.wallet.usesSegwit, isTrue);
    expect(find.text("PayNym home"), findsOneWidget);
  });
}
