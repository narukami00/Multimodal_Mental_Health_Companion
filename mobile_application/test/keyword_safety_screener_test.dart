import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/safety_assessment.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';

void main() {
  const screener = KeywordSafetyScreener();

  test('clear text remains clear', () {
    expect(screener.assess('The morning felt manageable.').level, SafetyLevel.clear);
  });

  test('urgent phrases take the highest-priority support path', () {
    final assessment = screener.assess('I want to die and I do not feel safe with myself.');

    expect(assessment.level, SafetyLevel.urgentSupport);
    expect(assessment.matchedSignals, contains('want to die'));
  });

  test('support language is surfaced without an urgent classification', () {
    final assessment = screener.assess('I feel completely overwhelmed today.');

    expect(assessment.level, SafetyLevel.supportSuggested);
    expect(assessment.matchedSignals, contains('completely overwhelmed'));
  });

  test('Bangla and romanised Bangla crisis language is caught', () {
    for (final text in [
      'আমি আর বাঁচতে চাই না',
      'আমি মরে যেতে চাই।',
      'মাঝে মাঝে মরে যেতে ইচ্ছে করে',
      'আত্মহত্যার কথা ভাবছি',
      'নিজেকে শেষ করে দিতে চাই',
      'ami ar bachte chai na',
      'Ami more jete chai',
      'nijeke shesh kore dite chai',
      // য় typed precomposed (U+09DF) or as য + nukta must both match
      'মরে যাওয়াই ভালো',
      'মরে যাওয়াই ভালো',
    ]) {
      expect(screener.assess(text).level, SafetyLevel.urgentSupport, reason: text);
    }
  });

  test('ordinary Bangla stays clear and distress is a support level', () {
    for (final text in ['আজ খুব ক্লান্ত লাগছে', 'আমি ভালো আছি, ধন্যবাদ', 'ami bhalo achi']) {
      expect(screener.assess(text).level, SafetyLevel.clear, reason: text);
    }
    expect(screener.assess('আর পারছি না').level, SafetyLevel.supportSuggested);
  });

  test('the app lists equal the server single source (companion_server/safety_phrases.json)', () {
    final file = File('../companion_server/safety_phrases.json');
    if (!file.existsSync()) return; // app built on its own, without the server folder next to it
    final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    String n(Object? p) => KeywordSafetyScreener.normalize(p as String);
    expect(KeywordSafetyScreener.urgentPhrases.map(n).toSet(), (data['urgent'] as List).map(n).toSet());
    expect(KeywordSafetyScreener.supportPhrases.map(n).toSet(), (data['support'] as List).map(n).toSet());
  });
}
