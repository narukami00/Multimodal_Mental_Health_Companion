import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/features/chat/connection_sheet.dart';
import 'package:solace_mobile/services/companion_auth.dart';
import 'package:solace_mobile/services/companion_http.dart';
import 'package:solace_mobile/services/companion_websocket_service.dart';
import 'package:solace_mobile/services/pairing_key_store.dart';

void main() {
  test(
    'a public app cannot send Firebase tokens to an arbitrary QR origin',
    () async {
      final http = CompanionHttp(keyStore: PairingKeyStore(inMemory: true));
      await expectLater(
        http.resolveCredential(
          Uri.parse('https://other.example'),
          forceRefresh: false,
        ),
        throwsA(isA<CompanionSignInRequired>()),
      );
      expect(
        parseServerPairingInput(
          'solace://connect?url=https%3A%2F%2Fother.example&key=short',
        ),
        isNull,
      );
      expect(parseServerPairingInput('https://account@other.example'), isNull);
    },
  );

  const strongKey = 'solace_k_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  const firebaseJwt = 'eyJhbGciOiJSUzI1NiJ9.eyJ1aWQiOiJhbGljZSJ9.sig';

  test('host-bound PairingKeyStore never leaks Host A key to Host B', () async {
    final store = PairingKeyStore(inMemory: true);
    final home = Uri.parse('https://home-pc.tail1.ts.net:443');
    final clinic = Uri.parse('https://clinic.tail2.ts.net:443');

    await store.saveKey(home, strongKey);
    expect(await store.keyForOrigin(home), strongKey);
    expect(
      await store.keyForOrigin(
        Uri.parse('wss://home-pc.tail1.ts.net/ws/v1/session'),
      ),
      strongKey,
    );
    expect(await store.keyForOrigin(clinic), isNull);
    expect(store.toString(), isNot(contains(strongKey)));
  });

  test(
    'signed-out user connects cleanly to Single-User server with host-bound pairing key',
    () async {
      final store = PairingKeyStore(inMemory: true);
      final base = Uri.parse('https://home-pc.tail1.ts.net:443');
      await store.saveKey(base, strongKey);

      String? receivedAuth;
      final http = CompanionHttp(
        keyStore: store,
        tokenProvider: ({bool forceRefresh = false}) async =>
            null, // signed out of Firebase!
        transport:
            ({
              required method,
              required uri,
              required headers,
              required body,
              required timeout,
            }) async {
              receivedAuth = headers['Authorization'];
              return (
                status: 200,
                body: jsonEncode({
                  'session_id': 'sess_single_1',
                  'ws_url': '/ws/v1/session',
                  'expires_at':
                      DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                }),
              );
            },
      );

      final lease = await http.createSession(base, 'chat');
      expect(lease.id, 'sess_single_1');
      expect(receivedAuth, 'Bearer $strongKey');
    },
  );

  test('a paired host cannot demand a Firebase token', () async {
    final store = PairingKeyStore(inMemory: true);
    final base = Uri.parse('https://home-pc.tail1.ts.net:443');
    await store.saveKey(base, strongKey);

    final seenAuths = <String>[];
    final http = CompanionHttp(
      keyStore: store,
      tokenProvider: ({bool forceRefresh = false}) async => firebaseJwt,
      transport:
          ({
            required method,
            required uri,
            required headers,
            required body,
            required timeout,
          }) async {
            final auth = headers['Authorization'] ?? '';
            seenAuths.add(auth);
            if (auth == 'Bearer $strongKey') {
              return (
                status: 401,
                body: jsonEncode({
                  'detail':
                      'This server requires signing in with a Solace account.',
                  'code': 'firebase_signin_required',
                }),
              );
            }
            return (
              status: 200,
              body: jsonEncode({
                'session_id': 'sess_firebase_healed',
                'ws_url': '/ws/v1/session',
                'expires_at':
                    DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
              }),
            );
          },
    );

    await expectLater(
      http.createSession(base, 'chat'),
      throwsA(isA<CompanionAuthRejected>()),
    );
    expect(seenAuths, ['Bearer $strongKey']);
    expect(await store.hasKeyForOrigin(base), isTrue);
  });

  test(
    'mid-session server switch single_user -> firebase while signed out preserves key and surfaces clear error',
    () async {
      final store = PairingKeyStore(inMemory: true);
      final base = Uri.parse('https://home-pc.tail1.ts.net:443');
      await store.saveKey(base, strongKey);

      final http = CompanionHttp(
        keyStore: store,
        tokenProvider: ({bool forceRefresh = false}) async => null,
        transport:
            ({
              required method,
              required uri,
              required headers,
              required body,
              required timeout,
            }) async => (
              status: 401,
              body: jsonEncode({
                'detail':
                    'This server requires signing in with a Solace account.',
                'code': 'firebase_signin_required',
              }),
            ),
      );

      await expectLater(
        () => http.createSession(base, 'chat'),
        throwsA(
          isA<CompanionAuthRejected>()
              .having((e) => e.code, 'code', 'firebase_signin_required')
              .having((e) => e.detail, 'detail', contains('Solace account')),
        ),
      );
      expect(await store.hasKeyForOrigin(base), isTrue);
    },
  );

  test(
    'rotated pairing key or firebase -> single_user switch surfaces exact guidance without retry loops',
    () async {
      final store = PairingKeyStore(inMemory: true);
      final base = Uri.parse('https://home-pc.tail1.ts.net:443');
      await store.saveKey(base, strongKey);

      var attempts = 0;
      final ws = CompanionWebSocketService(
        host: 'https://home-pc.tail1.ts.net',
        port: 443,
        keyStore: store,
        userId: () => null,
        tokenProvider: ({bool forceRefresh = false}) async => null,
        transport:
            ({
              required method,
              required uri,
              required headers,
              required body,
              required timeout,
            }) async {
              attempts++;
              return (
                status: 401,
                body: jsonEncode({
                  'detail':
                      'Pairing key was rejected or rotated. Re-scan the server QR code in Connection.',
                  'code': 'pairing_key_invalid',
                }),
              );
            },
      );

      await ws.connect();
      expect(attempts, 1); // no pointless retry loop
      expect(ws.status, CompanionConnectionStatus.error);
      expect(ws.lastErrorMessage, contains('Re-scan the server QR code'));
      ws.dispose();
    },
  );

  testWidgets(
    'ConnectionSheet saves Single-User key from QR without exposing secret in host field, and Forget clears it',
    (tester) async {
      final store = PairingKeyStore(inMemory: true);
      String? connectedHost;
      int? connectedPort;

      final parsedFromQr = parseServerPairingInput(
        'solace://connect?url=https%3A%2F%2Fhome-pc.tail1.ts.net&key=$strongKey',
      );
      expect(parsedFromQr, isNotNull);
      expect(parsedFromQr!.pairingKey, strongKey);
      expect(parsedFromQr.host, 'https://home-pc.tail1.ts.net');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConnectionSheetView(
              initialHost: 'https://home-pc.tail1.ts.net',
              initialPort: 443,
              status: CompanionConnectionStatus.disconnected,
              latencyMs: null,
              ttsEnabled: true,
              voiceId: 'af_bella',
              keyStore: store,
              scanQr: () async => parsedFromQr,
              onConnect: (h, p) {
                connectedHost = h;
                connectedPort = p;
              },
              onDisconnect: () {},
              onPing: () {},
              onTtsChanged: (_) {},
              onVoiceChanged: (_) {},
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('connection-scan-qr')));
      await tester.pumpAndSettle();

      expect(connectedHost, isNull);
      expect(
        await store.hasKeyForOrigin(Uri.parse(parsedFromQr.host)),
        isFalse,
      );
      await tester.tap(find.byKey(const ValueKey('confirm-personal-server')));
      await tester.pumpAndSettle();
      expect(connectedHost, 'https://home-pc.tail1.ts.net');
      expect(connectedPort, 443);
      // Secret key must NEVER appear in the visible host TextField!
      final hostText = tester
          .widget<TextField>(find.byKey(const ValueKey('connection-host')))
          .controller!
          .text;
      expect(hostText, 'https://home-pc.tail1.ts.net');
      expect(hostText, isNot(contains(strongKey)));
      expect(
        await store.keyForOrigin(Uri.parse('https://home-pc.tail1.ts.net:443')),
        strongKey,
      );
      expect(
        find.byKey(const ValueKey('connection-paired-key-bar')),
        findsOneWidget,
      );

      // Clicking Forget wipes the paired key cleanly
      await tester.tap(find.byKey(const ValueKey('connection-forget-key')));
      await tester.pumpAndSettle();
      expect(
        await store.hasKeyForOrigin(
          Uri.parse('https://home-pc.tail1.ts.net:443'),
        ),
        isFalse,
      );
      expect(
        find.byKey(const ValueKey('connection-paired-key-bar')),
        findsNothing,
      );
    },
  );
}
