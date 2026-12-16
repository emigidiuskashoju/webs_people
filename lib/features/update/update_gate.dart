import 'package:webs_people/core/i18n/tr.dart';
import 'package:flutter/material.dart';

import '/core/theme/webs_colors.dart';
import 'models/app_release_info.dart';
import 'services/app_update_service.dart';
import 'widgets/update_required_screen.dart';

/// Wraps the app. On launch (and when the app comes back to the
/// foreground) it checks the server for a newer release:
///   - an important (critical) update blocks the app until installed
///   - any other update is offered in a small card with "Later", so
///     nobody has to spend data on every release
class UpdateGate extends StatefulWidget {
  final Widget child;

  const UpdateGate({super.key, required this.child});

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> with WidgetsBindingObserver {
  final AppUpdateService _service = AppUpdateService();

  bool _checking = true;
  AppReleaseInfo? _requiredRelease;
  bool _offerShowing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _requiredRelease == null) {
      _check();
    }
  }

  Future<void> _check() async {
    final release = await _service.fetchLatestRelease();
    final available = await _service.isUpdateAvailable(release);

    if (!mounted) return;

    setState(() {
      _checking = false;
      _requiredRelease = available && release!.critical ? release : null;
    });

    if (available &&
        !release!.critical &&
        await _service.shouldOfferNow(release.versionCode)) {
      _offer(release);
    }
  }

  // Optional update: a card at the bottom, once every few days at most
  void _offer(AppReleaseInfo release) {
    if (_offerShowing || !mounted) return;
    _offerShowing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final update = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => _UpdateOfferSheet(release: release),
      );
      _offerShowing = false;
      if (update == true) {
        await openReleaseDownload(release);
      } else {
        await _service.remindLater(release.versionCode);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: const Center(
          child: CircularProgressIndicator(color: WebsColors.primaryGreen),
        ),
      );
    }

    final release = _requiredRelease;
    if (release != null) {
      return UpdateRequiredScreen(release: release);
    }

    return widget.child;
  }
}

class _UpdateOfferSheet extends StatelessWidget {
  final AppReleaseInfo release;

  const _UpdateOfferSheet({required this.release});

  @override
  Widget build(BuildContext context) {
    final notes = release.releaseNotes?.trim() ?? '';
    final size = downloadSizeText(release);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.system_update_alt,
                  color: WebsColors.primaryGreen,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tr('Webs {versionName} is available', {'versionName': release.versionName}),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: WebsColors.textDark(context),
                    ),
                  ),
                ),
              ],
            ),
            if (size.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                size,
                style: TextStyle(color: WebsColors.textLight(context)),
              ),
            ],
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                notes,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: WebsColors.textDark(context),
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: Text(tr('Later')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => Navigator.of(context).pop(true),
                    icon: const Icon(Icons.download),
                    label: Text(tr('Update now')),
                    style: FilledButton.styleFrom(
                      backgroundColor: WebsColors.primaryGreen,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              tr('Use Wi-Fi to save mobile data. You will not lose any messages.'),
              style: TextStyle(
                fontSize: 12,
                color: WebsColors.textLight(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
