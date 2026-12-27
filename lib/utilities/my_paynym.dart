import 'dart:async';

import 'package:bip47/bip47.dart';
import 'package:bitcoindart/bitcoindart.dart' as bitcoindart;
import 'package:collection/collection.dart';

import '../models/paynym/paynym_account.dart';
import '../models/paynym/paynym_account_lite.dart';
import '../models/paynym/paynym_code.dart';
import '../models/paynym/paynym_response.dart';
import '../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import 'logger.dart';
import 'paynym_is_api.dart';

/// Finds the paynym.rs account of a wallet that can share several payment
/// codes for one key ([myCodes]). A claimed account wins over an unclaimed
/// one, so a v1 PayNym claimed in another wallet is found even when this
/// wallet registered its taproot code too. Throws if no claimed one is found
/// while paynym.rs did not answer every lookup.
Future<PaynymAccount?> findPaynymAccount(
  PaynymIsApi api,
  List<String> myCodes,
) async {
  PaynymAccount? unclaimed;
  String? failure;
  for (final code in myCodes) {
    final response = await api.nym(code);
    final account = response.value;
    if (account == null) {
      if (response.statusCode < 0 || response.statusCode >= 500) {
        failure = response.message;
      }
      continue;
    }
    if (account.isClaimedBy(myCodes)) return account;
    unclaimed ??= account;
  }
  if (failure != null) throw Exception("paynym.rs did not answer: $failure");
  return unclaimed;
}

/// The nymID of the stand-in for this wallet's own PayNym while paynym.rs
/// cannot be reached.
const kOfflinePaynymId = "";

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
/// codes are registered in the background. If paynym.rs does not answer, a
/// wallet that claimed its PayNym before gets a stand-in, as its connections
/// are on chain and do not need paynym.rs.
Future<PaynymAccount?> fetchMyClaimedPaynym(
  PaynymInterface wallet,
  PaynymIsApi api,
) async {
  final myCodes = await wallet.getMyPaymentCodeStrings();
  final PaynymAccount? account;
  try {
    account = await findPaynymAccount(
      api,
      myCodes,
    ).timeout(const Duration(seconds: 20));
  } catch (e, s) {
    Logging.instance.w("fetchMyClaimedPaynym", error: e, stackTrace: s);
    if (!wallet.info.isPaynymClaimed) return null;
    return PaynymAccount(
      kOfflinePaynymId,
      "My PayNym",
      true,
      [PaynymCode(true, false, myCodes.first)],
      const [],
      const [],
    );
  }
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
          _connectionCache[code] = _lite(
            account.nymID,
            account.nymName,
            code,
            acceptsSegwit: account.segwit,
          );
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

PaynymAccountLite _lite(
  String nymId,
  String nymName,
  String code, {
  bool acceptsSegwit = false,
}) {
  bool segwit = acceptsSegwit;
  try {
    segwit |= PaymentCode.fromPaymentCode(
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

/// The same for every payment code of one contact, on any network.
String paynymContactKey(String code) => _contactKeys[code] ??=
    notificationAddressOf(code, bitcoindart.bitcoin) ?? code;

final Map<String, String> _contactKeys = {};

/// The PayNym among those that [me] is, is [connections] with, follows or is
/// followed by whose notification address is [address].
PaynymAccountLite? knownPaynymAt(
  String address, {
  PaynymAccount? me,
  Iterable<PaynymAccountLite> connections = const [],
}) => [
  if (me != null && me.nymID != kOfflinePaynymId && me.codes.isNotEmpty)
    _lite(me.nymID, me.nymName, me.primaryPaymentCode.code),
  ...connections,
  ...?me?.following,
  ...?me?.followers,
].firstWhereOrNull((e) => e.hasPaynym && paynymContactKey(e.code) == address);

/// Whether [me] follows the PayNym with payment code [code].
bool isFollowing(PaynymAccount? me, String code) =>
    me?.following.any(
      (e) => paynymContactKey(e.code) == paynymContactKey(code),
    ) ??
    false;

/// The claimed code of [me], which paynym.rs issues tokens for. It may be the
/// segwit or taproot code rather than the v1 code.
Future<String> _claimedCode(PaynymInterface wallet, PaynymAccount? me) async =>
    me?.codes.where((e) => e.claimed).firstOrNull?.code ??
    (await wallet.getPaymentCode(isSegwit: false)).toString();

/// Makes [me], the PayNym of [wallet], follow the PayNym with payment code
/// [code] on paynym.rs, or stop following it if [follow] is false. Returns
/// that PayNym, or null if the code has none. Throws if paynym.rs did not do
/// it.
Future<PaynymAccountLite?> setFollowing(
  PaynymIsApi api,
  PaynymInterface wallet,
  PaynymAccount? me,
  String code, {
  required bool follow,
}) async {
  final lookup = await api.nym(code, true);
  final account = lookup.value;
  if (account == null) {
    if (lookup.statusCode == 404) return null;
    throw Exception("Looking up the PayNym: $lookup");
  }
  final target = account.primaryPaymentCode.code;
  final myCode = await _claimedCode(wallet, me);

  // paynym.rs sometimes answers "bad signature" to a good one.
  const tries = 10;
  for (int i = 1; ; i++) {
    final token = await api.token(myCode);
    if (token.value == null) throw Exception("PayNym token: $token");
    final signature = await wallet.signStringWithNotificationKey(token.value!);
    final PaynymResponse<Object> result = follow
        ? await api.follow(token.value!, signature, target)
        : await api.unfollow(token.value!, signature, target);
    if (result.statusCode == 200) break;
    if (result.statusCode != 401 || i == tries) {
      throw Exception("PayNym follow: $result");
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return _lite(
    account.nymID,
    account.nymName,
    target,
    acceptsSegwit: account.segwit,
  );
}

/// Whether [message] could be an Auth47 challenge or a paynym.rs login token.
/// The notification key signs those too, so someone who asks for a signature
/// of one could log in with it. A token is a single word.
bool couldBeLogin(String message) =>
    message.toLowerCase().contains("auth47:") ||
    !message.trim().contains(RegExp(r"\s"));

/// A contact for a payment code that has no PayNym.
PaynymAccountLite unnamedContact(String code) =>
    _lite(code, kUnnamedPaymentCode, code);

/// The contacts [wallet] has a BIP47 connection with on chain, other than
/// [me]: those it notified, and those that notified it. The ones that
/// paynym.rs does not know are unnamed.
Future<List<PaynymAccountLite>> loadPaynymConnections(
  PaynymIsApi api,
  PaynymInterface wallet,
  PaynymAccount me,
) async {
  final codes = await wallet.getNotificationPaymentCodes();
  final sent = codes.sent.map((e) => e.toString()).toSet();
  final received = [
    for (final candidates in codes.received)
      candidates.map((e) => e.toString()).toList(),
  ];
  final resolved = {
    for (final contact in await resolvePaymentCodes(api, {
      ...sent,
      ...received.flattened,
    }, keepUnknown: (_) => true))
      contact.code: contact,
  };
  return [
    for (final code in sent) resolved[code]!,
    // At most one candidate is a code that someone owns.
    for (final candidates in received)
      candidates
              .map((e) => resolved[e]!)
              .firstWhereOrNull((e) => e.hasPaynym) ??
          resolved[candidates.first]!,
  ].where((e) => e.nymId != me.nymID).toList();
}

/// One contact per nym: the ones that are connected on chain, then the other
/// accounts that this wallet's PayNym follows on paynym.rs.
List<PaynymAccountLite> mergeContacts(
  List<PaynymAccountLite> following,
  List<PaynymAccountLite> connections,
) {
  final contacts = <PaynymAccountLite>[];
  for (final contact in [...connections, ...following]) {
    final index = contacts.indexWhere(
      (e) =>
          e.nymId == contact.nymId ||
          paynymContactKey(e.code) == paynymContactKey(contact.code),
    );
    if (index < 0) {
      contacts.add(contact);
    } else if (contact.hasPaynym && !contacts[index].hasPaynym) {
      contacts[index] = contact;
    }
  }
  return contacts;
}
