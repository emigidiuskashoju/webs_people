import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Where a person is on a route: the closest point ON the road (not just the
/// nearest corner), how far they are from the road, and how far along it.
class RouteSnap {
  /// Index of the route segment (between point [segment] and [segment] + 1).
  final int segment;

  /// The closest point on the route.
  final LatLng point;

  /// Distance from the person to the route, in meters.
  final double offMeters;

  /// Distance from the start of the route to [point], in meters.
  final double alongMeters;

  const RouteSnap({
    required this.segment,
    required this.point,
    required this.offMeters,
    required this.alongMeters,
  });
}

/// Small helpers that keep a route in step with the people on it:
///  - [snap]: put a GPS position onto the road
///  - [between]: the part of the road between two people (what is left to travel)
///  - [isOffRoute]: the person took another road -> time for a new route
class RouteFollower {
  RouteFollower._();

  /// Meters per degree of latitude / of longitude at the equator.
  static const double _mPerDegLat = 110574.0;
  static const double _mPerDegLng = 111320.0;

  /// Snap [position] onto [route]. Null when the route has fewer than 2 points.
  static RouteSnap? snap(List<LatLng> route, LatLng position) {
    if (route.length < 2) return null;

    // Work in meters on a flat map around the position (fine for city distances).
    final cosLat = math.cos(position.latitude * math.pi / 180);
    double x(LatLng p) =>
        (p.longitude - position.longitude) * _mPerDegLng * cosLat;
    double y(LatLng p) => (p.latitude - position.latitude) * _mPerDegLat;

    var best = double.infinity;
    var bestSeg = 0;
    var bestT = 0.0;
    var along = 0.0;
    var bestAlong = 0.0;

    for (var i = 0; i < route.length - 1; i++) {
      final ax = x(route[i]), ay = y(route[i]);
      final bx = x(route[i + 1]), by = y(route[i + 1]);
      final dx = bx - ax, dy = by - ay;
      final len2 = dx * dx + dy * dy;
      // the position is the origin (0, 0) of this flat map
      final t = len2 == 0 ? 0.0 : ((-ax * dx - ay * dy) / len2).clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final d = math.sqrt(px * px + py * py);
      final segLen = math.sqrt(len2);
      if (d < best) {
        best = d;
        bestSeg = i;
        bestT = t;
        bestAlong = along + t * segLen;
      }
      along += segLen;
    }

    final a = route[bestSeg], b = route[bestSeg + 1];
    return RouteSnap(
      segment: bestSeg,
      point: LatLng(
        a.latitude + (b.latitude - a.latitude) * bestT,
        a.longitude + (b.longitude - a.longitude) * bestT,
      ),
      offMeters: best,
      alongMeters: bestAlong,
    );
  }

  /// The road from [from] to [to] (both snapped onto [route]).
  /// [to] = null means "to the end of the route".
  /// Returns an empty list when [from] is already at or past [to].
  static List<LatLng> between(
    List<LatLng> route,
    RouteSnap from, [
    RouteSnap? to,
  ]) {
    final endAlong = to?.alongMeters ?? double.infinity;
    if (from.alongMeters >= endAlong) return <LatLng>[];

    final endSeg = to?.segment ?? route.length - 2;
    final out = <LatLng>[from.point];
    for (var i = from.segment + 1; i <= endSeg; i++) {
      out.add(route[i]);
    }
    out.add(to?.point ?? route.last);
    return out;
  }

  /// Length of a line in meters.
  static double lengthMeters(List<LatLng> line) {
    const d = Distance();
    var total = 0.0;
    for (var i = 0; i < line.length - 1; i++) {
      total += d.as(LengthUnit.Meter, line[i], line[i + 1]);
    }
    return total;
  }

  /// How far from the road counts as "on another road": at least 40 m, more
  /// when the GPS itself is unsure (accuracy), but never more than 80 m.
  static double offRouteLimit(double? accuracyMeters) {
    final acc = accuracyMeters ?? 0;
    return math.min(80.0, math.max(40.0, acc * 1.5));
  }
}
