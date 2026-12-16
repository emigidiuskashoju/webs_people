import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webs_people/core/i18n/sw.dart';
import 'package:webs_people/core/i18n/tr.dart';

void main() {
  tearDown(() => AppLanguage.code.value = 'en');

  test('English stays English, Kiswahili is translated', () {
    AppLanguage.code.value = 'en';
    expect(tr('Settings'), 'Settings');
    AppLanguage.code.value = 'sw';
    expect(tr('Settings'), 'Mipangilio');
  });

  test('placeholders are filled in both languages', () {
    AppLanguage.code.value = 'sw';
    expect(tr('Order {code}', {'code': 'SP-1'}), 'Oda SP-1');
    AppLanguage.code.value = 'en';
    expect(tr('Order {code}', {'code': 'SP-1'}), 'Order SP-1');
  });

  test('a text without Kiswahili falls back to English', () {
    AppLanguage.code.value = 'sw';
    expect(tr('Some brand new text'), 'Some brand new text');
  });

  test('every translation keeps the same {placeholders}', () {
    final ph = RegExp(r'\{\w+\}');
    kSwahili.forEach((en, sw) {
      final a = ph.allMatches(en).map((m) => m[0]).toList()..sort();
      final b = ph.allMatches(sw).map((m) => m[0]).toList()..sort();
      expect(b, a, reason: en);
    });
  });

  test('every single-line tr() text in the app has Kiswahili', () {
    // Simple check of tr('...') with one literal on one line.
    final call = RegExp(r"""\btr\(\s*'((?:[^'\\]|\\.)*)'\s*[,)]""");
    final missing = <String>{};
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.contains('core/i18n')) continue;
      for (final m in call.allMatches(f.readAsStringSync())) {
        final text = m[1]!
            .replaceAll(r"\'", "'")
            .replaceAll(r'\$', r'$')
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\"', '"');
        if (!kSwahili.containsKey(text)) {
          missing.add('${f.path}: $text');
        }
      }
    }
    expect(missing, isEmpty);
  });
}
