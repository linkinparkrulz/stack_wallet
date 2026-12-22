import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// Centralised Qr code image widget
class QR extends StatelessWidget {
  const QR({
    super.key,
    required this.data,
    this.size,
    this.padding,
    this.embedded,
  });

  final String data;
  final double? size;
  final EdgeInsets? padding;

  /// Drawn over the middle of the code, such as an avatar. The code then
  /// uses the highest error correction, so it still scans.
  final Widget? embedded;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          QrImageView(
            data: data,
            size: size,
            padding: padding ?? const EdgeInsets.all(10),
            backgroundColor: Colors.white,
            foregroundColor: Colors.black,
            errorCorrectionLevel: embedded == null
                ? QrErrorCorrectLevel.L
                : QrErrorCorrectLevel.H,
            // backgroundColor:
            // Theme.of(context).extension<StackColors>()!.background,
            // foregroundColor: Theme.of(context)
            //     .extension<StackColors>()!
            //     .accentColorDark,
          ),
          if (embedded != null) embedded!,
        ],
      ),
    );
  }
}
