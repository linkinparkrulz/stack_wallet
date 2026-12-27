import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/paynym/paynym_account_lite.dart';
import '../../../providers/global/wallets_provider.dart';
import '../../../providers/wallet/my_paynym_account_state_provider.dart';
import '../../../utilities/text_styles.dart';
import '../../../utilities/util.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import '../../../widgets/custom_buttons/simple_edit_button.dart';
import 'paynym_connection_status.dart';

/// The name of a contact in its details, with a button to give a nickname, and
/// whether the wallet is connected with it.
class PaynymContactName extends ConsumerWidget {
  const PaynymContactName({
    super.key,
    required this.walletId,
    required this.contact,
  });

  final String walletId;
  final PaynymAccountLite contact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nickname = ref.watch(
      pPaynymNickname((walletId: walletId, code: contact.code)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                nickname ?? contact.nymName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Util.isDesktop
                    ? STextStyles.desktopTextSmall(context)
                    : STextStyles.w600_14(context),
              ),
            ),
            const SizedBox(width: 8),
            SimpleEditButton(
              editValue: nickname ?? "",
              editLabel: "nickname",
              onValueChanged: (value) =>
                  (ref.read(pWallets).getWallet(walletId) as PaynymInterface)
                      .setPaynymNickname(contact.code, value),
            ),
          ],
        ),
        if (nickname != null && contact.hasPaynym)
          Text(
            contact.nymName,
            overflow: TextOverflow.ellipsis,
            style: Util.isDesktop
                ? STextStyles.desktopTextExtraExtraSmall(context)
                : STextStyles.w500_12(context),
          ),
        PaynymConnectionStatus(
          walletId: walletId,
          paymentCodeString: contact.code,
        ),
      ],
    );
  }
}
