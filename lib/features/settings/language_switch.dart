import 'package:flutter/material.dart';

import '../../core/i18n/tr.dart';
import '../../main.dart' show websNavigatorKey;

/// Change the app language and reopen [restartTo], so every screen
/// is drawn again in the new language.
Future<void> switchLanguage(String code, WidgetBuilder restartTo) async {
  if (code == AppLanguage.code.value) return;
  await AppLanguage.set(code);
  final navigator = websNavigatorKey.currentState;
  if (navigator == null) return;
  navigator.pushAndRemoveUntil(
    MaterialPageRoute(builder: restartTo),
    (_) => false,
  );
}

/// Small "Kiswahili" / "English" button for app bars.
class LanguageSwitchButton extends StatelessWidget {
  final WidgetBuilder restartTo;
  final Color? color;

  const LanguageSwitchButton({
    super.key,
    required this.restartTo,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final toSwahili = !AppLanguage.isSwahili;
    return TextButton.icon(
      style: TextButton.styleFrom(foregroundColor: color),
      onPressed: () => switchLanguage(toSwahili ? 'sw' : 'en', restartTo),
      icon: const Icon(Icons.translate, size: 18),
      // Each name is written in its own language on purpose.
      label: Text(toSwahili ? 'Kiswahili' : 'English'),
    );
  }
}

/// Settings > Language: pick English or Kiswahili.
Future<void> showLanguagePicker(
  BuildContext context,
  WidgetBuilder restartTo,
) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              tr('Language'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          for (final option in const [
            ['sw', 'Kiswahili'],
            ['en', 'English'],
          ])
            ListTile(
              leading: Icon(
                AppLanguage.code.value == option[0]
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: const Color(0xFF2E7D32),
              ),
              title: Text(option[1]),
              onTap: () => Navigator.pop(ctx, option[0]),
            ),
        ],
      ),
    ),
  );
  if (picked != null) await switchLanguage(picked, restartTo);
}
