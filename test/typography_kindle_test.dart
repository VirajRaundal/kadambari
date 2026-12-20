import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/pagination/hyphenator.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/pagination/paginator.dart';

void main() {
  test('englishHyphenBreaks produces sensible breaks and skips non-English', () {
    expect(englishHyphenBreaks('escaped'), isNotEmpty);
    expect(englishHyphenBreaks('century'), isNotEmpty);
    expect(englishHyphenBreaks('destruction'), isNotEmpty);
    expect(englishHyphenBreaks('kilometres'), isNotEmpty);
    expect(englishHyphenBreaks('uninhabited'), isNotEmpty);
    expect(englishHyphenBreaks('short'), isEmpty);
    expect(englishHyphenBreaks('UNESCO'), isEmpty);
    expect(
      DisplayTextMap.build(
        rawText: 'कादंबरी मराठी पुस्तक आहे',
        hyphenate: true,
        leadingIndent: false,
      ).hasHyphens,
      isFalse,
    );
  });

  test('DisplayTextMap round-trips raw <-> display offsets with indent and hyphens', () {
    const raw = 'Sooner or later, Moscow escaped destruction during the twentieth century.';
    final map = DisplayTextMap.build(
      rawText: raw,
      hyphenate: true,
      leadingIndent: true,
    );
    expect(map.leadingShift, 1);
    expect(map.hasHyphens, isTrue);

    for (var i = 0; i <= raw.length; i++) {
      final disp = map.toDisplay(i);
      final back = map.toRaw(disp);
      expect(back, i, reason: 'round-trip failed at raw offset $i (display $disp)');
    }

    final idx = raw.indexOf('escaped');
    final word = rawWordBoundary(raw, idx + 3);
    expect(raw.substring(word.start, word.end), 'escaped');
  });

  test('resolveBookTextColor preserves vivid red and adapts unreadable black', () {
    final oled = KadambariThemePalette.fromId(KadambariThemeId.oled);
    final vividRed = resolveBookTextColor(0xFFCC2222, oled);
    expect(vividRed.r, greaterThan(vividRed.g));
    expect(vividRed.r, greaterThan(vividRed.b));

    final adaptedBlack = resolveBookTextColor(0xFF000000, oled);
    expect(adaptedBlack, oled.foreground);

    final light = KadambariThemePalette.fromId(KadambariThemeId.paper);
    final adaptedWhite = resolveBookTextColor(0xFFFFFFFF, light);
    expect(adaptedWhite, light.foreground);
  });

  test('ChapterPaginator renders styled title blocks and indented hyphenated prose', () async {
    final ch = ChapterDoc.fromJson(const <String, dynamic>{
      'chapter_index': 0,
      'title': 'Spaceguard',
      'word_count': 45,
      'blocks': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'paragraph',
          'id': 1,
          'text': 'Arthur C. Clarke',
          'spans': <Map<String, dynamic>>[],
          'indent': false,
          'style': <String, dynamic>{'align': 'center', 'bold': true, 'space_after_em': 1.0},
          'source_map': <Map<String, dynamic>>[],
        },
        <String, dynamic>{
          'type': 'paragraph',
          'id': 2,
          'text': 'Rendezvous with Rama',
          'spans': <Map<String, dynamic>>[],
          'indent': false,
          'style': <String, dynamic>{
            'align': 'center',
            'bold': true,
            'font_scale': 1.6,
            'color': 0xFFCC2222,
            'space_after_em': 1.2,
          },
          'source_map': <Map<String, dynamic>>[],
        },
        <String, dynamic>{
          'type': 'paragraph',
          'id': 3,
          'text':
              'Sooner or later, it was bound to happen. On 30 June 1908, Moscow escaped destruction by three hours and four thousand kilometres across the wilderness of the twentieth century.',
          'spans': <Map<String, dynamic>>[
            <String, dynamic>{
              'start': 0,
              'end': 6,
              'style': <String, dynamic>{'kind': 'italic'},
            },
          ],
          'indent': true,
          'source_map': <Map<String, dynamic>>[],
        },
      ],
      'footnotes': <String, dynamic>{},
    });

    final pool = TextPainterPool();
    final paginator = ChapterPaginator(
      settings: const TypographySettings(themeId: KadambariThemeId.oled),
      viewportWidth: 360,
      viewportHeight: 740,
      painterPool: pool,
    );

    final snapshots = await paginator.paginateIncremental(ch).toList();
    expect(snapshots, isNotEmpty);
    final firstPage = snapshots.last.first;
    expect(firstPage.elements.length, 3);

    final titleTp = pool.acquire(0, 2);
    expect(titleTp.textAlign, TextAlign.center);

    final proseMap = pool.acquireMap(0, 3);
    expect(proseMap.leadingShift, 1);
    expect(proseMap.hasHyphens, isTrue);

    pool.clear();
  });
}
