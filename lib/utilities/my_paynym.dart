import 'dart:async';

import 'package:bip47/bip47.dart';
import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;

import '../models/paynym/paynym_account.dart';
import '../models/paynym/paynym_account_lite.dart';
import '../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import 'logger.dart';
import 'paynym_is_api.dart';

/// Finds the paynym.rs account of a wallet that can share several payment
/// codes for one key ([myCodes]). A claimed account wins over an unclaimed
/// one, so a v1 PayNym claimed in another wallet is found even when this
/// wallet registered its taproot code too.
Future<PaynymAccount?> findPaynymAccount(
  PaynymIsApi api,
  List<String> myCodes,
) async {
  PaynymAccount? unclaimed;
  for (final code in myCodes) {
    final account = (await api.nym(code)).value;
    if (account == null) continue;
    if (account.isClaimedBy(myCodes)) return account;
    unclaimed ??= account;
  }
  return unclaimed;
}

/// Registers the v1 and segwit codes of [wallet] that [account] does not list
/// yet, as Samourai and Ashigaru do, so that other wallets find this PayNym by
/// either. Needs a claimed code.
Future<void> addMissingPaymentCodes(
  PaynymIsApi api,
  PaynymInterface wallet,
  PaynymAccount account,
  List<String> myCodes,
) async {
  final claimed = account.codes
      .where((e) => e.claimed && myCodes.contains(e.code))
      .firstOrNull;
  if (claimed == null) return;

  for (final code in account.missingCodes(myCodes)) {
    // Do not invite payments to Taproot addresses.
    if (PaynymAccountLite.inferTaproot(code)) continue;

    final token = (await api.token(claimed.code)).value;
    if (token == null) return;
    final signature = await wallet.signStringWithNotificationKey(token);
    final added = await api.add(token, signature, account.nymID, code);
    if (added.value != true) {
      Logging.instance.w("Adding $code to ${account.nymName}: $added");
    }
  }
}

/// This wallet's paynym.rs account if one of its codes is claimed. Missing
/// codes are registered in the background.
Future<PaynymAccount?> fetchMyClaimedPaynym(
  PaynymInterface wallet,
  PaynymIsApi api,
) async {
  final myCodes = await wallet.getMyPaymentCodeStrings();
  final account = await findPaynymAccount(api, myCodes);
  if (account == null || !account.isClaimedBy(myCodes)) return null;

  await wallet.useSegwitForPaynym();
  unawaited(
    addMissingPaymentCodes(api, wallet, account, myCodes).catchError(
      (Object e, StackTrace s) =>
          Logging.instance.w("addMissingPaymentCodes", error: e, stackTrace: s),
    ),
  );
  return account;
}

/// The name shown for a contact whose payment code has no PayNym.
const kUnnamedPaymentCode = "Payment code";

/// PayNyms by payment code, resolved once per app session. Null for a code
/// that paynym.rs does not know; a failed lookup is not cached.
final Map<String, PaynymAccountLite?> _connectionCache = {};

/// The PayNym behind each of [codes]. paynym.rs names the code and gives the
/// nymID that ties a nym's v1, segwit and taproot codes together. Codes it
/// does not know are kept, unnamed, when [keepUnknown] returns true.
Future<List<PaynymAccountLite>> resolvePaymentCodes(
  PaynymIsApi api,
  Iterable<String> codes, {
  required bool Function(String code) keepUnknown,
}) async {
  final resolved = await Future.wait(
    codes.map((code) async {
      if (!_connectionCache.containsKey(code)) {
        final response = await api.nym(code, true);
        final account = response.value;
        if (account != null) {
          _connectionCache[code] = _lite(account.nymID, account.nymName, code);
        } else if (response.statusCode == 404) {
          _connectionCache[code] = null;
        }
      }
      return _connectionCache[code] ??
          (keepUnknown(code) ? unnamedContact(code) : null);
    }),
  );
  return resolved.nonNulls.toList();
}

PaynymAccountLite _lite(String nymId, String nymName, String code) {
  bool segwit = false;
  try {
    segwit = PaymentCode.fromPaymentCode(
      code,
      networkType: bitcoindart.bitcoin,
    ).isSegWitEnabled();
  } catch (_) {}
  return PaynymAccountLite(
    nymId,
    nymName,
    code,
    segwit,
    taproot: PaynymAccountLite.inferTaproot(code),
  );
}

/// Whether [code] is a BIP47 payment code.
bool isPaymentCode(String code, bitcoindart.NetworkType networkType) {
  try {
    return PaymentCode.fromPaymentCode(
      code,
      networkType: networkType,
    ).isValid();
  } catch (_) {
    return false;
  }
}

/// The notification address of [code], or null if [code] is not a payment
/// code. A message signed with a payment code is signed with the key of this
/// address, as Samourai and Ashigaru do, so it verifies against it.
String? notificationAddressOf(
  String code,
  bitcoindart.NetworkType networkType,
) => isPaymentCode(code, networkType)
    ? PaymentCode.fromPaymentCode(
        code,
        networkType: networkType,
      ).notificationAddressP2PKH()
    : null;

/// Whether [message] could be an Auth47 challenge or a paynym.rs login token.
/// The notification key signs those too, so someone who asks for a signature
/// of one could log in with it. A token is a single word.
bool couldBeLogin(String message) =>
    message.toLowerCase().contains("auth47:") ||
    !message.trim().contains(RegExp(r"\s"));

/// A contact for a payment code that has no PayNym.
PaynymAccountLite unnamedContact(String code) =>
    _lite(code, kUnnamedPaymentCode, code);

/// The PayNyms [wallet] has a BIP47 connection with on chain, other than
/// [me]: codes it notified, and codes that notified it. A received code that
/// paynym.rs does not know is left out, since un-blinding a transaction that
/// only looks like a notification gives a code nobody owns.
Future<List<PaynymAccountLite>> loadPaynymConnections(
  PaynymIsApi api,
  PaynymInterface wallet,
  PaynymAccount me,
) async {
  final codes = await wallet.getNotificationPaymentCodes();
  final sent = codes.sent.map((e) => e.toString()).toSet();
  final connected = await resolvePaymentCodes(api, {
    ...sent,
    ...codes.received.map((e) => e.toString()),
  }, keepUnknown: sent.contains);
  return connected.where((e) => e.nymId != me.nymID).toList();
}

/// One contact per nym: the accounts [me] follows on paynym.rs, then the ones
/// it is only connected with on chain.
List<PaynymAccountLite> mergeContacts(
  List<PaynymAccountLite> following,
  List<PaynymAccountLite> connections,
) {
  final byNym = <String, PaynymAccountLite>{};
  for (final contact in [...following, ...connections]) {
    byNym.putIfAbsent(contact.nymId, () => contact);
  }
  return byNym.values.toList();
}
