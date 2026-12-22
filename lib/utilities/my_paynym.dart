import 'dart:async';

import '../models/paynym/paynym_account.dart';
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

/// Registers the codes of [wallet] that [account] does not list yet, so that
/// other wallets find this PayNym by any of them. Needs a claimed code.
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

  unawaited(
    addMissingPaymentCodes(api, wallet, account, myCodes).catchError(
      (Object e, StackTrace s) =>
          Logging.instance.w("addMissingPaymentCodes", error: e, stackTrace: s),
    ),
  );
  return account;
}
