import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:webs_people/features/map/services/route_follower.dart';

void main() {
  // An "L"-shaped road in Dar es Salaam: east ~1.1 km, then north ~1.1 km.
  const a = LatLng(-6.8000, 39.2700);
  const b = LatLng(-6.8000, 39.2800);
  const c = LatLng(-6.7900, 39.2800);
  final route = [a, b, c];

  test(
    'a position next to the road is snapped onto the road, not to a corner',
    () {
      final s = RouteFollower.snap(
        route,
        const LatLng(-6.8001, 39.2750),
      )!; // ~11 m south of the middle of the first part
      expect(s.segment, 0);
      expect(s.point.latitude, closeTo(-6.8000, 1e-6));
      expect(s.point.longitude, closeTo(39.2750, 1e-6));
      expect(s.offMeters, closeTo(11, 2));
      expect(s.alongMeters, closeTo(553, 10));
    },
  );

  test(
    'the road left to travel starts exactly at me and ends at the other person',
    () {
      final me = RouteFollower.snap(route, const LatLng(-6.8000, 39.2750))!;
      final friend = RouteFollower.snap(
        route,
        const LatLng(-6.7950, 39.2801),
      )!; // halfway up the second part
      final left = RouteFollower.between(route, me, friend);
      expect(
        left.first.longitude,
        closeTo(39.2750, 1e-6),
      ); // starts at me: the part behind me is gone
      expect(left[1], b); // goes round the corner
      expect(left.last.latitude, closeTo(-6.7950, 1e-6)); // ends at the friend
      expect(RouteFollower.lengthMeters(left), closeTo(553 + 553, 25));
    },
  );

  test('once we meet (or I pass them), nothing is left to draw', () {
    final me = RouteFollower.snap(route, const LatLng(-6.7940, 39.2800))!;
    final friend = RouteFollower.snap(route, const LatLng(-6.7950, 39.2800))!;
    expect(RouteFollower.between(route, me, friend), isEmpty);
  });

  test('taking another road is noticed', () {
    final s = RouteFollower.snap(
      route,
      const LatLng(-6.8010, 39.2750),
    )!; // ~110 m south of the road
    expect(s.offMeters, greaterThan(RouteFollower.offRouteLimit(10)));
    expect(RouteFollower.offRouteLimit(10), 40); // good GPS: 40 m
    expect(RouteFollower.offRouteLimit(45), 67.5); // unsure GPS: more room
    expect(RouteFollower.offRouteLimit(200), 80); // never more than 80 m
  });

  test('to the end of the route when there is no second person', () {
    final me = RouteFollower.snap(route, const LatLng(-6.7990, 39.2800))!;
    expect(RouteFollower.between(route, me).last, c);
    expect(RouteFollower.snap([a], a), isNull);
  });
}
