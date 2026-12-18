import 'package:flutter/material.dart';

class KadambariPagePhysics extends PageScrollPhysics {
  const KadambariPagePhysics({super.parent});

  @override
  KadambariPagePhysics applyTo(ScrollPhysics? ancestor) =>
      KadambariPagePhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring => const SpringDescription(
        mass: 0.75,
        stiffness: 360.0,
        damping: 33.0,
      );

  @override
  double get minFlingVelocity => 180.0;

  @override
  bool get allowImplicitScrolling => false;
}
