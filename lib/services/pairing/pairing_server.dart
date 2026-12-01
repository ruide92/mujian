// LAN pairing listener, IO-backed on every native platform and a throwing stub
// on the web.
//
// Re-exported through a conditional import so `auth_screen.dart` and the QR
// pairing screen can stay free of `dart:io`, which does not compile for web.
export 'pairing_server_stub.dart' if (dart.library.io) 'pairing_server_io.dart';

export 'pairing_models.dart';
