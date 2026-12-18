/// Offline script, Indian-language, and right-to-left (RTL) detection helpers.

#[derive(Debug, Clone, Copy, Default)]
struct ScriptCounts {
    latin: usize,
    devanagari: usize,
    bengali: usize,
    assamese_marker: usize,
    gurmukhi: usize,
    gujarati: usize,
    odia: usize,
    tamil: usize,
    telugu: usize,
    kannada: usize,
    malayalam: usize,
    sinhala: usize,
    meetei: usize,
    ol_chiki: usize,
    arabic: usize,
    urdu_marker: usize,
    hebrew: usize,
    syriac: usize,
    thaana: usize,
}

impl ScriptCounts {
    fn observe(&mut self, ch: char) {
        let cp = ch as u32;
        match cp {
            0x0041..=0x005A | 0x0061..=0x007A | 0x00C0..=0x024F => self.latin += 1,
            0x0900..=0x097F => self.devanagari += 1,
            0x0980..=0x09FF => {
                self.bengali += 1;
                if matches!(cp, 0x09F0 | 0x09F1) {
                    self.assamese_marker += 1;
                }
            }
            0x0A00..=0x0A7F => self.gurmukhi += 1,
            0x0A80..=0x0AFF => self.gujarati += 1,
            0x0B00..=0x0B7F => self.odia += 1,
            0x0B80..=0x0BFF => self.tamil += 1,
            0x0C00..=0x0C7F => self.telugu += 1,
            0x0C80..=0x0CFF => self.kannada += 1,
            0x0D00..=0x0D7F => self.malayalam += 1,
            0x0D80..=0x0DFF => self.sinhala += 1,
            0xABC0..=0xABFF => self.meetei += 1,
            0x1C50..=0x1C7F => self.ol_chiki += 1,
            0x0600..=0x06FF | 0x0750..=0x077F | 0x08A0..=0x08FF | 0xFB50..=0xFDFF | 0xFE70..=0xFEFF => {
                self.arabic += 1;
                // Distinct Urdu / Shahmukhi / Kashmiri Nastaliq extensions
                if matches!(
                    cp,
                    0x0679 | 0x067E | 0x0686 | 0x0688 | 0x0691 | 0x0698 | 0x06AF | 0x06BA | 0x06BE | 0x06C1 | 0x06D2
                ) {
                    self.urdu_marker += 1;
                }
            }
            0x0590..=0x05FF => self.hebrew += 1,
            0x0700..=0x074F => self.syriac += 1,
            0x0780..=0x07BF => self.thaana += 1,
            _ => {}
        }
    }

    fn rtl_total(&self) -> usize {
        self.arabic + self.hebrew + self.syriac + self.thaana
    }

    fn dominant_non_latin(&self) -> Option<(&'static str, usize)> {
        let bengali_code = if self.assamese_marker > 0 { "as" } else { "bn" };
        let arabic_code = if self.urdu_marker > 0 { "ur" } else { "ar" };
        let candidates = [
            ("hi", self.devanagari),
            (bengali_code, self.bengali),
            ("pa", self.gurmukhi),
            ("gu", self.gujarati),
            ("or", self.odia),
            ("ta", self.tamil),
            ("te", self.telugu),
            ("kn", self.kannada),
            ("ml", self.malayalam),
            ("si", self.sinhala),
            ("mni", self.meetei),
            ("sat", self.ol_chiki),
            (arabic_code, self.arabic),
            ("he", self.hebrew),
            ("syr", self.syriac),
            ("dv", self.thaana),
        ];
        candidates
            .into_iter()
            .max_by_key(|(_, cnt)| *cnt)
            .filter(|(_, cnt)| *cnt >= 8)
    }
}

pub fn is_rtl_codepoint(ch: char) -> bool {
    let cp = ch as u32;
    matches!(
        cp,
        0x0590..=0x05FF
            | 0x0600..=0x06FF
            | 0x0700..=0x074F
            | 0x0750..=0x077F
            | 0x0780..=0x07BF
            | 0x07C0..=0x07FF
            | 0x08A0..=0x08FF
            | 0xFB1D..=0xFDFF
            | 0xFE70..=0xFEFF
    )
}

pub fn is_rtl_language_code(lang: &str) -> bool {
    let primary = lang
        .trim()
        .to_ascii_lowercase()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_string();
    matches!(
        primary.as_str(),
        "ar" | "fa" | "ur" | "he" | "iw" | "ps" | "sd" | "ug" | "yi" | "ks" | "dv" | "syr" | "ckb"
    )
}

pub fn is_rtl_text(text: &str) -> bool {
    let mut rtl = 0usize;
    let mut ltr_alpha = 0usize;
    for ch in text.chars() {
        if is_rtl_codepoint(ch) {
            rtl += 1;
        } else if ch.is_alphabetic() {
            ltr_alpha += 1;
        }
    }
    rtl > 0 && rtl >= ltr_alpha
}

/// Resolves canonical `(bcp47_language, is_rtl)` from declared metadata + text sample.
pub fn detect_language_and_rtl<'a>(
    declared_lang: Option<&str>,
    texts: impl IntoIterator<Item = &'a str>,
    explicit_rtl_hint: bool,
) -> (String, bool) {
    let mut counts = ScriptCounts::default();
    let mut sampled_chars = 0usize;
    for seg in texts {
        for ch in seg.chars() {
            counts.observe(ch);
            sampled_chars += 1;
            if sampled_chars >= 6000 {
                break;
            }
        }
        if sampled_chars >= 6000 {
            break;
        }
    }

    let clean_declared = declared_lang
        .map(str::trim)
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("und"));

    let detected = counts.dominant_non_latin();
    let lang = match clean_declared {
        Some(decl) if !decl.eq_ignore_ascii_case("en") => decl.to_string(),
        _ => match detected {
            Some((script_lang, cnt)) if cnt > counts.latin / 3 => script_lang.to_string(),
            _ => clean_declared.unwrap_or("en").to_string(),
        },
    };

    let ltr_non_rtl = (counts.latin
        + counts.devanagari
        + counts.bengali
        + counts.gurmukhi
        + counts.gujarati
        + counts.odia
        + counts.tamil
        + counts.telugu
        + counts.kannada
        + counts.malayalam)
        .max(1);
    let script_is_rtl = counts.rtl_total() >= 8 && counts.rtl_total() >= ltr_non_rtl / 2;
    let is_rtl = explicit_rtl_hint || is_rtl_language_code(&lang) || script_is_rtl;

    (lang, is_rtl)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_urdu_arabic_and_indian_scripts() {
        let (ur_lang, ur_rtl) = detect_language_and_rtl(
            Some("en"),
            ["یہ کتاب اردو ادب کی تاریخ پر مشتمل ہے۔"],
            false,
        );
        assert_eq!(ur_lang, "ur");
        assert!(ur_rtl);

        let (hi_lang, hi_rtl) = detect_language_and_rtl(
            None,
            ["यह हिंदी साहित्य की एक प्रसिद्ध पुस्तक है।"],
            false,
        );
        assert_eq!(hi_lang, "hi");
        assert!(!hi_rtl);

        let (ta_lang, ta_rtl) = detect_language_and_rtl(
            Some("en"),
            ["தமிழ் இலக்கியம் மிகவும் தொன்மையானது."],
            false,
        );
        assert_eq!(ta_lang, "ta");
        assert!(!ta_rtl);
    }
}
