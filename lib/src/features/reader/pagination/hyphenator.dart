import 'dart:math' as math;

const int kSoftHyphenCodeUnit = 0x00AD;
const String kSoftHyphen = '\u00AD';

/// Bidirectional UTF-16 offset map between raw `block.text` and the display
/// `TextSpan` laid out by `TextPainter` (which may have a leading `WidgetSpan`
/// first-line indent and inserted `\u00AD` soft hyphens).
class DisplayTextMap {
  const DisplayTextMap._({
    required this.leadingShift,
    required this.rawInsertOffsets,
    required this.displayText,
  });

  /// Identity map for un-indented, un-hyphenated blocks.
  static const DisplayTextMap identity = DisplayTextMap._(
    leadingShift: 0,
    rawInsertOffsets: <int>[],
    displayText: '',
  );

  /// `1` when a leading `WidgetSpan` first-line indent placeholder precedes the
  /// block text in the `TextPainter` span tree, else `0`.
  final int leadingShift;

  /// Sorted UTF-16 code unit indices in the *raw* `block.text` where one
  /// `\u00AD` soft hyphen was inserted in the display string.
  final List<int> rawInsertOffsets;

  /// Hyphenated text (empty when [rawInsertOffsets] is empty).
  final String displayText;

  bool get hasHyphens => rawInsertOffsets.isNotEmpty;
  bool get isIdentity => leadingShift == 0 && rawInsertOffsets.isEmpty;

  /// Maps a raw UTF-16 offset in `block.text` to the corresponding offset in
  /// `TextPainter`'s laid-out text.
  int toDisplay(int rawOffset) {
    if (isIdentity) return rawOffset;
    var insertedBefore = 0;
    if (rawInsertOffsets.isNotEmpty) {
      // Count soft hyphens inserted strictly before rawOffset (binary search).
      var lo = 0;
      var hi = rawInsertOffsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (rawInsertOffsets[mid] < rawOffset) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      insertedBefore = lo;
    }
    return rawOffset + leadingShift + insertedBefore;
  }

  /// Maps a UTF-16 offset in `TextPainter`'s laid-out text back to the exact
  /// raw UTF-16 offset in `block.text`.
  int toRaw(int displayOffset) {
    if (isIdentity) return displayOffset;
    final adjusted = math.max(0, displayOffset - leadingShift);
    if (rawInsertOffsets.isEmpty) return adjusted;
    var lo = 0;
    var hi = rawInsertOffsets.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      // Display position of the `mid`-th soft hyphen is `rawInsertOffsets[mid] + mid`.
      if (rawInsertOffsets[mid] + mid < adjusted) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return math.max(0, adjusted - lo);
  }

  /// Builds a [DisplayTextMap] for [rawText]. Only ASCII English words of
  /// length >= 6 receive soft-hyphen break opportunities; non-ASCII scripts
  /// (Devanagari, Arabic, CJK, emoji, etc.) are left completely untouched.
  static DisplayTextMap build({
    required String rawText,
    required bool hyphenate,
    required bool leadingIndent,
  }) {
    final shift = leadingIndent ? 1 : 0;
    if (!hyphenate || rawText.length < 6) {
      return shift == 0
          ? identity
          : const DisplayTextMap._(
              leadingShift: 1,
              rawInsertOffsets: <int>[],
              displayText: '',
            );
    }

    final inserts = <int>[];
    StringBuffer? buf;
    var copiedUpTo = 0;
    final len = rawText.length;
    var i = 0;

    while (i < len) {
      final c = rawText.codeUnitAt(i);
      if (!_isAsciiLetter(c)) {
        i++;
        continue;
      }
      final wordStart = i;
      while (i < len && _isAsciiLetter(rawText.codeUnitAt(i))) {
        i++;
      }
      final wordEnd = i;
      final wordLen = wordEnd - wordStart;
      if (wordLen < 6) continue;

      // Skip words glued directly to digits/URLs/slashes or existing hyphens.
      final prev = wordStart > 0 ? rawText.codeUnitAt(wordStart - 1) : 0;
      final next = wordEnd < len ? rawText.codeUnitAt(wordEnd) : 0;
      if (_isAsciiDigit(prev) ||
          _isAsciiDigit(next) ||
          prev == 0x2F /* / */ ||
          prev == 0x40 /* @ */ ||
          next == 0x2F /* / */ ||
          next == 0x40 /* @ */) {
        continue;
      }

      // Skip all-caps acronyms (e.g. NASA, UNESCO).
      var allUpper = true;
      for (var k = wordStart; k < wordEnd; k++) {
        final cu = rawText.codeUnitAt(k);
        if (cu >= 0x61 && cu <= 0x7A) {
          allUpper = false;
          break;
        }
      }
      if (allUpper) continue;

      final breaks = englishHyphenBreaks(rawText.substring(wordStart, wordEnd));
      if (breaks.isEmpty) continue;

      buf ??= StringBuffer();
      var localPrev = wordStart;
      for (final rel in breaks) {
        final abs = wordStart + rel;
        buf
          ..write(rawText.substring(copiedUpTo, abs))
          ..write(kSoftHyphen);
        copiedUpTo = abs;
        localPrev = abs;
        inserts.add(abs);
      }
      assert(localPrev <= wordEnd);
    }

    if (inserts.isEmpty) {
      return shift == 0
          ? identity
          : const DisplayTextMap._(
              leadingShift: 1,
              rawInsertOffsets: <int>[],
              displayText: '',
            );
    }

    buf!.write(rawText.substring(copiedUpTo));
    return DisplayTextMap._(
      leadingShift: shift,
      rawInsertOffsets: List<int>.unmodifiable(inserts),
      displayText: buf.toString(),
    );
  }
}

const List<String> _prefixes = <String>[
  'contra', 'inter', 'multi', 'super', 'trans', 'under', 'micro', 'macro',
  'hyper', 'extra', 'ultra', 'infra', 'intra', 'photo', 'tele', 'semi',
  'anti', 'auto', 'over', 'para', 'post', 'mini', 'mono', 'poly', 'sub',
  'dis', 'mis', 'non', 'pre', 'pro', 'out', 'con', 'com', 'per', 'for',
  'un', 're', 'de', 'in', 'im', 'ex', 'bi',
];

const List<String> _suffixes = <String>[
  'ization', 'isation', 'ational', 'fulness', 'ousness', 'iveness',
  'ication', 'ability', 'ibility', 'ations', 'itions', 'ements',
  'ation', 'ition', 'ement', 'ments', 'ships', 'hoods', 'tudes', 'tures',
  'sures', 'ables', 'ibles', 'ances', 'ences', 'eries', 'aries', 'ories',
  'ally', 'tion', 'sion', 'ment', 'ness', 'less', 'able', 'ible',
  'ance', 'ence', 'ship', 'hood', 'like', 'ward', 'wise', 'tude',
  'ture', 'sure', 'ings', 'ious', 'eous', 'ical', 'logy', 'ling',
  'ous', 'ive', 'ful', 'ing', 'ize', 'ise', 'ary', 'ory', 'ity', 'ish',
  'ism', 'ist', 'ers', 'est', 'ely', 'ily', 'ent', 'ant', 'ate', 'ify',
  'ry', 'ly',
];

const Set<String> _inseparableDigraphs = <String>{
  'ch', 'sh', 'th', 'ph', 'wh', 'ck', 'ng', 'qu', 'gh', 'gn', 'kn', 'wr',
  'bl', 'br', 'cl', 'cr', 'dr', 'fl', 'fr', 'gl', 'gr', 'pl', 'pr', 'sc',
  'sk', 'sl', 'sm', 'sn', 'sp', 'st', 'sw', 'tr', 'tw',
};

const Set<String> _vowels = <String>{'a', 'e', 'i', 'o', 'u', 'y'};

bool _isAsciiLetter(int cu) =>
    (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A);

bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

bool _isVowel(String ch) => _vowels.contains(ch);

bool _hasVowel(String s, int start, int end) {
  for (var i = start; i < end; i++) {
    if (_isVowel(s[i])) return true;
  }
  return false;
}

/// Returns sorted intra-word character offsets where a soft hyphen is safe.
/// Enforces at least 2 characters on the left and 3 characters on the right.
List<int> englishHyphenBreaks(String word) {
  final n = word.length;
  if (n < 6) return const <int>[];
  // Never hyphenate all-caps acronyms (e.g. NASA, UNESCO).
  var allUpper = true;
  for (var i = 0; i < n; i++) {
    final cu = word.codeUnitAt(i);
    if (cu >= 0x61 && cu <= 0x7A) {
      allUpper = false;
      break;
    }
  }
  if (allUpper) return const <int>[];
  final lower = word.toLowerCase();
  const minLeft = 2;
  const minRight = 3;
  final candidates = <int>{};

  // 1. Prefix boundary.
  for (final p in _prefixes) {
    if (n - p.length >= minRight &&
        p.length >= minLeft &&
        lower.startsWith(p) &&
        _hasVowel(lower, 0, p.length) &&
        _hasVowel(lower, p.length, n)) {
      candidates.add(p.length);
      break;
    }
  }

  // 2. Suffix boundary (longest matching suffix wins).
  for (final s in _suffixes) {
    final cut = n - s.length;
    if (cut >= minLeft &&
        s.length >= minRight &&
        lower.endsWith(s) &&
        _hasVowel(lower, 0, cut)) {
      candidates.add(cut);
      break;
    }
  }

  // 3. Phonotactic VCCV / VCV syllable boundaries.
  for (var i = minLeft; i <= n - minRight; i++) {
    if (candidates.any((c) => (c - i).abs() < 2)) continue;
    final leftHasV = _hasVowel(lower, 0, i);
    final rightHasV = _hasVowel(lower, i, n);
    if (!leftHasV || !rightHasV) continue;

    final c0 = lower[i - 2];
    final c1 = lower[i - 1];
    final c2 = lower[i];
    final c3 = i + 1 < n ? lower[i + 1] : '';

    final v1 = _isVowel(c1);
    final v2 = _isVowel(c2);

    // Double consonant split (e.g. "riv-al", "bom-bard", "lit-tle").
    if (!v1 && !v2 && c1 == c2 && c1 != 's' && c1 != 'l') {
      candidates.add(i);
      continue;
    }
    // Classic V-CC-V split (e.g. "es-caped", "cen-tury", "des-truction", "chris-tened").
    if (!v1 && !v2 && _isVowel(c0) && c3.isNotEmpty) {
      final pair = '$c1$c2';
      // Treat 'st'/'sc' between vowels inside longer words as splittable ("es-caped", "chris-tened").
      final allowCluster = (pair == 'st' || pair == 'sc') && n >= 7;
      if (allowCluster || !_inseparableDigraphs.contains(pair)) {
        candidates.add(i);
        continue;
      }
    }
    // Special English consonant + 'le' rule (e.g. "ta-ble", "pur-ple").
    if (!v1 && c2 == 'l' && i + 2 == n && lower.endsWith('le')) {
      candidates.add(i - 1);
      continue;
    }
    // Open syllable V-CV split when surrounded by clear vowel nuclei (e.g. "me-teor", "ki-lo").
    if (v1 && !v2 && c3.isNotEmpty && _isVowel(c3) && i >= 2 && (i + 2 <= n - 1)) {
      final trailingPast = i + 3 == n && lower.endsWith('ed');
      if (!trailingPast &&
          lower[i - 1] != 'y' &&
          !(_isVowel(c0) && c0 != 'u' && c1 != 'o')) {
        candidates.add(i);
      }
    }
  }

  // Never split right after a prefix vowel-consonant boundary that leaves a 2-char final stub.
  final sorted = candidates
      .where((c) => c >= minLeft && n - c >= minRight)
      .toList()
    ..sort();
  return sorted;
}

/// Computes the raw UTF-16 word boundary around [rawOffset] in [rawText]
/// without letting inserted `\u00AD` soft hyphens break words in half.
({int start, int end}) rawWordBoundary(String rawText, int rawOffset) {
  final len = rawText.length;
  if (len == 0) return (start: 0, end: 0);
  var idx = rawOffset.clamp(0, len - 1);

  bool isWordChar(int cu) =>
      _isAsciiLetter(cu) ||
      _isAsciiDigit(cu) ||
      cu == 0x5F /* _ */ ||
      cu == 0x2019 /* ’ */ ||
      cu == 0x27 /* ' */ ||
      cu >= 0x00C0; // accented Latin, Devanagari, Arabic, CJK, etc.

  if (!isWordChar(rawText.codeUnitAt(idx))) {
    if (idx > 0 && isWordChar(rawText.codeUnitAt(idx - 1))) {
      idx--;
    } else {
      return (start: rawOffset.clamp(0, len), end: rawOffset.clamp(0, len));
    }
  }

  var start = idx;
  while (start > 0 && isWordChar(rawText.codeUnitAt(start - 1))) {
    start--;
  }
  var end = idx + 1;
  while (end < len && isWordChar(rawText.codeUnitAt(end))) {
    end++;
  }
  // Trim leading/trailing straight or curly apostrophes.
  while (start < end &&
      (rawText.codeUnitAt(start) == 0x27 || rawText.codeUnitAt(start) == 0x2019)) {
    start++;
  }
  while (end > start &&
      (rawText.codeUnitAt(end - 1) == 0x27 ||
          rawText.codeUnitAt(end - 1) == 0x2019)) {
    end--;
  }
  return (start: start, end: end);
}
