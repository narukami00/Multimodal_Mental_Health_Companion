import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'companion_auth.dart';
import 'pairing_key_store.dart';

typedef CompanionHttpTransport =
    Future<({int status, String body})> Function({
      required String method,
      required Uri uri,
      required Map<String, String> headers,
      required List<int> body,
      required Duration timeout,
    });

class CompanionHttp {
  CompanionHttp({
    CompanionHttpTransport? transport,
    CompanionTokenProvider? tokenProvider,
    CompanionTransportPolicy? transportPolicy,
    PairingKeyStore? keyStore,
  }) : transport = transport ?? httpTransport,
       tokenProvider = tokenProvider ?? companionIdToken,
       transportPolicy = transportPolicy ?? CompanionTransportPolicy(),
       keyStore = keyStore ?? PairingKeyStore.instance;

  final CompanionHttpTransport transport;
  final CompanionTokenProvider tokenProvider;
  final CompanionTransportPolicy transportPolicy;
  final PairingKeyStore keyStore;

  static ({String detail, String code}) parseServerError(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final detail = decoded['detail'] is String ? (decoded['detail'] as String).trim() : '';
        final code = decoded['code'] is String ? (decoded['code'] as String).trim() : '';
        if (detail.isNotEmpty || code.isNotEmpty) {
          return (detail: detail, code: code);
        }
      }
    } catch (_) {
      // Non-JSON error body
    }
    return (
      detail: status == 401
          ? 'Sign in or re-scan the server QR code in Connection.'
          : status == 503
          ? 'Companion server authentication is temporarily unavailable.'
          : 'Companion server error ($status).',
      code: '',
    );
  }

  Future<({String token, bool isPairingKey})?> resolveCredential(
    Uri uri, {
    required bool forceRefresh,
    bool skipPairingKey = false,
  }) async {
    if (!skipPairingKey) {
      final paired = await keyStore.keyForOrigin(uri);
      if (paired != null && paired.isNotEmpty) {
        return (token: paired, isPairingKey: true);
      }
    }
    final jwt = await tokenProvider(forceRefresh: forceRefresh);
    if (jwt != null && jwt.isNotEmpty) {
      return (token: jwt, isPairingKey: false);
    }
    return null;
  }

  Future<({int status, String body})> request({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    List<int> body = const [],
    Duration timeout = const Duration(seconds: 8),
  }) async {
    transportPolicy.requireSecure(uri);
    var skipPairingKey = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      final cred = await resolveCredential(
        uri,
        forceRefresh: attempt == 1 && !skipPairingKey,
        skipPairingKey: skipPairingKey,
      );
      if (cred == null) throw const CompanionSignInRequired();

      final reply = await transport(
        method: method,
        uri: uri,
        headers: {...headers, 'Authorization': 'Bearer ${cred.token}'},
        body: body,
        timeout: timeout,
      );

      if (reply.status != 401 || attempt == 1) {
        return reply;
      }

      final err = parseServerError(reply.body, reply.status);
      // Mid-session switch from Single-User -> Firebase: evict stale pairing key
      // for this origin and fall back cleanly to Firebase JWT if signed in.
      if (cred.isPairingKey && err.code == 'firebase_signin_required') {
        await keyStore.removeKey(uri);
        skipPairingKey = true;
        final hasFirebase = await tokenProvider(forceRefresh: false);
        if (hasFirebase == null || hasFirebase.isEmpty) {
          throw CompanionAuthRejected(
            status: reply.status,
            detail: err.detail,
            code: err.code,
          );
        }
        continue;
      }

      // Pairing key rejected/rotated or Firebase JWT sent to a Single-User server:
      // do not waste a retry; surface the exact server guidance immediately.
      if (cred.isPairingKey ||
          err.code == 'pairing_key_invalid' ||
          err.code == 'single_user_key_required') {
        throw CompanionAuthRejected(
          status: reply.status,
          detail: err.detail,
          code: err.code,
        );
      }
    }
    throw StateError('Unreachable authentication retry');
  }

  Future<({String id, DateTime expiresAt})> createSession(
    Uri base,
    String purpose,
  ) async {
    final reply = await request(
      method: 'POST',
      uri: base.replace(path: '/v1/sessions', query: ''),
      headers: const {'Content-Type': 'application/json'},
      body: utf8.encode(jsonEncode({'purpose': purpose})),
    );
    if (reply.status == 401 || reply.status == 403 || reply.status == 503) {
      final err = parseServerError(reply.body, reply.status);
      throw CompanionAuthRejected(
        status: reply.status,
        detail: err.detail,
        code: err.code,
      );
    }
    if (reply.status != 200 && reply.status != 201) {
      throw const HttpException('Unable to create server session');
    }
    final data = jsonDecode(reply.body) as Map<String, dynamic>;
    final id = data['session_id'];
    final expiry = data['expires_at'];
    if (id is! String || id.isEmpty || expiry is! num) {
      throw const FormatException('Invalid server session');
    }
    return (
      id: id,
      expiresAt: DateTime.fromMillisecondsSinceEpoch((expiry * 1000).round()),
    );
  }

  static Future<({int status, String body})> httpTransport({
    required String method,
    required Uri uri,
    required Map<String, String> headers,
    required List<int> body,
    required Duration timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      request.followRedirects =
          false; // Never forward credentials to a different server.
      headers.forEach(request.headers.set);
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(timeout);
      return (
        status: response.statusCode,
        body: await response.transform(utf8.decoder).join().timeout(timeout),
      );
    } finally {
      client.close(force: true);
    }
  }
}
