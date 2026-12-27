import 'dart:convert';

import 'package:bip47/bip47.dart';
import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;
import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:platform/platform.dart' as platform;
import 'package:stackwallet/models/isar/models/isar_models.dart';
import 'package:stackwallet/models/isar/stack_theme.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_account_lite.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/pages/paynym/subwidgets/paynym_bot.dart';
import 'package:stackwallet/pages/signing/signing_view.dart';
import 'package:stackwallet/providers/global/paynym_api_provider.dart';
import 'package:stackwallet/providers/global/wallets_provider.dart';
import 'package:stackwallet/providers/wallet/my_paynym_account_state_provider.dart';
import 'package:stackwallet/services/wallets.dart';
import 'package:stackwallet/themes/stack_colors.dart';
import 'package:stackwallet/themes/theme_providers.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/utilities/signed_message.dart';
import 'package:stackwallet/utilities/util.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
import 'package:stackwallet/wallets/isar/providers/wallet_info_provider.dart';
import 'package:stackwallet/wallets/wallet/impl/bitcoin_wallet.dart';
import 'package:stackwallet/wallets/wallet/wallet.dart';

import '../../sample_data/theme_json.dart';

// Alice of the BIP47 test vectors.
const _seed =
    "response seminar brave tip suit recall often sound stick owner lottery "
    "motion";
const _paymentCode =
    "PM8TJTLJbPRGxSbc8EJi42Wrr6QbNSaSSVJ5Y3E4pbCYiTHUskHg13935Ubb7q8tx9GVbh2UuR"
    "nBc3WSyJHhUrw8KhprKnn9eDznYGieTzFcwQRya4GA";
const _notificationAddress = "1JDdmqFLhpzcUwPeinhJbUPw4Co3aWLyzW";

const _walletId = "alice";

WalletInfo _info({String? nickname}) => WalletInfo.createNew(
  coin: Bitcoin(CryptoCurrencyNetwork.main),
  name: "Alice",
  walletIdOverride: _walletId,
  otherDataJsonString: jsonEncode({
    WalletInfoKeys.paynymNicknames: {_notificationAddress: ?nickname},
  }),
);

/// paynym.rs with one PayNym, or none if [account] is null.
class _PaynymRs extends PaynymIsApi {
  PaynymAccount? account;
  int status = 404;
  final looked = <String>[];

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) async {
    looked.add(code);
    return PaynymResponse(account, account == null ? status : 200, "");
  }
}

class _Wallet extends BitcoinWallet {
  _Wallet() : super(CryptoCurrencyNetwork.main);

  @override
  String get walletId => _walletId;

  @override
  bool get isViewOnly => false;

  @override
  WalletInfo get info => _info();

  @override
  Future<String> getMnemonic() async => _seed;

  @override
  Future<String> getMnemonicPassphrase() async => "";

  @override
  Future<Address> getMyNotificationAddress() async => Address(
    walletId: walletId,
    value: _notificationAddress,
    publicKey: const [],
    derivationIndex: 0,
    derivationPath: DerivationPath()..value = "m/47'/0'/0'/0",
    type: AddressType.p2pkh,
    subType: AddressSubType.paynymNotification,
  );

  @override
  Future<List<PaymentCode>>
  getAllPaymentCodesFromNotificationTransactions() async => [];
}

class _Wallets extends Fake implements Wallets {
  final _wallet = _Wallet();

  @override
  Wallet getWallet(String walletId) => _wallet;
}

void main() {
  String? clipboard;
  late _PaynymRs paynymRs;

  setUpAll(() => coinlib.loadCoinlib());

  setUp(() {
    clipboard = null;
    // Not cached, unlike "not found".
    paynymRs = _PaynymRs()..status = -1;
    final previous = Util.layoutPlatform;
    Util.layoutPlatform = platform.FakePlatform(operatingSystem: "android");
    addTearDown(() => Util.layoutPlatform = previous);
  });

  // Keys are derived in another isolate, which needs real time to pass.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    PaynymAccount? me,
    String? nickname,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == "Clipboard.setData") {
          clipboard = (call.arguments as Map)["text"] as String;
        } else if (call.method == "Clipboard.getData") {
          return {"text": clipboard};
        }
        return null;
      },
    );
    final theme = StackTheme.fromJson(json: lightThemeJsonMap);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pWallets.overrideWithValue(_Wallets()),
          themeProvider.overrideWithValue(StateController(theme)),
          paynymAPIProvider.overrideWithValue(paynymRs),
          pWalletInfo(_walletId).overrideWithValue(_info(nickname: nickname)),
          myPaynymAccountStateProvider.overrideWithProvider(
            StateProvider((ref) => me),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(
            extensions: [StackColors.fromStackColorTheme(theme)],
          ),
          home: const SigningView(walletId: "alice"),
        ),
      ),
    );
    // The payment code is shown once the keys were derived, however long that
    // takes on a busy machine.
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    do {
      await settle(tester);
    } while (find.text(_paymentCode).evaluate().isEmpty &&
        DateTime.now().isBefore(deadline));
  }

  Future<void> openVerify(
    WidgetTester tester, {
    PaynymAccount? me,
    String? nickname,
  }) async {
    await open(tester, me: me, nickname: nickname);
    // The tab draws its title twice, to fade between two colours.
    await tester.tap(find.text("Verify message").last, warnIfMissed: false);
    await settle(tester);
  }

  Future<void> tapButton(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await settle(tester);
  }

  String signedByAlice(String message) => SignedMessage(
    message: message,
    address: _notificationAddress,
    signature: coinlib.MessageSignature.sign(
      key: coinlib.HDPrivateKey.fromSeed(bip39.mnemonicToSeed(_seed))
          .derivePath("m/47'/0'/0'/0")
          .privateKey,
      message: message,
      prefix: "Bitcoin Signed Message:\n",
    ).toString(),
  ).format("Bitcoin");

  testWidgets("write, sign, and the signed message is on the clipboard", (
    tester,
  ) async {
    await open(tester);
    expect(find.text(_paymentCode), findsOneWidget);

    await tester.enterText(find.byType(TextField), " Hello from +alice\n");
    await tester.pump();
    await tapButton(tester, "Sign and copy");

    expect(clipboard, signedByAlice("Hello from +alice"));
    expect(find.text(clipboard!), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets("paste and verify", (tester) async {
    await openVerify(tester);
    clipboard = signedByAlice("Hello from +alice").replaceAll("\n", "\r\n");
    expect(find.byType(TextField), findsOneWidget);

    await tester.enterText(find.byType(TextField), clipboard!);
    await tester.pump();
    // Nothing else to fill in.
    expect(find.byType(TextField), findsOneWidget);
    await tapButton(tester, "Verify");

    expect(find.text("Verification succeeded"), findsOneWidget);
    expect(find.textContaining(_paymentCode), findsOneWidget);
    expect(find.textContaining(_notificationAddress), findsWidgets);
    expect(find.byType(PayNymBot), findsNothing);
  });

  group("the signer is shown with their PayNym", () {
    PaynymAccount account(String name, List<PaynymAccountLite> following) =>
        PaynymAccount(
          name,
          "+$name",
          true,
          [PaynymCode(true, false, name == "alice" ? _paymentCode : "PM8Tme")],
          const [],
          following,
        );

    Future<void> verify(WidgetTester tester) async {
      await tester.enterText(
        find.byType(TextField),
        signedByAlice("Hello from +alice"),
      );
      await tester.pump();
      await tapButton(tester, "Verify");
      expect(find.text("Verification succeeded"), findsOneWidget);
      expect(find.byType(PayNymBot), findsOneWidget);
      expect(find.textContaining(_paymentCode), findsOneWidget);
    }

    testWidgets("when followed, without asking paynym.rs", (tester) async {
      await openVerify(
        tester,
        me: account("bob", [
          PaynymAccountLite("alice", "+alice", _paymentCode, true),
        ]),
      );
      await verify(tester);
      expect(find.text("+alice"), findsOneWidget);
      expect(paynymRs.looked, isEmpty);
    });

    testWidgets("when it is this wallet itself", (tester) async {
      await openVerify(tester, me: account("alice", []));
      await verify(tester);
      expect(find.text("+alice"), findsOneWidget);
    });

    testWidgets("and with their nickname", (tester) async {
      paynymRs.account = account("alice", []);
      await openVerify(tester, nickname: "Ally");
      await verify(tester);
      expect(find.text("Ally"), findsOneWidget);
      expect(find.text("+alice"), findsOneWidget);
      expect(paynymRs.looked, [_paymentCode]);
    });
  });

  for (final (what, change) in [
    ("a changed message", (String s) => s.replaceFirst("Hello", "Hallo")),
    (
      "another address",
      (String s) => s.replaceFirst(
        _notificationAddress,
        "1ChvUUvht2hUQufHBXF8NgLhW8SwE2ecGV",
      ),
    ),
    ("a cut off signature", (String s) => s.replaceFirst("=\n", "\n")),
  ]) {
    testWidgets("$what does not verify", (tester) async {
      await openVerify(tester);
      await tester.enterText(
        find.byType(TextField),
        change(signedByAlice("Hello from +alice")),
      );
      await tester.pump();
      await tapButton(tester, "Verify");
      expect(find.text("Verification failed"), findsOneWidget);
    });
  }

  testWidgets("message, address and signature can be entered separately", (
    tester,
  ) async {
    await openVerify(tester);
    final signed = SignedMessage.tryParse(signedByAlice("Hello there"))!;
    await tester.enterText(find.byType(TextField), signed.message);
    await tester.pump();
    expect(find.byType(TextField), findsNWidgets(3));
    await tester.enterText(find.byType(TextField).at(1), _paymentCode);
    await tester.enterText(find.byType(TextField).at(2), signed.signature);
    await tester.pump();
    await tapButton(tester, "Verify");
    expect(find.text("Verification succeeded"), findsOneWidget);
  });
}
