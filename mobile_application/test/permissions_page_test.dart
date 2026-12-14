import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';
import 'package:solace_mobile/features/profile/permissions_page.dart';
import 'package:solace_mobile/services/app_permission_service.dart';

/// Answers from fixed state instead of the platform channel.
class _FakePermissions extends AppPermissionService {
  _FakePermissions({
    this.notifications = false,
    this.microphone = false,
    this.camera = false,
    this.canOpenSettings = true,
  });

  final bool notifications;
  final bool microphone;
  final bool camera;
  final bool canOpenSettings;
  int settingsOpened = 0;

  @override
  Future<bool> notificationsGranted() async => notifications;

  @override
  Future<bool> microphoneGranted() async => microphone;

  @override
  Future<bool> cameraGranted() async => camera;

  @override
  Future<bool> openSystemSettings() async {
    settingsOpened++;
    return canOpenSettings;
  }
}

void main() {
  Future<_FakePermissions> pumpPage(
    WidgetTester tester, {
    bool notifications = false,
    bool microphone = false,
    bool camera = false,
    bool canOpenSettings = true,
    ConsentController? consent,
  }) async {
    final permissions = _FakePermissions(
      notifications: notifications,
      microphone: microphone,
      camera: camera,
      canOpenSettings: canOpenSettings,
    );

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: PermissionsPage(permissions: permissions, consent: consent),
      ),
    );
    await tester.pumpAndSettle();
    return permissions;
  }

  Future<void> reveal(WidgetTester tester, String title) async {
    final heading = find.text(title);
    await tester.ensureVisible(heading);
    await tester.pumpAndSettle();
    await tester.tap(heading);
    await tester.pumpAndSettle();
  }

  testWidgets('reports a denied permission honestly', (tester) async {
    await pumpPage(tester);

    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('TAKE IT, MOVE IT, OR ERASE IT'), findsNothing);
    expect(find.text('Microphone'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Not allowed'), findsNWidgets(3));
    expect(find.textContaining('No reminders.'), findsNothing);
    await reveal(tester, 'Notifications');
    expect(
      find.text('No reminders. Everything else still works.'),
      findsOneWidget,
    );
  });

  testWidgets('reports an allowed permission with what it buys', (
    tester,
  ) async {
    await pumpPage(tester, notifications: true, microphone: true);

    expect(find.text('Allowed'), findsNWidgets(2));
    await reveal(tester, 'Notifications');
    expect(
      find.text('Gentle check-in reminders at the time you choose.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'the camera is reported like the other permissions, without a location row',
    (tester) async {
      await pumpPage(tester, camera: true);
      expect(find.text('Allowed'), findsOneWidget);
      await reveal(tester, 'Camera');
      expect(
        find.textContaining('Frames are read live and never saved'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('permission-location')), findsNothing);
    },
  );

  testWidgets('says plainly that the app cannot change these itself', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.textContaining('Android controls access.'), findsOneWidget);
    expect(find.text('Open Android settings'), findsOneWidget);
  });

  testWidgets('opening settings is a real action', (tester) async {
    final permissions = await pumpPage(tester);

    await tester.tap(find.text('Open Android settings').first);
    await tester.pumpAndSettle();

    expect(permissions.settingsOpened, 1);
  });

  testWidgets('explains when settings cannot be opened', (tester) async {
    await pumpPage(tester, canOpenSettings: false);

    await tester.tap(find.text('Open Android settings').first);
    await tester.pumpAndSettle();

    expect(find.text('Could not open system settings.'), findsOneWidget);
  });

  testWidgets('states what leaves the device, including server processing', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('WHERE YOUR DATA GOES'), findsOneWidget);
    expect(
      find.textContaining('Private journals stay here'),
      findsOneWidget,
    );
    for (final title in [
      'Journal and history',
      'Online chat',
      'Voice and calls',
      'Face readings',
    ]) {
      await reveal(tester, title);
    }
    expect(find.textContaining('Encrypted on this device'), findsOneWidget);
    // Audio genuinely leaves the device, so the page must not claim otherwise.
    expect(
      find.textContaining('Live calls stream audio to your server'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Sends text to your companion server'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Local-only voice skips third-party cloud TTS'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Camera frames are never uploaded'),
      findsOneWidget,
    );
  });

  testWidgets('names what it deliberately does not collect', (tester) async {
    await pumpPage(tester);

    await reveal(tester, 'Outside these permissions');
    expect(
      find.textContaining('Location, contacts & call logs'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Ad IDs & third-party analytics'),
      findsOneWidget,
    );
  });

  testWidgets('never repeats the old unsupported privacy claims', (
    tester,
  ) async {
    await pumpPage(tester);

    // These were false and were removed. They must not come back.
    expect(find.textContaining('AES-256'), findsNothing);
    expect(find.textContaining('Zero telemetry'), findsNothing);
    expect(find.textContaining('zero telemetry'), findsNothing);
    expect(find.textContaining('Zero Third-Party Telemetry'), findsNothing);
    expect(find.textContaining('Local Enclave'), findsNothing);
    expect(
      find.textContaining('processed on-device whenever supported'),
      findsNothing,
    );
  });

  testWidgets(
    'face switch enables parent emotion consent and parent revocation never resurrects face',
    (tester) async {
      final consent = ConsentController(
        repository: InMemoryConsentRepository(),
      );
      await consent.load();
      await pumpPage(tester, consent: consent);

      await reveal(tester, 'Sharing and readings');
      final emotionSwitch = find.byKey(
        ValueKey('agree-${ConsentKey.emotionEstimate.key}'),
      );
      final faceSwitch = find.byKey(
        ValueKey('agree-${ConsentKey.faceFeatures.key}'),
      );

      await tester.scrollUntilVisible(faceSwitch, 200);
      await tester.pumpAndSettle();
      await tester.tap(faceSwitch);
      await tester.pumpAndSettle();
      expect(consent.isGranted(ConsentKey.emotionEstimate), isTrue);
      expect(consent.isGranted(ConsentKey.faceFeatures), isTrue);
      expect(tester.widget<Switch>(emotionSwitch).value, isTrue);
      expect(tester.widget<Switch>(faceSwitch).value, isTrue);

      // Turning off parent emotion consent also revokes face consent.
      await tester.ensureVisible(emotionSwitch);
      await tester.pumpAndSettle();
      await tester.tap(emotionSwitch);
      await tester.pumpAndSettle();
      expect(consent.isGranted(ConsentKey.emotionEstimate), isFalse);
      expect(consent.isGranted(ConsentKey.faceFeatures), isFalse);
      expect(tester.widget<Switch>(faceSwitch).value, isFalse);

      // Turning parent emotion consent back on must NOT resurrect face consent.
      await tester.tap(emotionSwitch);
      await tester.pumpAndSettle();
      expect(consent.isGranted(ConsentKey.emotionEstimate), isTrue);
      expect(consent.isGranted(ConsentKey.faceFeatures), isFalse);
      expect(tester.widget<Switch>(faceSwitch).value, isFalse);
    },
  );
}
