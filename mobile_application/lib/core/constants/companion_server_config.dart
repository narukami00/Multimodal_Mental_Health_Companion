import 'dart:io';
import 'package:flutter/foundation.dart';

/// Central configuration for Solace Companion server connectivity.
/// Supports Tailscale mesh VPN, MagicDNS, local Wi-Fi, and USB reverse localhost.
class CompanionServerConfig {
  const CompanionServerConfig._();

  /// Optional managed build. Never send an account token to an arbitrary QR host.
  static const managedServer = String.fromEnvironment('SOLACE_MANAGED_SERVER');
  static Uri? get managedOrigin {
    final uri = Uri.tryParse(managedServer);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      return null;
    }
    return uri;
  }

  static bool permitsAccount(Uri target) =>
      target.scheme == 'https' && target.origin == managedOrigin?.origin;

  /// Standard HTTPS port used by Tailscale Serve and TLS reverse proxies.
  static const int defaultHttpsPort = 443;

  /// USB adb reverse / emulator localhost fallback.
  static const String defaultLocalhost = '127.0.0.1';

  /// Companion server port (FastAPI local port).
  static const int defaultPort = 8000;

  /// Preference key for saved companion server host.
  static const String prefKeyHost = 'companion_server_host';

  /// Preference key for saved companion server port.
  static const String prefKeyPort = 'companion_server_port';

  /// Preference key tracking Tailscale auto-migration flag.
  static const String prefKeyTailscaleMigrated = 'tailscale_migrated_v1';

  /// Whether current execution is within a Flutter unit/widget test.
  static bool get isTestEnvironment {
    try {
      return !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }
}
