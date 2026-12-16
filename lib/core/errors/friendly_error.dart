import 'package:webs_people/core/i18n/tr.dart';

/// Turns what the server said into something a person can read.
///
/// Normal messages ("This email address is already registered.") are shown as
/// they are. Technical ones — database errors, code, file paths, very long text —
/// are never shown: they confuse people and reveal how the server works.
String friendlyServerMessage(String? message, int? statusCode) {
  final text = (message ?? '').trim();
  if (text.isNotEmpty && !looksTechnical(text)) return text;
  return defaultMessageFor(statusCode);
}

final RegExp _technical = RegExp(
  r'SQLSTATE|SQL:|Integrity constraint|Duplicate entry|Exception|Stack trace|'
  r'\.php|vendor/|Connection: |Call to |Undefined |Unexpected token|<html|<!DOCTYPE|'
  r'\b(insert into|select \*|update `|delete from)\b',
  caseSensitive: false,
);

bool looksTechnical(String text) =>
    text.length > 220 || _technical.hasMatch(text) || text.contains(r'\App\') || text.contains(r'App\');

String defaultMessageFor(int? statusCode) {
  final s = statusCode ?? 0;
  if (s == 429) return tr('Too many attempts. Please wait a moment and try again.');
  if (s == 401) return tr('Please log in again.');
  if (s == 403) return tr('You are not allowed to do this.');
  if (s == 404) return tr('We could not find what you were looking for.');
  if (s == 413) return tr('This file is too big. Please choose a smaller one.');
  if (s >= 500) return tr('Something went wrong on our side. Please try again in a moment.');
  return tr('Something went wrong. Please try again.');
}

