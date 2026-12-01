import 'pairing_models.dart';

/// Web build of the pairing listener.
///
/// `dart:io` sockets do not exist in the browser, so the "扫码登录" entry is
/// hidden there and this class only exists to keep the conditional export
/// resolvable.
class PairingServer {
  static Future<PairingSession> start({Duration ttl = const Duration(minutes: 5)}) async {
    throw const PairingException('当前平台不支持局域网配对');
  }
}
