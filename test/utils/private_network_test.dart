import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/utils/private_network.dart';

void main() {
  // Two consumers share this predicate: Plex's connection classifier and the
  // Windows transport's proxy bypass. A false negative on the second one costs
  // the user their whole library, so the mesh ranges are pinned explicitly.
  group('isLocalOrPrivateHost', () {
    test('RFC 1918 and loopback literals are private', () {
      for (final host in const ['10.0.0.5', '172.16.4.2', '172.31.255.254', '192.168.31.160', '127.0.0.1', '0.0.0.0']) {
        expect(isLocalOrPrivateHost(host), isTrue, reason: host);
      }
    });

    test('CGNAT covers Tailscale and ZeroTier mesh addresses', () {
      // The reported failure: a Clash system proxy answered 502 for this
      // address while a direct connection resolved in 30 ms.
      for (final host in const ['100.64.0.1', '100.66.222.41', '100.127.255.254']) {
        expect(isLocalOrPrivateHost(host), isTrue, reason: host);
      }
      // Outside the /10: ordinary internet space keeps the proxy.
      for (final host in const ['100.63.255.255', '100.128.0.1']) {
        expect(isLocalOrPrivateHost(host), isFalse, reason: host);
      }
    });

    test('link-local IPv4 and private IPv6 are private', () {
      expect(isLocalOrPrivateHost('169.254.11.7'), isTrue);
      expect(isLocalOrPrivateHost('::1'), isTrue);
      expect(isLocalOrPrivateHost('[::1]'), isTrue);
      expect(isLocalOrPrivateHost('fd12:3456:789a::1'), isTrue);
      expect(isLocalOrPrivateHost('fe80::1'), isTrue);
    });

    test('public literals are not private', () {
      for (final host in const ['8.8.8.8', '172.15.0.1', '172.32.0.1', '192.169.0.1', '203.0.113.10']) {
        expect(isLocalOrPrivateHost(host), isFalse, reason: host);
      }
    });

    test('single-label and private-suffix names are private', () {
      for (final host in const ['localhost', 'nas', 'appletv.local', 'media.lan', 'box.home.arpa', 'wiki.internal']) {
        expect(isLocalOrPrivateHost(host), isTrue, reason: host);
      }
      for (final host in const ['plex.tv', 'example.com', 'media.example.com']) {
        expect(isLocalOrPrivateHost(host), isFalse, reason: host);
      }
    });
  });

  group('normalizeHost', () {
    test('unwraps IPv6 brackets and lowercases', () {
      expect(normalizeHost('[::1]'), '::1');
      expect(normalizeHost('NAS.Local'), 'nas.local');
    });
  });
}
