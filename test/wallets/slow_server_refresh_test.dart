import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bip47/bip47.dart';
import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';
import 'package:stackwallet/db/isar/main_db.dart';
import 'package:stackwallet/electrumx_rpc/cached_electrumx_client.dart';
import 'package:stackwallet/electrumx_rpc/electrumx_client.dart';
import 'package:stackwallet/models/isar/models/isar_models.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_account_lite.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/networking/http.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
import 'package:stackwallet/wallets/wallet/impl/bitcoin_wallet.dart';

import '../support/isar_test_utils.dart';

// The payment code of Alice in the BIP47 test vectors.
const _code =
    "PM8TJTLJbPRGxSbc8EJi42Wrr6QbNSaSSVJ5Y3E4pbCYiTHUskHg13935Ubb7q8tx9GVb"
    "h2UuRnBc3WSyJHhUrw8KhprKnn9eDznYGieTzFcwQRya4GA";

/// Like electrs, it does not say that it can batch.
class _Node extends Fake implements ElectrumXClient {
  final List<String> asked = [];
  int pending = 0;
  int mostPending = 0;

  Future<List<Map<String, dynamic>>> _answer(
    String scripthash,
    Map<String, dynamic> entry,
  ) async {
    asked.add(scripthash);
    pending++;
    if (pending > mostPending) mostPending = pending;
    // Later requests are answered first.
    await Future<void>.delayed(Duration(milliseconds: 20 - asked.length % 10));
    pending--;
    return [entry];
  }

  @override
  Future<Map<String, dynamic>> getServerFeatures({String? requestID}) async => {
    "server_version": "electrs/0.10.5",
  };

  @override
  Future<List<Map<String, dynamic>>> getHistory({
    required String scripthash,
    String? requestID,
  }) => _answer(scripthash, {"tx_hash": "tx of $scripthash", "height": 1});

  @override
  Future<List<Map<String, dynamic>>> getUTXOs({
    required String scripthash,
    String? requestID,
  }) => _answer(scripthash, {
    "tx_hash": scripthash,
    "tx_pos": 0,
    "height": 1,
    "value": 1000,
  });
}

class _CachedNode extends Fake implements CachedElectrumXClient {
  @override
  Future<Map<String, dynamic>> getTransaction({
    required String txHash,
    required CryptoCurrency cryptoCurrency,
    bool verbose = true,
  }) async => {
    "txid": txHash,
    "blockhash": "00",
    "blocktime": 1,
    "vout": [
      {
        "n": 0,
        "scriptPubKey": {"address": "address of $txHash"},
      },
    ],
  };
}

class _PaynymRs extends PaynymIsApi {
  final answer = Completer<PaynymResponse<PaynymAccount>>();

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) => answer.future;
}

class _SilentServer extends HTTP {
  @override
  Future<Response> post({
    required Uri url,
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
    required ({InternetAddress host, int port})? proxyInfo,
  }) => Completer<Response>().future;
}

class _Wallet extends BitcoinWallet {
  _Wallet() : super(CryptoCurrencyNetwork.main) {
    mainDB = MainDB.instance;
    electrumXClient = node;
    electrumXCachedClient = _CachedNode();
    paynymIsApi = paynymRs;
    doNotFireRefreshEvents = true;
  }

  final node = _Node();
  final paynymRs = _PaynymRs();

  @override
  String get walletId => "slow-server-test";

  @override
  bool get isViewOnly => false;

  @override
  WalletInfo get info => WalletInfo.createNew(
    coin: cryptoCurrency,
    name: walletId,
    walletIdOverride: walletId,
  );

  @override
  Future<int> fetchChainHeight({int retries = 1}) async => 100;
}

/// Only records the steps of a refresh.
class _RefreshingWallet extends _Wallet {
  final List<String> steps = [];
  final balanceShown = Completer<void>();

  @override
  Future<PaymentCode> getPaymentCode({
    required bool isSegwit,
    bool isTaproot = false,
  }) async => PaymentCode.fromPaymentCode(_code, networkType: networkType);

  @override
  Future<void> updateChainHeight() async {}

  @override
  Future<void> checkReceivingAddressForTransactions() async {}

  @override
  Future<void> checkChangeAddressForTransactions() async {}

  @override
  Future<void> updateTransactions({List<Address>? overrideAddresses}) async =>
      steps.add("history");

  @override
  Future<bool> updateUTXOs() async {
    steps.add("coins");
    return true;
  }

  @override
  Future<void> updateBalance() async {
    steps.add("balance");
    if (!balanceShown.isCompleted) balanceShown.complete();
  }

  @override
  Future<void> checkForNotificationTransactionsTo(
    Set<String> otherCodeStrings,
  ) async => steps.add("contacts $otherCodeStrings");
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group("a server that cannot batch is asked a few addresses at a time", () {
    late Isar isar;
    late _Wallet wallet;
    late List<String> addresses;

    setUpAll(() async {
      await initializeTestIsar();
      await coinlib.loadCoinlib();
    });

    setUp(() async {
      final directory = await Directory.systemTemp.createTemp("slow_server_");
      addTearDown(() => directory.delete(recursive: true));
      isar = await Isar.open(
        [AddressSchema, TransactionSchema, UTXOSchema],
        directory: directory.path,
        name: "slow-server-test",
        inspector: false,
      );
      addTearDown(() => isar.close());
      await MainDB.instance.initMainDB(mock: isar);
      wallet = _Wallet();
      addresses = [
        for (int i = 1; i <= 25; i++)
          coinlib.P2WPKHAddress.fromPublicKey(
            coinlib.ECPrivateKey(Uint8List(32)..[31] = i).pubkey,
            hrp: wallet.cryptoCurrency.networkParams.bech32Hrp,
          ).toString(),
      ];
    });

    String hash(String address) =>
        wallet.cryptoCurrency.addressToScriptHash(address: address);

    void expectAllAsked() {
      expect(wallet.node.asked, addresses.map(hash));
      expect(wallet.node.mostPending, 10);
    }

    test("for the history", () async {
      final history = await wallet.fetchHistory(addresses);
      expectAllAsked();
      expect(
        [for (final e in history) (e["address"], e["tx_hash"])],
        [for (final a in addresses) (a, "tx of ${hash(a)}")],
      );
    });

    test("for the coins", () async {
      await MainDB.instance.putAddresses([
        for (final (index, address) in addresses.indexed)
          Address(
            walletId: wallet.walletId,
            value: address,
            publicKey: const [],
            derivationIndex: index,
            derivationPath: null,
            type: AddressType.p2wpkh,
            subType: AddressSubType.receiving,
          ),
      ]);
      await wallet.updateUTXOs();
      expect(wallet.node.asked.toSet(), addresses.map(hash).toSet());
      expect(wallet.node.mostPending, 10);
      final coins = await isar.utxos.where().findAll();
      expect(coins.map((e) => e.txid).toSet(), addresses.map(hash).toSet());
    });
  });

  group("a slow paynym.rs", () {
    late _RefreshingWallet wallet;
    late Future<void> refresh;

    setUp(() async {
      wallet = _RefreshingWallet();
      refresh = wallet.refresh();
      await wallet.balanceShown.future.timeout(const Duration(seconds: 5));
    });

    const loaded = ["history", "coins", "balance"];

    test("does not hold up the balance, history and coins", () async {
      expect(wallet.steps, loaded);
      wallet.paynymRs.answer.complete(
        PaynymResponse(
          PaynymAccount("id", "+me", true, const [], const [], [
            PaynymAccountLite("a", "+a", _code, true),
          ]),
          200,
          "",
        ),
      );
      await refresh;
      expect(wallet.steps, [
        ...loaded,
        "contacts {$_code}",
        "coins",
        "balance",
      ]);
    });

    test("does not fail the refresh when it fails", () async {
      wallet.paynymRs.answer.completeError(const SocketException("offline"));
      await refresh;
      expect(wallet.steps, loaded);
      expect(wallet.refreshMutex.isLocked, isFalse);
    });
  });

  testWidgets("a paynym.rs that never answers is given up on", (tester) async {
    final api = PaynymIsApi()..client = _SilentServer();
    PaynymResponse<PaynymAccount>? response;
    unawaited(api.nym(_code).then((value) => response = value));
    await tester.pump(PaynymIsApi.requestTimeout ~/ 2);
    expect(response, isNull);
    await tester.pump(PaynymIsApi.requestTimeout);
    expect(response!.value, isNull);
  });
}
