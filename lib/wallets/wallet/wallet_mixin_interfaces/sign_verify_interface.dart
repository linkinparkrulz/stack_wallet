import '../../../models/isar/models/blockchain_data/address.dart';

mixin SignVerifyInterface {
  Future<String> signMessage(String message, {required Address address});

  Future<bool> verifyMessage(
    String message, {
    required String address,
    required String signature,
  });
}

/// Whether a message signed with an address of [type] can be verified. The
/// usual message signature recovers a public key, which only proves ownership
/// of an address that is the hash of one.
bool canSignMessageWith(AddressType type) =>
    type != AddressType.p2tr && type != AddressType.p2sh;
