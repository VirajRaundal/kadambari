import 'package:flutter/material.dart';

class KadambariPagePhysics extends PageScrollPhysics {
  const KadambariPagePhysics({super.parent});

  @override
  KadambariPagePhysics applyTo(ScrollPhysics? ancestor) =>
      KadambariPagePhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => const SpringDescription(
        mass: 0.75,
        stiffness: 290.0,
        damping: 30.0,
      );

  @override
  double get minFlingVelocity => 180.0;

  @override
  bool get allowImplicitScrolling => false;
}

/// Weighted, leisurely spring physics tailored for realistic page-curl turns.
class KadambariCurlPhysics extends KadambariPagePhysics {
  const KadambariCurlPhysics({super.parent});

  @override
  KadambariCurlPhysics applyTo(ScrollPhysics? ancestor) =>
      KadambariCurlPhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => const SpringDescription(
        mass: 1.35,
        stiffness: 125.0,
        damping: 26.5,
      );

  @override
  double get minFlingVelocity => 140.0;
}
