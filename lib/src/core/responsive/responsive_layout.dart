import 'package:flutter/material.dart';

/// Material 3 width breakpoints without third-party scaling packages.
enum VellumWindowClass {
  compact,
  standard,
  medium,
  expanded;

  bool get isTabletOrWide =>
      this == VellumWindowClass.medium || this == VellumWindowClass.expanded;
}

abstract final class VellumResponsive {
  static const double compactMaxWidth = 360.0;
  static const double mediumMinWidth = 600.0;
  static const double expandedMinWidth = 840.0;

  static const double contentMaxWidth = 640.0;
  static const double modalMaxWidth = 480.0;
  static const double mediaMaxHeight = 320.0;

  static const List<FontFeature> tabularFigures = [
    FontFeature.tabularFigures(),
  ];

  static VellumWindowClass windowClassForWidth(double width) {
    if (width < compactMaxWidth) return VellumWindowClass.compact;
    if (width < mediumMinWidth) return VellumWindowClass.standard;
    if (width < expandedMinWidth) return VellumWindowClass.medium;
    return VellumWindowClass.expanded;
  }

  static VellumWindowClass windowClassOf(BuildContext context) =>
      windowClassForWidth(MediaQuery.sizeOf(context).width);

  static bool useNavigationRail(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= mediumMinWidth;

  static double horizontalPaddingForWidth(double width) =>
      switch (windowClassForWidth(width)) {
        VellumWindowClass.compact => 16.0,
        VellumWindowClass.standard => 20.0,
        VellumWindowClass.medium => 24.0,
        VellumWindowClass.expanded => 32.0,
      };

  static double horizontalPaddingOf(BuildContext context) =>
      horizontalPaddingForWidth(MediaQuery.sizeOf(context).width);

  static SliverGridDelegateWithMaxCrossAxisExtent bookGridDelegate() =>
      const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 260.0,
        mainAxisSpacing: 16.0,
        crossAxisSpacing: 16.0,
        childAspectRatio: 0.58,
      );

  static BoxConstraints sheetConstraints() =>
      const BoxConstraints(maxWidth: modalMaxWidth);

  static TextScaler clampedChromeScaler(BuildContext context) =>
      MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
}

/// Centers and constrains single-column feeds, forms, and settings on tablets.
class VellumConstrainedBody extends StatelessWidget {
  const VellumConstrainedBody({
    super.key,
    required this.child,
    this.maxWidth = VellumResponsive.contentMaxWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}

/// Ensures short screens and soft keyboards scroll smoothly without overflows.
class VellumScrollableDialogContent extends StatelessWidget {
  const VellumScrollableDialogContent({
    super.key,
    required this.child,
    this.maxWidth = VellumResponsive.modalMaxWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SingleChildScrollView(child: child),
      );
}
