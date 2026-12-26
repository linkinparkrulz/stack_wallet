import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bip32/bip32.dart' as bip32;
import 'package:bip39/bip39.dart' as bip39;
import 'package:bip47/bip47.dart';
import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;
import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_community/isar.dart';
import 'package:stackwallet/db/isar/main_db.dart';
import 'package:stackwallet/electrumx_rpc/cached_electrumx_client.dart';
import 'package:stackwallet/electrumx_rpc/electrumx_client.dart';
import 'package:stackwallet/models/isar/models/blockchain_data/v2/transaction_v2.dart';
import 'package:stackwallet/models/isar/models/isar_models.dart';
import 'package:stackwallet/models/paynym/paynym_account.dart';
import 'package:stackwallet/models/paynym/paynym_response.dart';
import 'package:stackwallet/utilities/extensions/extensions.dart';
import 'package:stackwallet/utilities/flutter_secure_storage_interface.dart';
import 'package:stackwallet/utilities/paynym_is_api.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';
import 'package:stackwallet/wallets/isar/models/wallet_info.dart';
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
          "height": _tipHeight - 9,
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
