import 'dart:convert';

import '../app_config.dart';
import '../networking/http.dart';
import '../services/tor_service.dart';
import '../wallets/wallet/wallet_mixin_interfaces/paynym_interface.dart';
import 'prefs.dart';

/// An Auth47 sign-in request: a service asks the wallet to prove it owns a
/// payment code by signing a challenge with the code's notification key.
///
/// Format: `auth47://<nonce>?c=<callback>[&r=<resource>][&e=<expiry>]`, with
/// an https callback.
class Auth47Request {
  Auth47Request._(this.nonce, this.callback, this.resource, this.expiry);

  final String nonce;

  /// Where the signed response is posted.
  final Uri callback;

  /// What the service signs the user in to. Defaults to [callback].
  final String resource;

  /// Unix time in seconds after which the request is void.
  final int? expiry;

  /// The service, as shown to the user.
  String get domain => callback.host;

  /// The text that is signed. It always names the resource with `r=`, as
  /// Samourai, Sparrow and Ashigaru do.
  String get challenge =>
      "auth47://$nonce?r=$resource${expiry == null ? "" : "&e=$expiry"}";

  bool isExpired([DateTime? now]) =>
      expiry != null &&
      (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000 > expiry!;

  /// Parses [uri], or returns null if it is not an Auth47 request. The
  /// query is split by hand, as the callback is often an unencoded URL.
  static Auth47Request? tryParse(String uri) {
    final text = uri.trim();
    const scheme = "auth47://";
    if (!text.toLowerCase().startsWith(scheme)) return null;

    final rest = text.substring(scheme.length);
    final q = rest.indexOf("?");
    if (q < 1) return null;

    final params = <String, String>{};
    for (final pair in rest.substring(q + 1).split("&")) {
      final eq = pair.indexOf("=");
      if (eq > 0) params[pair.substring(0, eq)] = pair.substring(eq + 1);
    }

    final callback = Uri.tryParse(params["c"] ?? "");
    if (callback == null ||
        !callback.isScheme("https") ||
        callback.host.isEmpty) {
      return null;
    }

    final e = params["e"];
    final expiry = e == null || e.isEmpty ? null : int.tryParse(e);
    if (e != null && e.isNotEmpty && expiry == null) return null;

    final r = params["r"];
    return Auth47Request._(
      rest.substring(0, q),
      callback,
      r == null || r.isEmpty ? params["c"]! : r,
      expiry,
    );
  }

  /// The body posted to [callback].
  Map<String, dynamic> response({
    required String signature,
    required String paymentCode,
  }) => {
    "auth47_response": "1.0",
    "challenge": challenge,
    "signature": signature,
    "nym": paymentCode,
  };
}

/// Thrown when a service answers that it does not accept a sign-in.
class Auth47RejectedException implements Exception {
  Auth47RejectedException(this.domain, this.statusCode);

  final String domain;
  final int statusCode;

  @override
  String toString() => "$domain answered $statusCode";
}

/// Signs [request] with [wallet]'s notification key and posts the response
/// for [paymentCode], one of the wallet's codes, which all share that key.
/// Throws an [Auth47RejectedException] if the service does not accept it.
Future<void> sendAuth47Response(
  Auth47Request request,
  PaynymInterface wallet,
  String paymentCode, {
  HTTP? client,
}) async {
  final signature = await wallet.signStringWithNotificationKey(
    request.challenge,
  );

  final response = await (client ?? const HTTP()).post(
    url: request.callback,
    headers: {"Content-Type": "application/json"},
    body: jsonEncode(
      request.response(signature: signature, paymentCode: paymentCode),
    ),
    proxyInfo: AppConfig.hasFeature(AppFeature.tor) && Prefs.instance.useTor
        ? TorService.sharedInstance.getProxyInfo()
        : null,
  );

  // Services built for browsers answer an accepted sign-in by redirecting to
  // the next page (302 or 303). Other redirects ask to post somewhere else.
  final accepted =
      (response.code >= 200 && response.code <= 299) ||
      response.code == 302 ||
      response.code == 303;
  if (!accepted) {
    throw Auth47RejectedException(request.domain, response.code);
  }
}
