import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sw.dart';

/// The app language: 'en' (English) or 'sw' (Kiswahili).
///
/// Every text on screen goes through [tr]. English text is the key,
/// so a text with no Kiswahili yet simply shows in English.
class AppLanguage {
  AppLanguage._();

  static const String _key = 'webs_language';

  /// Changes rebuild the whole app (see main.dart).
  static final ValueNotifier<String> code = ValueNotifier<String>('en');

  static bool get isSwahili => code.value == 'sw';

  static Locale get locale => Locale(code.value);

  /// Saved choice, or the phone's language the first time.
  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_key);
      if (saved == 'en' || saved == 'sw') {
        code.value = saved!;
        return;
      }
    } catch (_) {}
    final phone = PlatformDispatcher.instance.locale.languageCode;
    code.value = phone == 'sw' ? 'sw' : 'en';
  }

  static Future<void> set(String value) async {
    if (value != 'en' && value != 'sw') return;
    code.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, value);
    } catch (_) {}
  }
}

/// Translate [english] into the chosen language. Placeholders such as
/// `{name}` are filled from [args]:
/// `tr('Waiting for {name}', {'name': widget.name})`.
String tr(String english, [Map<String, Object?> args = const {}]) {
  var text = AppLanguage.isSwahili ? (kSwahili[english] ?? english) : english;
  args.forEach((key, value) {
    text = text.replaceAll('{$key}', '${value ?? ''}');
  });
  return text;
}
