import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../exceptions/wallet/paynym_send_exception.dart';
import '../../../notifications/show_flush_bar.dart';
import '../../../pages_desktop_specific/desktop_home_view.dart';
import '../../../providers/global/wallets_provider.dart';
import '../../../route_generator.dart';
import '../../../utilities/show_loading.dart';
import '../../../utilities/util.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import '../../../widgets/desktop/desktop_dialog.dart';
import '../../../widgets/desktop/primary_button.dart';
import '../../../widgets/desktop/secondary_button.dart';
import '../../../widgets/stack_dialog.dart';
import '../../send_view/confirm_transaction_view.dart';
import '../paynym_home_view.dart';

/// Closes everything on top of the PayNym page.
void popToPaynymHome(NavigatorState rootNavigator) => rootNavigator.popUntil(
  (route) =>
      route.isFirst ||
      route.settings.name ==
          (Util.isDesktop
              ? DesktopHomeView.routeName
              : PaynymHomeView.routeName),
);

/// Tells why connecting to a PayNym failed. If that is because the wallet only
/// has Taproot coins, offers to move one of them to a SegWit address.
Future<void> showPaynymConnectProblem(
  BuildContext context,
  WidgetRef ref, {
  required String walletId,
  required Object error,
}) async {
  if (error is PaynymTaprootCoinsException) {
    return _offerMoveToSegwit(context, ref, walletId);
  }
  await _showMessage(
    context,
    error is PaynymCoinPendingException ? "Almost ready" : "Error",
    error,
  );
}

Future<void> _showMessage(BuildContext context, String title, Object message) =>
    showDialog<void>(
      context: context,
      builder: (context) => StackOkDialog(
        title: title,
        message: message.toString(),
        desktopPopRootNavigator: Util.isDesktop,
        maxWidth: Util.isDesktop ? 400 : null,
      ),
    );

Future<void> _offerMoveToSegwit(
  BuildContext context,
  WidgetRef ref,
  String walletId,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final buttonHeight = Util.isDesktop ? ButtonHeight.l : ButtonHeight.xl;

  final move = await showDialog<bool>(
    context: context,
    builder: (context) => StackDialog(
      width: Util.isDesktop ? 450 : null,
      title: "Move a coin to SegWit",
      message:
          "All your coins are on Taproot addresses, and those cannot be used "
          "to connect to a PayNym.\n\n"
          "You can move one coin to your own SegWit address and connect once "
          "it has confirmed. You will see the network fee before you send. "
          "Anyone can see on the blockchain that the coin moved.",
      leftButton: SecondaryButton(
        label: "Cancel",
        buttonHeight: buttonHeight,
        onPressed: () => navigator.pop(false),
      ),
      rightButton: PrimaryButton(
        label: "Move a coin",
        buttonHeight: buttonHeight,
        onPressed: () => navigator.pop(true),
      ),
    ),
  );
  if (move != true || !context.mounted) return;

  Exception? error;
  final wallet = ref.read(pWallets).getWallet(walletId) as PaynymInterface;
  final txData = await showLoading(
    whileFuture: wallet.prepareMoveToSegwit(),
    context: context,
    message: "Preparing transaction",
    rootNavigator: true,
    onException: (e) => error = e,
  );
  if (!context.mounted) return;
  if (txData == null) {
    return _showMessage(context, "Could not move a coin", error ?? "");
  }

  final confirmView = ConfirmTransactionView(
    walletId: walletId,
    txData: txData,
    onSuccess: () {},
    onSuccessInsteadOfRouteOnSuccess: () {
      if (context.mounted) {
        showFloatingFlushBar(
          type: FlushBarType.success,
          message: "Coin sent. Connect again once it has confirmed.",
          duration: const Duration(seconds: 4),
          context: context,
        );
      }
      popToPaynymHome(navigator);
    },
  );
  if (Util.isDesktop) {
    await showDialog<void>(
      context: context,
      builder: (context) => DesktopDialog(
        maxHeight: MediaQuery.of(context).size.height - 64,
        maxWidth: 580,
        child: confirmView,
      ),
    );
  } else {
    await navigator.push(
      RouteGenerator.getRoute<void>(builder: (_) => confirmView),
    );
  }
}
