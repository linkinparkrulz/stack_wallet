import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/svg.dart';

import '../../../notifications/show_flush_bar.dart';
import '../../../providers/global/barcode_scanner_provider.dart';
import '../../../providers/global/wallets_provider.dart';
import '../../../providers/wallet/my_paynym_account_state_provider.dart';
import '../../../themes/stack_colors.dart';
import '../../../utilities/assets.dart';
import '../../../utilities/auth47.dart';
import '../../../utilities/show_loading.dart';
import '../../../utilities/text_styles.dart';
import '../../../utilities/util.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import '../../../widgets/desktop/desktop_dialog.dart';
import '../../../widgets/desktop/desktop_dialog_close_button.dart';
import '../../../widgets/desktop/primary_button.dart';
import '../../../widgets/desktop/secondary_button.dart';
import '../../../widgets/stack_dialog.dart';

/// Signs in to a service with the open wallet's PayNym. Scans the service's
/// Auth47 QR code, or on desktop reads an auth47:// link from the clipboard.
Future<void> signInWithAuth47({
  required BuildContext context,
  required WidgetRef ref,
  required String walletId,
}) async {
  final isDesktop = Util.isDesktop;
  String? text;
  try {
    text = isDesktop
        ? (await Clipboard.getData(Clipboard.kTextPlain))?.text
        : (await ref.read(pBarcodeScanner).scan(context: context)).rawContent;
  } catch (_) {
    return; // scan cancelled or failed
  }
  if (!context.mounted || (!isDesktop && text == null)) return;

  final request = Auth47Request.tryParse(text ?? "");
  if (request == null || request.isExpired()) {
    unawaited(
      showFloatingFlushBar(
        type: FlushBarType.warning,
        message: request != null
            ? "This sign-in request has expired. Get a new one."
            : isDesktop
            ? "Copy the site's auth47:// link first"
            : "This is not an Auth47 QR code",
        context: context,
      ),
    );
    return;
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => Auth47Dialog(domain: request.domain),
  );
  if (confirmed != true || !context.mounted) return;

  final wallet = ref.read(pWallets).getWallet(walletId) as PaynymInterface;
  final paymentCode = ref
      .read(myPaynymAccountStateProvider.state)
      .state!
      .primaryPaymentCode
      .code;
  Exception? error;
  await showLoading(
    whileFuture: sendAuth47Response(request, wallet, paymentCode),
    context: context,
    rootNavigator: isDesktop,
    message: "Signing in to ${request.domain}",
    onException: (e) => error = e,
  );
  if (!context.mounted) return;

  unawaited(
    showFloatingFlushBar(
      type: error == null ? FlushBarType.success : FlushBarType.warning,
      message: error == null
          ? "Signed in to ${request.domain}"
          : error is Auth47RejectedException
          ? "${request.domain} did not accept the sign-in"
          : "Could not sign in to ${request.domain}",
      context: context,
    ),
  );
}

/// Asks before signing in to [domain]. Pops true to go ahead.
class Auth47Dialog extends StatelessWidget {
  const Auth47Dialog({super.key, required this.domain});

  final String domain;

  String get title => "Sign in to $domain?";

  String get message =>
      "$domain asks you to prove that this PayNym is yours. The wallet signs "
      "the request with your PayNym's key. Nothing is spent and no keys "
      "leave the wallet.";

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    final cancel = SecondaryButton(
      buttonHeight: Util.isDesktop ? ButtonHeight.l : ButtonHeight.xl,
      label: "Cancel",
      onPressed: () => Navigator.of(context).pop(false),
    );
    final signIn = PrimaryButton(
      buttonHeight: Util.isDesktop ? ButtonHeight.l : ButtonHeight.xl,
      label: "Sign in",
      onPressed: () => Navigator.of(context).pop(true),
    );

    if (!Util.isDesktop) {
      return StackDialog(
        title: title,
        icon: SvgPicture.asset(
          Assets.svg.key,
          colorFilter: ColorFilter.mode(colors.textDark, BlendMode.srcIn),
          width: 24,
          height: 24,
        ),
        message: message,
        leftButton: cancel,
        rightButton: signIn,
      );
    }

    return DesktopDialog(
      maxHeight: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 40),
                child: SvgPicture.asset(
                  Assets.svg.key,
                  colorFilter: ColorFilter.mode(
                    colors.textDark,
                    BlendMode.srcIn,
                  ),
                  width: 32,
                  height: 32,
                ),
              ),
              const DesktopDialogCloseButton(),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 40, bottom: 32, right: 40),
            child: Text(title, style: STextStyles.desktopH3(context)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Text(
              message,
              style: STextStyles.desktopTextMedium(context)
                  .copyWith(color: colors.textDark3),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(40, 32, 40, 40),
            child: Row(
              children: [
                Expanded(child: cancel),
                const SizedBox(width: 16),
                Expanded(child: signIn),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
