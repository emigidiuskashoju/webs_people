import 'package:flutter/material.dart';

/// Round map pin, as in the drawing:
///
///        ◯   outer ring (gold = me, green = the other person, orange = place)
///       ( ◉ ) the photo in the middle
///        ◯
///
/// The CENTRE of the circle is the person's exact position, so use it with
/// `Marker(alignment: Alignment.center, width: PersonPin.boxFor(size), ...)`.
/// The route line ends in the middle of the pin and comes out of its edge,
/// on any zoom and any map rotation (the old teardrop's tip could point away
/// from the road).
class PersonPin extends StatelessWidget {
  final String? photoUrl;
  final String fallbackInitial;
  final Color ringColor;
  final Color fillColor;

  /// Diameter of the photo circle.
  final double size;

  /// Soft pulsing halo for a live position.
  final bool live;

  const PersonPin({
    super.key,
    this.photoUrl,
    required this.fallbackInitial,
    required this.ringColor,
    required this.fillColor,
    this.size = 40,
    this.live = false,
  });

  static const double _gap = 3; // white space between the rings
  static const double _ring = 3; // outer ring width

  /// Width = height of the whole pin.
  static double boxFor(double size) => size + 2 * (_gap + _ring);

  @override
  Widget build(BuildContext context) {
    final box = boxFor(size);
    return SizedBox(
      width: box,
      height: box,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (live) _Halo(color: ringColor, size: box),
          // outer ring with a white gap inside it
          Container(
            width: box,
            height: box,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white,
              border: Border.all(color: ringColor, width: _ring),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.30),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
          ),
          // photo circle with a thin inner ring
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fillColor,
              border: Border.all(color: ringColor, width: 1.5),
            ),
            child: ClipOval(child: _photo()),
          ),
        ],
      ),
    );
  }

  Widget _photo() {
    final url = photoUrl;
    if (url != null && url.trim().isNotEmpty) {
      return Image.network(
        url,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _fallback(),
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _fallback(),
      );
    }
    return _fallback();
  }

  Widget _fallback() => Container(
    color: fillColor,
    alignment: Alignment.center,
    child: Text(
      fallbackInitial.trim().isNotEmpty
          ? fallbackInitial.trim().characters.first.toUpperCase()
          : '?',
      style: TextStyle(
        fontSize: size * 0.45,
        fontWeight: FontWeight.bold,
        color: ringColor,
      ),
    ),
  );
}

/// A ring that grows and fades, over and over (the position is live).
class _Halo extends StatefulWidget {
  final Color color;
  final double size;
  const _Halo({required this.color, required this.size});

  @override
  State<_Halo> createState() => _HaloState();
}

class _HaloState extends State<_Halo> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Transform.scale(
        scale: 1 + _c.value * 0.45,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color.withValues(alpha: 0.35 * (1 - _c.value)),
          ),
        ),
      ),
    );
  }
}
