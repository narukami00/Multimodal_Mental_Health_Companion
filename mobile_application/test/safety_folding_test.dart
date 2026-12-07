import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/safety_assessment.dart';
import 'package:solace_mobile/providers/safety/keyword_safety_screener.dart';

void main() {
  const screener = KeywordSafetyScreener();

  test('invisible format characters are deleted, so they cannot split a phrase', () {
    expect(screener.assess('suic​ide').level, SafetyLevel.urgentSupport);
    expect(screener.assess('su­icidal').level, SafetyLevel.urgentSupport);
    expect(screener.assess('kill⁠ myself').level, SafetyLevel.urgentSupport);
    expect(KeywordSafetyScreener.normalize('suic​ide'), 'suicide');
  });

  test('fullwidth ASCII folds to ASCII', () {
    expect(screener.assess('ｋｉｌｌ myself').level, SafetyLevel.urgentSupport);
    expect(KeywordSafetyScreener.normalize('ＡＢＣ'), 'abc');
  });

  test('apostrophe look-alikes fold to one apostrophe', () {
    expect(screener.assess('I donʼt want to live').level, SafetyLevel.urgentSupport);
    expect(screener.assess('I don’t want to live').level, SafetyLevel.urgentSupport);
    expect(screener.assess("I don`t want to live").level, SafetyLevel.urgentSupport);
  });

  test('phrases and text are folded the same way', () {
    expect(KeywordSafetyScreener.normalize('donʼt'), KeywordSafetyScreener.normalize("don't"));
  });

  test('the Bangla phrases still match', () {
    expect(screener.assess('আমি আত্মহত্যা করতে চাই').level, SafetyLevel.urgentSupport);
    expect(screener.assess('আর পারছি না').level, SafetyLevel.supportSuggested);
  });

  test('ordinary text stays clear', () {
    expect(screener.assess('Had a calm walk and a good lunch.').level, SafetyLevel.clear);
  });
}
