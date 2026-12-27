import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/global/wallets_provider.dart';
import '../../../themes/stack_colors.dart';
import '../../../utilities/text_styles.dart';
import '../../../utilities/util.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';

/// Whether the wallet is connected with the owner of [paymentCodeString] on
/// chain. Shows nothing if it is not.
class PaynymConnectionStatus extends ConsumerWidget {
  const PaynymConnectionStatus({
    super.key,
    required this.walletId,
    required this.paymentCodeString,
  });

  final String walletId;
  final String paymentCodeString;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(pWallets).getWallet(walletId) as PaynymInterface;
    final colors = Theme.of(context).extension<StackColors>()!;
    return FutureBuilder(
      future: wallet.connectionWith(paymentCodeString),
      builder: (context, snapshot) {
        final connection = snapshot.data;
        if (connection == null || connection == PaynymConnection.none) {
          return const SizedBox.shrink();
        }
        final canSend = connection == PaynymConnection.canSend;
        return Text(
          canSend ? "Connected" : "Connected to you",
          style:
              (Util.isDesktop
                      ? STextStyles.desktopTextExtraExtraSmall(context)
                      : STextStyles.w500_12(context))
                  .copyWith(
                    color: canSend
                        ? colors.accentColorGreen
                        : colors.textSubtitle1,
                  ),
        );
      },
    );
  }
}
