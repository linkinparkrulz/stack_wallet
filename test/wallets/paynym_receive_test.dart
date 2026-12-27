import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bip47/bip47.dart';
import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;
import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;
import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';
import 'package:stackwallet/db/isar/main_db.dart';
import 'package:stackwallet/electrumx_rpc/cached_electrumx_client.dart';
import 'package:stackwallet/electrumx_rpc/electrumx_client.dart';
import 'package:stackwallet/exceptions/wallet/insufficient_balance_exception.dart';
import 'package:stackwallet/exceptions/wallet/paynym_send_exception.dart';
import 'package:stackwallet/models/isar/models/blockchain_data/v2/transaction_v2.dart';
import 'package:stackwallet/models/isar/models/isar_models.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_account_lite.dart';
import 'package:stackwallet/models/paynym/paynym_code.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/utilities/enums/derive_path_type_enum.dart';
import 'package:stackwallet/utilities/extensions/extensions.dart';
import 'package:stackwallet/utilities/flutter_secure_storage_interface.dart';
import 'package:stackwallet/utilities/my_paynym.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
import 'package:stackwallet/wallets/models/tx_data.dart';
import 'package:stackwallet/wallets/wallet/impl/bitcoin_wallet.dart';
import 'package:stackwallet/wallets/wallet/wallet.dart';
import 'package:stackwallet/wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';

import '../support/isar_test_utils.dart';

// The seeds of the BIP47 test vectors.
const _aliceSeed =
    "response seminar brave tip suit recall often sound stick owner lottery "
    "motion";
const _bobSeed =
    "reward upper indicate eight swift arch injury crystal super wrestle "
    "already dentist";

const _tipHeight = 800000;

/// A node with whatever transactions a test adds. Like electrs, it does not
/// report a version that the wallet knows can batch.
class _Node extends Fake implements ElectrumXClient {
  final Map<String, coinlib.Transaction> txs = {};
  final Map<String, Map<String, dynamic>> json = {};

  /// Transactions that are not in a block yet.
  final Set<String> unconfirmed = {};

  /// Set to make the node unreachable.
  bool offline = false;

  int pending = 0;
  int mostPending = 0;

  /// The address of each script, for the JSON of a transaction.
  final Map<String, String> addresses = {};

  String add(coinlib.Transaction tx, {List<String>? witness}) {
    txs[tx.txid] = tx;
    json[tx.txid] = {
      "txid": tx.txid,
      "hash": tx.txid,
      "version": tx.version,
      "size": 250,
      "vsize": 250,
      "blockhash": "00" * 32,
      "blocktime": 1700000000,
      "confirmations": 10,
      "vin": [
        for (final input in tx.inputs)
          {
            "txid": Uint8List.fromList(input.prevOut.hash.reversed.toList())
                .toHex,
            "vout": input.prevOut.n,
            "txinwitness": ?witness,
            "sequence": 0xffffffff,
          },
      ],
      "vout": [
        for (final (n, output) in tx.outputs.indexed)
          {
            "n": n,
            "value": output.value.toInt() / 1e8,
            "scriptPubKey": _script(output.scriptPubKey),
          },
      ],
    };
    return tx.txid;
  }

  Map<String, dynamic> _script(Uint8List script) {
    if (script.first == 0x6a) {
      // OP_RETURN OP_PUSHDATA1 80 <payment code>
      return {
        "asm": "OP_RETURN ${Uint8List.sublistView(script, 3).toHex}",
        "hex": script.toHex,
      };
    }
    return {"asm": "", "hex": script.toHex, "address": addresses[script.toHex]};
  }

  Iterable<(String, int, coinlib.Output)> _outputsTo(String scripthash) sync* {
    for (final MapEntry(key: txid, value: tx) in txs.entries) {
      for (final (n, output) in tx.outputs.indexed) {
        final hash = coinlib.sha256Hash(output.scriptPubKey);
        if (Uint8List.fromList(hash.reversed.toList()).toHex == scripthash) {
          yield (txid, n, output);
        }
      }
    }
  }

  Future<T> _answer<T>(T Function() answer) async {
    if (offline) throw const SocketException("offline");
    pending++;
    if (pending > mostPending) mostPending = pending;
    await Future<void>.delayed(Duration.zero);
    pending--;
    return answer();
  }

  @override
  Future<Map<String, dynamic>> getServerFeatures({String? requestID}) =>
      _answer(() => {"server_version": "electrs/0.10.5"});

  /// 5 sats per vByte.
  @override
  Future<Decimal> estimateFee({String? requestID, required int blocks}) =>
      _answer(() => Decimal.parse("0.00005"));

  @override
  Future<Map<String, dynamic>> getBlockHeadTip({String? requestID}) =>
      _answer(() => {"height": _tipHeight});

  @override
  Future<List<Map<String, dynamic>>> getHistory({
    required String scripthash,
    String? requestID,
  }) => _answer(
    () => [
      for (final (txid, _, _) in _outputsTo(scripthash))
        {"tx_hash": txid, "height": _tipHeight - 9},
    ],
  );

  @override
  Future<List<Map<String, dynamic>>> getUTXOs({
    required String scripthash,
    String? requestID,
  }) => _answer(
    () => [
      for (final (txid, n, output) in _outputsTo(scripthash))
        {
          "tx_hash": txid,
          "tx_pos": n,
          "height": unconfirmed.contains(txid) ? 0 : _tipHeight - 9,
          "value": output.value.toInt(),
        },
    ],
  );

  @override
  Future<Map<String, dynamic>> getTransaction({
    required String txHash,
    bool verbose = true,
    String? requestID,
  }) => _answer(
    () => verbose
        ? Map<String, dynamic>.from(json[txHash]!)
        : {"rawtx": txs[txHash]!.toHex()},
  );
}

class _CachedNode extends Fake implements CachedElectrumXClient {
  _CachedNode(this.node);

  final _Node node;

  @override
  Future<String?> getAuthenticatedRawTransaction({
    required String txHash,
    required CryptoCurrency cryptoCurrency,
  }) async => null;

  @override
  Future<void> putAuthenticatedRawTransaction({
    required String txHash,
    required String rawTxHex,
    required CryptoCurrency cryptoCurrency,
  }) async {}

  @override
  Future<Map<String, dynamic>> getTransaction({
    required String txHash,
    required CryptoCurrency cryptoCurrency,
    bool verbose = true,
  }) => node.getTransaction(txHash: txHash, verbose: verbose);
}

/// paynym.rs, which does not know anyone unless [answer] says otherwise.
class _PaynymRs extends PaynymIsApi {
  Future<PaynymResponse<PaynymAccount>> Function() answer = () async =>
      PaynymResponse(null, 404, "");

  @override
  Future<PaynymResponse<PaynymAccount>> nym(
    String code, [
    bool compact = false,
  ]) => answer();

  final List<String> added = [];

  @override
  Future<PaynymResponse<String>> token(String code) async =>
      PaynymResponse("token", 200, "");

  @override
  Future<PaynymResponse<bool>> add(
    String token,
    String signature,
    String nymID,
    String code,
  ) async {
    added.add(code);
    return PaynymResponse(true, 200, "");
  }
}

class _Storage extends FakeSecureStorage {
  final Set<String> _keys = {};

  @override
  Future<void> write({
    required String key,
    required String? value,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) {
    _keys.add(key);
    return super.write(key: key, value: value);
  }

  @override
  Future<List<String>> get keys async => _keys.toList();
}

class _BobsWallet extends BitcoinWallet {
  _BobsWallet(_Node node, this.paynymRs) : super(CryptoCurrencyNetwork.main) {
    mainDB = MainDB.instance;
    electrumXClient = node;
    electrumXCachedClient = _CachedNode(node);
    secureStorageInterface = _Storage();
    paynymIsApi = paynymRs;
    paynymContactsTimeout = const Duration(seconds: 1);
    doNotFireRefreshEvents = true;
  }

  final _PaynymRs paynymRs;

  @override
  String get walletId => "bob";

  @override
  bool get isViewOnly => false;

  @override
  Future<int> fetchChainHeight({int retries = 1}) async => _tipHeight;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Isar isar;
  late _Node node;
  late _PaynymRs paynymRs;
  late _BobsWallet bob;

  final aliceAccount = bip32.BIP32
      .fromSeed(bip39.mnemonicToSeed(_aliceSeed))
      .derivePath("m/47'/0'/0'");
  final aliceCode = PaymentCode.fromBip32Node(
    aliceAccount,
    networkType: bitcoindart.bitcoin,
    shouldSetSegwitBit: false,
  );

  setUpAll(() async {
    await initializeTestIsar();
    await coinlib.loadCoinlib();
  });

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp("paynym_receive_");
    addTearDown(() => directory.delete(recursive: true));
    isar = await Isar.open(
      [
        AddressSchema,
        TransactionSchema,
        TransactionV2Schema,
        UTXOSchema,
        WalletInfoSchema,
      ],
      directory: directory.path,
      name: "paynym-receive-test",
      inspector: false,
    );
    addTearDown(() => isar.close());
    await MainDB.instance.initMainDB(mock: isar);

    node = _Node();
    paynymRs = _PaynymRs();
    bob = _BobsWallet(node, paynymRs);
    await isar.writeTxn(
      () => isar.walletInfo.put(
        WalletInfo.createNew(
          coin: bob.cryptoCurrency,
          name: "Bob",
          walletIdOverride: "bob",
          // As created before SegWit was the default.
          overrideAddressType: AddressType.p2tr,
        ),
      ),
    );
    await bob.secureStorageInterface.write(
      key: Wallet.mnemonicKey(walletId: "bob"),
      value: _bobSeed,
    );
    await bob.checkSaveInitialReceivingAddress();
    await bob.getMyNotificationAddress();
  });

  coinlib.Output output(int value, String address) {
    final output = coinlib.Output.fromAddress(
      BigInt.from(value),
      coinlib.Address.fromString(address, bob.cryptoCurrency.networkParams),
    );
    node.addresses[output.scriptPubKey.toHex] = address;
    return output;
  }

  int funded = 0;

  /// An output of someone else, for a transaction to spend.
  coinlib.OutPoint funding() {
    final tx = coinlib.Transaction(
      inputs: [
        coinlib.RawInput(
          prevOut: coinlib.OutPoint(Uint8List(32), 0xffffffff),
          scriptSig: Uint8List.fromList([2, funded >> 8, funded++ & 0xff]),
        ),
      ],
      outputs: [output(5000000, "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")],
    );
    node.add(tx);
    node.json[tx.txid]!["vin"] = [
      {"coinbase": "00"},
    ];
    return coinlib.OutPoint(tx.hash, 0);
  }

  /// Alice connects to Bob, as in the BIP47 specification.
  Future<String> aliceConnects() async {
    final bobCode = await bob.getPaymentCode(isSegwit: false);
    final outpoint = funding();
    final aliceKey = coinlib.ECPrivateKey(Uint8List(32)..[31] = 7);
    final position = Uint8List(36)..setAll(0, outpoint.hash);
    ByteData.sublistView(position).setUint32(32, outpoint.n, Endian.little);
    final blinded = PaymentCode.blind(
      payload: aliceCode.getPayload(),
      mask: PaymentCode.getMask(
        SecretPoint(
          aliceKey.data,
          bobCode.notificationPublicKey(),
        ).ecdhSecret(),
        position,
      ),
      unBlind: false,
    );
    return node.add(
      coinlib.Transaction(
        inputs: [coinlib.RawInput(prevOut: outpoint, scriptSig: Uint8List(0))],
        outputs: [
          output(546, bobCode.notificationAddressP2PKH()),
          coinlib.Output.fromScriptBytes(
            BigInt.zero,
            Uint8List.fromList([0x6a, 0x4c, 80, ...blinded]),
          ),
        ],
      ),
      witness: ["30" * 71, aliceKey.pubkey.data.toHex],
    );
  }

  String pay(int value, String address) => node.add(
    coinlib.Transaction(
      inputs: [coinlib.RawInput(prevOut: funding(), scriptSig: Uint8List(0))],
      outputs: [output(value, address)],
    ),
  );

  /// The address Alice uses for her payment number [index] to Bob.
  Future<PaymentAddress> toBob(int index) async => PaymentAddress(
    bip32Node: aliceAccount.derive(0),
    paymentCode: await bob.getPaymentCode(isSegwit: true),
    networkType: bitcoindart.bitcoin,
    index: index,
  );

  String taprootAddress(PaymentAddress address) =>
      coinlib.P2TRAddress.fromTaproot(
        coinlib.Taproot(
          internalKey: coinlib.ECPublicKey(address.getDerivedSendPublicKey()),
        ),
        hrp: "bc",
      ).toString();

  Future<Map<String, UTXO>> coins() async => {
    for (final coin
        in await isar.utxos.where().walletIdEqualTo("bob").findAll())
      coin.txid: coin,
  };

  Future<Set<String>> shownHistory() async => {
    for (final tx
        in await isar.transactionV2s
            .buildQuery<TransactionV2>(
              whereClauses: [
                const IndexWhereClause.equalTo(
                  indexName: "walletId",
                  value: ["bob"],
                ),
              ],
              filter: bob.transactionFilterOperation,
            )
            .findAll())
      tx.txid,
  };

  test("payments from a connected PayNym arrive, on every type", () async {
    await aliceConnects();
    final legacy = pay(1000, (await toBob(0)).getSendAddressP2PKH());
    final segwit = pay(2000, (await toBob(0)).getSendAddressP2WPKH());
    final taproot = pay(4000, taprootAddress(await toBob(0)));

    await bob.refresh();

    expect((await coins()).keys, containsAll([legacy, segwit, taproot]));
    expect(await shownHistory(), {legacy, segwit, taproot});
    expect(bob.info.cachedBalance.spendable.raw.toInt(), 7000);
  });

  test("later payments arrive, also when one was skipped", () async {
    await aliceConnects();
    await bob.refresh();

    final sent = [
      pay(1000, (await toBob(0)).getSendAddressP2WPKH()),
      // Payments 1 to 3 never confirmed.
      pay(2000, (await toBob(4)).getSendAddressP2WPKH()),
      pay(4000, (await toBob(9)).getSendAddressP2WPKH()),
    ];
    await bob.refresh();

    expect((await coins()).keys, containsAll(sent));
    expect(bob.info.cachedBalance.spendable.raw.toInt(), 7000);
  });

  test("a coin from a PayNym can be spent and sign a message", () async {
    await aliceConnects();
    pay(2000, (await toBob(0)).getSendAddressP2WPKH());
    await bob.refresh();

    final address = (await MainDB.instance.getAddress(
      "bob",
      (await toBob(0)).getSendAddressP2WPKH(),
    ))!;
    final key = await bob.getPrivateKey(address);
    expect(
      coinlib.P2WPKHAddress.fromPublicKey(key.pubkey, hrp: "bc").toString(),
      address.value,
    );
    expect(
      await bob.verifyMessage(
        "hello from bob",
        address: address.value,
        signature: await bob.signMessage("hello from bob", address: address),
      ),
      isTrue,
    );
  });

  test("the 546 sat connection is not in the balance or history", () async {
    final connection = await aliceConnects();
    await bob.refresh();

    expect(bob.info.cachedBalance.total.raw, BigInt.zero);
    expect(bob.info.cachedBalance.blockedTotal.raw, BigInt.zero);
    expect(await shownHistory(), isEmpty);
    // It is kept frozen, so that it is never spent by accident.
    expect((await coins())[connection]!.isBlocked, isTrue);
  });

  test("the 546 sat connection is only listed as a frozen output", () async {
    final payment = pay(2000, (await toBob(0)).getSendAddressP2WPKH());
    final connection = await aliceConnects();
    await bob.refresh();

    Set<String> listed(CCFilter filter, {String search = ""}) {
      final ids = MainDB.instance.queryUTXOsSync(
        walletId: "bob",
        filter: filter,
        sort: CCSortDescriptor.age,
        searchTerm: search,
        locale: "en_US",
        cryptoCurrency: bob.cryptoCurrency,
      );
      final grouped = MainDB.instance.queryUTXOsGroupedByAddressSync(
        walletId: "bob",
        filter: filter,
        sort: CCSortDescriptor.address,
        searchTerm: search,
        locale: "en_US",
        cryptoCurrency: bob.cryptoCurrency,
      );
      expect(grouped.values.expand((e) => e).toSet(), ids.toSet());
      return isar.utxos.getAllSync(ids).map((e) => e!.txid).toSet();
    }

    expect(listed(CCFilter.all), {payment});
    expect(listed(CCFilter.available), {payment});
    expect(listed(CCFilter.frozen), {connection});
    expect(listed(CCFilter.all, search: connection), {connection});

    await MainDB.instance.putUTXO(
      (await coins())[connection]!.copyWith(isBlocked: false),
    );
    expect(listed(CCFilter.all), {payment, connection});
  });

  test("an unfrozen connection output is counted", () async {
    final connection = await aliceConnects();
    await bob.refresh();
    await MainDB.instance.putUTXO(
      (await coins())[connection]!.copyWith(isBlocked: false),
    );
    await bob.refresh();

    expect(bob.info.cachedBalance.spendable.raw.toInt(), 546);
  });

  group("once the PayNym is claimed", () {
    Future<PaynymAccount> claimedAccount({bool taproot = false}) async =>
        PaynymAccount(
          "id",
          "+bob",
          true,
          [
            PaynymCode(
              true,
              true,
              (await bob.getPaymentCode(
                isSegwit: true,
                isTaproot: taproot,
              )).toString(),
            ),
          ],
          const [],
          const [],
        );

    test("the wallet receives and gets change on SegWit", () async {
      final taproot = (await bob.getCurrentReceivingAddress())!;
      expect(taproot.type, AddressType.p2tr);
      final coin = pay(3000, taproot.value);
      await bob.refresh();
      expect(bob.info.mainAddressType, AddressType.p2tr);
      expect(bob.supportedAddressTypes, contains(AddressType.p2tr));

      // Another device used this seed's first SegWit addresses.
      final account = await claimedAccount();
      final segwit = await bob.getOrCreateCurrentReceivingAddress(
        derivePathType: DerivePathType.bip84,
      );
      final onSegwit = pay(1000, segwit.value);
      paynymRs.answer = () async => PaynymResponse(account, 200, "");
      await bob.refresh();

      expect(bob.info.mainAddressType, AddressType.p2wpkh);
      expect(bob.supportedAddressTypes, {
        AddressType.p2pkh,
        AddressType.p2wpkh,
      });
      final receiving = (await bob.getCurrentReceivingAddress())!;
      expect(receiving.type, AddressType.p2wpkh);
      expect(receiving.derivationIndex, 1);
      expect(bob.info.cachedReceivingAddress, receiving.value);
      expect((await bob.getCurrentChangeAddress())!.type, AddressType.p2wpkh);

      // Taproot coins are kept, also ones that arrive later.
      final later = pay(5000, taproot.value);
      await bob.refresh();
      expect((await coins()).keys, containsAll([coin, onSegwit, later]));
      expect(bob.info.cachedBalance.spendable.raw.toInt(), 9000);
      expect((await bob.getCurrentReceivingAddress())!.value, receiving.value);
    });

    test("it stays on SegWit without paynym.rs", () async {
      await bob.useSegwitForPaynym();
      // As after restoring a backup.
      await bob.info.updateMainAddressType(
        newType: AddressType.p2tr,
        isar: isar,
      );
      await bob.refresh();
      expect(bob.info.mainAddressType, AddressType.p2wpkh);
    });

    test("only the v1 and SegWit codes are registered", () async {
      for (final taproot in [false, true]) {
        paynymRs.added.clear();
        final account = await claimedAccount(taproot: taproot);
        paynymRs.answer = () async => PaynymResponse(account, 200, "");
        expect(await fetchMyClaimedPaynym(bob, paynymRs), account);
        await pumpEventQueue();
        expect(paynymRs.added, [
          (await bob.getPaymentCode(isSegwit: false)).toString(),
          if (taproot) (await bob.getPaymentCode(isSegwit: true)).toString(),
        ]);
        expect(bob.info.mainAddressType, AddressType.p2wpkh);
      }
    });

    test("an unclaimed PayNym changes nothing", () async {
      final account = await claimedAccount();
      paynymRs.answer = () async => PaynymResponse(
        account.copyWith(
          codes: [PaynymCode(false, true, account.codes.single.code)],
        ),
        200,
        "",
      );
      await bob.refresh();
      expect(bob.info.mainAddressType, AddressType.p2tr);
      expect(bob.info.isPaynymClaimed, isFalse);
    });
  });

  group("connecting with only Taproot coins", () {
    late String alice;
    late String taproot;

    Future<TxData> connect() async => bob.prepareNotificationTx(
      selectedTxFeeRate: (await bob.fees).medium,
      targetPaymentCodeString: alice,
    );

    setUp(() async {
      alice = aliceCode.toString();
      taproot = (await bob.getCurrentReceivingAddress())!.value;
      await bob.useSegwitForPaynym();
    });

    test("one coin can be moved to SegWit, and then pays for it", () async {
      final small = pay(1500, taproot);
      final enough = pay(40000, taproot);
      final large = pay(900000, taproot);
      await bob.refresh();
      await expectLater(connect(), throwsA(isA<PaynymTaprootCoinsException>()));

      final move = await bob.prepareMoveToSegwit();
      final receiving = (await bob.getCurrentReceivingAddress())!;
      expect(receiving.type, AddressType.p2wpkh);
      expect(move.usedUTXOs!.single.id, contains(enough));
      expect(move.recipients!.single.address, receiving.value);
      expect(move.recipients!.single.isChange, isFalse);
      final fee = move.fee!.raw.toInt();
      expect(fee, inInclusiveRange(5 * 95, 5 * 115));
      expect(move.amountWithoutChange!.raw.toInt(), 40000 - fee);

      // Sent, but the wallet has not synced yet.
      final spent = (await coins())[enough]!;
      await MainDB.instance.putUTXO(spent.copyWith(used: true));
      await expectLater(connect(), throwsA(isA<PaynymCoinPendingException>()));
      expect(
        (await bob.prepareMoveToSegwit()).usedUTXOs!.single.id,
        contains(large),
      );

      final tx = coinlib.Transaction.fromHex(move.raw!);
      node.addresses[tx.outputs.single.scriptPubKey.toHex] = receiving.value;
      final moved = node.add(tx);
      node.unconfirmed.add(moved);
      await isar.writeTxn(() => isar.utxos.delete(spent.id));
      await bob.refresh();
      await expectLater(connect(), throwsA(isA<PaynymCoinPendingException>()));

      node.unconfirmed.clear();
      await bob.refresh();
      final connection = await connect();
      expect(connection.utxos!.single.id, contains(moved));
      expect((await coins()).keys, containsAll([small, large]));
    });

    test("the largest coin is moved if none is large enough", () async {
      pay(1500, taproot);
      final larger = pay(3000, taproot);
      await bob.refresh();
      expect(
        (await bob.prepareMoveToSegwit()).usedUTXOs!.single.id,
        contains(larger),
      );
    });

    test("a wallet without coins still needs a deposit", () async {
      await bob.refresh();
      await expectLater(
        connect(),
        throwsA(isA<InsufficientBalanceException>()),
      );
      await expectLater(
        bob.prepareMoveToSegwit(),
        throwsA(isA<PaynymSendException>()),
      );
    });
  });

  test("a new wallet uses SegWit, and still finds its Taproot coins when it "
      "is restored from its seed", () async {
    final old = (await bob.getCurrentReceivingAddress())!.value;
    expect(old, startsWith("bc1p"));
    final coin = pay(40000, old);

    await isar.writeTxn(() async {
      await isar.addresses.clear();
      await isar.walletInfo.clear();
      await isar.walletInfo.put(
        WalletInfo.createNew(
          coin: bob.cryptoCurrency,
          name: "Bob",
          walletIdOverride: "bob",
        ),
      );
    });
    await bob.recover(isRescan: false);
    await bob.refresh();

    expect((await coins()).keys, [coin]);
    await bob.checkChangeAddressForTransactions();
    for (final address in [
      await bob.getCurrentReceivingAddress(),
      await bob.getCurrentChangeAddress(),
    ]) {
      expect(address!.value, startsWith("bc1q"));
    }
  });

  group("a contact", () {
    /// Alice's codes: v1, SegWit and Taproot.
    late List<String> codes;

    Future<List<PaynymConnection>> connections() =>
        Future.wait(codes.map(bob.connectionWith));

    setUp(
      () => codes = [
        for (final (segwit, taproot) in [
          (false, false),
          (true, false),
          (false, true),
        ])
          PaymentCode.fromBip32Node(
            aliceAccount,
            networkType: bitcoindart.bitcoin,
            shouldSetSegwitBit: segwit,
            shouldSetTaprootBit: taproot,
          ).toString(),
      ],
    );

    test("who connected to this wallet can pay it, but not be paid", () async {
      expect(await connections(), everyElement(PaynymConnection.none));
      await aliceConnects();
      await bob.refresh();
      expect(await connections(), everyElement(PaynymConnection.receiveOnly));

      final contact = PaynymAccountLite("a", "+a", codes.first, true);
      await expectLater(
        bob.preparePaymentCodeSend(
          txData: TxData(
            paynymAccountLite: contact,
            recipients: [
              TxRecipient(
                address: contact.code,
                amount: bob.info.cachedBalance.total,
                isChange: false,
                addressType: AddressType.unknown,
              ),
            ],
          ),
        ),
        throwsA(isA<PaynymSendException>()),
      );
    });

    test("this wallet connected to can be paid, on any code", () async {
      await aliceConnects();
      await bob.useSegwitForPaynym();
      pay(40000, (await bob.getCurrentReceivingAddress())!.value);
      await bob.refresh();

      final connection = await bob.prepareNotificationTx(
        selectedTxFeeRate: (await bob.fees).medium,
        targetPaymentCodeString: codes[1],
      );
      final tx = coinlib.Transaction.fromHex(connection.raw!);
      for (final address in [
        aliceCode.notificationAddressP2PKH(),
        (await bob.getCurrentChangeAddress())!.value,
      ]) {
        output(0, address); // Tells the node which script it has.
      }
      node.add(tx);
      await bob.refresh();
      expect(await connections(), everyElement(PaynymConnection.canSend));
    });

    test("without a PayNym is listed if it is connected, also when paynym.rs "
        "does not answer", () async {
      await aliceConnects();
      await bob.refresh();
      final me = PaynymAccount("bob", "+bob", true, const [], const [], []);
      for (final status in [-1, 404]) {
        paynymRs.answer = () async => PaynymResponse(null, status, "");
        final contact = (await loadPaynymConnections(paynymRs, bob, me)).single;
        expect(contact.code, codes.first);
        expect(contact.nymName, kUnnamedPaymentCode);
      }
    });

    test("can be given a nickname, for all of its codes", () async {
      Map<String, String> saved() => bob.info.paynymNicknames;
      await bob.setPaynymNickname(codes[1], " Alice ");
      for (final code in codes) {
        expect(saved()[paynymContactKey(code)], "Alice");
      }
      await bob.setPaynymNickname(codes[0], "Ally");
      expect(saved().values, ["Ally"]);
      await bob.setPaynymNickname(codes[2], " ");
      expect(saved(), isEmpty);
    });
  });

  test("the PayNym page can be opened while paynym.rs does not answer, once "
      "the PayNym is claimed", () async {
    paynymRs.answer = () async => PaynymResponse(null, -1, "offline");
    expect(await fetchMyClaimedPaynym(bob, paynymRs), isNull);
    await bob.useSegwitForPaynym();
    final account = (await fetchMyClaimedPaynym(bob, paynymRs))!;
    expect(account.nymID, kOfflinePaynymId);
    expect(
      account.primaryPaymentCode.code,
      (await bob.getPaymentCode(isSegwit: false)).toString(),
    );
    // paynym.rs says that it is not claimed any more.
    paynymRs.answer = () async => PaynymResponse(null, 404, "");
    expect(await fetchMyClaimedPaynym(bob, paynymRs), isNull);
  });

  test("contacts are paid on SegWit, even if they accept Taproot", () async {
    PaymentCode code({required bool segwit, required bool taproot}) =>
        PaymentCode.fromBip32Node(
          aliceAccount,
          networkType: bitcoindart.bitcoin,
          shouldSetSegwitBit: segwit,
          shouldSetTaprootBit: taproot,
        );
    DerivePathType typeFor(PaymentCode code) => paynymSendType(
      code,
      PaynymAccountLite(
        "id",
        "+alice",
        code.toString(),
        false,
        taproot: code.isTaprootEnabled(),
      ),
    );
    expect(typeFor(code(segwit: true, taproot: true)), DerivePathType.bip84);
    expect(typeFor(code(segwit: true, taproot: false)), DerivePathType.bip84);
    expect(typeFor(code(segwit: false, taproot: false)), DerivePathType.bip44);

    Future<Address> next(DerivePathType type) async =>
        bob.nextUnusedSendAddressFrom(
          pCode: aliceCode,
          derivePathType: type,
          privateKeyNode: await bob.deriveNotificationBip32Node(),
        );
    // An unpaid Taproot address is not used up, a paid one is.
    final taproot = await next(DerivePathType.bip86);
    expect(taproot.value, startsWith("bc1p"));
    final segwit = await next(DerivePathType.bip84);
    expect(segwit.value, startsWith("bc1q"));
    expect(segwit.derivationIndex, 0);
    pay(1000, taproot.value);
    expect((await next(DerivePathType.bip84)).derivationIndex, 1);
  });

  test("a refresh without news adds no addresses or stored codes", () async {
    await aliceConnects();
    await bob.refresh();
    final storage = bob.secureStorageInterface as _Storage;
    final addresses = await isar.addresses.count();
    final writes = storage.writes;
    final reads = storage.reads;

    await bob.refresh();

    expect(await isar.addresses.count(), addresses);
    expect(storage.writes, writes);
    // Payment codes are kept in memory. All of this is for one contact; the
    // reads used to grow with every address of every contact.
    expect(storage.reads - reads, lessThan(5));
    expect(
      (await storage.keys).where((e) => e.startsWith(kPCodeKeyPrefix)),
      hasLength(lessThanOrEqualTo(4)),
    );
  });

  test("requests are sent a few at a time to a node without batches", () async {
    await aliceConnects();
    await bob.refresh();
    expect(node.mostPending, inInclusiveRange(2, 25));
  });

  group("a plain payment arrives", () {
    Future<void> expectPaymentArrives() async {
      final address = (await bob.getCurrentReceivingAddress())!.value;
      final sent = [pay(1000, address), pay(2000, address)];
      await bob.refresh().timeout(const Duration(seconds: 10));

      expect(await shownHistory(), sent.toSet());
      expect((await coins()).keys, containsAll(sent));
      expect(bob.info.cachedBalance.spendable.raw.toInt(), 3000);
      expect(bob.refreshMutex.isLocked, isFalse);
    }

    test("when paynym.rs is offline", () async {
      paynymRs.answer = () async => throw const SocketException("offline");
      await expectPaymentArrives();
    });

    test("when paynym.rs never answers", () async {
      paynymRs.answer = () => Completer<PaynymResponse<PaynymAccount>>().future;
      await expectPaymentArrives();
    });
  });
}
