import 'package:flutter/material.dart';

import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';

import '../../core/theme/typography.dart';
import '../../core/widgets/detail_disclosure.dart';

const _green = Color(0xFF4F9D76);
const _blue = Color(0xFF6E73C8);

/// Shared chrome: a painted hero and a scrolling body.
class _AboutScaffold extends StatelessWidget {
  const _AboutScaffold({
    required this.scene,
    required this.title,
    required this.children,
  });

  final HeroScene scene;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SolaceColors.from(context).background,
      body: HeroPageList(
        padding: EdgeInsets.zero,
        children: [
          PageHero(scene: scene, title: title),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 40),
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

class _Intro extends StatelessWidget {
  const _Intro(this.title, this.description);
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: TextStyle(
                fontFamily: solaceDisplayFamily,
                fontSize: 25,
                height: 1.2,
                color: colors.ink,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            description,
            style: TextStyle(fontSize: 15, height: 1.5, color: colors.ink),
          ),
        ],
      ),
    );
  }
}

class _Topic extends StatelessWidget {
  const _Topic(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => DetailDisclosure(
    title: title,
    child: Text(
      body,
      style: TextStyle(
        fontSize: 15,
        height: 1.5,
        color: SolaceColors.from(context).ink,
      ),
    ),
  );
}

class _Credit extends StatelessWidget {
  const _Credit(this.name, this.roll);
  final String name;
  final String roll;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            name,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.ink,
            ),
          ),
          Text(roll, style: TextStyle(fontSize: 14, color: colors.mutedInk)),
        ],
      ),
    );
  }
}

class _Source extends StatelessWidget {
  const _Source();

  @override
  Widget build(BuildContext context) => DetailDisclosure(
    title: 'Source code & MIT license',
    child: SelectableText(
      'github.com/narukami00/Multimodal_Mental_Health_Companion',
      style: TextStyle(color: SolaceColors.from(context).ink, height: 1.5),
    ),
  );
}

class AboutSolacePage extends StatelessWidget {
  const AboutSolacePage({super.key});
  static const version = '0.2.0';

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return _AboutScaffold(
      scene: HeroScene.about,
      title: 'About Solace',
      children: [
        const _Intro(
          'A journal for everyday life',
          'Write, speak or record a video check-in. Look back at how you felt and see which activities helped.',
        ),
        const _Topic(
          'What else can I do?',
          'Talk to Sol by chat or call, try a guided activity or grow your forest. Insights shows mood and phone patterns. You can also make a PDF summary for your therapist.',
        ),
        const _Topic(
          'Do I need an account?',
          'Journal without signing in. Pair your own companion server for chat and calls. Only a managed server needs a Solace account.',
        ),
        const _Source(),
        Divider(height: 1, color: colors.border),
        const SizedBox(height: 24),
        Text(
          'Made at KUET',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: colors.ink,
          ),
        ),
        Text('CSE · Batch 2K22', style: TextStyle(color: colors.mutedInk)),
        const SizedBox(height: 10),
        const _Credit('Rafsan Riasat', '2207006'),
        const _Credit('Dadhichi Sarker', '2207118'),
        Divider(height: 32, color: colors.border),
        Text(
          'Solace v$version · For personal reflection only. Solace cannot diagnose, provide medical care or respond to emergencies.',
          style: TextStyle(fontSize: 14, height: 1.5, color: colors.mutedInk),
        ),
      ],
    );
  }
}

class TermsAndPrivacyPage extends StatelessWidget {
  const TermsAndPrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const _AboutScaffold(
      scene: HeroScene.terms,
      title: 'Terms & privacy',
      children: [
        _Intro(
          'Your journal lives on this phone',
          'Solace stores your history locally. Private entries stay on your device. Online features send data to the companion server to answer requests.',
        ),
        _Topic(
          'What’s stored here?',
          'This phone keeps your journals, chats, notes, saved moments, contacts and settings. If you enable phone patterns, it also keeps usage estimates and top apps.',
        ),
        _Topic(
          'What goes to the server?',
          'Your chosen server receives chat messages, voice message transcripts, live call audio and country for local resources. When you reconnect, recent messages and a summary can travel to the selected server. Chat titles and enabled AI tasks use conversation text. A journal enters chat only when you choose to share it. Use a server you trust. Its operator controls logging and voice providers.',
        ),
        _Topic(
          'Who runs the server?',
          'You can run it yourself and pair by private QR code. Keep the code and link secret. A managed deployment uses Firebase to verify your sign-in. Signing in does not sync your journal.',
        ),
        _Topic(
          'On-device readings',
          'Emotion and facial estimates run here with permission. Sharing a short chat tone hint is a separate choice. The restricted research pack requires approved access. Whisper is available separately for transcription. Downloads contact the model host. No journal content is required.',
        ),
        _Topic(
          'Camera and microphone',
          'Solace uses the camera and microphone during active capture. It does not save live camera frames as photos or videos.',
        ),
        _Topic(
          'What can Sol use in a chat?',
          'You can allow your style note, learned details and relevant saved moments to be included. Optional hints about screen-time goals or estimated sleep are off by default.',
        ),
        _Topic(
          'What Solace doesn’t collect',
          'Phone patterns exclude the contents of other apps and messages. Solace does not collect your location, address book, advertising IDs or analytics.',
        ),
        _Topic(
          'Change, export or delete data',
          'Change consent, phone patterns or usage hints in settings. You can delete entries, clear phone patterns or erase local data. You can also export a backup or a therapist PDF. Keep exported copies somewhere safe.',
        ),
        _Topic(
          'Using Solace',
          'Solace is for personal reflection. Mood readings are estimates. Solace cannot diagnose or treat a condition, replace a therapist or provide emergency help.',
        ),
        _Source(),
      ],
    );
  }
}

/// Frequently asked questions — accurate to v0.2.0.
class FaqPage extends StatelessWidget {
  const FaqPage({super.key});

  @override
  Widget build(BuildContext context) {
    return _AboutScaffold(
      scene: HeroScene.faq,
      title: 'Frequently asked',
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
              'Only managed deployments use Firebase sign-in. Personal servers pair by QR code. '
              'Check-ins, journals, insights, phone patterns, forest, and PDF export work without signing in.',
        ),
        _Faq(
          icon: Icons.phone_android_rounded,
          color: _green,
          question: 'Where is my data stored?',
          answer:
              'Encrypted on this phone. Signing in does not upload or sync your history. '
              'Online features can share messages, call audio and context you allow.',
        ),
        _Faq(
          icon: Icons.dns_outlined,
          color: _blue,
          question: 'What is the companion server?',
          answer:
              'The backend that runs Sol\'s replies, voice calls and background AI tasks. '
              'Open Pairing on your computer, then scan the private QR in Chat > Connection. No server is needed for text journaling.',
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
              'Expression readings require the on-device models and camera permission.',
        ),
        _Faq(
          icon: Icons.bookmark_border_rounded,
          color: kitAmber,
          question: 'What are moments and journal chats?',
          answer:
              'Moments are positive notes Sol asks before keeping; nothing is saved without your yes. '
              'You can also start a chat with Sol from entries that are not marked private.',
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
              'Yes. In Everything Solace keeps, save a backup file '
              'to move to another phone, or erase everything on this device. Private journals stay on this device and are excluded from backups.',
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
