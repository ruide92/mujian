import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/update_service.dart';

/// Guards the packaging identity that no widget test can see.
///
/// Everything asserted here is what the installed product calls itself, or where
/// it looks for updates. Both had drifted to the upstream project without a
/// single failing test, because none of it is Dart code: a Mac build introduced
/// itself as Plezy because an xcconfig said so, and the update feed pointed at
/// another product's appcast because a URL constant said so.
///
/// Reading the files is deliberate. A test that built the app would only run on
/// the platform it packs, so a Linux or Windows CI run would never catch a Mac
/// regression.
String _read(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: '$path must exist');
  return file.readAsStringSync();
}

/// Value of a `<key>` entry in an XML plist, or null.
String? _plistValue(String plist, String key) {
  final match = RegExp('<key>$key</key>\\s*<string>([^<]*)</string>').firstMatch(plist);
  return match?.group(1);
}

void main() {
  group('desktop packaging identity', () {
    test('the macOS app is named after this product', () {
      final config = _read('macos/Runner/Configs/AppInfo.xcconfig');
      // PRODUCT_NAME drives the .app filename, the Dock label and the About panel.
      final productName = RegExp(
        r'^PRODUCT_NAME\s*=\s*(.+)$',
        multiLine: true,
      ).firstMatch(config)?.group(1)?.trim();
      expect(productName, 'Mujian');

      // Getting this wrong silently renames the bundle, so the plist has to keep
      // deriving its name rather than hard-coding one.
      expect(_read('macos/Runner/Info.plist'), contains(r'$(PRODUCT_NAME)'));
    });

    test('the Windows runner is named after this product', () {
      expect(_read('windows/runner/Runner.rc'), contains('"ProductName", "Mujian"'));
      // windows/CMakeLists.txt feeds both the exe name and the installer manifest.
      expect(_read('windows/CMakeLists.txt'), contains(r'set(BINARY_NAME "mujian")'));
    });

    test('no platform installs under the upstream display name', () {
      for (final plist in ['ios/Runner/Info.plist', 'tvos/Runner/Info.plist']) {
        final text = _read(plist);
        for (final key in ['CFBundleDisplayName', 'CFBundleName']) {
          final value = _plistValue(text, key);
          expect(value, isNotNull, reason: '$plist is missing $key');
          expect(value, 'Mujian', reason: '$plist $key');
        }
      }
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      final label = RegExp(r'android:label="([^"]*)"').firstMatch(manifest)?.group(1);
      expect(label, 'Mujian');
    });
  });

  group('update channel', () {
    test('the Dart feed belongs to this repository', () {
      // A feed naming another project is not a cosmetic leftover: the app would
      // offer that project's release as an update to itself.
      expect(_read('lib/services/update_service.dart'), isNot(contains('edde746')));
    });

    test('the native macOS feed belongs to this repository', () {
      final feed = _plistValue(_read('macos/Runner/Info.plist'), 'SUFeedURL');
      expect(feed, isNotNull, reason: 'macOS needs a Sparkle feed URL');
      expect(feed, contains('ruide92/mujian'));
    });

    test('no signing key from another project can validate a payload', () {
      // Sparkle accepts an update only when the payload matches this key. Keeping
      // the upstream one would let their signed builds validate as ours, and we
      // hold no matching private key to publish our own.
      final plist = _read('macos/Runner/Info.plist');
      expect(plist, isNot(contains('<key>SUPublicEDKey</key>')));
    });

    test('update checking stays off until a signed feed is published', () {
      expect(UpdateService.isUpdateCheckEnabled, isFalse);
    });
  });
}
