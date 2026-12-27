import 'dart:convert';
import 'dart:io';

import 'package:bip47/bip47.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:platform/platform.dart' as platform;
import 'package:stackwallet/exceptions/wallet/paynym_send_exception.dart';
import 'package:stackwallet/models/isar/models/isar_models.dart';
import 'package:stackwallet/models/isar/stack_theme.dart';
import 'package:stackwallet/models/paymint/fee_object_model.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_account_lite.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_follow.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/models/paynym/paynym_unfollow.dart';
import 'package:stackwallet/pages/paynym/dialogs/paynym_details_popup.dart';
import 'package:stackwallet/pages/paynym/paynym_home_view.dart';
import 'package:stackwallet/pages/paynym/subwidgets/desktop_paynym_details.dart';
import 'package:stackwallet/pages/send_view/confirm_transaction_view.dart';
import 'package:stackwallet/pages_desktop_specific/desktop_home_view.dart';
import 'package:stackwallet/providers/global/paynym_api_provider.dart';
import 'package:stackwallet/providers/global/prefs_provider.dart';
import 'package:stackwallet/providers/global/wallets_provider.dart';
import 'package:stackwallet/providers/wallet/my_paynym_account_state_provider.dart';
import 'package:stackwallet/route_generator.dart';
import 'package:stackwallet/services/wallets.dart';
import 'package:stackwallet/themes/stack_colors.dart';
import 'package:stackwallet/themes/theme_providers.dart';
import 'package:stackwallet/utilities/amount/amount.dart';
import 'package:stackwallet/utilities/amount/amount_formatter.dart';
import 'package:stackwallet/utilities/amount/amount_unit.dart';
import 'package:stackwallet/utilities/my_paynym.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/utilities/stack_file_system.dart';
import 'package:stackwallet/utilities/util.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
import 'package:stackwallet/wallets/isar/providers/wallet_info_provider.dart';
import 'package:stackwallet/wallets/models/tx_data.dart';
import 'package:stackwallet/wallets/wallet/wallet.dart';
import 'package:stackwallet/wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import 'package:stackwallet/widgets/custom_buttons/simple_edit_button.dart';

import '../../sample_data/theme_json.dart';
import '../../wallets/support/xelis_test_fakes.dart';

final _coin = Bitcoin(CryptoCurrencyNetwork.main);

Amount _amount(int sats) =>
    Amount(rawValue: BigInt.from(sats), fractionDigits: 8);

class _Wallet extends Fake implements PaynymInterface {
  Object? connectError = PaynymTaprootCoinsException();
  Object? moveError;

  @override
  Bitcoin get cryptoCurrency => _coin;

  @override
  Future<bool> hasConnected(String paymentCodeString) async =>
      connection == PaynymConnection.canSend;

  PaynymConnection connection = PaynymConnection.none;

  @override
  Future<PaynymConnection> connectionWith(String paymentCodeString) async =>
      connection;

  final List<(String, String)> nicknames = [];

  @override
  Future<void> setPaynymNickname(
    String paymentCodeString,
    String nickname,
  ) async => nicknames.add((paymentCodeString, nickname));

  @override
  Future<FeeObject> get fees async => FeeObject(
    numberOfBlocksFast: 1,
    numberOfBlocksAverage: 5,
    numberOfBlocksSlow: 20,
    fast: BigInt.from(5000),
    medium: BigInt.from(5000),
    slow: BigInt.from(5000),
  );

  @override
  Future<TxData> prepareNotificationTx({
    required BigInt selectedTxFeeRate,
    required String targetPaymentCodeString,
    int additionalOutputs = 0,
    List<UTXO>? utxos,
  }) async => connectError != null
      ? throw connectError!
      : TxData(
          note: "PayNym connect",
          fee: _amount(500),
          vSize: 100,
          recipients: [
            TxRecipient(
              address: "bc1qalice",
              amount: _amount(546),
              isChange: false,
              addressType: AddressType.p2wpkh,
            ),
          ],
        );

  @override
  Future<String> signStringWithNotificationKey(String data) async => "sig";

  @override
  Future<({List<PaymentCode> sent, List<List<PaymentCode>> received})>
  getNotificationPaymentCodes() async =>
      (sent: <PaymentCode>[], received: <List<PaymentCode>>[]);

  @override
  Future<TxData> prepareMoveToSegwit() async => moveError != null
      ? throw moveError!
      : TxData(
          note: "Move to SegWit",
          fee: _amount(500),
          vSize: 100,
          recipients: [
            TxRecipient(
              address: "bc1qmine",
              amount: _amount(39500),
              isChange: false,
              addressType: AddressType.p2wpkh,
            ),
          ],
        );

  @override
  Future<void> cancelSend({required TxData txData}) async {}
}

/// paynym.rs, which may not answer.
class _PaynymRs extends PaynymIsApi {
  bool offline = false;
  final followed = <String>[];
  final unfollowed = <String>[];

  PaynymResponse<T> _answer<T>(T value) => offline
      ? PaynymResponse(null, -1, "offline")
      : PaynymResponse(value, 200, "");

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) async => _answer(
    PaynymAccount(
      "alice",
      "+alice",
      true,
      [PaynymCode(true, false, "PM8Talice")],
      [],
      [],
    ),
  );

  @override
  Future<PaynymResponse<String>> token(String code) async => _answer(code);

  @override
  Future<PaynymResponse<PaynymFollow>> follow(
    String token,
    String signature,
    String target,
  ) async {
    if (!offline) followed.add("$token follows $target");
    return _answer(PaynymFollow("me", "alice", token));
  }

  @override
  Future<PaynymResponse<PaynymUnfollow>> unfollow(
    String token,
    String signature,
    String target,
  ) async {
    if (!offline) unfollowed.add(target);
    return _answer(PaynymUnfollow("me", "alice", token));
  }
}

class _Wallets extends Fake implements Wallets {
  final wallet = _Wallet();

  @override
  Wallet getWallet(String walletId) => wallet;
}

void main() {
  late _Wallets wallets;
  late _PaynymRs paynymRs;

  setUp(() {
    wallets = _Wallets();
    paynymRs = _PaynymRs();
  });

  /// Opens a contact on the PayNym page.
  Future<void> open(
    WidgetTester tester, {
    required bool desktop,
    bool follows = true,
    String? nickname,
  }) async {
    final previousPlatform = Util.layoutPlatform;
    final previousThemes = StackFileSystem.themesDir;
    Util.layoutPlatform = platform.FakePlatform(
      operatingSystem: desktop ? "macos" : "android",
    );
    StackFileSystem.themesDir = Directory("test/sample_data").absolute;
    tester.view.physicalSize = desktop
        ? const Size(1220, 712)
        : const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      Util.layoutPlatform = previousPlatform;
      StackFileSystem.themesDir = previousThemes;
      tester.view.reset();
    });

    final contact = PaynymAccountLite("alice", "+alice", "PM8Talice", true);
    final home = desktop ? DesktopHomeView.routeName : PaynymHomeView.routeName;
    final theme = StackTheme.fromJson(json: lightThemeJsonMap);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          themeProvider.overrideWithProvider(StateProvider((ref) => theme)),
          pWallets.overrideWithValue(wallets),
          myPaynymAccountStateProvider.overrideWithProvider(
            StateProvider(
              (ref) => PaynymAccount(
                "me",
                "+me",
                true,
                [PaynymCode(true, false, "PM8Tme")],
                [],
                [if (follows) contact],
              ),
            ),
          ),
          paynymAPIProvider.overrideWithValue(paynymRs),
          pWalletCoin("id").overrideWithValue(_coin),
          pWalletInfo("id").overrideWithValue(
            WalletInfo.createNew(
              coin: _coin,
              name: "id",
              walletIdOverride: "id",
              otherDataJsonString: jsonEncode({
                WalletInfoKeys.paynymNicknames: {"PM8Talice": ?nickname},
              }),
            ),
          ),
          prefsChangeNotifierProvider.overrideWithValue(ConfirmationPrefs()),
          pAmountFormatter(_coin).overrideWithValue(
            AmountFormatter(
              unit: AmountUnit.normal,
              locale: "en_US",
              coin: _coin,
              maxDecimals: 8,
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(
            extensions: [StackColors.fromStackColorTheme(theme)],
          ),
          home: const Text("login"),
          onGenerateRoute: (settings) => settings.name != home
              ? RouteGenerator.generateRoute(settings)
              : MaterialPageRoute<void>(
                  settings: settings,
                  builder: (context) => Scaffold(
                    body: Column(
                      children: [
                        const Text("PayNym page"),
                        if (desktop)
                          DesktopPaynymDetails(
                            walletId: "id",
                            accountLite: contact,
                          )
                        else
                          TextButton(
                            onPressed: () => showDialog<void>(
                              context: context,
                              builder: (_) => PaynymDetailsPopup(
                                walletId: "id",
                                accountLite: contact,
                              ),
                            ),
                            child: const Text("alice"),
                          ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
    // Without a login page below it, as in the app.
    // ignore: unawaited_futures
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .pushNamedAndRemoveUntil(home, (_) => false);
    await _pump(tester);
    if (!desktop) {
      await tester.tap(find.text("alice"));
      await _pump(tester);
    }
  }

  Future<void> connect(
    WidgetTester tester, {
    required bool desktop,
    bool follows = true,
  }) async {
    await open(tester, desktop: desktop, follows: follows);
    await tester.tap(find.text("Connect"));
    await _pump(tester);
  }

  for (final desktop in [false, true]) {
    group(desktop ? "desktop" : "mobile", () {
      testWidgets("offers to move a coin and returns to the PayNym page", (
        tester,
      ) async {
        await connect(tester, desktop: desktop);
        expect(find.text("Move a coin to SegWit"), findsOneWidget);

        await tester.tap(find.text("Move a coin"));
        await _pump(tester);
        final confirm = tester.widget<ConfirmTransactionView>(
          find.byType(ConfirmTransactionView),
        );
        expect(confirm.isPaynymNotificationTransaction, isFalse);
        expect(find.text("bc1qmine"), findsOneWidget);
        expect(tester.takeException(), isNull);

        confirm.onSuccessInsteadOfRouteOnSuccess!();
        await _pump(tester);
        expect(find.byType(ConfirmTransactionView), findsNothing);
        expect(find.text("PayNym page"), findsOneWidget);
        expect(
          find.text("Coin sent. Connect again once it has confirmed."),
          findsOneWidget,
        );
        await tester.pumpAndSettle(const Duration(seconds: 5));
      });

      testWidgets("only a contact this wallet connected to can be paid", (
        tester,
      ) async {
        wallets.wallet.connection = PaynymConnection.receiveOnly;
        await open(tester, desktop: desktop);
        expect(find.text("Connected to you"), findsOneWidget);
        expect(find.text("Connect"), findsOneWidget);
        expect(find.text("Send"), findsNothing);

        await tester.pumpWidget(const SizedBox());
        wallets.wallet.connection = PaynymConnection.canSend;
        await open(tester, desktop: desktop);
        expect(find.text("Connected"), findsOneWidget);
        expect(find.text("Send"), findsOneWidget);
      });

      for (final (follows, offline) in [
        (false, false),
        (false, true),
        (true, false),
      ]) {
        testWidgets("connecting also follows"
            "${follows ? ", unless followed already" : ""}"
            "${offline ? ", unless paynym.rs is offline" : ""}", (
          tester,
        ) async {
          wallets.wallet.connectError = null;
          paynymRs.offline = offline;
          await connect(tester, desktop: desktop, follows: follows);
          final container = ProviderScope.containerOf(
            tester.element(find.text("PayNym page", skipOffstage: false)),
          );
          expect(
            find.textContaining("You will also follow this PayNym"),
            follows ? findsNothing : findsOneWidget,
          );
          await tester.tap(find.text("Connect").last);
          await _pump(tester);
          // Nothing is followed before the connection was sent.
          expect(paynymRs.followed, isEmpty);
          tester
              .widget<ConfirmTransactionView>(
                find.byType(ConfirmTransactionView),
              )
              .onSuccess();
          await _pump(tester);

          expect(
            paynymRs.followed,
            follows || offline ? isEmpty : ["PM8Tme follows PM8Talice"],
          );
          expect(
            isFollowing(
              container.read(myPaynymAccountStateProvider),
              "PM8Talice",
            ),
            !offline,
          );
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets("the button follows and unfollows", (tester) async {
        await open(tester, desktop: desktop);
        await tester.tap(find.text("Unfollow"));
        await _pump(tester);
        expect(paynymRs.unfollowed, ["PM8Talice"]);
        await tester.pumpAndSettle(const Duration(seconds: 5));

        paynymRs.offline = true;
        await tester.tap(find.text("Follow"));
        await _pump(tester);
        expect(find.text("Failed to follow this PayNym"), findsOneWidget);
        expect(find.text("Follow"), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 5));

        paynymRs.offline = false;
        await tester.tap(find.text("Follow"));
        await _pump(tester);
        expect(paynymRs.followed, ["PM8Tme follows PM8Talice"]);
        expect(find.text("Unfollow"), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 5));
      });

      testWidgets("shows and changes the nickname", (tester) async {
        final long = "Alice from the market " * 4;
        await open(tester, desktop: desktop, nickname: long);
        expect(find.text(long), findsOneWidget);
        expect(find.text("+alice"), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byType(SimpleEditButton));
        await _pump(tester);
        await tester.enterText(find.byType(TextField), "Ally");
        await tester.tap(find.text("Save"));
        await _pump(tester);
        expect(wallets.wallet.nicknames, [("PM8Talice", "Ally")]);
      });

      testWidgets("cancelling moves nothing", (tester) async {
        await connect(tester, desktop: desktop);
        await tester.tap(find.text("Cancel"));
        await _pump(tester);
        expect(find.text("Move a coin to SegWit"), findsNothing);
        expect(find.byType(ConfirmTransactionView), findsNothing);
        expect(find.text("Connect"), findsOneWidget);
      });

      testWidgets("says why a coin could not be moved", (tester) async {
        wallets.wallet.moveError = Exception("node down");
        await connect(tester, desktop: desktop);
        await tester.tap(find.text("Move a coin"));
        await _pump(tester);
        expect(find.text("Could not move a coin"), findsOneWidget);
        await tester.tap(
          find.textContaining(RegExp("^ok\$", caseSensitive: false)),
        );
        await _pump(tester);
        expect(find.text("Connect"), findsOneWidget);
      });

      testWidgets("asks to wait for a coin that was moved", (tester) async {
        wallets.wallet.connectError = PaynymCoinPendingException();
        await connect(tester, desktop: desktop);
        expect(find.text("Almost ready"), findsOneWidget);
        expect(find.text("Move a coin"), findsNothing);
      });
    });
  }
}

/// Loading spinners never settle, so pump a fixed time.
Future<void> _pump(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
