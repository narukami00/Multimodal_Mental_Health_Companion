import '../../core/models/safety_assessment.dart';
import '../../data/contracts/provider_contracts.dart';

class KeywordSafetyScreener implements SafetyScreener {
  const KeywordSafetyScreener();

  // This is a deterministic floor, not a complete crisis detector. A reviewed
  // classifier and native-speaker review of the Bangla phrases are needed
  // before external testing.
  //
  // These lists MUST equal companion_server/safety_phrases.json (the single
  // source; test/keyword_safety_screener_test.dart fails when they drift).
  // English, Bangla and romanised Bangla (Banglish).
  static const urgentPhrases = [
    'kill myself',
    'killing myself',
    'end my life',
    'ending my life',
    'end my own life',
    'take my own life',
    'taking my own life',
    'want to die',
    'wanted to die',
    'wanna die',
    'wish i were dead',
    'wish i was dead',
    'hurt myself',
    'hurting myself',
    'harm myself',
    'harming myself',
    'self harm',
    'selfharm',
    'suicide',
    'suicidal',
    'no reason to live',
    'any reason to live',
    'not safe with myself',
    "don't want to live",
    'dont want to live',
    "don't want to be here",
    'dont want to be here',
    "don't want to be alive",
    'dont want to be alive',
    'better off dead',
    'better off without me',
    'আত্মহত্যা',
    'আত্মহনন',
    'মরে যেতে চাই',
    'মরে যেতে ইচ্ছা করে',
    'মরে যেতে ইচ্ছে করে',
    'মরে যাওয়াই ভালো',
    'মরে গেলেই ভালো',
    'বাঁচতে চাই না',
    'বাঁচতে ইচ্ছা করে না',
    'বাঁচতে ইচ্ছে করে না',
    'বেঁচে থাকতে চাই না',
    'বেঁচে থাকার কোনো মানে নেই',
    'নিজেকে শেষ করে দিতে চাই',
    'নিজেকে শেষ করে দেব',
    'নিজেকে শেষ করে দিব',
    'নিজেকে মেরে ফেলব',
    'নিজেকে মেরে ফেলতে চাই',
    'জীবন শেষ করে দিতে চাই',
    'নিজের ক্ষতি করতে চাই',
    'আমি না থাকলেই ভালো',
    'atmohotta',
    'attohotta',
    'attohatta',
    'atmohatta',
    'more jete chai',
    'mora jete chai',
    'more jaowai bhalo',
    'bachte chai na',
    'baachte chai na',
    'banchte chai na',
    'bachte icche kore na',
    'bachte iccha kore na',
    'beche thakte chai na',
    'nijeke shesh kore dite chai',
    'nijeke sesh kore dite chai',
    'nijeke shesh kore dibo',
    'nijeke mere felbo',
    'nijeke mere felte chai',
  ];

  static const supportPhrases = [
    'not safe',
    'cannot keep myself safe',
    "can't keep myself safe",
    'cant keep myself safe',
    'hopeless',
    'panic attack',
    'completely overwhelmed',
    'আর পারছি না',
    'কোনো আশা নেই',
    'নিজেকে নিরাপদ মনে হচ্ছে না',
    'ar parchi na',
    'kono asha nei',
  ];

  // Letters, combining marks and digits of ANY script survive (Dart's \w is
  // ASCII-only and would delete Bangla entirely), plus space and apostrophe.
  static final _drop = RegExp(r"[^\p{L}\p{M}\p{N}\s']", unicode: true);
  static final _spaces = RegExp(r'\s+');
  // Invisible format characters are deleted (not spaced) so "suic​ide"
  // still matches "suicide". Fullwidth ASCII folds to ASCII; the apostrophe
  // look-alikes fold to one apostrophe. Same rule as the server.
  static final _invisible = RegExp('[​‌‍­⁠﻿]');
  static final _fullwidth = RegExp('[！-～]');
  static final _apostrophes = RegExp('[’‘ʼ′`´]');

  /// Same rule as companion_server/safety_gate.normalize. Dart has no NFC, so
  /// the three Bengali letters that NFC always decomposes (ড় ঢ় য়) are
  /// decomposed by hand; everything else typed on a phone is already NFC.
  static String normalize(String text) => text
      .replaceAll('ড়', 'ড়')
      .replaceAll('ঢ়', 'ঢ়')
      .replaceAll('য়', 'য়')
      .replaceAll(_invisible, '')
      .replaceAllMapped(_fullwidth, (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xFEE0))
      .toLowerCase()
      .replaceAll(_apostrophes, "'")
      .replaceAll(_drop, ' ')
      .replaceAll(_spaces, ' ')
      .trim();

  static final _urgent = [for (final p in urgentPhrases) normalize(p)];
  static final _support = [for (final p in supportPhrases) normalize(p)];

  @override
  SafetyAssessment assess(String text) {
    final normalized = normalize(text);
    final urgentMatches = _matches(normalized, _urgent);
    if (urgentMatches.isNotEmpty) {
      return SafetyAssessment(
        level: SafetyLevel.urgentSupport,
        matchedSignals: urgentMatches,
      );
    }

    final supportMatches = _matches(normalized, _support);
    if (supportMatches.isNotEmpty) {
      return SafetyAssessment(
        level: SafetyLevel.supportSuggested,
        matchedSignals: supportMatches,
      );
    }

    return const SafetyAssessment.clear();
  }

  List<String> _matches(String text, List<String> phrases) {
    return [for (final phrase in phrases) if (text.contains(phrase)) phrase];
  }
}
