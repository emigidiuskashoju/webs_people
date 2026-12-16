import '../main/main_navigation_screen.dart';
import 'language_switch.dart';
import 'package:webs_people/core/i18n/tr.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/errors/api_exception.dart';
import '../auth/services/auth_service.dart';

import '../../core/notifications/notification_preferences.dart';
import '../../core/storage/auth_storage.dart';
import '../../core/theme/webs_colors.dart';
import '../../core/widgets/cached_avatar.dart';
import '../auth/register_screen.dart';
import '../../main.dart' show WebsThemeScope;
import 'about_webs_people_screen.dart';
import 'appearance_settings_screen.dart';
import 'privacy_settings_screen.dart';
import 'profile_settings_screen.dart';
import 'services/profile_service.dart';

class SettingsScreen extends StatefulWidget {
  final ThemeMode currentThemeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;

  const SettingsScreen({
    super.key,
    this.currentThemeMode = ThemeMode.system,
    this.onThemeModeChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _locationSharingEnabled = false;
  bool _notificationsEnabled = true;
  bool _notificationsLoading = true;

  final AuthStorage _authStorage = AuthStorage();
  final ProfileService _profileService = ProfileService();

  String _profileName = tr('Your Profile');
  String? _profilePhotoUrl;
  bool _profileLoading = true;

  @override
  void initState() {
    super.initState();
    _loadProfile();
    _loadNotificationPreference();
  }

  Future<void> _loadNotificationPreference() async {
    final enabled = await NotificationPreferences.instance.load();

    if (!mounted) return;

    setState(() {
      _notificationsEnabled = enabled;
      _notificationsLoading = false;
    });
  }

  Future<void> _loadProfile() async {
    try {
      final response = await _profileService.getProfile();
      final user = response['user'];

      if (user is Map) {
        final name = user['name'];
        final photoUrl = user['profile_photo_url'];
        if (!mounted) return;

        setState(() {
          if (name != null && name.toString().trim().isNotEmpty) {
            _profileName = name.toString().trim();
          }
          if (photoUrl != null &&
              photoUrl.toString().trim().isNotEmpty) {
            _profilePhotoUrl = photoUrl.toString();
          } else {
            _profilePhotoUrl = null;
          }
          _profileLoading = false;
        });
      } else {
        if (!mounted) return;
        setState(() => _profileLoading = false);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _profileLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Text(tr('Settings')),
      ),
      body: ListView(
        children: [
          _buildProfileHeader(),
          Divider(height: 1, color: WebsColors.border(context)),
          _buildSectionTitle(tr('Account')),
          _buildSettingsTile(
            icon: Icons.person_outline,
            title: tr('Profile'),
            subtitle: tr('Manage your personal information'),
            onTap: _openProfile,
          ),
          _buildSettingsTile(
            icon: Icons.contacts_outlined,
            title: tr('Contacts'),
            subtitle: tr('Manage contact access'),
            onTap: _openContacts,
          ),
          _buildSettingsTile(
            icon: Icons.people_outline,
            title: tr('Connections'),
            subtitle: tr('Manage your Webs connections'),
            onTap: _openConnections,
          ),
          _buildSectionTitle(tr('Privacy')),
          SwitchListTile(
            secondary: const Icon(Icons.location_on_outlined),
            title: Text(tr('Location sharing')),
            subtitle: Text(
              _locationSharingEnabled
                  ? tr('Your location sharing is enabled')
                  : tr('Your location sharing is disabled'),
            ),
            value: _locationSharingEnabled,
            onChanged: _setLocationSharing,
            activeThumbColor: WebsColors.primaryGreen,
          ),
          _buildSettingsTile(
            icon: Icons.lock_outline,
            title: tr('Privacy'),
            subtitle: tr('Learn how Webs protects your data'),
            onTap: _openPrivacy,
          ),
          _buildSectionTitle(tr('Communication')),
          SwitchListTile(
            secondary: const Icon(Icons.notifications_outlined),
            title: Text(tr('Notifications')),
            subtitle: Text(
              _notificationsLoading
                  ? tr('Loading...')
                  : _notificationsEnabled
                      ? tr('Notifications are enabled')
                      : tr('Notifications are disabled'),
            ),
            value: _notificationsEnabled,
            onChanged: _notificationsLoading ? null : _setNotifications,
            activeThumbColor: WebsColors.primaryGreen,
          ),
          _buildSettingsTile(
            icon: Icons.call_outlined,
            title: tr('Call settings'),
            subtitle: tr('Audio and video call options'),
            onTap: _openCallSettings,
          ),
          _buildSectionTitle(tr('App')),
          _buildSettingsTile(
            icon: Icons.translate,
            title: tr('Language'),
            subtitle: AppLanguage.isSwahili ? 'Kiswahili' : 'English',
            onTap: () => showLanguagePicker(
              context,
              (_) => const MainNavigationScreen(),
            ),
          ),
          _buildSettingsTile(
            icon: Icons.palette_outlined,
            title: tr('Appearance'),
            subtitle: tr('Choose how Webs looks'),
            onTap: _openAppearance,
          ),
          _buildSettingsTile(
            icon: Icons.info_outline,
            title: tr('About Webs'),
            subtitle: tr('Information about Webs'),
            onTap: _openAbout,
          ),
          _buildSectionTitle(tr('Account')),
          _buildSettingsTile(
            icon: Icons.privacy_tip_outlined,
            title: tr('Privacy policy'),
            subtitle: tr('How Webs uses your information'),
            onTap: _openPrivacyPolicy,
          ),
          ListTile(
            leading: const Icon(Icons.delete_forever_outlined, color: Colors.red),
            title: Text(
              tr('Delete my account'),
              style: TextStyle(color: Colors.red, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(tr('Delete your account and all its data')),
            onTap: _deleteAccount,
          ),
          if (kDebugMode) ...[
            _buildSectionTitle(tr('Development')),
            _buildSettingsTile(
              icon: Icons.developer_mode_outlined,
              title: tr('Reset Test Account'),
              subtitle:
                  tr('Clear local authentication and return to registration'),
              onTap: _resetTestAccount,
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildProfileHeader() {
    return InkWell(
      onTap: _openProfile,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            _buildAvatar(),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _profileLoading ? tr('Loading...') : _profileName,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: WebsColors.textDark(context),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr('Manage your Webs account'),
                    style: TextStyle(color: WebsColors.textLight(context)),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: WebsColors.textLight(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatar() {
    return CachedAvatar(
      photoUrl: _profilePhotoUrl,
      fallbackInitial: _profileName.isNotEmpty ? _profileName : 'U',
      radius: 34,
    );
  }

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.bold,
          color: WebsColors.primaryGreen,
        ),
      ),
    );
  }

  Widget _buildSettingsTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      leading: Icon(icon, color: WebsColors.primaryGreen),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: WebsColors.textDark(context),
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(color: WebsColors.textLight(context)),
      ),
      trailing: Icon(Icons.chevron_right, color: WebsColors.textLight(context)),
      onTap: onTap,
    );
  }

  void _setLocationSharing(bool enabled) {
    setState(() => _locationSharingEnabled = enabled);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          enabled ? tr('Location sharing enabled.') : tr('Location sharing disabled.'),
        ),
      ),
    );
  }

  Future<void> _setNotifications(bool enabled) async {
    setState(() => _notificationsEnabled = enabled);

    await NotificationPreferences.instance.setEnabled(enabled);

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          enabled
              ? tr('Notifications enabled.')
              : tr('Notifications disabled. New messages will not show a banner.'),
        ),
      ),
    );
  }

  void _openProfile() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ProfileSettingsScreen()),
    );
    _loadProfile();
  }

  void _openContacts() =>
      _showComingSoon(tr('Contact settings will be connected next.'));

  void _openConnections() =>
      _showComingSoon(tr('Connection settings will be connected next.'));

  void _openPrivacy() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const PrivacySettingsScreen()),
    );
  }

  void _openCallSettings() => _showComingSoon(
        tr('Call settings will be connected when audio and video calling are built.'),
      );

  void _openAppearance() {
    final themeScope = WebsThemeScope.of(context);
    if (themeScope == null) return;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AppearanceSettingsScreen(
          currentThemeMode: themeScope.themeMode,
          onThemeModeChanged: themeScope.onThemeModeChanged,
        ),
      ),
    );
  }

  void _openAbout() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AboutWebsPeopleScreen()),
    );
  }

  Future<void> _openPrivacyPolicy() async {
    final uri = Uri.parse('https://webzapp.org/privacy');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _showComingSoon(tr('Open webzapp.org/privacy in your browser.'));
    }
  }

  Future<void> _deleteAccount() async {
    final pinController = TextEditingController();
    String? error;
    bool busy = false;

    final deleted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(tr('Delete your account?')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Your account, devices, location history, messages, connections and sharing will be deleted. This cannot be undone.\n\nType your PIN to confirm.'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pinController,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: tr('PIN'),
                  errorText: error,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: busy
                  ? null
                  : () async {
                      if (pinController.text.trim().length != 4) {
                        setDialogState(() => error = tr('Type your 4-digit PIN'));
                        return;
                      }
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await AuthService().deleteAccount(pinController.text);
                        if (dialogContext.mounted) {
                          Navigator.of(dialogContext).pop(true);
                        }
                      } on ApiException catch (e) {
                        setDialogState(() {
                          busy = false;
                          error = e.statusCode == 422 ? tr('Wrong PIN') : e.message;
                        });
                      } catch (_) {
                        setDialogState(() {
                          busy = false;
                          error = tr('Could not delete. Check your internet and try again.');
                        });
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(tr('Delete')),
            ),
          ],
        ),
      ),
    );
    pinController.dispose();

    if (deleted != true || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('Your account was deleted.'))),
    );
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const RegisterScreen()),
      (route) => false,
    );
  }

  Future<void> _resetTestAccount() async {
    final shouldReset = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text(tr('Reset test account?')),
          content: Text(
            tr('This will clear the authentication token stored on this phone and return you to the registration screen.\n\nYour Webs account on the server will NOT be deleted.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: WebsColors.primaryGreen,
              ),
              child: Text(tr('Reset')),
            ),
          ],
        );
      },
    );

    if (shouldReset != true) return;

    await _authStorage.clearToken();
    if (!mounted) return;

    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const RegisterScreen()),
      (route) => false,
    );
  }

  void _showComingSoon(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}