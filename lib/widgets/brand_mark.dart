import 'package:flutter/material.dart';

/// The 幕间 mark.
///
/// A rounded tile carrying two round-ended uprights — the curtain — and one
/// round-ended bar beneath them, the stage lip. Every rectangle is placed by
/// fraction of the tile, so the same drawing is crisp at 14 px and at 104 px.
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 28,
    this.tile = Colors.white,
    this.ink = const Color(0xFF0A0A0C),
  });

  final double size;
  final Color tile;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: DecoratedBox(
        decoration: BoxDecoration(color: tile, borderRadius: BorderRadius.circular(size * 0.28)),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final s = constraints.maxWidth;
            const radius = BorderRadius.all(Radius.circular(999));
            return Stack(
              children: [
                Positioned(
                  left: s * 0.285,
                  top: s * 0.21,
                  width: s * 0.18,
                  height: s * 0.32,
                  child: DecoratedBox(decoration: BoxDecoration(color: ink, borderRadius: radius)),
                ),
                Positioned(
                  right: s * 0.285,
                  top: s * 0.21,
                  width: s * 0.18,
                  height: s * 0.32,
                  child: DecoratedBox(decoration: BoxDecoration(color: ink, borderRadius: radius)),
                ),
                Positioned(
                  left: s * 0.285,
                  right: s * 0.285,
                  bottom: s * 0.21,
                  height: s * 0.18,
                  child: DecoratedBox(decoration: BoxDecoration(color: ink, borderRadius: radius)),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
