import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/constants/companion_server_config.dart';
import 'package:solace_mobile/features/chat/connection_sheet.dart';
import 'package:solace_mobile/services/companion_websocket_service.dart';

Widget _sheet({
  String initialHost = 'https://home.example',
  int initialPort = CompanionServerConfig.defaultHttpsPort,
  CompanionConnectionStatus status = CompanionConnectionStatus.disconnected,
  bool tts = true,
  void Function(String, int)? onConnect,
  ValueChanged<String>? onVoice,
  Future<String?> Function()? readClipboard,
  Future<ParsedServerEndpoint?> Function()? scanQr,
  double keyboard = 0,
  Size size = const Size(360, 640),
  double textScale = 1,
}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        viewInsets: EdgeInsets.only(bottom: keyboard),
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ConnectionSheetView(
            initialHost: initialHost,
            initialPort: initialPort,
            status: status,
            latencyMs: 6,
            ttsEnabled: tts,
            voiceId: 'af_bella',
            onConnect: onConnect ?? (_, __) {},
            onDisconnect: () {},
            onPing: () {},
            onTtsChanged: (_) {},
            onVoiceChanged: onVoice ?? (_) {},
            readClipboard: readClipboard,
            scanQr: scanQr,
          ),
        ),
      ),
    ),
  );
}

void main() {
  test(
    'parseServerPairingInput handles solace:// QR links, HTTPS URLs, and bare ts.net',
    () {
      final fromPairing = parseServerPairingInput(
        'solace://connect?url=https%3A%2F%2Fclinic-host.tail1234.ts.net',
      );
      expect(fromPairing, isNotNull);
      expect(fromPairing!.host, 'https://clinic-host.tail1234.ts.net');
      expect(fromPairing.port, 443);

      final fromBareTs = parseServerPairingInput(
        'desktop-cdej4vj.tailc05ab0.ts.net',
      );
      expect(fromBareTs!.host, 'https://desktop-cdej4vj.tailc05ab0.ts.net');
      expect(fromBareTs.port, 443);

      final fromCustomHttps = parseServerPairingInput(
        'https://solace.campus.edu:8443/',
      );
      expect(fromCustomHttps!.host, 'https://solace.campus.edu');
      expect(fromCustomHttps.port, 8443);
    },
  );

  testWidgets(
    'shows Tailscale HTTPS pairing controls without legacy Route or USB sections',
    (tester) async {
      await tester.pumpWidget(
        _sheet(status: CompanionConnectionStatus.connected),
      );
      expect(find.text('Connection'), findsOneWidget);
      expect(find.text('Live · 6 ms'), findsOneWidget);
      expect(find.byKey(const ValueKey('connection-scan-qr')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('connection-paste-link')),
        findsOneWidget,
      );
      expect(find.text('USB cable'), findsNothing);
      expect(find.text('ROUTE'), findsNothing);
      expect(
        find.byKey(const ValueKey('connection-disconnect')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('voice-af_bella')), findsOneWidget);
    },
  );

  testWidgets(
    'Scan QR fills Tailscale HTTPS address + port 443 and auto-connects',
    (tester) async {
      String? host;
      int? port;
      await tester.pumpWidget(
        _sheet(
          scanQr: () async => const ParsedServerEndpoint(
            host: 'https://campus-solace.tail99.ts.net',
            port: 443,
          ),
          onConnect: (h, p) {
            host = h;
            port = p;
          },
        ),
      );
      await tester.tap(find.byKey(const ValueKey('connection-scan-qr')));
      await tester.pumpAndSettle();
      expect(host, 'https://campus-solace.tail99.ts.net');
      expect(port, 443);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('connection-host')))
            .controller!
            .text,
        'https://campus-solace.tail99.ts.net',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('connection-port')))
            .controller!
            .text,
        '443',
      );
    },
  );

  testWidgets(
    'Paste link unwraps solace:// URL from clipboard and updates host + port 443',
    (tester) async {
      String? host;
      int? port;
      await tester.pumpWidget(
        _sheet(
          readClipboard: () async =>
              'solace://connect?url=https%3A%2F%2Fmy-org.tail99.ts.net',
          onConnect: (h, p) {
            host = h;
            port = p;
          },
        ),
      );
      await tester.tap(find.byKey(const ValueKey('connection-paste-link')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('connection-paste-notice')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('connection-connect')));
      expect(host, 'https://my-org.tail99.ts.net');
      expect(port, 443);
    },
  );

  testWidgets('a voice can be chosen only when speaking is on', (tester) async {
    String? chosen;
    await tester.pumpWidget(_sheet(onVoice: (v) => chosen = v));
    await tester.ensureVisible(find.byKey(const ValueKey('voice-am_michael')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('voice-am_michael')));
    expect(chosen, 'am_michael');
    await tester.pumpWidget(_sheet(tts: false));
    expect(find.byKey(const ValueKey('voice-af_bella')), findsNothing);
  });

  testWidgets(
    'never overflows while the keyboard is up, on a small screen, at large text',
    (tester) async {
      for (final keyboard in [0.0, 120.0, 300.0, 420.0]) {
        await tester.pumpWidget(
          _sheet(
            keyboard: keyboard,
            size: const Size(320, 568),
            textScale: 1.6,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull, reason: 'keyboard $keyboard');
      }
    },
  );

  testWidgets(
    'the sheet scrolls so the voice section is reachable above the keyboard',
    (tester) async {
      await tester.pumpWidget(
        _sheet(keyboard: 300, size: const Size(360, 640)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('connection-tts')),
        80,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('connection-tts')), findsOneWidget);
    },
  );
}
