import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/paynym/paynym_account_lite.dart';
import '../../../providers/global/paynym_api_provider.dart';
import '../../../providers/wallet/my_paynym_account_state_provider.dart';
import '../../../themes/stack_colors.dart';
import '../../../utilities/logger.dart';
import '../../../utilities/my_paynym.dart';
import '../../../utilities/text_styles.dart';
import '../../paynym/subwidgets/paynym_bot.dart';

/// The avatar and name of the PayNym that signed a message with
/// [paymentCode], looked up on paynym.rs unless it is [known] already. Shows
/// nothing for a payment code without a PayNym or a nickname.
class SignerPaynym extends ConsumerStatefulWidget {
  const SignerPaynym({
    super.key,
    required this.walletId,
    required this.paymentCode,
    this.known,
  });

  final String walletId;
  final String paymentCode;
  final PaynymAccountLite? known;

  @override
  ConsumerState<SignerPaynym> createState() => _SignerPaynymState();
}

class _SignerPaynymState extends ConsumerState<SignerPaynym> {
  late final Future<PaynymAccountLite?> _lookup = _find();

  Future<PaynymAccountLite?> _find() async {
    try {
      final found = await resolvePaymentCodes(ref.read(paynymAPIProvider), [
        widget.paymentCode,
      ], keepUnknown: (_) => false);
      return found.firstOrNull;
    } catch (e, s) {
      Logging.instance.w("SignerPaynym", error: e, stackTrace: s);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final known = widget.known;
    if (known != null) return _paynym(known);
    return FutureBuilder(
      future: _lookup,
      builder: (_, snapshot) => _paynym(snapshot.data),
    );
  }

  Widget _paynym(PaynymAccountLite? paynym) {
    final nickname = ref.watch(
      pPaynymNickname((walletId: widget.walletId, code: widget.paymentCode)),
    );
    final name = nickname ?? paynym?.nymName;
    if (name == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Row(
        children: [
          PayNymBot(
            size: 48,
            paymentCodeString: paynym?.code ?? widget.paymentCode,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: STextStyles.titleBold12(context)
                      .copyWith(fontSize: 16),
                ),
                if (nickname != null && paynym != null)
                  Text(
                    paynym.nymName,
                    style: STextStyles.w500_14(context).copyWith(
                      color: Theme.of(context)
                          .extension<StackColors>()!
                          .textSubtitle1,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
