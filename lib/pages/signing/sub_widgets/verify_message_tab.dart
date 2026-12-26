import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/global/wallets_provider.dart';
import '../../../themes/stack_colors.dart';
import '../../../utilities/constants.dart';
import '../../../utilities/if_not_already.dart';
import '../../../utilities/show_loading.dart';
import '../../../utilities/signed_message.dart';
import '../../../utilities/text_styles.dart';
import '../../../utilities/util.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/sign_verify_interface.dart';
import '../../../widgets/conditional_parent.dart';
import '../../../widgets/desktop/primary_button.dart';
import '../../../widgets/stack_dialog.dart';
import '../../../widgets/textfields/adaptive_text_field.dart';
import '../signing_view.dart';

final class _VerifyState {
  final String address, message, signature;

  _VerifyState({
    required this.address,
    required this.message,
    required this.signature,
  });

  /// What to verify: the block in [message] if there is one, or else [message]
  /// with the separate [address] and [signature].
  SignedMessage get signed {
    final block = SignedMessage.tryParse(message);
    if (block == null) {
      return SignedMessage(
        message: message,
        address: address,
        signature: signature,
      );
    }
    return block.address.isNotEmpty
        ? block
        : SignedMessage(
            message: block.message,
            address: address,
            signature: block.signature,
          );
  }

  /// Whether [message] is only the text, or does not say who signed it.
  bool get needsSignature =>
      message.trim().isNotEmpty && SignedMessage.tryParse(message) == null;
  bool get needsAddress =>
      needsSignature || SignedMessage.tryParse(message)?.address == "";

  bool get isValid {
    final signed = this.signed;
    return signed.message.isNotEmpty &&
        signed.signature.isNotEmpty &&
        signed.address.isNotEmpty;
  }

  _VerifyState copyWith({String? address, String? message, String? signature}) {
    return _VerifyState(
      address: address ?? this.address,
      message: message ?? this.message,
      signature: signature ?? this.signature,
    );
  }

  @override
  String toString() =>
      "_VerifyState(address: $address, message: $message, signature: $signature)";
}

final _pVerifyState = StateProvider.autoDispose((ref) {
  return _VerifyState(address: "", message: "", signature: "");
});

final pVerifyIsValid = Provider.autoDispose(
  (ref) => ref.watch(_pVerifyState).isValid,
);

class VerifyMessageForm extends ConsumerStatefulWidget {
  const VerifyMessageForm({super.key, required this.walletId});

  final String walletId;

  @override
  ConsumerState<VerifyMessageForm> createState() => _VerifyMessageFormState();
}

class _VerifyMessageFormState extends ConsumerState<VerifyMessageForm> {
  final messageController = TextEditingController();
  final addressController = TextEditingController();
  final signatureController = TextEditingController();

  late final VoidCallback _verify;

  TextStyle _getStyle(BuildContext context) {
    return Util.isDesktop
        ? STextStyles.desktopTextExtraExtraSmall(context).copyWith(
            color: Theme.of(context)
                .extension<StackColors>()!
                .textFieldActiveSearchIconRight,
          )
        : STextStyles.smallMed12(context);
  }

  @override
  void initState() {
    super.initState();

    addressController.text = ref.read(_pVerifyState).address;
    messageController.text = ref.read(_pVerifyState).message;
    signatureController.text = ref.read(_pVerifyState).signature;

    _verify = IfNotAlreadyAsync<void>(() async {
      Exception? ex;
      final state = ref.read(_pVerifyState);

      final signed = state.signed;
      final signer = await showLoading(
        whileFuture: _findSigner(signed),
        context: context,
        message: "Verifying...",
        delay: const Duration(seconds: 1),
        onException: (e) => ex = e,
      );

      if (mounted && identical(ref.read(_pVerifyState), state)) {
        if (ex != null) {
          await showSignVerifyError(ex!, context: context);
        } else {
          await showDialog<void>(
            context: context,
            builder: (context) => StackOkDialog(
              title: signer != null
                  ? "Verification succeeded"
                  : "Verification failed",
              message: signer != null
                  ? "This message was signed by $signer.\n\n"
                        "Check that this is who you expect."
                  : "The signature does not match this message and "
                        "${signed.address}.",
              maxWidth: Util.isDesktop ? 400 : null,
              desktopPopRootNavigator: Util.isDesktop,
            ),
          );
        }
      }
    }).execute;
  }

  /// Who signed [signed], or null if the signature is not valid.
  Future<String?> _findSigner(SignedMessage signed) async {
    final wallet = ref.read(pWallets).getWallet(widget.walletId);
    for (final message in signed.messageCandidates) {
      final bool verified;
      try {
        verified = await (wallet as SignVerifyInterface).verifyMessage(
          message,
          address: signed.address,
          signature: signed.signature,
        );
      } on FormatException {
        // Not a signature at all, for example cut off when copied.
        return null;
      }
      if (verified) {
        final code = wallet is PaynymInterface
            ? await wallet.findPaymentCodeOf(signed.address)
            : null;
        return code == null
            ? signed.address
            : "the payment code $code (${signed.address})";
      }
    }
    return null;
  }

  @override
  void dispose() {
    messageController.dispose();
    addressController.dispose();
    signatureController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final needsAddress = ref.watch(_pVerifyState.select((s) => s.needsAddress));
    final needsSignature = ref.watch(
      _pVerifyState.select((s) => s.needsSignature),
    );

    return ConditionalParent(
      condition: !Util.isDesktop,
      builder: (child) => Padding(
        padding: EdgeInsets.all(Constants.size.standardPadding),
        child: child,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: Util.isDesktop ? 20 : 12),

          SelectableText("Signed message", style: _getStyle(context)),
          SizedBox(height: Util.isDesktop ? 10 : 8),
          AdaptiveTextField(
            controller: messageController,
            showPasteClearButton: true,
            trimPastedText: false,
            autocorrect: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            enableSuggestions: false,
            minLines: 6,
            maxLines: 12,
            hintText: "Paste the whole signed message",
            onChangedComprehensive: (_) {
              if (mounted) {
                ref.read(_pVerifyState.notifier).state = ref
                    .read(_pVerifyState)
                    .copyWith(message: messageController.text);
              }
            },
          ),
          if (needsAddress) ...[
            SizedBox(height: Util.isDesktop ? 20 : 12),

            SelectableText(
              ref.watch(pWallets).getWallet(widget.walletId) is PaynymInterface
                  ? "Address or payment code"
                  : "Address",
              style: _getStyle(context),
            ),
            SizedBox(height: Util.isDesktop ? 10 : 8),
            AdaptiveTextField(
              controller: addressController,
              showPasteClearButton: true,
              maxLines: 1,
              onChangedComprehensive: (_) {
                if (mounted) {
                  ref.read(_pVerifyState.notifier).state = ref
                      .read(_pVerifyState)
                      .copyWith(address: addressController.text);
                }
              },
            ),
          ],
          if (needsSignature) ...[
            SizedBox(height: Util.isDesktop ? 20 : 12),

            SelectableText("Signature", style: _getStyle(context)),
            SizedBox(height: Util.isDesktop ? 10 : 8),
            AdaptiveTextField(
              controller: signatureController,
              showPasteClearButton: true,
              maxLines: 1,
              onChangedComprehensive: (_) {
                if (mounted) {
                  ref.read(_pVerifyState.notifier).state = ref
                      .read(_pVerifyState)
                      .copyWith(signature: signatureController.text);
                }
              },
            ),
          ],

          const SizedBox(height: 32),

          PrimaryButton(
            buttonHeight: Util.isDesktop ? ButtonHeight.l : null,
            label: "Verify",
            enabled: ref.watch(pVerifyIsValid),
            onPressed: ref.watch(pVerifyIsValid) ? _verify : null,
          ),
        ],
      ),
    );
  }
}
