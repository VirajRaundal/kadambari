import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/physics/kadambari_page_physics.dart';
import 'package:kadambari/src/features/reader/widgets/curl_page_deck.dart';
import 'package:kadambari/src/features/reader/widgets/reader_gesture_layer.dart';
import 'package:kadambari/src/features/reader/widgets/typography_sheet.dart';

void main() {
  testWidgets('KadambariTypographySheet fires theme, font, slider, and toggle callbacks', (
    WidgetTester tester,
  ) async {
    var dragStarted = 0;
    final liveUpdates = <TypographySettings>[];
    final committedUpdates = <TypographySettings>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KadambariTypographySheet(
              initialSettings: const TypographySettings(),
              onDragStart: () => dragStarted++,
              onLiveChanged: liveUpdates.add,
              onCommitted: committedUpdates.add,
            ),
          ),
        ),
      ),
    );

    // 1. All 5 theme swatches exist and switching theme to OLED updates callbacks.
    expect(find.text('Paper'), findsOneWidget);
    expect(find.text('Sepia'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('OLED'), findsOneWidget);
    expect(find.text('Custom'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('theme_swatch_oled')));
    await tester.pump();
    expect(liveUpdates.last.themeId, KadambariThemeId.oled);
    expect(committedUpdates.last.themeId, KadambariThemeId.oled);

    // 2. Horizontally scrolling 10-font list switches cleanly.
    expect(find.text('OpenDyslexic'), findsNothing);
    final fontScroll = find.descendant(
      of: find.byKey(const ValueKey('typography_font_list')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('font_chip_JetBrainsMono')),
      180,
      scrollable: fontScroll,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('font_chip_JetBrainsMono')));
    await tester.pump();
    expect(committedUpdates.last.fontFamily, 'JetBrainsMono');

    // 3. Dragging Font Size slider fires onDragStart, onLiveChanged, and onCommitted.
    final fontSlider = find.byKey(const ValueKey('slider_font_size'));
    await tester.drag(fontSlider, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(dragStarted, greaterThanOrEqualTo(1));
    expect(liveUpdates.last.fontSize, greaterThan(18.0));
    expect(committedUpdates.last.fontSize, greaterThan(18.0));

    // 4. Dragging Line Height and Margins sliders updates values.
    await tester.drag(
      find.byKey(const ValueKey('slider_line_height')),
      const Offset(60, 0),
    );
    await tester.pumpAndSettle();
    expect(committedUpdates.last.lineHeight, greaterThan(1.50));

    await tester.drag(
      find.byKey(const ValueKey('slider_margins')),
      const Offset(60, 0),
    );
    await tester.pumpAndSettle();
    expect(committedUpdates.last.horizontalMargin, greaterThan(22.0));

    // 5. Edge Align / Justify and Slide / Turn / Instant / Scroll toggles fire callbacks.
    await tester.tap(find.text('Edge Align'));
    await tester.pump();
    expect(committedUpdates.last.textAlign, TextAlign.left);

    await tester.tap(find.text('Turn'));
    await tester.pump();
    expect(committedUpdates.last.turnMode, PageTurnMode.curl);

    await tester.tap(find.text('Instant'));
    await tester.pump();
    expect(committedUpdates.last.turnMode, PageTurnMode.instant);

    await tester.tap(find.text('Scroll'));
    await tester.pump();
    expect(committedUpdates.last.turnMode, PageTurnMode.scroll);

    // 6. Custom Theme customizer supports both light and dark presets independently of Dark.
    await tester.tap(find.byKey(const ValueKey('reader_customize_theme_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('custom_preset_dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pure White').last);
    await tester.pumpAndSettle();
    expect(committedUpdates.last.themeId, KadambariThemeId.custom);
    expect(committedUpdates.last.customTheme.preset, KadambariThemePreset.pureWhite);
  });

  testWidgets('ReaderGestureLayer routes tap zones, HUD dismissal, and two-finger X-Ray peek', (
    WidgetTester tester,
  ) async {
    var prevCount = 0;
    var nextCount = 0;
    var hudToggleCount = 0;
    var hudVisible = false;
    var blockContentHit = false;
    Offset? xRayMidpoint;
    Offset? longPressPos;

    Future<void> pumpLayer() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 600,
              child: ReaderGestureLayer(
                isHudVisible: hudVisible,
                onTryContentHitTest: (_) => blockContentHit,
                onToggleHud: () => hudToggleCount++,
                onPreviousPage: () => prevCount++,
                onNextPage: () => nextCount++,
                onLongPressWord: (pos) => longPressPos = pos,
                onXRaySourcePeek: (mid) => xRayMidpoint = mid,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
    }

    await pumpLayer();

    // Left 25% -> previous page
    await tester.tapAt(const Offset(40, 300));
    await tester.pump();
    expect(prevCount, 1);

    // Center zones (both 0.35 and 0.50) -> toggle HUD
    await tester.tapAt(const Offset(140, 300));
    await tester.pump();
    expect(hudToggleCount, 1);

    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    expect(hudToggleCount, 2);

    // Right edge (>= 0.65) -> next page
    await tester.tapAt(const Offset(300, 300));
    await tester.pump();
    expect(nextCount, 1);

    // Content hit test absorbs tap before navigation
    blockContentHit = true;
    await tester.tapAt(const Offset(300, 300));
    await tester.pump();
    expect(nextCount, 1);
    blockContentHit = false;

    // HUD visible dismisses HUD even on Right tap
    hudVisible = true;
    await pumpLayer();
    await tester.tapAt(const Offset(320, 300));
    await tester.pump();
    expect(hudToggleCount, 3);
    expect(nextCount, 1);
    hudVisible = false;
    await pumpLayer();

    // Two-finger crisp tap triggers X-Ray Source Peek at midpoint
    final g1 = await tester.startGesture(const Offset(160, 260), pointer: 10);
    final g2 = await tester.startGesture(const Offset(240, 340), pointer: 11);
    await tester.pump(const Duration(milliseconds: 60));
    await g1.up();
    await g2.up();
    await tester.pump();
    expect(xRayMidpoint, const Offset(200, 300));

    // Long press fires onLongPressWord
    await tester.longPressAt(const Offset(220, 280));
    await tester.pump();
    expect(longPressPos, const Offset(220, 280));
  });

  testWidgets('CurlPageDeck layers stationary next page under curled active page', (
    WidgetTester tester,
  ) async {
    final controller = PageController();
    addTearDown(controller.dispose);
    var settledPage = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 700,
            child: CurlPageDeck(
              controller: controller,
              itemCount: 3,
              physics: const KadambariPagePhysics(),
              palette: KadambariThemePalette.fromId(KadambariThemeId.paper),
              onPageChanged: (index) => settledPage = index,
              pageBuilder: (_, index) => ColoredBox(
                color: KadambariThemePalette.fromId(KadambariThemeId.paper).background,
                child: Center(child: Text('Page ${index + 1}')),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('Page 2'), findsNothing);

    // Mid-curl drag renders under-page + curled top-page + mirror bleed-through.
    final drag = await tester.startGesture(const Offset(360, 420));
    await drag.moveBy(const Offset(-160, 0));
    await tester.pump();
    expect(find.text('Page 2'), findsOneWidget);
    expect(find.text('Page 1'), findsWidgets);

    await drag.moveBy(const Offset(-140, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(settledPage, 1);
    expect(find.text('Page 2'), findsOneWidget);
  });

  testWidgets('ReaderGestureLayer mirrors tap zones in RTL mode and TypographySheet toggles RTL', (
    WidgetTester tester,
  ) async {
    var prevCount = 0;
    var nextCount = 0;
    var hudToggleCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: ReaderGestureLayer(
              isHudVisible: false,
              isRtl: true,
              onTryContentHitTest: (_) => false,
              onToggleHud: () => hudToggleCount++,
              onPreviousPage: () => prevCount++,
              onNextPage: () => nextCount++,
              onLongPressWord: (_) {},
              onXRaySourcePeek: (_) {},
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );

    // Left tap advances next page in RTL
    await tester.tapAt(const Offset(40, 300));
    await tester.pump();
    expect(nextCount, 1);

    // Right tap returns to previous page in RTL
    await tester.tapAt(const Offset(360, 300));
    await tester.pump();
    expect(prevCount, 1);
    expect(hudToggleCount, 0);

    TypographySettings? updated;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KadambariTypographySheet(
            initialSettings: const TypographySettings(),
            onDragStart: () {},
            onLiveChanged: (_) {},
            onCommitted: (TypographySettings s) => updated = s,
          ),
        ),
      ),
    );
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('RTL'));
    await tester.pumpAndSettle();
    expect(updated?.directionMode, ReadingDirectionMode.rtl);
  });
}
