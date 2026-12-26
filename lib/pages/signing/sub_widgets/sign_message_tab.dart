import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/isar/models/isar_models.dart';
import '../../../notifications/show_flush_bar.dart';
import '../../../providers/global/wallets_provider.dart';
import '../../../themes/stack_colors.dart';
import '../../../utilities/constants.dart';
import '../../../utilities/if_not_already.dart';
import '../../../utilities/show_loading.dart';
import '../../../utilities/signed_message.dart';
import '../../../utilities/text_styles.dart';
import '../../../utilities/util.dart';
import '../../../wallets/crypto_currency/crypto_currency.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import '../../../wallets/wallet/wallet_mixin_interfaces/sign_verify_interface.dart';
import '../../../widgets/conditional_parent.dart';
import '../../../widgets/custom_buttons/blue_text_button.dart';
import '../../../widgets/custom_buttons/simple_copy_button.dart';
import '../../../widgets/desktop/desktop_dialog_close_button.dart';
import '../../../widgets/desktop/primary_button.dart';
import '../../../widgets/detail_item.dart';
import '../../../widgets/dialogs/s_dialog.dart';
import '../../../widgets/rounded_container.dart';
import '../../../widgets/textfields/adaptive_text_field.dart';
import '../../wallet_view/transaction_views/transaction_details_view.dart'
    show IconCopyButton;
import '../signing_view.dart';
import 'address_list.dart';

final class _SignState {
  final String message;

  /// The signed message block. Empty until the message is signed.
  final String signed;
  final Address? address;

  /// Set when signing with this payment code, whose notification address is
  /// [address].
  final String? paymentCode;

  _SignState({
    required this.address,
    required this.message,
    required this.signed,
    this.paymentCode,
  });

  bool get isValid => message.trim().isNotEmpty && address != null;

  _SignState copyWith({String? message, String? signed}) {
    return _SignState(
      address: address,
      message: message ?? this.message,
      signed: signed ?? this.signed,
      paymentCode: paymentCode,
    );
  }

  _SignState copyWithAddress(Address? address, {String? paymentCode}) {
    return _SignState(
      address: address,
      message: message,
      signed: signed,
      paymentCode: paymentCode,
    );
  }

  @override
  String toString() =>
      "_SignState(address: $address, message: $message, signed: $signed)";
}

final _pSignState = StateProvider.autoDispose((ref) {
  return _SignState(address: null, message: "", signed: "");
});

final pSignIsValid = Provider.autoDispose(
  (ref) => ref.watch(_pSignState).isValid,
);

class SignMessageForm extends ConsumerStatefulWidget {
  const SignMessageForm({super.key, required this.walletId});

  final String walletId;

  @override
  ConsumerState<SignMessageForm> createState() => _SignMessageFormState();
}

class _SignMessageFormState extends ConsumerState<SignMessageForm> {
  final messageController = TextEditingController();

  late final VoidCallback _chooseAddress;
  late final VoidCallback _usePaymentCode;
  late final VoidCallback _sign;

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

    messageController.text = ref.read(_pSignState).message;

    _chooseAddress = IfNotAlreadyAsync<void>(() async {
      final Address? address;

      if (Util.isDesktop) {
        address = await showDialog<Address>(
          context: context,
          builder: (context) {
            return SDialog(
              contentCanScroll: false,
              child: ConditionalParent(
                condition: Util.isDesktop,
                builder: (child) => SizedBox(width: 600, child: child),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (Util.isDesktop)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              "Choose address",
                              style: STextStyles.desktopH3(context),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const DesktopDialogCloseButton(),
                        ],
                      ),
                    Expanded(
                      child: ConditionalParent(
                        condition: Util.isDesktop,
                        builder: (child) => Padding(
                          padding: const EdgeInsets.only(
                            top: 10,
                            left: 32,
                            right: 32,
                            bottom: 32,
                          ),
                          child: RoundedContainer(
                            padding: EdgeInsets.zero,
                            color: Colors.transparent,
                            borderColor: Theme.of(context)
                                .extension<StackColors>()!
                                .textFieldDefaultBG,
                            child: child,
                          ),
                        ),

                        child: AddressList(walletId: widget.walletId),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      } else {
        address = await Navigator.of(context).pushNamed<Address>(
          CompactAddressListView.routeName,
          arguments: widget.walletId,
        );
      }

      if (address != null &&
          address.value != ref.read(_pSignState).address?.value &&
          mounted) {
        ref.read(_pSignState.notifier).state = ref
            .read(_pSignState)
            .copyWithAddress(address)
            .copyWith(signed: "");
      }
    }).execute;

    _usePaymentCode = IfNotAlreadyAsync<void>(() async {
      final wallet =
          ref.read(pWallets).getWallet(widget.walletId) as PaynymInterface;
      final signer = await _paymentCodeSigner(wallet);
      if (mounted) {
        ref.read(_pSignState.notifier).state = ref
            .read(_pSignState)
            .copyWithAddress(signer.address, paymentCode: signer.code)
            .copyWith(signed: "");
      }
    }).execute;

    _sign = IfNotAlreadyAsync<void>(() async {
      Exception? ex;

      final state = ref.read(_pSignState);
      final wallet = ref.read(pWallets).getWallet(widget.walletId);
      // Blank space around a message does not survive being pasted elsewhere,
      // and the signature would then not match.
      final message = state.message.trim();
      final signature = await showLoading(
        whileFuture: (wallet as SignVerifyInterface).signMessage(
          message,
          address: state.address!,
        ),
        context: context,
        message: "Signing...",
        delay: const Duration(seconds: 1),
        onException: (e) => ex = e,
      );

      if (!mounted || !identical(ref.read(_pSignState), state)) return;

      if (ex != null) {
        await showSignVerifyError(ex!, context: context);
      } else if (signature != null) {
        final signed =
            SignedMessage(
              message: message,
              address: state.address!.value,
              signature: signature,
            ).format(
              wallet.cryptoCurrency is Bitcoin
                  ? "Bitcoin"
                  : wallet.cryptoCurrency.prettyName,
            );
        ref.read(_pSignState.notifier).state = state.copyWith(signed: signed);
        await Clipboard.setData(ClipboardData(text: signed));
        if (mounted) {
          unawaited(
            showFloatingFlushBar(
              type: FlushBarType.success,
              message: "Signed message copied to clipboard",
              context: context,
            ),
          );
        }
      }
    }).execute;

    if (ref.read(_pSignState).address == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _useDefaultSigner());
    }
  }

  Future<({Address address, String code})> _paymentCodeSigner(
    PaynymInterface wallet,
  ) async => (
    address: await wallet.getMyNotificationAddress(),
    code: (await wallet.getPaymentCode(isSegwit: false)).toString(),
  );

  /// Starts with a signer that others can recognise, so that signing takes one
  /// tap: the payment code, or else the current receiving address.
  Future<void> _useDefaultSigner() async {
    if (!mounted) return;
    final wallet = ref.read(pWallets).getWallet(widget.walletId);

    final Address? address;
    final String? code;
    if (wallet is PaynymInterface) {
      (:address, :code) = await _paymentCodeSigner(wallet);
    } else {
      address = await wallet.getCurrentReceivingAddress();
      code = null;
    }

    if (mounted &&
        address != null &&
        canSignMessageWith(address.type) &&
        ref.read(_pSignState).address == null) {
      ref.read(_pSignState.notifier).state = ref
          .read(_pSignState)
          .copyWithAddress(address, paymentCode: code);
    }
  }

  @override
  void dispose() {
    messageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paymentCode = ref.watch(_pSignState.select((s) => s.paymentCode));
    final signed = ref.watch(_pSignState.select((s) => s.signed));
    final canUsePaymentCode =
        ref.watch(pWallets).getWallet(widget.walletId) is PaynymInterface;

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
          SelectableText("Message", style: _getStyle(context)),
          SizedBox(height: Util.isDesktop ? 10 : 8),
          AdaptiveTextField(
            controller: messageController,
            showPasteClearButton: true,
            trimPastedText: false,
            autocorrect: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            enableSuggestions: false,
            minLines: 4,
            maxLines: 8,
            onChangedComprehensive: (_) {
              if (mounted) {
                ref.read(_pSignState.notifier).state = ref
                    .read(_pSignState)
                    .copyWith(message: messageController.text, signed: "");
              }
            },
          ),
          SizedBox(height: Util.isDesktop ? 20 : 12),

          DetailItem(
            title: paymentCode != null
                ? "Sign with your payment code"
                : "Sign with address",
            titleStyle: _getStyle(context),
            detail:
                paymentCode ??
                ref.watch(_pSignState.select((s) => s.address))?.value ??
                "",
            showEmptyDetail: true,
            detailPlaceholder: "n/a",
            noPadding: Util.isDesktop,
            button: CustomTextButton(
              text: "Choose address",
              onTap: _chooseAddress,
            ),
          ),
          if (canUsePaymentCode && paymentCode == null) ...[
            const SizedBox(height: 8),
            CustomTextButton(
              text: "Use your payment code",
              onTap: _usePaymentCode,
            ),
          ],
          SizedBox(height: Util.isDesktop ? 20 : 12),

          PrimaryButton(
            buttonHeight: Util.isDesktop ? ButtonHeight.l : null,
            label: "Sign and copy",
            enabled: ref.watch(pSignIsValid),
            onPressed: ref.watch(pSignIsValid) ? _sign : null,
          ),

          if (signed.isNotEmpty) ...[
            SizedBox(height: Util.isDesktop ? 20 : 12),
            DetailItem(
              title: "Signed message",
              titleStyle: _getStyle(context),
              detail: signed,
              noPadding: Util.isDesktop,
              button: Util.isDesktop
                  ? IconCopyButton(data: signed)
                  : SimpleCopyButton(data: signed),
            ),
          ],
        ],
      ),
    );
  }
}
