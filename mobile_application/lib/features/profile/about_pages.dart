import 'package:flutter/material.dart';

import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';

/// The About group: what this app is, the legal pages, and the FAQ.
///
/// Three separate pages because they have different jobs: [AboutSolacePage] is
/// orientation, the other two are reference material someone arrives at
/// deliberately.
///
/// ## Status
///
/// [TermsAndPrivacyPage] and [FaqPage] are **drafts**. They describe what the
/// app does today in plain words, carry a visible marker saying so, and are not
/// legal text. Nothing here has been reviewed by anyone.
///
/// Deliberately restrained about claims. Every statement is something the code
/// does today: local storage encrypted on the device (AES-256-GCM with an Android
/// Keystore key, see MainActivity.kt), optional online identity, no clinical claims.
/// No compliance claims, because those are not settled and a settings page is the
/// last place to overstate them.

const _green = Color(0xFF4F9D76);
const _blue = Color(0xFF6E73C8);

/// Shared chrome: a painted hero and a scrolling body.
class _AboutScaffold extends StatelessWidget {
  const _AboutScaffold({
    required this.scene,
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final HeroScene scene;
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SolaceColors.from(context).background,
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          PageHero(scene: scene, title: title, subtitle: subtitle),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 40),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

/// An icon tile with one short line, optionally with a bold lead word.
class _Line extends StatelessWidget {
  const _Line(this.icon, this.color, this.text, {this.lead});

  final IconData icon;
  final Color color;
  final String text;
  final String? lead;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IconTile(icon: icon, color: color, size: 36),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text.rich(
              TextSpan(
                children: [
                  if (lead != null)
                    TextSpan(
                      text: '$lead\n',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: kitInk,
                      ),
                    ),
                  TextSpan(
                    text: text,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                      color: kitSoft,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Stack extends StatelessWidget {
  const _Stack(this.children);

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => KitCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          children[i],
        ],
      ],
    ),
  );
}

/// A tile in a two-column grid: icon beside a short label.
class _GridTile extends StatelessWidget {
  const _GridTile(this.icon, this.color, this.label);

  final IconData icon;
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.25,
                fontWeight: FontWeight.w800,
                color: kitInk,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid(this.tiles);

  final List<_GridTile> tiles;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: tiles[i]),
              const SizedBox(width: 8),
              Expanded(
                child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox(),
              ),
            ],
          ),
        ),
      );
      if (i + 2 < tiles.length) rows.add(const SizedBox(height: 8));
    }
    return KitCard(child: Column(children: rows));
  }
}

/// One of the two people who built the app.
class _Developer extends StatelessWidget {
  const _Developer({
    required this.initials,
    required this.name,
    required this.roll,
    required this.color,
  });

  final String initials;
  final String name;
  final String roll;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: KitCard(
        padding: const EdgeInsets.fromLTRB(12, 18, 12, 16),
        child: Column(
          children: [
            Container(
              width: 62,
              height: 62,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [color.withValues(alpha: 0.55), color],
                ),
              ),
              child: Text(
                initials,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              name,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 14.5,
                height: 1.2,
                fontWeight: FontWeight.w800,
                color: kitInk,
              ),
            ),
            const SizedBox(height: 6),
            StatusPill(roll, color: color),
          ],
        ),
      ),
    );
  }
}

/// What this app is, and what it is not.
///
/// Everything here is verifiable in the code today. No capability is described
/// that the app does not currently have.
class AboutSolacePage extends StatelessWidget {
  const AboutSolacePage({super.key});

  /// Shown as the trailing value on the settings row. Keep in step with pubspec.yaml.
  static const version = '0.1.1';

  @override
  Widget build(BuildContext context) {
    return _AboutScaffold(
      scene: HeroScene.about,
      title: 'About Solace',
      subtitle: 'A quiet reflection space on your phone.',
      children: [
        const KitLabel('WHAT IT DOES'),
        const _Stack([
          _Line(
            Icons.edit_note_rounded,
            kitAmber,
            'Text, voice, and video check-ins with rough mood readings.',
            lead: 'Reflect',
          ),
          _Line(
            Icons.chat_bubble_outline_rounded,
            _blue,
            'Chat or call Sol, or start a chat from any journal entry.',
            lead: 'Talk',
          ),
          _Line(
            Icons.insights_rounded,
            _green,
            'Mood trends, phone rhythm, goals, and a 2-page therapist PDF.',
            lead: 'Insights',
          ),
          _Line(
            Icons.spa_outlined,
            kitCoral,
            'Guided ideas matched to what lifts you, plus a growing forest.',
            lead: 'Try & grow',
          ),
        ]),
        const KitLabel('WHAT IT IS NOT'),
        const _Grid([
          _GridTile(Icons.psychology_alt_outlined, kitCoral, 'Not a therapist'),
          _GridTile(Icons.medical_services_outlined, kitCoral, 'Not a doctor'),
          _GridTile(
            Icons.emergency_outlined,
            kitCoral,
            'Not an emergency service',
          ),
          _GridTile(Icons.fact_check_outlined, kitCoral, 'Does not diagnose'),
        ]),
        const KitLabel('WHERE YOUR DATA LIVES'),
        const _Stack([
          _Line(
            Icons.phone_android_rounded,
            _green,
            'Journals, insights, forest, and backups stay encrypted on this phone.',
            lead: 'Local by default',
          ),
          _Line(
            Icons.cloud_queue_rounded,
            _blue,
            'An account is only needed for companion server features (Sol chat, calls, server emotion readings, and model downloads).',
            lead: 'Companion server',
          ),
          _Line(
            Icons.delete_outline_rounded,
            kitCoral,
            'Export a full backup or erase everything on this phone anytime.',
            lead: 'Yours to move or erase',
          ),
        ]),
        const KitLabel('MADE BY'),
        const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Developer(
              initials: 'RR',
              name: 'Rafsan Riasat',
              roll: '2207006',
              color: kitAmber,
            ),
            SizedBox(width: 10),
            _Developer(
              initials: 'DS',
              name: 'Dadhichi Sarker',
              roll: '2207118',
              color: _blue,
            ),
          ],
        ),
        const SizedBox(height: 10),
        KitCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const IconTile(
                icon: Icons.school_outlined,
                color: _green,
                size: 38,
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: 'KUET\n',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: kitInk,
                        ),
                      ),
                      TextSpan(
                        text: 'CSE · Batch 2K22',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: kitSoft,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              StatusPill('v$version', color: kitAmber),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const SelectableText(
          'Open source (MIT) · github.com/narukami00/Multimodal_Mental_Health_Companion',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: kitMuted,
          ),
        ),
      ],
    );
  }
}

/// Terms and privacy — concise, accurate summary of data boundaries in v0.1.1.
class TermsAndPrivacyPage extends StatelessWidget {
  const TermsAndPrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return _AboutScaffold(
      scene: HeroScene.terms,
      title: 'Terms & privacy',
      subtitle: 'What stays on your phone, what reaches the server, and your controls.',
      children: [
        const KitLabel('STAYS ON THIS PHONE'),
        const _Grid([
          _GridTile(Icons.edit_note_rounded, kitAmber, 'Check-ins & journals'),
          _GridTile(Icons.forum_outlined, _blue, 'Chats & short notes'),
          _GridTile(
            Icons.bookmark_border_rounded,
            kitCoral,
            'Kept moments & facts',
          ),
          _GridTile(
            Icons.phone_android_rounded,
            _green,
            'Phone rhythm & top apps',
          ),
          _GridTile(
            Icons.picture_as_pdf_outlined,
            kitAmber,
            'Therapist summary PDF',
          ),
          _GridTile(Icons.contacts_outlined, _blue, 'Contacts & settings'),
        ]),
        const KitLabel('GOES TO THE COMPANION SERVER'),
        const _Stack([
          _Line(
            Icons.badge_outlined,
            _blue,
            'Firebase sign-in verifies access to server features. History is never synced or uploaded.',
            lead: 'Account token',
          ),
          _Line(
            Icons.chat_bubble_outline_rounded,
            _blue,
            'Chat messages, calls, and voice/video journals sent for replies or mood readings.',
            lead: 'Active requests',
          ),
          _Line(
            Icons.videocam_outlined,
            kitCoral,
            'Camera and mic run only while active. Live frames are never stored as images or video.',
            lead: 'Live capture only',
          ),
        ]),
        const KitLabel('ONLY IF YOU SWITCH IT ON'),
        const _Stack([
          _Line(
            Icons.notes_rounded,
            _green,
            'Your short style note and learned details.',
            lead: 'Profile context',
          ),
          _Line(
            Icons.favorite_border_rounded,
            _green,
            'Kept moments relevant to the current chat.',
            lead: 'Kept moments',
          ),
          _Line(
            Icons.query_stats_rounded,
            kitAmber,
            'Occasional screen-time goal or sleep estimate hints for Sol (off by default).',
            lead: 'Usage hints for Sol',
          ),
        ]),
        const KitLabel('NEVER COLLECTED'),
        const _Grid([
          _GridTile(
            Icons.apps_outage_rounded,
            kitCoral,
            'Message or app contents',
          ),
          _GridTile(Icons.location_off_outlined, kitCoral, 'Location data'),
          _GridTile(
            Icons.contact_phone_outlined,
            kitCoral,
            'Your contact list',
          ),
          _GridTile(
            Icons.ads_click_outlined,
            kitCoral,
            'Ad IDs & analytics',
          ),
        ]),
        const KitLabel('YOUR CONTROLS'),
        const _Stack([
          _Line(
            Icons.toggle_off_outlined,
            kitAmber,
            'Toggle any consent, phone patterns, or usage hints anytime.',
          ),
          _Line(
            Icons.ios_share_rounded,
            _green,
            'Export a full local backup or a 2-page therapist summary PDF.',
          ),
          _Line(
            Icons.delete_outline_rounded,
            kitCoral,
            'Delete individual entries, clear phone patterns, or erase everything.',
          ),
        ]),
        const KitLabel('USE & LICENSE'),
        const _Stack([
          _Line(
            Icons.health_and_safety_outlined,
            kitCoral,
            'Solace is a personal reflection tool, not medical care or a crisis service.',
            lead: 'Not clinical care',
          ),
          _Line(
            Icons.code_rounded,
            _blue,
            'Open source under the MIT license · github.com/narukami00/Multimodal_Mental_Health_Companion.',
            lead: 'Source & contact',
          ),
        ]),
      ],
    );
  }
}

/// Frequently asked questions — accurate to v0.1.1.
class FaqPage extends StatelessWidget {
  const FaqPage({super.key});

  @override
  Widget build(BuildContext context) {
    return _AboutScaffold(
      scene: HeroScene.faq,
      title: 'Frequently asked',
      subtitle: 'Tap a question.',
      children: const [
        _Faq(
          icon: Icons.psychology_alt_outlined,
          color: kitCoral,
          question: 'Is Solace a replacement for therapy?',
          answer:
              'No. It is a reflection tool and cannot diagnose or treat. '
              'In a crisis, use the crisis support page.',
        ),
        _Faq(
          icon: Icons.badge_outlined,
          color: _blue,
          question: 'Why do I need an account?',
          answer:
              'Only to access companion server features: Sol chat, voice/video calls, '
              'server emotion readings, Face Playground, and model downloads. '
              'Check-ins, journals, insights, phone patterns, forest, and PDF export work without signing in.',
        ),
        _Faq(
          icon: Icons.phone_android_rounded,
          color: _green,
          question: 'Where is my data stored?',
          answer:
              'Encrypted on this phone. Signing in does not upload or sync your history. '
              'Only active requests to Sol or the emotion server leave your device.',
        ),
        _Faq(
          icon: Icons.dns_outlined,
          color: _blue,
          question: 'What is the companion server?',
          answer:
              'The backend that runs Sol\'s replies, voice calls, and server emotion models. '
              'You can connect to a hosted server or your own computer via QR code or URL.',
        ),
        _Faq(
          icon: Icons.picture_as_pdf_outlined,
          color: kitAmber,
          question: 'What is the therapist summary PDF?',
          answer:
              'A 2-page visual report built on your phone: mood trajectory, recurring themes, '
              'helpful activities, screen time, sleep estimates, and goals. '
              'Journal quotes and top app names are off by default.',
        ),
        _Faq(
          icon: Icons.query_stats_rounded,
          color: _green,
          question: 'Does Sol see my phone usage or most-used apps?',
          answer:
              'No by default. Most-used apps stay local on your phone. '
              'Sol only receives brief, occasional hints about missed screen-time goals or sleep estimates '
              'if you separately turn on "Usage hints for Sol".',
        ),
        _Faq(
          icon: Icons.graphic_eq_rounded,
          color: kitCoral,
          question: 'How accurate are the emotion readings?',
          answer:
              'They are rough estimates, not clinical labels. Sol treats them as soft hints '
              'and stays quiet when unsure. You can edit any entry\'s mood or turn readings off.',
        ),
        _Faq(
          icon: Icons.videocam_off_outlined,
          color: _blue,
          question: 'Does the camera record me?',
          answer:
              'No. Live frames are read in memory and never saved as photos or video. '
              'Download on-device camera models in Permissions & privacy to keep face reading on your phone.',
        ),
        _Faq(
          icon: Icons.bookmark_border_rounded,
          color: kitAmber,
          question: 'What are moments and journal chats?',
          answer:
              'Moments are positive notes Sol asks before keeping; nothing is saved without your yes. '
              'You can also start a chat with Sol directly from any journal entry.',
        ),
        _Faq(
          icon: Icons.park_outlined,
          color: _green,
          question: 'How does the forest grow?',
          answer:
              'Check-ins water it, and voice or video journals water it more. '
              'Missed days never shrink it, and deleting an entry never removes growth.',
        ),
        _Faq(
          icon: Icons.wifi_off_rounded,
          color: _blue,
          question: 'Does Solace work offline?',
          answer:
              'Check-ins, written journals, insights, phone patterns, forest, and PDF export work offline. '
              'Voice and video journals transcribe offline once on-device models are downloaded. '
              'Live chat and calls require a server connection.',
        ),
        _Faq(
          icon: Icons.ios_share_rounded,
          color: _green,
          question: 'Can I move or delete all my data?',
          answer:
              'Yes. In Permissions & privacy or Everything Solace keeps, save a full backup file '
              'to move to another phone, or erase everything on this device.',
        ),
        _Faq(
          icon: Icons.code_rounded,
          color: kitMuted,
          question: 'Is Solace open source?',
          answer:
              'Yes, under the MIT license at '
              'github.com/narukami00/Multimodal_Mental_Health_Companion.',
        ),
      ],
    );
  }
}

/// One question that opens to its answer.
class _Faq extends StatefulWidget {
  const _Faq({
    required this.icon,
    required this.color,
    required this.question,
    required this.answer,
  });

  final IconData icon;
  final Color color;
  final String question;
  final String answer;

  @override
  State<_Faq> createState() => _FaqState();
}

class _FaqState extends State<_Faq> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: KitCard(
        padding: const EdgeInsets.all(14),
        onTap: () => setState(() => _open = !_open),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconTile(icon: widget.icon, color: widget.color, size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.question,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      height: 1.3,
                      color: kitInk,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 220),
                  child: const Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: kitMuted,
                  ),
                ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: _open
                  ? Padding(
                      padding: const EdgeInsets.only(top: 10, left: 50),
                      child: Text(
                        widget.answer,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          fontWeight: FontWeight.w600,
                          color: kitSoft,
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}
