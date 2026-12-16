import 'package:webs_people/core/i18n/tr.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../../core/background/background_location_service.dart';
import '../../core/map/mapbox_tile_layer.dart';
import '../../core/map/map_style_preference.dart';
import '../../core/storage/auth_storage.dart';
import '../../core/theme/webs_colors.dart';
import '../auth/services/auth_service.dart';
import 'models/route_point.dart';
import 'models/location_request.dart';
import 'models/custom_route.dart';
import 'models/place.dart';
import 'services/location_request_service.dart';
import 'services/map_location_service.dart';
import 'services/custom_route_progress.dart';
import 'services/custom_route_service.dart';
import 'services/place_search_service.dart';
import 'services/place_routing_service.dart';
import 'widgets/destination_route_bar.dart';
import 'widgets/location_ticker.dart';
import 'widgets/map_style_sheet.dart';
import 'widgets/pair_marker.dart';
import 'widgets/place_search_card.dart';
import 'widgets/route_flow_dots.dart';
import 'widgets/person_pin.dart';
import 'services/route_follower.dart';

class MapScreen extends StatefulWidget {
  final int currentUserId;
  final int userId;
  final String name;
  final String? currentUserPhotoUrl;
  final String? otherUserPhotoUrl;

  const MapScreen({
    super.key,
    required this.currentUserId,
    required this.userId,
    required this.name,
    this.currentUserPhotoUrl,
    this.otherUserPhotoUrl,
  });

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
    static const String _bgApiBase = 'https://webzapp.org/api/v1';

  static const double _maxAcceptableAccuracyMeters = 100.0;

  // ------------------------------------------------------------
  // Marker geometry
  // ------------------------------------------------------------
  // Round pins (PersonPin): the CENTRE of the circle is the exact
  // position, so the route line runs into the middle of the pin from
  // any direction, at any zoom or map rotation. (The old teardrop's
  // tip could point away from the road.)
  static const Alignment _pinAlignment = Alignment.center;
  static const double _pinCircleDiameter = 40.0;
  static final double _pinBoxWidth = PersonPin.boxFor(_pinCircleDiameter);
  static final double _pinBoxHeight = _pinBoxWidth;

  // Pin colors
  static const Color _meRing = Color(0xFFD4AF37);
  static const Color _meFill = Color(0xFFFFF8E1);
  static const Color _otherRing = Color(0xFF25D366);
  static const Color _otherFill = Color(0xFFE8F5E9);
  static const Color _destRing = Color(0xFFF57C00);
  static const Color _destFill = Color(0xFFFFF3E0);

  // Accuracy circles bigger than this are hidden (they would cover
  // the whole map and say nothing useful).
  static const double _maxAccuracyCircleMeters = 150.0;

  // "Together" detection. Two phones side by side report positions a
  // few metres apart (each GPS fix has its own error), which looks
  // like two different places once you zoom in. If the people are
  // closer than this — the larger of the minimum and both accuracy
  // radii added up, capped at the maximum — show one shared pin.
  static const double _togetherMinMeters = 15.0;
  static const double _togetherMaxMeters = 40.0;
  static const double _pairAvatarSize = 40.0;

  // ------------------------------------------------------------
  // Direction-dot tuning
  // ------------------------------------------------------------
  // Two golden dots per the request. Bump to 3–5 later if you want
  // a denser trail without touching any other code.
  static const int _routeDotCount = 2;

  // How fast the dots slide on screen. Higher = more urgent.
  static const double _routeDotPixelsPerSecond = 70.0;

  final MapController _mapController = MapController();
  final MapLocationService _locationService = MapLocationService();
  final LocationRequestService _requestService = LocationRequestService();
  final CustomRouteService _customRouteService = CustomRouteService();
  final PlaceSearchService _placeSearchService = PlaceSearchService();
  final PlaceRoutingService _placeRoutingService = PlaceRoutingService();
  final TextEditingController _codeController = TextEditingController();

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  List<Place> _searchResults = <Place>[];
  bool _searchLoading = false;
  String? _searchError;

  Place? _activeDestination;
  List<LatLng> _destinationRouteGeometry = <LatLng>[];
  // Full road to the destination (what's drawn is the part still ahead).
  List<LatLng> _destinationRouteFull = <LatLng>[];
  double? _destinationTotalMeters;
  double? _destinationTotalSeconds;
  DateTime? _lastDestinationRouteAt;
  int _destOffRouteFixes = 0;
  // Up to two alternative routes, shown faintly behind the main one.
  List<List<LatLng>> _alternativeRoutes = <List<LatLng>>[];
  double? _destinationRemainingMeters;
  double? _destinationRemainingSeconds;
  LatLng? _lastRouteOrigin;

  /// True while a manual reroute (button tap) is in-flight.
  bool _destinationRerouting = false;

  Timer? _reverseGeocodeTimer;
  LocationTickerData _tickerData = const LocationTickerData();
  String? _lastTickerPlaceLabel;

  LocationTickerData _otherTickerData = const LocationTickerData();
  Timer? _otherReverseGeocodeTimer;
  String? _lastOtherTickerPlaceLabel;

  Timer? _otherLocationPollTimer;

  Timer? _freshnessTickTimer;

  StreamSubscription<Position>? _locationSubscription;
  LatLng? _currentLocation;
  LatLng? _otherLocation;

  /// True once we said "you are together"; reset when you
  /// move apart again, so the alert shows once per meeting.
  bool _arrivedShown = false;
  double? _otherAccuracy;
  DateTime? _otherLocationUpdatedAt;

  bool _requesting = false;
  bool _refreshingOther = false;
  String? _error;

  String? _currentUserPhotoUrl;
  String? _currentUserName;

  String? _dailyCode;
  DateTime? _dailyCodeExpiresAt;
  Timer? _dailyCodeTimer;
  bool _dailyCodeLoading = true;

  LocationRequest? _activeRequest;
  List<RoutePoint> _routePoints = [];
  // Route to the other person: the full road from the router, and the
  // part still to travel (between the two pins) that is drawn.
  List<LatLng> _routeFull = [];
  List<LatLng> _routeGeometry = [];
  DateTime? _lastOtherRouteAt;
  int _otherOffRouteFixes = 0;
  bool _otherRouteLoading = false;

  Timer? _customRouteTimer;
  CustomRoute? _customRoute;
  List<LatLng> _customRouteRemainingPoints = [];
  double? _customRouteRemainingDistance;
  bool _customRouteMode = false;
  bool _customRouteGenerating = false;

  MapStyleKind _mapStyle = MapStyleKind.satellite;

  static LatLng? _cachedLastPosition;

  @override
  void initState() {
    super.initState();
    _initialize();

    _customRouteTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadSharedCustomRoute(silent: true),
    );

    _reverseGeocodeTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshTickerPlaceLabel(),
    );

    _otherReverseGeocodeTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _refreshOtherTickerPlaceLabel(),
    );

    _otherLocationPollTimer = Timer.periodic(
      const Duration(seconds: 8),
      (_) => _pollOtherLocation(),
    );

    _freshnessTickTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (mounted) setState(() {});
      },
    );
  }

  @override
  void dispose() {
    _customRouteTimer?.cancel();
    _reverseGeocodeTimer?.cancel();
    _otherReverseGeocodeTimer?.cancel();
    _otherLocationPollTimer?.cancel();
    _freshnessTickTimer?.cancel();
    _locationSubscription?.cancel();
    _dailyCodeTimer?.cancel();
    _codeController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    _placeSearchService.dispose();
    _locationService.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    if (!mounted) return;

    setState(() {
      _currentLocation = _cachedLastPosition;
    });

    unawaited(_loadCurrentUserPhoto());
    unawaited(_loadMapStyle());

    unawaited(
      _loadCurrentLocation().catchError((e) {
        if (mounted) setState(() => _error = _cleanError(e));
      }),
    );

    unawaited(
      _loadDailyCode().catchError((e) {
        if (mounted) setState(() => _error = _cleanError(e));
      }),
    );

    unawaited(
      _loadConversationRequest().catchError((e) {
        if (mounted) setState(() => _error = _cleanError(e));
      }),
    );

    unawaited(
      _startTracking().catchError((e) {
        if (mounted) setState(() => _error = _cleanError(e));
      }),
    );
  }

  Future<void> _loadCurrentUserPhoto() async {
    try {
      final user = await AuthService().me();
      if (!mounted) return;
      setState(() {
        _currentUserPhotoUrl =
            user['profile_photo_url']?.toString();
        _currentUserName = user['name']?.toString();
      });
    } catch (_) {}
  }

  Future<void> _loadMapStyle() async {
    final kind = await MapStylePreference.load();
    if (!mounted) return;
    setState(() => _mapStyle = kind);
  }

  Future<void> _pickMapStyle() async {
    final picked = await MapStyleSheet.show(
      context,
      current: _mapStyle,
    );
    if (picked == null || !mounted) return;

    setState(() => _mapStyle = picked);
    await MapStylePreference.save(picked);
  }

  void _scheduleDailyCodeRefresh() {
    _dailyCodeTimer?.cancel();
    final expiresAt = _dailyCodeExpiresAt;
    if (expiresAt == null) return;
    final delay = expiresAt.difference(DateTime.now());
    if (delay.isNegative) {
      _loadDailyCode();
      return;
    }
    _dailyCodeTimer = Timer(delay + const Duration(seconds: 1), () async {
      await _loadDailyCode();
      if (mounted) _scheduleDailyCodeRefresh();
    });
  }

  String _cleanError(Object error) =>
      error.toString().replaceFirst('Exception: ', '');

  Future<void> _loadCurrentLocation() async {
    final position = await _locationService.getCurrentPosition();
    final location = LatLng(position.latitude, position.longitude);
    if (!mounted) return;

    _cachedLastPosition = location;
    setState(() => _currentLocation = location);
    _updateTickerFromPosition(position);

    if (position.accuracy <= _maxAcceptableAccuracyMeters) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _mapController.move(location, 16);
      });
    }

    _refreshTickerPlaceLabel();
  }

  Future<void> _startTracking() async {
    await _locationSubscription?.cancel();
    _locationSubscription =
        _locationService.startTracking().listen(_handleLocalPosition);
  }

  Future<void> _handleLocalPosition(Position position) async {
    final location = LatLng(position.latitude, position.longitude);
    if (!mounted) return;

    _cachedLastPosition = location;
    setState(() => _currentLocation = location);

    _updateTickerFromPosition(position);
    _updateCustomRouteProgress(location);
    _trimDestinationRoute(location, position.accuracy);
    _updateOtherRoute();

    final request = _activeRequest;
    if (request == null || !request.isAccepted) return;

    if (position.accuracy > _maxAcceptableAccuracyMeters) {
      debugPrint(
        'GPS: skipping upload — accuracy=${position.accuracy.toStringAsFixed(1)}m '
        '(limit ${_maxAcceptableAccuracyMeters}m)',
      );
      return;
    }

    try {
      await _requestService
          .updateLocation(
            requestId: request.id,
            latitude: position.latitude,
            longitude: position.longitude,
            accuracy: position.accuracy,
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  Future<void> _startBackgroundUploads({required int requestId}) async {
    try {
      final token = await AuthStorage().getToken();
      if (token == null || token.isEmpty) return;

      final currentPermission = await Geolocator.checkPermission();

      if (currentPermission == LocationPermission.whileInUse) {
        await Geolocator.requestPermission();
      }

      await BackgroundLocationService.instance.start(
        token: token,
        apiBase: _bgApiBase,
        requestId: requestId,
      );

      debugPrint('BG: background uploads started for request $requestId');
    } catch (e) {
      debugPrint('BG: failed to start: $e');
    }
  }

  void _updateTickerFromPosition(Position position) {
    setState(() {
      _tickerData = LocationTickerData(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracyMeters: position.accuracy,
        speedMetersPerSecond: position.speed,
        address: _lastTickerPlaceLabel,
      );
    });
  }

  Future<void> _refreshTickerPlaceLabel() async {
    final loc = _currentLocation;
    if (loc == null) return;

    final label = await _placeSearchService.reverseGeocode(
      latitude: loc.latitude,
      longitude: loc.longitude,
    );

    if (!mounted || label == null) return;

    setState(() {
      _lastTickerPlaceLabel = label;
      _tickerData = LocationTickerData(
        latitude: _tickerData.latitude,
        longitude: _tickerData.longitude,
        accuracyMeters: _tickerData.accuracyMeters,
        speedMetersPerSecond: _tickerData.speedMetersPerSecond,
        address: label,
      );
    });
  }

  void _updateOtherTicker() {
    final loc = _otherLocation;
    if (loc == null) {
      setState(() {
        _otherTickerData = const LocationTickerData();
        _lastOtherTickerPlaceLabel = null;
      });
      return;
    }

    setState(() {
      _otherTickerData = LocationTickerData(
        latitude: loc.latitude,
        longitude: loc.longitude,
        accuracyMeters: _otherAccuracy,
        speedMetersPerSecond: null,
        address: _lastOtherTickerPlaceLabel,
      );
    });

    if (_lastOtherTickerPlaceLabel == null) {
      _refreshOtherTickerPlaceLabel();
    }
  }

  Future<void> _refreshOtherTickerPlaceLabel() async {
    final loc = _otherLocation;
    if (loc == null) return;

    final label = await _placeSearchService.reverseGeocode(
      latitude: loc.latitude,
      longitude: loc.longitude,
    );

    if (!mounted || label == null) return;

    setState(() {
      _lastOtherTickerPlaceLabel = label;
      _otherTickerData = LocationTickerData(
        latitude: loc.latitude,
        longitude: loc.longitude,
        accuracyMeters: _otherAccuracy,
        speedMetersPerSecond: null,
        address: label,
      );
    });
  }

  Future<void> _pollOtherLocation() async {
    if (!mounted) return;

    final request = _activeRequest;
    if (request == null || !request.isAccepted) return;

    if (_refreshingOther) return;

    try {
      _refreshingOther = true;

      final location = await _requestService
          .getLocation(request.id)
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;

      if (location == null) return;

      final position = LatLng(location.latitude, location.longitude);

      setState(() {
        _otherLocation = position;
        _otherAccuracy = location.accuracy;
        _otherLocationUpdatedAt = location.updatedAt;
      });

      _updateOtherTicker();
      _updateCustomRouteProgress(_currentLocation);
      _checkArrived(position);
    } catch (_) {
    } finally {
      _refreshingOther = false;
    }
  }

  /// Shows "You have met" when the two people are within
  /// about 50 m of each other. Uses only positions we already
  /// have, so it costs no extra server calls.
  void _checkArrived(LatLng other) {
    final me = _currentLocation;
    if (me == null || !mounted) return;

    final meters = Geolocator.distanceBetween(
      me.latitude,
      me.longitude,
      other.latitude,
      other.longitude,
    );

    if (meters > 150) {
      _arrivedShown = false;
      return;
    }
    if (_arrivedShown || meters > 50) return;

    _arrivedShown = true;
    HapticFeedback.heavyImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: WebsColors.primaryGreen,
        duration: const Duration(seconds: 6),
        content: Text(
          tr('You have met! {name} is about {meters} m away.', {'name': widget.name, 'meters': meters.round()}),
        ),
      ),
    );
  }

  Duration? get _otherStaleness {
    final updated = _otherLocationUpdatedAt;
    if (updated == null) return null;
    return DateTime.now().difference(updated);
  }

  String _formatStaleness(Duration d) {
    if (d.inSeconds < 30) return tr('LIVE');
    if (d.inMinutes < 60) return '${d.inMinutes}m ago';
    if (d.inHours < 24) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  Color _stalenessColor(Duration? d) {
    if (d == null) return Colors.grey.shade700;
    if (d.inSeconds < 30) return const Color(0xFF25D366);
    if (d.inMinutes < 5) return Colors.orange.shade700;
    if (d.inHours < 1) return Colors.orange.shade800;
    if (d.inHours < 24) return Colors.red.shade700;
    return Colors.grey.shade700;
  }

  void _onSearchQueryChanged(String query) {
    _placeSearchService.searchDebounced(
      query: query,
      onResults: (results) {
        if (!mounted) return;
        setState(() {
          _searchResults = results;
          _searchLoading = false;
          _searchError = null;
        });
      },
      onError: (e) {
        if (!mounted) return;
        setState(() {
          _searchResults = <Place>[];
          _searchLoading = false;
          _searchError = _cleanError(e);
        });
      },
    );

    if (!mounted) return;
    setState(() {
      _searchLoading = query.trim().length >= 3;
      _searchError = null;
    });
  }

  Future<void> _selectPlace(Place place) async {
    _searchFocus.unfocus();
    setState(() {
      _activeDestination = place;
      _searchResults = <Place>[];
      _searchController.text = place.name;
    });
    await _buildDestinationRoute(force: true);
  }

  /// Builds (or rebuilds) the route from the current location to
  /// the active destination. Called:
  ///   - automatically after the user picks a destination
  ///   - manually by the "Reroute" button
  Future<void> _buildDestinationRoute({bool force = false, bool auto = false}) async {
    final destination = _activeDestination;
    final origin = _currentLocation;
    if (destination == null || origin == null) return;

    if (!force && _lastRouteOrigin != null) {
      final moved = const Distance().as(
        LengthUnit.Meter,
        _lastRouteOrigin!,
        origin,
      );
      if (moved < 25) return;
    }

    // When called as a manual reroute (force == true and we
    // already have a route), light up the button spinner so the
    // user gets immediate feedback.
    final isManualReroute = force && !auto && _destinationRouteGeometry.isNotEmpty;

    if (isManualReroute && mounted) {
      setState(() => _destinationRerouting = true);
    }

    try {
      final plan = await _placeRoutingService.fetchRoutes(
        from: origin,
        to: destination.position,
      );

      if (!mounted || plan == null) {
        if (mounted && isManualReroute) {
          setState(() => _destinationRerouting = false);
        }
        return;
      }

      setState(() {
        _destinationRouteFull = plan.main.geometry;
        _destinationRouteGeometry = plan.main.geometry;
        _alternativeRoutes = auto ? <List<LatLng>>[] : plan.alternatives;
        _destinationRemainingMeters = plan.main.distanceMeters;
        _destinationRemainingSeconds = plan.main.durationSeconds;
        _destinationTotalMeters = plan.main.distanceMeters;
        _destinationTotalSeconds = plan.main.durationSeconds;
        _lastRouteOrigin = origin;
        _lastDestinationRouteAt = DateTime.now();
        _destOffRouteFixes = 0;
        _destinationRerouting = false;
      });

      // Don't move the map when the route changed by itself on the way
      if (!auto && plan.main.geometry.length >= 2) {
        final bounds = LatLngBounds.fromPoints(plan.main.geometry);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(40, 100, 40, 260),
          ),
        );
      }
    } catch (_) {
      if (mounted) setState(() => _destinationRerouting = false);
    }
  }

  /// While going to a destination: only the road still ahead is drawn
  /// (it starts exactly at my pin), and a new road is fetched by itself
  /// when I take another way.
  void _trimDestinationRoute(LatLng currentPosition, [double? accuracy]) {
    if (_destinationRouteFull.length < 2 || _activeDestination == null) return;

    final mine = RouteFollower.snap(_destinationRouteFull, currentPosition)!;
    final offRoad = mine.offMeters > RouteFollower.offRouteLimit(accuracy);
    _destOffRouteFixes = offRoad ? _destOffRouteFixes + 1 : 0;

    if (_destOffRouteFixes >= 2 || mine.offMeters > 150) {
      final last = _lastDestinationRouteAt;
      if (!_destinationRerouting &&
          (last == null || DateTime.now().difference(last) >= const Duration(seconds: 15))) {
        _lastDestinationRouteAt = DateTime.now();
        _buildDestinationRoute(force: true, auto: true);
      }
      return;
    }
    if (offRoad) return;   // one odd GPS fix: wait for the next one

    final remaining = RouteFollower.between(_destinationRouteFull, mine);
    final remainingDistance = RouteFollower.lengthMeters(remaining);
    final total = _destinationTotalMeters ?? 0;
    final share = total > 0 ? (remainingDistance / total).clamp(0.0, 1.0) : 1.0;

    setState(() {
      _destinationRouteGeometry = remaining;
      _destinationRemainingMeters = remainingDistance;
      _destinationRemainingSeconds = (_destinationTotalSeconds ?? 0) * share;
      // Once the user is actually moving along the main route, drop
      // the faint alternatives so the map stays clean (like Google).
      if (mine.alongMeters > 30) _alternativeRoutes = <List<LatLng>>[];
    });
  }

  void _clearDestination() {
    _searchController.clear();
    setState(() {
      _activeDestination = null;
      _destinationRouteGeometry = <LatLng>[];
      _destinationRouteFull = <LatLng>[];
      _destinationTotalMeters = null;
      _destinationTotalSeconds = null;
      _alternativeRoutes = <List<LatLng>>[];
      _destinationRemainingMeters = null;
      _destinationRemainingSeconds = null;
      _lastRouteOrigin = null;
      _searchResults = <Place>[];
      _searchError = null;
      _searchLoading = false;
      _destinationRerouting = false;
    });
  }

  Future<void> _loadConversationRequest() async {
    try {
      final requests = await _requestService
          .getConversationRequests(widget.userId)
          .timeout(const Duration(seconds: 10));

      if (requests.isEmpty) {
        if (mounted) setState(() => _activeRequest = null);
        return;
      }

      final active = requests.firstWhere(
        (r) => r.isPending || r.isAccepted,
        orElse: () => requests.first,
      );

      if (!mounted) return;

      setState(() {
        _activeRequest = active;

        final other = active.otherLocation(widget.currentUserId);

        if (other != null) {
          _otherLocation = LatLng(other.latitude, other.longitude);
          _otherAccuracy = other.accuracy;
          _otherLocationUpdatedAt = other.updatedAt;
        }
      });

      _updateOtherTicker();

      if (active.isAccepted) {
        await _startBackgroundUploads(requestId: active.id);
        await _refreshOtherLocation();
        await _loadSharedCustomRoute();
      }
    } on TimeoutException {
      if (mounted) {
        setState(() => _error = tr('Request took too long. Retrying...'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = _cleanError(e));
      }
    }
  }

  Future<void> _loadDailyCode() async {
    if (mounted) setState(() => _dailyCodeLoading = true);
    try {
      final result = await _requestService
          .generateDailyCode()
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;
      setState(() {
        _dailyCode = result.code;
        _dailyCodeExpiresAt = result.expiresAt;
        _dailyCodeLoading = false;
        _error = null;
      });
      _scheduleDailyCodeRefresh();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _dailyCodeLoading = false;
        _error = _cleanError(e);
      });
    }
  }

  Future<void> _requestOtherPersonLocation() async {
    final code = _codeController.text.trim();
    if (code.length != 6) {
      _showMessage(tr('Enter the 6-digit location code.'));
      return;
    }
    if (_requesting) return;
    setState(() {
      _requesting = true;
      _error = null;
    });
    try {
      final request = await _requestService
          .requestLocation(code)
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;
      setState(() => _activeRequest = request);
      _codeController.clear();
      _showMessage(tr('Location request sent in Webs.'));
    } catch (e) {
      if (!mounted) return;
      _showMessage(_cleanError(e));
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  Future<void> _refreshOtherLocation() async {
    final request = _activeRequest;
    if (request == null || !request.isAccepted) return;

    try {
      final location = await _requestService
          .getLocation(request.id)
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;

      if (location == null) {
        setState(() {
          _otherLocation = null;
          _otherAccuracy = null;
          _otherLocationUpdatedAt = null;
        });
        _updateOtherTicker();
        return;
      }

      final position = LatLng(location.latitude, location.longitude);

      setState(() {
        _otherLocation = position;
        _otherAccuracy = location.accuracy;
        _otherLocationUpdatedAt = location.updatedAt;
      });

      _updateOtherTicker();
      _updateCustomRouteProgress(_currentLocation);

      // First time: fetch the road. After that, keep it in step:
      // the part already travelled disappears, and a new road is
      // fetched when one of us takes another way (_updateOtherRoute).
      if (_routeFull.isEmpty) {
        await _buildRouteToOtherPerson();
      } else {
        _updateOtherRoute();
      }
    } catch (_) {}
  }

  Future<void> _buildRouteToOtherPerson() async {
    final start = _currentLocation;
    final destination = _otherLocation;
    if (start == null || destination == null) return;

    setState(() => _otherRouteLoading = true);
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${start.longitude},${start.latitude};'
        '${destination.longitude},${destination.latitude}'
        '?overview=full&geometries=geojson',
      );
      final response =
          await http.get(url).timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) return;
      final data = jsonDecode(response.body);
      final routes = data['routes'];
      if (routes is! List || routes.isEmpty) return;
      final geometry = routes.first['geometry'];
      final coordinates = geometry['coordinates'];
      if (coordinates is! List) return;
      final points = coordinates
          .whereType<List>()
          .where((item) => item.length >= 2)
          .map((item) => LatLng(
                (item[1] as num).toDouble(),
                (item[0] as num).toDouble(),
              ))
          .toList();

      if (!mounted) return;
      _routeFull = points;
      _lastOtherRouteAt = DateTime.now();
      _otherOffRouteFixes = 0;
      setState(() => _routeGeometry = points);
      _updateOtherRoute();
    } catch (_) {
    } finally {
      if (mounted) setState(() => _otherRouteLoading = false);
    }
  }

  /// Keeps the road to the other person in step with both of you:
  ///  - only the part still to travel is drawn (from my pin to theirs);
  ///    the road already behind me disappears
  ///  - if I take another road (2 GPS fixes in a row away from it, or
  ///    far away at once), or they do, a new road is fetched
  ///  - once we meet, the line is gone
  void _updateOtherRoute() {
    final me = _currentLocation;
    final other = _otherLocation;
    final request = _activeRequest;
    if (me == null || other == null || request == null || !request.isAccepted) return;
    if (_routeFull.length < 2) return;

    final mine = RouteFollower.snap(_routeFull, me)!;
    final theirs = RouteFollower.snap(_routeFull, other)!;

    final iLeftTheRoad = mine.offMeters > RouteFollower.offRouteLimit(_tickerData.accuracyMeters);
    final theyLeftTheRoad = theirs.offMeters > RouteFollower.offRouteLimit(_otherAccuracy);
    _otherOffRouteFixes = iLeftTheRoad ? _otherOffRouteFixes + 1 : 0;

    if (_otherOffRouteFixes >= 2 || mine.offMeters > 150 || theyLeftTheRoad) {
      _rerouteToOtherPerson();
    }

    final left = RouteFollower.between(_routeFull, mine, theirs);
    if (!mounted) return;
    setState(() => _routeGeometry = left);
  }

  /// A new road, at most every 15 seconds (the free router asks for that).
  void _rerouteToOtherPerson() {
    if (_otherRouteLoading) return;
    final last = _lastOtherRouteAt;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 15)) return;
    _lastOtherRouteAt = DateTime.now();
    _buildRouteToOtherPerson();
  }

  Future<void> _loadSharedCustomRoute({bool silent = false}) async {
    final request = _activeRequest;
    if (request == null || !request.isAccepted) return;
    try {
      final route = await _customRouteService
          .getRoute(request.id)
          .timeout(const Duration(seconds: 10));

      if (!mounted) return;

      if (route == null) {
        setState(() {
          _customRoute = null;
          _customRouteRemainingPoints = [];
          _customRouteRemainingDistance = null;
        });
        return;
      }
      setState(() {
        _customRoute = route;
        _customRouteRemainingPoints = route.positions;
        _customRouteRemainingDistance = route.totalDistanceMeters;
      });
      _updateCustomRouteProgress(_currentLocation);
    } catch (e) {
      if (!silent && mounted) _showMessage(_cleanError(e));
    }
  }

  void _updateCustomRouteProgress(LatLng? location) {
    final route = _customRoute;
    if (route == null || route.points.length < 2) return;

    // The custom route is a path one person draws for the other to
    // follow. Both connected users are considered, so the route also
    // shrinks on the drawer's phone as the follower advances (before,
    // it only moved on the phone that was walking).
    //
    // Among the users actually ON the route, the one who has advanced
    // the LEAST is the follower still making their way to the end, so
    // the remaining path is measured from them. A person waiting at
    // the destination end does not count as "remaining 0".
    CustomRouteProgress? progress;
    for (final loc in <LatLng?>[location, _otherLocation]) {
      if (loc == null) continue;
      final p = CustomRouteProgressCalculator.calculate(
        currentLocation: loc,
        route: route.positions,
      );
      if (!p.onRoute) continue;
      if (progress == null ||
          p.travelledDistanceMeters < progress.travelledDistanceMeters) {
        progress = p;
      }
    }
    // Nobody is on the route yet: leave it as drawn.
    if (progress == null) return;

    // Copy into a final so it stays non-null inside the setState
    // closures below (Dart drops the null-promotion of a mutable
    // local variable once you use it inside a closure).
    final chosen = progress;

    if (!mounted) return;
    if (chosen.isComplete) {
      setState(() {
        _customRouteRemainingPoints = [];
        _customRouteRemainingDistance = 0;
      });
      _showMessage(tr('Custom route completed.'));
      return;
    }
    setState(() {
      _customRouteRemainingPoints = chosen.remainingPoints;
      _customRouteRemainingDistance = chosen.remainingDistanceMeters;
    });
  }

  Future<void> _generateCustomRoute() async {
    if (_customRouteGenerating) return;
    final request = _activeRequest;
    if (request == null || !request.isAccepted) {
      _showMessage(
        tr('Location sharing must be accepted before creating a custom route.'),
      );
      return;
    }
    if (_routePoints.length < 2) {
      _showMessage(tr('Add at least 2 points to create a route.'));
      return;
    }
    setState(() {
      _customRouteGenerating = true;
      _error = null;
    });
    try {
      final points = _routePoints
          .asMap()
          .entries
          .map((entry) => CustomRoutePoint(
                latitude: entry.value.position.latitude,
                longitude: entry.value.position.longitude,
                order: entry.key + 1,
              ))
          .toList();
      final route = await _customRouteService
          .createRoute(
            locationRequestId: request.id,
            points: points,
          )
          .timeout(const Duration(seconds: 15));

      if (!mounted) return;
      setState(() {
        _customRoute = route;
        _customRouteRemainingPoints = route.positions;
        _customRouteRemainingDistance = route.totalDistanceMeters;
        _customRouteMode = false;
        _routePoints = [];
      });
      _showMessage(
        tr('Custom route generated: {distance}', {'distance': _formatDistance(route.totalDistanceMeters)}),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _cleanError(e));
      _showMessage(_cleanError(e));
    } finally {
      if (mounted) {
        setState(() => _customRouteGenerating = false);
      }
    }
  }

  void _startCustomRouteMode() {
    final request = _activeRequest;
    if (request == null || !request.isAccepted) {
      _showMessage(tr('Accept location sharing first.'));
      return;
    }
    setState(() {
      _customRouteMode = true;
      _routePoints = [];
    });
  }

  void _undoCustomRoutePoint() {
    if (_routePoints.isEmpty) return;
    setState(() {
      _routePoints = List<RoutePoint>.from(_routePoints)..removeLast();
    });
  }

  void _cancelCustomRouteMode() {
    setState(() {
      _customRouteMode = false;
      _routePoints = [];
    });
  }

  void _cancelCustomRouteLocally() {
    setState(() {
      _customRoute = null;
      _customRouteRemainingPoints = [];
      _customRouteRemainingDistance = null;
    });
  }

  void _addRoutePoint(LatLng position) {
    if (!_customRouteMode) return;
    final point = RoutePoint(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      position: position,
      order: _routePoints.length + 1,
    );
    setState(() => _routePoints.add(point));
  }

  void _moveToCurrentLocation() {
    final location = _currentLocation;
    if (location == null) return;
    _mapController.move(location, 17);
  }

  void _moveToOtherLocation() {
    final location = _otherLocation;
    if (location == null) {
      _showMessage(tr('Other person\'s location is not available yet.'));
      return;
    }
    _mapController.move(location, 17);
  }

  void _moveToDestination() {
    final destination = _activeDestination;
    if (destination == null) return;
    _mapController.move(destination.position, 15);
  }

  Future<void> _endLocationSharing() async {
    final request = _activeRequest;
    if (request == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('End location sharing?')),
        content: Text(
          tr('You and {name} will no longer see each other\'s location.', {'name': widget.name}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
            ),
            child: Text(tr('End')),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final updated =
          await _requestService.endRequest(request.id);

      if (!mounted) return;

      setState(() {
        _activeRequest = updated;
        _otherLocation = null;
        _otherAccuracy = null;
        _otherLocationUpdatedAt = null;
      });

      _showMessage(tr('Location sharing ended.'));
    } catch (e) {
      if (!mounted) return;
      _showMessage(_cleanError(e));
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _formatExpiry(DateTime? dateTime) {
    if (dateTime == null) return '';
    final hour = dateTime.hour.toString().padLeft(2, '0');
    final minute = dateTime.minute.toString().padLeft(2, '0');
    return tr('Changes automatically at {hour}:{minute}', {'hour': hour, 'minute': minute});
  }

  String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(2)} km';
  }

  String _requestStatusText() {
    final request = _activeRequest;
    if (request == null) return tr('No location request');
    switch (request.status) {
      case LocationRequestStatus.pending:
        return tr('Location request pending');
      case LocationRequestStatus.accepted:
        return tr('Location sharing active');
      case LocationRequestStatus.denied:
        return tr('Location request denied');
      case LocationRequestStatus.expired:
        return tr('Location request expired');
    }
  }

  // ============================================================
  // MARKERS
  // ============================================================

  Widget _buildCurrentLocationMarker() {
    final name = _currentUserName?.trim() ?? '';
    return PersonPin(
      photoUrl: _currentUserPhotoUrl ?? widget.currentUserPhotoUrl,
      fallbackInitial: name.isNotEmpty ? name : tr('Me'),
      ringColor: _meRing,
      fillColor: _meFill,
      size: _pinCircleDiameter,
      live: true,
    );
  }

  Widget _buildOtherLocationMarker() {
    final staleness = _otherStaleness;
    final isStale = staleness != null && staleness.inMinutes >= 5;
    final isVeryOld = staleness != null && staleness.inHours >= 1;

    // Fresh = bright green. 5+ min old = faded. 1h+ old = grey ring,
    // so nobody mistakes an old position for a live one.
    final marker = PersonPin(
      photoUrl: widget.otherUserPhotoUrl,
      fallbackInitial: widget.name,
      ringColor: isVeryOld ? Colors.grey.shade600 : _otherRing,
      fillColor: isVeryOld ? Colors.grey.shade200 : _otherFill,
      size: _pinCircleDiameter,
      live: !isStale,
    );

    return isStale ? Opacity(opacity: 0.6, child: marker) : marker;
  }

  Widget _buildDestinationMarker() {
    return const PersonPin(
      photoUrl: null,
      fallbackInitial: '🚩',
      ringColor: _destRing,
      fillColor: _destFill,
      size: _pinCircleDiameter,
    );
  }

  /// Point where both users are drawn as one shared pin, or null when
  /// they should be drawn separately.
  ///
  /// Only for a fresh location: if the other person's position is
  /// 5+ minutes old, they may have walked away, so keep two pins.
  LatLng? _togetherPoint() {
    final me = _currentLocation;
    final other = _otherLocation;
    final request = _activeRequest;
    if (me == null || other == null) return null;
    if (request == null || !request.isAccepted) return null;

    final staleness = _otherStaleness;
    if (staleness == null || staleness.inMinutes >= 5) return null;

    final myAccuracy = _tickerData.accuracyMeters ?? 0;
    final otherAccuracy = _otherAccuracy ?? 0;
    final threshold = (myAccuracy + otherAccuracy)
        .clamp(_togetherMinMeters, _togetherMaxMeters);

    final gap = const Distance().as(LengthUnit.Meter, me, other);
    if (gap > threshold) return null;

    // Midpoint is the best guess for where both phones really are.
    return LatLng(
      (me.latitude + other.latitude) / 2,
      (me.longitude + other.longitude) / 2,
    );
  }

  Widget _buildTogetherMarker() {
    final myName = _currentUserName?.trim() ?? '';
    return PairMarker(
      firstPhotoUrl: _currentUserPhotoUrl ?? widget.currentUserPhotoUrl,
      firstInitial: myName.isNotEmpty ? myName : tr('Me'),
      firstColor: _meRing,
      secondPhotoUrl: widget.otherUserPhotoUrl,
      secondInitial: widget.name,
      secondColor: _otherRing,
      avatarSize: _pairAvatarSize,
    );
  }

  /// Translucent circle showing how precise a GPS fix is.
  CircleMarker? _accuracyCircle(LatLng? point, double? meters, Color color) {
    if (point == null || meters == null) return null;
    if (meters <= 0 || meters > _maxAccuracyCircleMeters) return null;
    return CircleMarker(
      point: point,
      radius: meters,
      useRadiusInMeter: true,
      color: color.withValues(alpha: 0.15),
      borderColor: color.withValues(alpha: 0.45),
      borderStrokeWidth: 1.5,
    );
  }

  Widget _buildRoutePointMarker(int number) {
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: WebsColors.primaryGreen,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 1.5),
        boxShadow: const [
          BoxShadow(blurRadius: 3, offset: Offset(0, 1)),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        number.toString(),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 8,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildFreshnessBadge() {
    final staleness = _otherStaleness;
    final color = _stalenessColor(staleness);
    final text = staleness == null ? tr('NO DATA') : _formatStaleness(staleness);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: Colors.white,
          letterSpacing: 1,
        ),
      ),
    );
  }

  Widget _buildInfoPanel() {
    return DraggableScrollableSheet(
      initialChildSize: 0.42,
      minChildSize: 0.20,
      maxChildSize: 0.85,
      builder: (context, controller) {
        return Container(
          decoration: BoxDecoration(
            color: WebsColors.surface(context),
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(24),
            ),
            boxShadow: [
              BoxShadow(
                color: WebsColors.shadow(context),
                blurRadius: 12,
                offset: const Offset(0, -3),
              ),
            ],
          ),
          child: ListView(
            controller: controller,
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: WebsColors.textLight(context)
                        .withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                tr('Location sharing'),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: WebsColors.textDark(context),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _requestStatusText(),
                style: TextStyle(color: WebsColors.textLight(context)),
              ),
              const SizedBox(height: 16),
              _buildDailyCodeCard(),
              const SizedBox(height: 12),
              _buildRequestCard(),
              const SizedBox(height: 12),
              _buildSharedLocationCard(),
              const SizedBox(height: 12),
              _buildCustomRouteCard(),
              const SizedBox(height: 12),

              if (_activeDestination != null) ...[
                DestinationRouteBar(
                  remainingMeters: _destinationRemainingMeters,
                  remainingSeconds: _destinationRemainingSeconds,
                  isRerouting: _destinationRerouting,
                  onReroute: () => _buildDestinationRoute(force: true),
                  onClear: _clearDestination,
                ),
                const SizedBox(height: 12),
              ],

              PlaceSearchCard(
                controller: _searchController,
                focusNode: _searchFocus,
                isLoading: _searchLoading,
                results: _searchResults,
                error: _searchError,
                hasActiveDestination: _activeDestination != null,
                activeDestinationName: _activeDestination?.name,
                remainingDistanceMeters: _destinationRemainingMeters,
                remainingDurationSeconds: _destinationRemainingSeconds,
                onQueryChanged: _onSearchQueryChanged,
                onPlaceSelected: _selectPlace,
                onClear: _clearDestination,
              ),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: WebsColors.shadow(context),
            blurRadius: 15,
            offset: const Offset(0, 5),
          ),
        ],
        border: Border.all(color: WebsColors.border(context), width: 2),
      ),
      child: child,
    );
  }

  Widget _buildDailyCodeCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('My location code'),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: WebsColors.textDark(context),
            ),
          ),
          const SizedBox(height: 8),
          if (_dailyCodeLoading)
            Text(
              tr('Loading your daily location code...'),
              style: TextStyle(color: WebsColors.textLight(context)),
            )
          else if (_dailyCode != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _dailyCode!,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 5,
                      color: WebsColors.textDark(context),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: tr('Copy code'),
                  icon: const Icon(Icons.copy,
                      color: WebsColors.primaryGreen),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: _dailyCode!),
                    );
                    if (!mounted) return;
                    _showMessage(tr('Location code copied.'));
                  },
                ),
              ],
            )
          else
            Text(
              tr('Your daily location code could not be loaded.'),
              style: TextStyle(color: WebsColors.textLight(context)),
            ),
          if (_dailyCodeExpiresAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _formatExpiry(_dailyCodeExpiresAt),
                style: TextStyle(
                  color: WebsColors.textLight(context),
                  fontSize: 12,
                ),
              ),
            ),
          const SizedBox(height: 6),
          Text(
            tr('This code changes automatically every 24 hours.'),
            style: TextStyle(
              color: WebsColors.textLight(context),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRequestCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Request another person\'s location'),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: WebsColors.textDark(context),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            tr('Enter their 6-digit Webs location code.'),
            style: TextStyle(color: WebsColors.textLight(context)),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _codeController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            decoration: InputDecoration(
              labelText: tr('6-digit code'),
              labelStyle:
                  TextStyle(color: WebsColors.textLight(context)),
              filled: true,
              fillColor: WebsColors.softGreen(context),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(
                  color: WebsColors.primaryGreen,
                  width: 2,
                ),
              ),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed:
                  _requesting ? null : _requestOtherPersonLocation,
              icon: _requesting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.location_searching),
              label: Text(tr('Request location')),
              style: FilledButton.styleFrom(
                backgroundColor: WebsColors.primaryGreen,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSharedLocationCard() {
    final request = _activeRequest;
    if (request == null) return const SizedBox.shrink();

    if (request.isDenied || request.isExpired) {
      return _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('{name}\'s location', {'name': widget.name}),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: WebsColors.textDark(context),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  request.isExpired
                      ? Icons.timer_off_outlined
                      : Icons.cancel_outlined,
                  color: Colors.orange.shade800,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    request.isExpired
                        ? tr('Location request expired.')
                        : tr('Location sharing ended.'),
                    style: TextStyle(
                      color: WebsColors.textLight(context),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (!request.isAccepted) {
      return _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('{name}\'s location', {'name': widget.name}),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: WebsColors.textDark(context),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              request.isPending
                  ? tr('Waiting for {name} to accept your request...', {'name': widget.name})
                  : tr('Location request is not active.'),
              style: TextStyle(color: WebsColors.textLight(context)),
            ),
          ],
        ),
      );
    }

    final staleness = _otherStaleness;
    final isStale = staleness != null && staleness.inMinutes >= 5;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('{name}\'s location', {'name': widget.name}),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: WebsColors.textDark(context),
                  ),
                ),
              ),
              if (_otherLocation != null) _buildFreshnessBadge(),
            ],
          ),
          const SizedBox(height: 10),

          if (_otherLocation == null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: WebsColors.primaryGreen,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        tr('Waiting for {name}\'s phone to upload its location...', {'name': widget.name}),
                        style: TextStyle(
                          color: WebsColors.textLight(context),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  tr('This can take a few moments. It updates automatically every 8 seconds.'),
                  style: TextStyle(
                    color: WebsColors.textLight(context),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _refreshOtherLocation,
                    icon: const Icon(
                      Icons.refresh,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Refresh now'),
                      style: TextStyle(color: WebsColors.primaryGreen),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else ...[
            if (isStale) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Colors.orange.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.cloud_off,
                      size: 18,
                      color: Colors.orange.shade800,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        tr('This is the last known location. {name}\'s phone may be offline or the app may be closed.', {'name': widget.name}),
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.orange.shade900,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],

            Text(
              tr('Latitude: {latitude}', {'latitude': _otherLocation!.latitude.toStringAsFixed(6)}),
              style: TextStyle(color: WebsColors.textDark(context)),
            ),
            Text(
              tr('Longitude: {longitude}', {'longitude': _otherLocation!.longitude.toStringAsFixed(6)}),
              style: TextStyle(color: WebsColors.textDark(context)),
            ),
            if (_otherAccuracy != null)
              Text(
                tr('Accuracy: {_otherAccuracy} m', {'_otherAccuracy': _otherAccuracy!.toStringAsFixed(1)}),
                style: TextStyle(color: WebsColors.textDark(context)),
              ),
            if (_otherLocationUpdatedAt != null)
              Text(
                tr('Updated: {time}', {
                  'time': '${_otherLocationUpdatedAt!.hour.toString().padLeft(2, '0')}:'
                      '${_otherLocationUpdatedAt!.minute.toString().padLeft(2, '0')}',
                }),
                style: TextStyle(color: WebsColors.textDark(context)),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _refreshOtherLocation,
                    icon: const Icon(Icons.refresh),
                    label: Text(tr('Refresh')),
                    style: FilledButton.styleFrom(
                      backgroundColor: WebsColors.primaryGreen,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _moveToOtherLocation,
                    icon: const Icon(
                      Icons.person_pin_circle,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Show'),
                      style: TextStyle(color: WebsColors.primaryGreen),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _endLocationSharing,
                    icon: const Icon(
                      Icons.cancel_outlined,
                      color: Colors.redAccent,
                    ),
                    label: Text(
                      tr('Cancel'),
                      style: TextStyle(color: Colors.redAccent),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.redAccent),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _endLocationSharing,
                    icon: const Icon(Icons.check_circle_outline),
                    label: Text(tr('Complete')),
                    style: FilledButton.styleFrom(
                      backgroundColor: WebsColors.primaryGreen,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],

          if (_otherRouteLoading)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: LinearProgressIndicator(
                color: WebsColors.primaryGreen,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCustomRouteCard() {
    final hasActiveRoute =
        _customRoute != null && _customRouteRemainingPoints.length >= 2;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Custom Route'),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 17,
              color: WebsColors.textDark(context),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            tr('Draw a route manually on the map when the normal map route does not show the path you want the other person to follow.'),
            style: TextStyle(color: WebsColors.textLight(context)),
          ),
          const SizedBox(height: 12),
          if (hasActiveRoute) ...[
            Row(
              children: [
                const Icon(
                  Icons.route,
                  size: 22,
                  color: WebsColors.primaryGreen,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('Route shared with {name}.', {'name': widget.name}),
                    style: TextStyle(
                      color: WebsColors.textDark(context),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              tr('Total distance: {totalDistanceMeters}', {'totalDistanceMeters': _formatDistance(_customRoute!.totalDistanceMeters)}),
              style: TextStyle(color: WebsColors.textDark(context)),
            ),
            const SizedBox(height: 4),
            Text(
              tr('Remaining: {_customRouteRemainingDistance}', {'_customRouteRemainingDistance': _formatDistance(_customRouteRemainingDistance ?? 0)}),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        _updateCustomRouteProgress(_currentLocation),
                    icon: const Icon(
                      Icons.refresh,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Refresh'),
                      style: TextStyle(
                        color: WebsColors.primaryGreen,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _cancelCustomRouteLocally,
                    icon: const Icon(
                      Icons.clear,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Hide'),
                      style: TextStyle(
                        color: WebsColors.primaryGreen,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Divider(height: 24, color: WebsColors.border(context)),
          ],
          if (_customRouteMode) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: WebsColors.softGreen(context),
              ),
              child: Text(
                tr('Custom route mode is ON.\nTap the map to add points.\nPoints added: {_routePoints}', {'_routePoints': _routePoints.length}),
                style: TextStyle(color: WebsColors.textDark(context)),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _routePoints.isEmpty
                        ? null
                        : _undoCustomRoutePoint,
                    icon: const Icon(
                      Icons.undo,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Undo'),
                      style: TextStyle(
                        color: WebsColors.primaryGreen,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _cancelCustomRouteMode,
                    icon: const Icon(
                      Icons.close,
                      color: WebsColors.primaryGreen,
                    ),
                    label: Text(
                      tr('Cancel'),
                      style: TextStyle(
                        color: WebsColors.primaryGreen,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(
                        color: WebsColors.primaryGreen,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    _routePoints.length < 2 || _customRouteGenerating
                        ? null
                        : _generateCustomRoute,
                icon: _customRouteGenerating
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.route),
                label: Text(
                  _customRouteGenerating
                      ? tr('Generating route...')
                      : tr('Generate Route'),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: WebsColors.primaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ] else
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _startCustomRouteMode,
                icon: const Icon(Icons.edit_road),
                label: Text(tr('Draw Custom Route')),
                style: FilledButton.styleFrom(
                  backgroundColor: WebsColors.primaryGreen,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const double tickerHeight = 30.0;

    final showOtherTicker =
        _activeRequest != null && _activeRequest!.isAccepted;

    final hasDestinationRoute =
        _destinationRouteGeometry.length >= 2 && _activeDestination != null;

    final togetherPoint = _togetherPoint();
    final pairSize = PairMarker.sizeFor(_pairAvatarSize);

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Map')),
        actions: [
          if (_activeDestination != null)
            IconButton(
              onPressed: _moveToDestination,
              tooltip: tr('Destination'),
              icon: const Icon(Icons.flag),
            ),
          IconButton(
            onPressed: _moveToCurrentLocation,
            tooltip: tr('My location'),
            icon: const Icon(Icons.my_location),
          ),
          IconButton(
            onPressed: _pickMapStyle,
            tooltip: tr('Map style'),
            icon: const Icon(Icons.layers_outlined),
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _currentLocation ??
                    _cachedLastPosition ??
                    const LatLng(-6.7924, 39.2083),
                initialZoom: 15,
                onTap: (tapPosition, point) {
                  if (_customRouteMode) _addRoutePoint(point);
                },
              ),
              children: [
                MapboxTileLayer.forStyle(_mapStyle),

                // Road to the other person, drawn like a road (dark edges,
                // light middle), only the part still to travel.
                if (_routeGeometry.length >= 2 &&
                    _activeRequest != null &&
                    _activeRequest!.isAccepted)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: _routeGeometry,
                        strokeWidth: 7,
                        color: const Color(0xFFA5D6A7),
                        borderStrokeWidth: 3,
                        borderColor: const Color(0xFF1B5E20),
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                    ],
                  ),
                if (_routeGeometry.length >= 2 &&
                    _activeRequest != null &&
                    _activeRequest!.isAccepted)
                  RouteFlowDotsLayer(
                    route: _routeGeometry,
                    dotCount: _routeDotCount,
                    pixelsPerSecond: _routeDotPixelsPerSecond,
                    color: const Color(0xFFFFC107),
                  ),

                if (_customRouteRemainingPoints.length >= 2)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: _customRouteRemainingPoints,
                        strokeWidth: 7,
                        color: WebsColors.accentGreen,
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                    ],
                  ),

                // Alternative routes: faint blue, drawn underneath.
                if (_activeDestination != null &&
                    _alternativeRoutes.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      for (final alt in _alternativeRoutes)
                        if (alt.length >= 2)
                          Polyline(
                            points: alt,
                            strokeWidth: 4,
                            color: const Color(0xFF1976D2)
                                .withValues(alpha: 0.30),
                            strokeCap: StrokeCap.round,
                            strokeJoin: StrokeJoin.round,
                          ),
                    ],
                  ),

                // Main route to a destination: a blue road, only the
                // part still ahead.
                if (_destinationRouteGeometry.length >= 2)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: _destinationRouteGeometry,
                        strokeWidth: 7,
                        color: const Color(0xFF90CAF9),
                        borderStrokeWidth: 3,
                        borderColor: const Color(0xFF0D47A1),
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                    ],
                  ),

                // Golden direction dots — only on the destination
                // route, and only when the user is actually going
                // somewhere. Two dots, sliding in the direction of
                // travel, looping until the route is cleared.
                if (hasDestinationRoute)
                  RouteFlowDotsLayer(
                    route: _destinationRouteGeometry,
                    dotCount: _routeDotCount,
                    pixelsPerSecond: _routeDotPixelsPerSecond,
                    color: const Color(0xFFFFC107),
                  ),

                // Accuracy circles sit under the pins.
                CircleLayer(
                  circles: [
                    ?_accuracyCircle(
                      _currentLocation,
                      _tickerData.accuracyMeters,
                      _meRing,
                    ),
                    if (showOtherTicker && togetherPoint == null)
                      ?_accuracyCircle(
                        _otherLocation,
                        _otherAccuracy,
                        _otherRing,
                      ),
                  ],
                ),

                MarkerLayer(
                  markers: [
                    if (togetherPoint != null)
                      Marker(
                        point: togetherPoint,
                        width: pairSize.width,
                        height: pairSize.height,
                        alignment: Alignment.topCenter,   // tail tip on the point
                        child: _buildTogetherMarker(),
                      ),
                    if (_currentLocation != null && togetherPoint == null)
                      Marker(
                        point: _currentLocation!,
                        width: _pinBoxWidth,
                        height: _pinBoxHeight,
                        alignment: _pinAlignment,
                        child: _buildCurrentLocationMarker(),
                      ),
                    if (_otherLocation != null &&
                        _activeRequest != null &&
                        _activeRequest!.isAccepted &&
                        togetherPoint == null)
                      Marker(
                        point: _otherLocation!,
                        width: _pinBoxWidth,
                        height: _pinBoxHeight,
                        alignment: _pinAlignment,
                        child: _buildOtherLocationMarker(),
                      ),
                    if (_activeDestination != null)
                      Marker(
                        point: _activeDestination!.position,
                        width: _pinBoxWidth,
                        height: _pinBoxHeight,
                        alignment: _pinAlignment,
                        child: _buildDestinationMarker(),
                      ),
                    ..._routePoints.map(
                      (point) => Marker(
                        point: point.position,
                        width: 22,
                        height: 22,
                        alignment: Alignment.center,
                        child: _buildRoutePointMarker(point.order),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Map data attribution (required by Mapbox and Esri).
          Positioned(
            right: 6,
            top: showOtherTicker ? tickerHeight + 6 : 6,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  _mapStyle.attribution,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                  ),
                ),
              ),
            ),
          ),

          if (_error != null)
            Positioned(
              top: showOtherTicker ? tickerHeight + 10 : 10,
              left: 12,
              right: 12,
              child: Material(
                color: Colors.red.shade100,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline,
                          color: Colors.red),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                      IconButton(
                        onPressed: () =>
                            setState(() => _error = null),
                        icon: const Icon(Icons.close, color: Colors.red),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          Positioned(
            left: 0,
            right: 0,
            top: showOtherTicker ? tickerHeight : 0,
            bottom: tickerHeight,
            child: _buildInfoPanel(),
          ),

          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: tickerHeight,
            child: LocationTicker(
              data: _tickerData,
              pixelsPerSecond: 40,
            ),
          ),

          if (showOtherTicker)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: tickerHeight,
              child: LocationTicker(
                data: _otherTickerData,
                pixelsPerSecond: 40,
              ),
            ),
        ],
      ),
    );
  }
}
