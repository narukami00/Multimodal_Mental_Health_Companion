import 'account_service.dart';

typedef CompanionTokenProvider =
    Future<String?> Function({required bool forceRefresh});

/// Managed servers use Firebase. Personal servers use an origin-bound key.
/// A missing token leaves local self-care features available without sending data.
Future<String?> companionIdToken({bool forceRefresh = false}) =>
    AccountService.instance.idToken(forceRefresh: forceRefresh);

class CompanionSignInRequired implements Exception {
  const CompanionSignInRequired();

  @override
  String toString() =>
      'Scan your own server QR in Connection. For managed access, use your provider’s app and sign in.';
}

/// Structured authentication / authorization failure returned by the companion
/// server (e.g., Single-User key rotated, server switched between Single-User
/// and Firebase modes, or server auth misconfigured).
class CompanionAuthRejected implements Exception {
  const CompanionAuthRejected({
    required this.status,
    required this.detail,
    this.code = '',
  });

  final int status;
  final String detail;
  final String code;

  /// True when retrying with the same credentials cannot succeed without user action.
  bool get isTerminal =>
      status == 401 ||
      status == 403 ||
      code == 'pairing_key_invalid' ||
      code == 'single_user_key_required' ||
      code == 'firebase_signin_required' ||
      code == 'auth_required' ||
      code == 'missing_firebase_project' ||
      code == 'weak_pairing_key';

  @override
  String toString() =>
      detail.isNotEmpty ? detail : 'Authentication failed ($status).';
}

class CompanionSecureConnectionRequired implements Exception {
  const CompanionSecureConnectionRequired();

  @override
  String toString() =>
      'Use an HTTPS companion server (Tailscale HTTPS on port 443).';
}

/// Bearer credentials may travel only over TLS, loopback, or an explicitly
/// declared private tunnel. An IP address alone never proves a tunnel exists.
class CompanionTransportPolicy {
  CompanionTransportPolicy({Set<String>? trustedPrivateHosts})
    : trustedPrivateHosts =
          trustedPrivateHosts ??
          const String.fromEnvironment('SOLACE_TRUSTED_PRIVATE_HOSTS')
              .split(',')
              .map((host) => host.trim().toLowerCase())
              .where((host) => host.isNotEmpty)
              .toSet();

  final Set<String> trustedPrivateHosts;

  void requireSecure(Uri uri) {
    final host = uri.host.toLowerCase();
    final scheme = uri.scheme.toLowerCase();
    if (uri.userInfo.isNotEmpty ||
        host.isEmpty ||
        !{'https', 'wss', 'http', 'ws'}.contains(scheme)) {
      throw const CompanionSecureConnectionRequired();
    }
    if (scheme == 'https' || scheme == 'wss') return;
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]' ||
        trustedPrivateHosts.contains(host)) {
      return;
    }
    throw const CompanionSecureConnectionRequired();
  }
}

/// Host settings accept a hostname/IP or an explicit HTTP(S) URL. The separate
/// port setting remains authoritative unless the URL includes its own port.
Uri companionHttpBase(String configuredHost, int port) {
  final raw = configuredHost.trim();
  if (!raw.contains('://')) return Uri(scheme: 'http', host: raw, port: port);
  final uri = Uri.parse(raw);
  if (!{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const CompanionSecureConnectionRequired();
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : port,
  );
}
