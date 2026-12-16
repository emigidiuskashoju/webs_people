import 'package:webs_people/core/i18n/tr.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' show FlutterContacts;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/errors/api_exception.dart';
import '../../core/network/api_endpoints.dart';
import '../../core/storage/auth_storage.dart';
import '../../core/storage/saved_account_storage.dart';
import '../../core/theme/webs_colors.dart';
import '../../core/widgets/cached_avatar.dart';
import '../../core/widgets/webs_background.dart';
import '../auth/services/auth_service.dart';
import '../main/main_navigation_screen.dart';
import '../map/services/location_request_service.dart';
import '../presence/models/user_presence.dart';
import '../presence/services/presence_service.dart';
import 'chat_screen.dart';
import 'contact_profile_screen.dart';
import 'data/chat_database.dart';
import 'data/chat_repository.dart';
import 'models/phone_contact.dart';
import 'models/preloaded_chats_data.dart';
import 'services/contact_match_service.dart';
import 'services/contact_preloader.dart';
import 'services/outbox_service.dart';
import 'services/phone_contacts_service.dart';
import 'services/unknown_sender_service.dart';

class ChatsScreen extends StatefulWidget {
  final PreloadedChatsData? preloaded;

  const ChatsScreen({
    super.key,
    this.preloaded,
  });

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> with WidgetsBindingObserver {
  final PhoneContactsService _contactsService = PhoneContactsService();
  final ContactMatchService _matchService = ContactMatchService();
  final AuthService _authService = AuthService();
  final SavedAccountStorage _savedAccountStorage = SavedAccountStorage();
  final AuthStorage _authStorage = AuthStorage();
  final ChatRepository _chatRepository = ChatRepository();
  final LocationRequestService _locationRequestService = LocationRequestService();
  final PresenceService _presenceService = PresenceService();

  final ContactPreloader _preloader = ContactPreloader();
  bool _backgroundRefreshRunning = false;

  final TextEditingController _searchController = TextEditingController();

  int? _currentUserId;
  bool _isLoading = true;
  String? _errorMessage;

  List<PhoneContact> _allContacts = [];
  List<PhoneContact> _registeredContacts = [];
  List<PhoneContact> _inviteContacts = [];
  Map<String, ContactMatchUser> _matchedUsersByPhone = {};

  // People who chatted with you but are not in your phone contacts.
  // Kept apart from the contact lists above because those are
  // replaced every time contacts refresh. Keyed by a fake "phone"
  // ('webs-user:<id>') so the existing tile code can be reused.
  List<PhoneContact> _otherChatContacts = [];
  Map<String, ContactMatchUser> _otherChatUsers = {};

  /// Name each of those people typed when they registered on Webs.
  /// Shown as "~ Name" under their number (like WhatsApp), never as
  /// the title, because you haven't saved them yourself.
  Map<String, String> _otherChatRegisteredNames = {};

  Map<String, ConversationSummary> _summaries = {};
  Map<int, UserPresence> _presences = {};

  Set<int> _pendingLocationUserIds = <int>{};

  Map<String, dynamic>? _announcement;
  bool _hasSeenAnnouncement = true; // Default to true (no unread badge)

  Timer? _presencePollTimer;

  String _searchQuery = '';

  // ------------------------------------------------------------
  // Automatic contact refresh (WhatsApp-style)
  // ------------------------------------------------------------
  // The list reloads by itself when:
  //   - a contact is added/edited in the phone book (while the
  //     app is running),
  //   - you come back to the app, or open this screen,
  //   - someone in the list changes their name or photo
  //     (detected through the presence poll).
  // A reload reads the phone book and asks the server who is on
  // Webs, so new users and new photos appear without pulling down.

  /// Don't auto-reload more often than this when reopening the
  /// app / screen.
  static const Duration _autoRefreshMinGap = Duration(minutes: 2);

  StreamSubscription<void>? _phoneBookSubscription;
  Timer? _autoRefreshDebounce;
  DateTime? _lastAutoRefreshAt;

  /// Last seen profile fingerprint per user (from presence).
  final Map<int, String> _profileRevs = {};

  @override
  void initState() {
    super.initState();

    _searchController.addListener(_onSearchChanged);

    WidgetsBinding.instance.addObserver(this);
    _listenToPhoneBook();

    _loadPresences();
    _presencePollTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _loadPresences(),
    );

    _fetchAnnouncement();

    final preloaded = widget.preloaded;

    if (preloaded != null) {
      _currentUserId = preloaded.currentUserId;
      _allContacts = preloaded.allContacts;
      _registeredContacts = preloaded.registeredContacts;
      _inviteContacts = preloaded.inviteContacts;
      _matchedUsersByPhone = preloaded.matchedUsersByPhone;
      _pendingLocationUserIds = preloaded.pendingLocationRequestUserIds;
      _errorMessage = preloaded.errorMessage;
      _isLoading = false;

      _loadSummariesAndPending();

      // The list above came from the saved copy. If that copy is
      // older than 2 minutes, re-read the phone book a few seconds
      // AFTER the screen is showing, so opening the app stays fast.
      _refreshInBackgroundIfStale();

      return;
    }

    _loadContacts();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _phoneBookSubscription?.cancel();
    _autoRefreshDebounce?.cancel();
    _presencePollTimer?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  // ============================================================
  // ANNOUNCEMENT FETCH (With Memory)
  // ============================================================

  Future<void> _fetchAnnouncement() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Get the last seen ID. Default to 0 if never seen one.
      final lastSeenId = prefs.getInt('last_seen_announcement_id') ?? 0;

      final response = await http.get(
        Uri.parse('${ApiEndpoints.baseUrl}${ApiEndpoints.announcementsLatest}'),
      ).timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['status'] == 'success') {
          if (!mounted) return;
          final ann = data['data'];
          final serverId = ann['id'] ?? 0;

          setState(() {
            _announcement = ann;
            // If server ID is higher than our saved ID, it's new/unread!
            _hasSeenAnnouncement = serverId <= lastSeenId;
          });
          return;
        }
      }
    } catch (_) {}
  }

  Future<void> _openAnnouncement() async {
    if (_announcement == null) return;
    
    setState(() => _hasSeenAnnouncement = true);

    // Save the ID so we remember they saw it
    final prefs = await SharedPreferences.getInstance();
    final serverId = _announcement!['id'] ?? 0;
    await prefs.setInt('last_seen_announcement_id', serverId);

    final title = _announcement!['title'] ?? tr('Webs Update');
    final body = _announcement!['body'] ?? '';
    final imageUrl = _announcement!['image_url'];

    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                const Icon(Icons.verified, color: Color(0xFF25D366), size: 20),
                const SizedBox(width: 8),
                Text('Webs'),
              ],
            ),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (imageUrl != null && imageUrl.isNotEmpty) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(imageUrl, width: double.infinity, fit: BoxFit.cover),
                  ),
                  const SizedBox(height: 20),
                ],
                Text(title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                Text(body, style: const TextStyle(fontSize: 16, height: 1.5)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ============================================================
  // PRESENCE & SEARCH & LOADING
  // ============================================================

  void _onSearchChanged() {
    final query = _searchController.text.trim().toLowerCase();
    if (query == _searchQuery) return;
    setState(() {
      _searchQuery = query;
    });
  }

  Future<void> _loadPresences() async {
    final currentUserId = _currentUserId;
    if (currentUserId == null) return;

    final ids = <int>{};
    for (final contact in _chatContacts) {
      final user = _userFor(contact);
      if (user != null && user.id != currentUserId) {
        ids.add(user.id);
      }
    }

    if (ids.isEmpty) {
      if (!mounted) return;
      if (_presences.isEmpty) return;
      setState(() => _presences = {});
      return;
    }

    try {
      final presences = await _presenceService.getForUsers(ids);
      if (!mounted) return;
      setState(() => _presences = presences);
      _checkProfileChanges(presences);
    } catch (_) {}
  }

  List<PhoneContact> _applySearch(List<PhoneContact> input) {
    if (_searchQuery.isEmpty) return input;

    return input.where((contact) {
      final name = contact.name.toLowerCase();
      // Rows for people not in your contacts use a placeholder key
      // instead of a number; search their real number instead.
      final phone = (_isOtherChat(contact)
              ? (_userFor(contact)?.phoneNumber ?? '')
              : contact.phoneNumber)
          .toLowerCase();

      final digitsQuery = _searchQuery.replaceAll(RegExp(r'\D'), '');
      final digitsPhone = phone.replaceAll(RegExp(r'\D'), '');

      final registeredName =
          (_otherChatRegisteredNames[contact.phoneNumber] ?? '').toLowerCase();
      final matchesName = name.contains(_searchQuery) ||
          (registeredName.isNotEmpty && registeredName.contains(_searchQuery));
      final matchesPhone = digitsQuery.isNotEmpty
          ? digitsPhone.contains(digitsQuery)
          : phone.contains(_searchQuery);

      return matchesName || matchesPhone;
    }).toList();
  }

  Future<void> _loadSummariesAndPending() async {
    final currentUserId = _currentUserId;
    if (currentUserId == null) return;

    // Keep the offline outbox running for this user.
    OutboxService.instance.start(currentUserId);

    try {
      await _chatRepository.receivePendingMessages(currentUserId: currentUserId);
    } catch (_) {}

    try {
      await _chatRepository.flushNotificationReplies(currentUserId);
    } catch (_) {}

    await _refreshPendingLocationRequests(silent: true);

    try {
      final summaries = await _chatRepository.getConversationSummaries(currentUserId: currentUserId);
      if (!mounted) return;
      setState(() {
        _summaries = summaries;
        _registeredContacts = _sortRegistered(_registeredContacts);
      });
      await _loadOtherChats(currentUserId);
    } catch (_) {}
  }

  // ============================================================
  // CHATS WITH PEOPLE NOT IN YOUR CONTACTS
  // ============================================================

  static const String _otherChatKeyPrefix = 'webs-user:';

  /// User behind a list row: a phone contact, or someone who
  /// messaged you without being in your contacts.
  ContactMatchUser? _userFor(PhoneContact contact) =>
      _matchedUsersByPhone[contact.phoneNumber] ??
      _otherChatUsers[contact.phoneNumber];

  bool _isOtherChat(PhoneContact contact) =>
      contact.phoneNumber.startsWith(_otherChatKeyPrefix);

  /// Everyone shown in the "Webs" section: contacts on Webs plus
  /// people who chatted with you, newest conversation first.
  List<PhoneContact> get _chatContacts {
    if (_otherChatContacts.isEmpty) return _registeredContacts;

    // If you just saved one of these people as a contact, the
    // contact row wins until the next reload drops the extra row.
    final knownIds = _matchedUsersByPhone.values.map((u) => u.id).toSet();
    final others = _otherChatContacts
        .where((c) => !knownIds.contains(_otherChatUsers[c.phoneNumber]?.id))
        .toList();

    return _sortRegistered([..._registeredContacts, ...others]);
  }

  /// Finds conversations whose other person is not one of your
  /// phone contacts, and adds them to the list so their messages
  /// can be opened.
  Future<void> _loadOtherChats(int currentUserId) async {
    final knownIds = _matchedUsersByPhone.values.map((u) => u.id).toSet();

    final otherIds = <int>{};
    for (final conversationId in _summaries.keys) {
      final parts = conversationId.split('_');
      if (parts.length != 2) continue;
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      if (a == null || b == null) continue;
      final other = a == currentUserId ? b : a;
      if (other == currentUserId || knownIds.contains(other)) continue;
      otherIds.add(other);
    }

    if (otherIds.isEmpty) {
      if (_otherChatContacts.isNotEmpty && mounted) {
        setState(() {
          _otherChatContacts = [];
          _otherChatUsers = {};
        });
      }
      return;
    }

    final resolved = await UnknownSenderService.instance.resolve(otherIds);
    if (!mounted) return;

    final users = <String, ContactMatchUser>{};
    final contacts = <PhoneContact>[];
    final registeredNames = <String, String>{};

    for (final id in otherIds) {
      final key = '$_otherChatKeyPrefix$id';
      final found = resolved[id];
      final name = found?.name.trim() ?? '';
      final phone = found?.phoneNumber.trim() ?? '';
      // Not a saved contact: the title is their phone number, like
      // WhatsApp. Even if the lookup failed (offline), still show the
      // chat so the messages can be read.
      final displayName = phone.isNotEmpty
          ? phone
          : (name.isNotEmpty ? name : tr('Webs user'));
      if (name.isNotEmpty) registeredNames[key] = name;

      users[key] = ContactMatchUser(
        id: id,
        name: displayName,
        phoneNumber: phone,
        profilePhotoUrl: found?.profilePhotoUrl,
      );
      contacts.add(PhoneContact(name: displayName, phoneNumber: key));
    }

    setState(() {
      _otherChatUsers = users;
      _otherChatContacts = contacts;
      _otherChatRegisteredNames = registeredNames;
    });
    unawaited(_loadPresences());
  }

  Future<void> _refreshPendingLocationRequests({bool silent = false}) async {
    try {
      final requests = await _locationRequestService.getPendingRequests();
      final ids = requests.map((request) => request.requesterId).toSet();
      if (!mounted) return;
      setState(() {
        _pendingLocationUserIds = ids;
      });
    } catch (_) {
      if (silent) return;
    }
  }

  List<PhoneContact> _sortRegistered(List<PhoneContact> input) {
    final currentUserId = _currentUserId;
    if (currentUserId == null) return input;

    final copy = List<PhoneContact>.from(input);

    copy.sort((a, b) {
      final userA = _userFor(a);
      final userB = _userFor(b);

      DateTime? lastA;
      DateTime? lastB;

      if (userA != null) {
        final convId = _chatRepository.createConversationId(currentUserId, userA.id);
        lastA = _summaries[convId]?.lastMessageAt;
      }
      if (userB != null) {
        final convId = _chatRepository.createConversationId(currentUserId, userB.id);
        lastB = _summaries[convId]?.lastMessageAt;
      }

      if (lastA != null && lastB == null) return -1;
      if (lastA == null && lastB != null) return 1;

      if (lastA != null && lastB != null) {
        final byTime = lastB.compareTo(lastA);
        if (byTime != 0) return byTime;
      }

      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    return copy;
  }

  Future<int> _ensureCurrentUserId() async {
    final cached = _currentUserId;
    if (cached != null) return cached;

    final currentUser = await _authService.me();
    final id = currentUser['id'];

    if (id is! int) {
      throw ApiException(tr('Invalid current user data.'));
    }

    _currentUserId = id;
    return id;
  }

  Future<void> _loadContacts() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      await _ensureCurrentUserId();
      final currentUserId = _currentUserId!;

      final cached = await _preloader.loadFromCacheOnly();
      if (mounted && cached.allContacts.isNotEmpty) {
        setState(() {
          _currentUserId = cached.currentUserId == 0 ? currentUserId : cached.currentUserId;
          _allContacts = cached.allContacts;
          _registeredContacts = cached.registeredContacts;
          _inviteContacts = cached.inviteContacts;
          _matchedUsersByPhone = cached.matchedUsersByPhone;
          _pendingLocationUserIds = cached.pendingLocationRequestUserIds;
          _isLoading = false;
        });
      }

      if (cached.allContacts.isEmpty) {
        // First run: nothing saved yet, so we have to wait for the
        // phone book once.
        await _runBackgroundRefresh(silent: false);
      } else {
        if (mounted) setState(() => _isLoading = false);
        // Show last messages and unread counts straight away...
        if (mounted) await _loadSummariesAndPending();
        // ...and re-read the phone book afterwards, in the background.
        _refreshInBackgroundIfStale();
        return;
      }

      if (mounted) {
        await _loadSummariesAndPending();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<void> _runBackgroundRefresh({bool silent = true}) async {
    if (_backgroundRefreshRunning) return;
    _backgroundRefreshRunning = true;

    try {
      final fresh = await _preloader.refresh();
      if (!mounted) return;

      // An automatic refresh that failed (e.g. no internet) keeps
      // the list you already see instead of replacing it with an
      // empty one and an error.
      if (silent && fresh.errorMessage != null && _allContacts.isNotEmpty) {
        return;
      }

      setState(() {
        if (fresh.currentUserId != 0) _currentUserId = fresh.currentUserId;
        _allContacts = fresh.allContacts;
        _registeredContacts = fresh.registeredContacts;
        _inviteContacts = fresh.inviteContacts;
        _matchedUsersByPhone = fresh.matchedUsersByPhone;
        _pendingLocationUserIds = fresh.pendingLocationRequestUserIds;
        _errorMessage = fresh.errorMessage;
        _isLoading = false;
      });

      if (mounted) {
        await _loadSummariesAndPending();
      }
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _errorMessage = e.toString();
          _isLoading = false;
        });
      }
    } finally {
      _backgroundRefreshRunning = false;
    }
  }

  // ============================================================
  // AUTOMATIC REFRESH
  // ============================================================

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Contacts may have been added, or friends may have joined
      // Webs, while the app was in the background.
      _scheduleAutoRefresh(respectMinGap: true);
    }
  }

  /// After the chats screen is shown, quietly re-read contacts if the
  /// saved copy is more than a few seconds old. This is what makes a
  /// contact's new profile photo appear on reopening without a manual
  /// pull-to-refresh. It runs in the background, so opening stays fast.
  static const Duration _openRefreshMaxAge = Duration(seconds: 20);

  Future<void> _refreshInBackgroundIfStale() async {
    try {
      final stale = await _preloader.isCacheStale(maxAge: _openRefreshMaxAge);
      if (stale) _scheduleAutoRefresh(respectMinGap: false);
    } catch (_) {}
  }

  void _listenToPhoneBook() {
    try {
      _phoneBookSubscription = FlutterContacts.onDatabaseChange.listen(
        (_) => _scheduleAutoRefresh(respectMinGap: false),
        onError: (_) {},
      );
    } catch (_) {
      // Listening isn't available (e.g. no permission yet); the
      // resume / open refresh still covers it.
    }
  }

  void _checkProfileChanges(Map<int, UserPresence> presences) {
    var changed = false;
    presences.forEach((userId, presence) {
      final rev = presence.profileRev;
      if (rev == null) return;
      final previous = _profileRevs[userId];
      if (previous != null && previous != rev) {
        changed = true;
        // Not in your contacts: their saved name/photo is old now.
        if (_otherChatUsers.values.any((u) => u.id == userId)) {
          unawaited(UnknownSenderService.instance.forget(userId));
        }
      }
      _profileRevs[userId] = rev;
    });
    if (changed) _scheduleAutoRefresh(respectMinGap: false);
  }

  /// Runs one silent refresh shortly after the last trigger, so a
  /// burst of events (e.g. syncing 50 contacts) causes one reload.
  void _scheduleAutoRefresh({required bool respectMinGap}) {
    if (respectMinGap) {
      final last = _lastAutoRefreshAt;
      if (last != null &&
          DateTime.now().difference(last) < _autoRefreshMinGap) {
        return;
      }
    }

    _autoRefreshDebounce?.cancel();
    // Wait a moment: the screen draws first, and a burst of events
    // (e.g. 50 contacts syncing) becomes a single reload.
    _autoRefreshDebounce = Timer(const Duration(seconds: 3), () async {
      if (!mounted || _backgroundRefreshRunning) return;
      _lastAutoRefreshAt = DateTime.now();
      await _runBackgroundRefresh(silent: true);
      await _loadPresences();
    });
  }

  Future<void> _forceRefresh() async {
    if (_backgroundRefreshRunning) return;
    await _runBackgroundRefresh(silent: false);
    await _loadPresences();
    await _fetchAnnouncement();
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            Icon(Icons.hub),
            SizedBox(width: 10),
            Text('Webs'),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _showAccountSwitcher,
            tooltip: tr('Switch account'),
            icon: const Icon(Icons.swap_horiz),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: RepaintBoundary(
        child: WebsBackground(
          child: _buildBody(),
        ),
      ),
    );
  }

  // ============================================================
  // ACCOUNT SWITCHER
  // ============================================================

  Future<void> _showAccountSwitcher() async {
    final accounts = await _savedAccountStorage.getAccounts();
    if (!mounted) return;

    final currentToken = await _authStorage.getToken();
    if (!mounted) return;

    if (accounts.isEmpty) {
      _showMessage(tr('No other saved accounts are available.'));
      return;
    }

    final working = List<SavedAccount>.from(accounts);

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: WebsColors.surface(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('Switch account'),
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: WebsColors.textDark(context)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tr('Choose a saved Webs account, or remove one.'),
                      style: TextStyle(color: WebsColors.textLight(context)),
                    ),
                    const SizedBox(height: 16),
                    ...working.map((account) {
                      final isCurrent = account.token == currentToken;
                      final displayName = account.name.trim().isNotEmpty ? account.name.trim() : tr('Webs user');

                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          backgroundColor: WebsColors.softGreen(context),
                          child: Text(
                            displayName.isNotEmpty ? displayName[0].toUpperCase() : '?',
                            style: const TextStyle(color: WebsColors.primaryGreen, fontWeight: FontWeight.bold),
                          ),
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                displayName,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w600, color: WebsColors.textDark(context)),
                              ),
                            ),
                            if (isCurrent) ...[
                              const SizedBox(width: 8),
                              const Icon(Icons.check_circle, color: WebsColors.primaryGreen, size: 18),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          account.email.trim().isNotEmpty ? account.email : account.phoneNumber,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: WebsColors.textLight(context)),
                        ),
                        trailing: IconButton(
                          tooltip: tr('Remove account'),
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          onPressed: () async {
                            final removed = await _confirmRemoveAccount(account, isCurrent);
                            if (removed) {
                              setSheetState(() => working.removeWhere((a) => a.userId == account.userId));
                            }
                          },
                        ),
                        onTap: isCurrent
                            ? null
                            : () async {
                                Navigator.of(context).pop();
                                await _switchAccount(account);
                              },
                      );
                    }),
                    if (working.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          tr('No saved accounts.'),
                          style: TextStyle(color: WebsColors.textLight(context)),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Confirms and removes a saved account from this phone.
  ///
  /// Returns true if it was removed. Removing the account you are
  /// currently signed in to also signs you out.
  Future<bool> _confirmRemoveAccount(SavedAccount account, bool isCurrent) async {
    final name = account.name.trim().isNotEmpty ? account.name.trim() : 'this account';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Remove account?')),
        content: Text(
          isCurrent
              ? tr('Remove {name} from this phone? You are signed in to it, so you will be signed out. Your chats on this phone will be kept, but you will need to sign in again to use this account.', {'name': name})
              : tr('Remove {name} from this phone? You can add it again later by signing in.', {'name': name}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: Text(tr('Remove')),
          ),
        ],
      ),
    );

    if (confirmed != true) return false;

    await _savedAccountStorage.removeAccount(account.userId);

    if (isCurrent) {
      // Signing out of the active account: clear the token and go to
      // the registration/login screen.
      await _authStorage.clearToken();
      if (!mounted) return true;
      Navigator.of(context).pop(); // close the sheet
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const MainNavigationScreen()),
        (route) => false,
      );
    } else if (mounted) {
      _showMessage(tr('Account removed from this phone.'));
    }
    return true;
  }

  Future<void> _switchAccount(SavedAccount account) async {
    try {
      await _authService.switchAccount(account.token);
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const MainNavigationScreen()),
        (route) => false,
      );
    } catch (e) {
      if (!mounted) return;
      _showMessage(tr('Could not switch account.'));
    }
  }

  // ============================================================
  // BODY
  // ============================================================

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: WebsColors.primaryGreen));
    }

    if (_errorMessage != null) {
      return _buildErrorState();
    }

    if (_allContacts.isEmpty && _otherChatContacts.isEmpty) {
      return _buildEmptyContactsState();
    }

    final filteredRegistered = _applySearch(_chatContacts);
    final filteredInvites = _applySearch(_inviteContacts);

    final items = <_ChatListItem>[
      const _ChatListItem.header(),
      if (_announcement != null && _searchQuery.isEmpty) ...[
        _ChatListItem.announcement(_announcement!),
        const _ChatListItem.spacer(16),
      ],
      _ChatListItem.sectionTitle(title: 'Webs'),
      if (filteredRegistered.isEmpty)
        _ChatListItem.sectionEmpty(
          icon: _searchQuery.isEmpty ? Icons.people_outline : Icons.search_off,
          text: _searchQuery.isEmpty
              ? tr('None of your phone contacts are using Webs yet.')
              : tr('No registered contacts match "{query}".', {'query': _searchQuery}),
        )
      else
        ...filteredRegistered.map((contact) => _ChatListItem.registered(contact)),
      const _ChatListItem.spacer(28),
      const _ChatListItem.divider(),
      const _ChatListItem.spacer(24),
      _ChatListItem.sectionTitle(title: tr('Invite to Webs')),
      _ChatListItem.sectionSubtitle(text: tr('Contacts who are not registered with Webs.')),
      if (filteredInvites.isEmpty)
        _ChatListItem.sectionEmpty(
          icon: _searchQuery.isEmpty ? Icons.check_circle_outline : Icons.search_off,
          text: _searchQuery.isEmpty
              ? tr('All contacts with phone numbers are already using Webs.')
              : tr('No unregistered contacts match "{query}".', {'query': _searchQuery}),
        )
      else
        ...filteredInvites.map((contact) => _ChatListItem.invite(contact)),
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: TextField(
            controller: _searchController,
            textInputAction: TextInputAction.search,
            style: TextStyle(color: WebsColors.textDark(context)),
            decoration: InputDecoration(
              hintText: tr('Search by name or phone number'),
              hintStyle: TextStyle(color: WebsColors.textLight(context)),
              prefixIcon: const Icon(Icons.search, color: WebsColors.primaryGreen),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('Clear'),
                      icon: Icon(Icons.close, color: WebsColors.textLight(context)),
                      onPressed: () => _searchController.clear(),
                    ),
              filled: true,
              fillColor: WebsColors.softGreen(context),
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: const BorderSide(color: WebsColors.primaryGreen, width: 2),
              ),
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            color: WebsColors.primaryGreen,
            onRefresh: _forceRefresh,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];

                switch (item.kind) {
                  case _ChatListItemKind.header:
                    return RepaintBoundary(child: _buildHeader());
                  case _ChatListItemKind.announcement:
                    return RepaintBoundary(child: _buildAnnouncementTile());
                  case _ChatListItemKind.sectionTitle:
                    return RepaintBoundary(child: _buildSectionTitle(item.title ?? ''));
                  case _ChatListItemKind.sectionSubtitle:
                    return RepaintBoundary(child: _buildSectionSubtitle(item.text ?? ''));
                  case _ChatListItemKind.sectionEmpty:
                    return RepaintBoundary(
                      child: _buildSectionEmpty(icon: item.icon ?? Icons.info_outline, text: item.text ?? ''),
                    );
                  case _ChatListItemKind.registered:
                    final contact = item.contact!;
                    final user = _userFor(contact);
                    if (user == null) return const SizedBox.shrink();
                    return RepaintBoundary(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _buildRegisteredUserTile(contact, user),
                      ),
                    );
                  case _ChatListItemKind.invite:
                    final contact = item.contact!;
                    return RepaintBoundary(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _buildInviteUserTile(contact),
                      ),
                    );
                  case _ChatListItemKind.divider:
                    return RepaintBoundary(
                      child: Divider(color: WebsColors.border(context), thickness: 2),
                    );
                  case _ChatListItemKind.spacer:
                    return SizedBox(height: item.height ?? 0);
                }
              },
            ),
          ),
        ),
      ],
    );
  }

  // ============================================================
  // ANNOUNCEMENT TILE (WhatsApp Style)
  // ============================================================

  Widget _buildAnnouncementTile() {
    if (_announcement == null) return const SizedBox.shrink();

    final title = _announcement!['title'] ?? tr('Webs Update');
    final body = _announcement!['body'] ?? '';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: WebsColors.border(context), width: 1.5),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: _openAnnouncement,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: const BoxDecoration(
                    color: Color(0xFF25D366), // WhatsApp Green
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.campaign, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            tr('Webs Updates'),
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: WebsColors.textDark(context),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.verified, color: Color(0xFF25D366), size: 16),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        body,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: WebsColors.textLight(context)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _hasSeenAnnouncement
                    ? Text(tr('Just now'), style: TextStyle(fontSize: 12, color: WebsColors.textLight(context)))
                    : Container(
                        constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: const BoxDecoration(
                          color: Color(0xFF25D366),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          '1',
                          style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ============================================================
  // HELPER WIDGETS
  // ============================================================

  Widget _buildHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Chats'), style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: WebsColors.textDark(context))),
        const SizedBox(height: 6),
        Text(tr('People from your phone contacts who use Webs.'), style: TextStyle(fontSize: 14, color: WebsColors.textLight(context))),
      ],
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(title, style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: WebsColors.textDark(context)));
  }

  Widget _buildSectionSubtitle(String text) {
    return Text(text, style: TextStyle(fontSize: 14, color: WebsColors.textLight(context)));
  }

  Widget _buildRegisteredAvatar(PhoneContact contact, ContactMatchUser user) {
    // For people not in your contacts the title is a number, which
    // would give "+" as the initial; use their registered name.
    final registered = _otherChatRegisteredNames[contact.phoneNumber] ?? '';
    final displayName = registered.isNotEmpty
        ? registered
        : (user.name.trim().isNotEmpty ? user.name.trim() : contact.name.trim());
    return CachedAvatar(photoUrl: user.profilePhotoUrl, fallbackInitial: displayName.isNotEmpty ? displayName : '?', radius: 28);
  }

  Widget _buildAvatarWithPresence(PhoneContact contact, ContactMatchUser user) {
    final isOnline = _presences[user.id]?.online == true;
    return Stack(
      children: [
        _buildRegisteredAvatar(contact, user),
        if (isOnline)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: const Color(0xFF25D366),
                shape: BoxShape.circle,
                border: Border.all(color: WebsColors.surface(context), width: 2),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRegisteredUserTile(PhoneContact contact, ContactMatchUser user) {
    final currentUserId = _currentUserId;
    final displayName = user.name.trim().isNotEmpty ? user.name.trim() : contact.name.trim();

    ConversationSummary? summary;
    if (currentUserId != null) {
      final conversationId = _chatRepository.createConversationId(currentUserId, user.id);
      summary = _summaries[conversationId];
    }

    final unreadCount = summary?.unreadCount ?? 0;
    final hasLocationRequest = _pendingLocationUserIds.contains(user.id);

    return Container(
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: WebsColors.border(context), width: 1.5),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => _openChat(user, contact),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // Tap the photo to see their profile (the rest opens the chat)
                GestureDetector(
                  onTap: () => _openProfile(user, contact),
                  child: _buildAvatarWithPresence(contact, user),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: WebsColors.textDark(context))),
                      if (_isOtherChat(contact))
                        Text(
                          _otherChatRegisteredNames[contact.phoneNumber] != null
                              ? '~ ${_otherChatRegisteredNames[contact.phoneNumber]} · Not in your contacts'
                              : tr('Not in your contacts'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: WebsColors.textLight(context)),
                        ),
                      const SizedBox(height: 4),
                      _buildPreviewLine(summary, user.id),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _buildTrailing(unreadCount: unreadCount, hasLocationRequest: hasLocationRequest),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewLine(ConversationSummary? summary, int otherUserId) {
    final light = WebsColors.textLight(context);
    final presence = _presences[otherUserId];
    final presenceLabel = presence?.statusLabel(isTypingHere: false);

    if (summary == null || summary.lastMessageText.trim().isEmpty) {
      if (presenceLabel != null && presenceLabel.isNotEmpty) {
        return Text(
          presenceLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontStyle: presence?.typing == true ? FontStyle.italic : FontStyle.normal,
            color: presence?.online == true ? WebsColors.primaryGreen : light,
          ),
        );
      }
      return Text('', style: TextStyle(fontSize: 13, color: light));
    }

    final prefix = summary.lastMessageIsMine ? tr('You: ') : '';
    final timeLabel = _formatRelativeTime(summary.lastMessageAt);

    return Row(
      children: [
        Expanded(
          child: Text(
            '$prefix${summary.lastMessageText}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: light),
          ),
        ),
        const SizedBox(width: 8),
        Text(timeLabel, style: TextStyle(fontSize: 12, color: light)),
      ],
    );
  }

  Widget _buildTrailing({required int unreadCount, required bool hasLocationRequest}) {
    if (unreadCount > 0 || hasLocationRequest) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasLocationRequest)
            Container(
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: const BoxDecoration(color: Color(0xFF25D366), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: const Text('R', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          if (hasLocationRequest && unreadCount > 0) const SizedBox(width: 6),
          if (unreadCount > 0)
            Container(
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: const BoxDecoration(color: Color(0xFF25D366), shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Text(
                unreadCount > 99 ? '99+' : '$unreadCount',
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: WebsColors.softGreen(context), shape: BoxShape.circle),
      child: const Icon(Icons.chevron_right, color: WebsColors.primaryGreen, size: 20),
    );
  }

  String _formatRelativeTime(DateTime time) {
    final local = time.toLocal();
    final now = DateTime.now();
    final diff = now.difference(local);

    if (diff.inSeconds < 60) return tr('Just now');
    if (diff.inMinutes < 60) return '${diff.inMinutes} min';
    if (diff.inHours < 24) return '${diff.inHours} hr';
    if (diff.inDays == 1) return tr('Yesterday');
    if (diff.inDays < 7) return '${diff.inDays} days';

    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    return '$day/$month';
  }

  Widget _buildInviteUserTile(PhoneContact contact) {
    return Container(
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: WebsColors.border(context), width: 1.5),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => _inviteContact(contact),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                _buildAvatar(contact.name, isInvite: true),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(contact.name, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: WebsColors.textDark(context))),
                      const SizedBox(height: 4),
                      Text(contact.phoneNumber, style: TextStyle(fontSize: 13, color: WebsColors.textLight(context))),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: WebsColors.softGreen(context), shape: BoxShape.circle),
                  child: const Icon(Icons.person_add_alt_1, color: WebsColors.primaryGreen, size: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAvatar(String name, {bool isInvite = false}) {
    final letter = name.isNotEmpty ? name[0].toUpperCase() : '?';

    return Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(
        color: isInvite ? WebsColors.textLight(context).withValues(alpha: 0.15) : WebsColors.softGreen(context),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.bold,
          color: isInvite ? WebsColors.textLight(context) : WebsColors.primaryGreen,
        ),
      ),
    );
  }

  Future<void> _openChat(ContactMatchUser user, PhoneContact contact) async {
    final currentUserId = _currentUserId;

    if (currentUserId == null) {
      _showMessage(tr('Your user information is not available. Please refresh and try again.'));
      return;
    }

    if (currentUserId == user.id) {
      _showMessage(tr('You cannot start a chat with yourself.'));
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          currentUserId: currentUserId,
          userId: user.id,
          name: user.name.trim().isNotEmpty ? user.name.trim() : contact.name,
          phoneNumber: user.phoneNumber,
          profilePhotoUrl: user.profilePhotoUrl,
          isSavedContact: !_isOtherChat(contact),
          registeredName: _otherChatRegisteredNames[contact.phoneNumber],
        ),
      ),
    );

    if (!mounted) return;
    await _loadSummariesAndPending();
  }

  void _openProfile(ContactMatchUser user, PhoneContact contact) {
    final currentUserId = _currentUserId;
    if (currentUserId == null || currentUserId == user.id) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (profileContext) => ContactProfileScreen(
          currentUserId: currentUserId,
          userId: user.id,
          name: user.name.trim().isNotEmpty ? user.name.trim() : contact.name,
          phoneNumber: user.phoneNumber,
          profilePhotoUrl: user.profilePhotoUrl,
          isSavedContact: !_isOtherChat(contact),
          registeredName: _otherChatRegisteredNames[contact.phoneNumber],
          onMessage: () {
            Navigator.of(profileContext).pop();
            _openChat(user, contact);
          },
        ),
      ),
    );
  }

  Future<void> _inviteContact(PhoneContact contact) async {
    // Sent in the language the user chose for Webs.
    final message = tr(
      'Hi {name}! I am using Webs, a free app for private messaging and live '
      'location sharing with friends and family. With Webs you can:\n'
      '- Chat privately with your contacts\n'
      '- Share your live location on the map\n'
      '- See which of your contacts are already on Webs\n'
      'Join me on Webs! Download it here: {link}',
      {'name': contact.name, 'link': 'https://webzapp.org/downloads/'},
    );

    // Encode manually so spaces become %20, not '+'
    final phone = contact.phoneNumber.replaceAll(RegExp(r'[^\d+]'), '');
    final smsUri = Uri.parse('sms:$phone?body=${Uri.encodeComponent(message)}');

    try {
      final launched = await launchUrl(smsUri, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        _showMessage(tr('Could not open the SMS application.'));
      }
    } catch (_) {
      if (mounted) {
        _showMessage(tr('Could not open the SMS application.'));
      }
    }
  }

  Widget _buildSectionEmpty({required IconData icon, required String text}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: WebsColors.border(context), width: 1.5),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: WebsColors.softGreen(context), shape: BoxShape.circle),
            child: Icon(icon, size: 42, color: WebsColors.primaryGreen),
          ),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: WebsColors.textLight(context), fontSize: 14, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: WebsColors.softGreen(context), shape: BoxShape.circle),
              child: const Icon(Icons.contacts_outlined, size: 56, color: WebsColors.primaryGreen),
            ),
            const SizedBox(height: 20),
            Text(
              tr('We could not load your contacts.'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: WebsColors.textDark(context)),
            ),
            const SizedBox(height: 8),
            Text(
              _errorMessage ?? tr('Please try again.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: WebsColors.textLight(context)),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _loadContacts,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Try again')),
              style: FilledButton.styleFrom(
                backgroundColor: WebsColors.primaryGreen,
                padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyContactsState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: WebsColors.softGreen(context), shape: BoxShape.circle),
              child: const Icon(Icons.contacts_outlined, size: 56, color: WebsColors.primaryGreen),
            ),
            const SizedBox(height: 20),
            Text(
              tr('No contacts found.'),
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: WebsColors.textDark(context)),
            ),
            const SizedBox(height: 8),
            Text(
              tr('Add phone numbers to your phone contacts and refresh Webs.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: WebsColors.textLight(context)),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _loadContacts,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Refresh contacts')),
              style: FilledButton.styleFrom(
                backgroundColor: WebsColors.primaryGreen,
                padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

// ================================================================
// FLAT LIST ITEM MODEL
// ================================================================

enum _ChatListItemKind {
  header,
  announcement,
  sectionTitle,
  sectionSubtitle,
  sectionEmpty,
  registered,
  invite,
  divider,
  spacer,
}

class _ChatListItem {
  final _ChatListItemKind kind;
  final PhoneContact? contact;
  final Map<String, dynamic>? announcement;
  final String? title;
  final String? text;
  final IconData? icon;
  final double? height;

  const _ChatListItem.header()
      : kind = _ChatListItemKind.header,
        contact = null,
        announcement = null,
        title = null,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.announcement(this.announcement)
      : kind = _ChatListItemKind.announcement,
        contact = null,
        title = null,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.sectionTitle({required String title})
      : kind = _ChatListItemKind.sectionTitle,
        contact = null,
        announcement = null,
        title = title,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.sectionSubtitle({required String text})
      : kind = _ChatListItemKind.sectionSubtitle,
        contact = null,
        announcement = null,
        title = null,
        text = text,
        icon = null,
        height = null;

  const _ChatListItem.sectionEmpty({required IconData icon, required String text})
      : kind = _ChatListItemKind.sectionEmpty,
        contact = null,
        announcement = null,
        title = null,
        text = text,
        icon = icon,
        height = null;

  const _ChatListItem.registered(this.contact)
      : kind = _ChatListItemKind.registered,
        announcement = null,
        title = null,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.invite(this.contact)
      : kind = _ChatListItemKind.invite,
        announcement = null,
        title = null,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.divider()
      : kind = _ChatListItemKind.divider,
        contact = null,
        announcement = null,
        title = null,
        text = null,
        icon = null,
        height = null;

  const _ChatListItem.spacer(this.height)
      : kind = _ChatListItemKind.spacer,
        contact = null,
        announcement = null,
        title = null,
        text = null,
        icon = null;
}