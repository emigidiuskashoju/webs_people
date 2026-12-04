import 'package:flutter_test/flutter_test.dart';
import 'package:webs_people/core/errors/friendly_error.dart';

void main() {
  test('the database error from the registration screenshot is never shown', () {
    const raw = "SQLSTATE[23000]: Integrity constraint violation: 1062 Duplicate entry '+255767730705' for key "
        "'pending_registrations.pending_registrations_phone_number_unique' (Connection: mysql, Host: 127.0.0.1, "
        "Port: 3306, Database: webs, SQL: insert into `pending_registrations` (`name`, `email`) values (Jackline, k@gmail.com))";
    expect(friendlyServerMessage(raw, 500), 'Something went wrong on our side. Please try again in a moment.');
    expect(friendlyServerMessage(raw, 422), 'Something went wrong. Please try again.');
  });

  test('normal messages written for people are kept', () {
    expect(friendlyServerMessage('This email address is already registered.', 422), 'This email address is already registered.');
    expect(friendlyServerMessage('We could not send the verification email. Please try again.', 500),
        'We could not send the verification email. Please try again.');
  });

  test('empty, HTML or code-like answers get a plain sentence for their status', () {
    expect(friendlyServerMessage('', 404), 'We could not find what you were looking for.');
    expect(friendlyServerMessage(null, 429), 'Too many attempts. Please wait a moment and try again.');
    expect(friendlyServerMessage('<!DOCTYPE html><html>Server Error</html>', 502), 'Something went wrong on our side. Please try again in a moment.');
    expect(friendlyServerMessage(r'Call to undefined method App\Models\User::foo()', 500), 'Something went wrong on our side. Please try again in a moment.');
  });
}
