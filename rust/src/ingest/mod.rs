pub mod css;
pub mod doc;
pub mod docx;
pub mod epub;
pub mod mobi;
pub mod txt;

use crate::lang::detect_language_and_rtl;
use crate::model::{
    BookManifest, BookSourceFormat, ChapterDoc, ChapterMeta, InlineSpan, ReflowConfig,
    SemanticBlock, SpanStyle, SplitStrategyUsed, TocNode,
};
use crate::pipeline::chapters::CompiledBook;
use anyhow::{bail, Result};
use std::borrow::Cow;
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use zip::ZipArchive;

#[derive(Debug, Clone)]
pub struct ExtractedAsset {
    pub rel_path: String,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct IngestedBook {
    pub compiled: CompiledBook,
    pub cover_rel_path: Option<String>,
    pub assets: Vec<ExtractedAsset>,
}

/// Identifies whether `path` is a PDF, EPUB, DOCX, DOC, TXT, or MOBI document.
pub fn sniff_book_format(path: &Path) -> Result<BookSourceFormat> {
    let mut file = File::open(path)?;
    let mut head = [0u8; 72];
    let n = file.read(&mut head)?;
    let slice = &head[..n];

    // Legacy Word 97-2003 OLE2 binary container (`D0 CF 11 E0 A1 B1 1A E1`)
    if slice.len() >= 8 && slice[..8] == [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] {
        return Ok(BookSourceFormat::Doc);
    }

    if slice.starts_with(b"%PDF") {
        return Ok(BookSourceFormat::Pdf);
    }

    // PalmDB / Mobipocket (`BOOKMOBI` or `TEXtREAd` at byte offset 60..68)
    if slice.len() >= 68
        && (&slice[60..68] == b"BOOKMOBI" || &slice[60..68] == b"TEXtREAd")
    {
        return Ok(BookSourceFormat::Mobi);
    }

    if slice.starts_with(b"{\\rtf") {
        return Ok(BookSourceFormat::Doc);
    }

    if slice.starts_with(b"PK\x03\x04") || slice.starts_with(b"PK\x05\x06") {
        let reopen = File::open(path)?;
        if let Ok(mut archive) = ZipArchive::new(reopen) {
            if archive.by_name("META-INF/container.xml").is_ok()
                || archive.by_name("mimetype").is_ok()
            {
                return Ok(BookSourceFormat::Epub);
            }
            if archive.by_name("word/document.xml").is_ok()
                || archive.by_name("[Content_Types].xml").is_ok()
            {
                return Ok(BookSourceFormat::Docx);
            }
            if archive.by_name("EncryptedPackage").is_ok() {
                bail!("Password-protected Word documents cannot be opened offline.");
            }
        }
    }

    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .as_deref()
    {
        Some("epub") => Ok(BookSourceFormat::Epub),
        Some("docx") => Ok(BookSourceFormat::Docx),
        Some("doc") | Some("rtf") => Ok(BookSourceFormat::Doc),
        Some("txt") | Some("text") => Ok(BookSourceFormat::Txt),
        Some("mobi") | Some("prc") | Some("azw") => Ok(BookSourceFormat::Mobi),
        Some("pdf") => Ok(BookSourceFormat::Pdf),
        Some(other) => bail!(
            "Unsupported file format '.{other}'. Supported formats: PDF, EPUB, DOCX, DOC, TXT, MOBI."
        ),
        None => Ok(BookSourceFormat::Pdf),
    }
}

/// Accumulates styled runs tracking exact UTF-16 code unit offsets for Flutter `TextSpan`s.
#[derive(Debug, Default)]
pub struct RichTextBuilder {
    text: String,
    utf16_len: u32,
    spans: Vec<InlineSpan>,
    preserve_whitespace: bool,
}

impl RichTextBuilder {
    pub fn new(preserve_whitespace: bool) -> Self {
        Self {
            text: String::new(),
            utf16_len: 0,
            spans: Vec::new(),
            preserve_whitespace,
        }
    }

    pub fn is_empty(&self) -> bool {
        self.text.trim().is_empty()
    }

    pub fn push_str(&mut self, raw: &str, style: SpanStyle) {
        if raw.is_empty() {
            return;
        }
        let start_u16 = self.utf16_len;
        if self.preserve_whitespace {
            for ch in raw.chars() {
                if ch == '\r' {
                    continue;
                }
                self.text.push(ch);
                self.utf16_len += ch.len_utf16() as u32;
            }
        } else {
            for ch in raw.chars() {
                if ch.is_whitespace() {
                    let prev = self.text.chars().last();
                    if prev.is_some() && prev != Some(' ') && prev != Some('\n') {
                        self.text.push(' ');
                        self.utf16_len += 1;
                    }
                } else {
                    self.text.push(ch);
                    self.utf16_len += ch.len_utf16() as u32;
                }
            }
        }
        let end_u16 = self.utf16_len;
        if end_u16 > start_u16 && style != SpanStyle::Normal {
            if let Some(last) = self.spans.last_mut() {
                if last.end == start_u16 && last.style == style {
                    last.end = end_u16;
                    return;
                }
            }
            self.spans.push(InlineSpan {
                start: start_u16,
                end: end_u16,
                style,
            });
        }
    }

    pub fn push_newline(&mut self) {
        while self.text.ends_with(' ') {
            self.text.pop();
            self.utf16_len = self.utf16_len.saturating_sub(1);
        }
        if self.text.is_empty() || self.text.ends_with("\n\n") {
            return;
        }
        self.text.push('\n');
        self.utf16_len += 1;
    }

    pub fn finish(mut self) -> (String, Vec<InlineSpan>) {
        if !self.preserve_whitespace {
            while self.text.ends_with(|c: char| c.is_whitespace()) {
                if let Some(ch) = self.text.pop() {
                    self.utf16_len = self.utf16_len.saturating_sub(ch.len_utf16() as u32);
                }
            }
        } else {
            while self.text.ends_with('\n') {
                self.text.pop();
                self.utf16_len = self.utf16_len.saturating_sub(1);
            }
        }
        let max_len = self.utf16_len;
        self.spans.retain_mut(|sp| {
            sp.end = sp.end.min(max_len);
            sp.end > sp.start
        });
        (self.text, self.spans)
    }
}

pub fn decode_xml_entity(name: &str) -> Option<Cow<'static, str>> {
    let ch = match name {
        "amp" => "&",
        "lt" => "<",
        "gt" => ">",
        "quot" => "\"",
        "apos" => "'",
        "nbsp" | "ensp" | "emsp" | "thinsp" => " ",
        "shy" | "zwj" | "zwnj" => "",
        "mdash" => "—",
        "ndash" => "–",
        "hellip" => "…",
        "lsquo" => "‘",
        "rsquo" => "’",
        "ldquo" => "“",
        "rdquo" => "”",
        "laquo" => "«",
        "raquo" => "»",
        "bull" => "•",
        "middot" => "·",
        "copy" => "©",
        "reg" => "®",
        "trade" => "™",
        "deg" => "°",
        "times" => "×",
        "divide" => "÷",
        "plusmn" => "±",
        "sect" => "§",
        "para" => "¶",
        "dagger" => "†",
        "Dagger" => "‡",
        "euro" => "€",
        "pound" => "£",
        "yen" => "¥",
        "eacute" => "é",
        "egrave" => "è",
        "ecirc" => "ê",
        "aacute" => "á",
        "agrave" => "à",
        "acirc" => "â",
        "auml" => "ä",
        "ouml" => "ö",
        "uuml" => "ü",
        "ccedil" => "ç",
        "ntilde" => "ñ",
        _ => return None,
    };
    Some(Cow::Borrowed(ch))
}

pub fn sanitize_title(raw: &str, fallback: &str) -> String {
    let clean: String = raw.split_whitespace().collect::<Vec<_>>().join(" ");
    let trimmed = clean.trim();
    if trimmed.is_empty() {
        fallback.replace(['_', '-'], " ").trim().to_string()
    } else {
        trimmed.to_string()
    }
}

pub fn count_blocks_words(blocks: &[SemanticBlock]) -> u32 {
    blocks.iter().map(SemanticBlock::word_count).sum()
}

pub fn normalize_zip_path(base_dir: &str, raw_href: &str) -> String {
    let no_frag = raw_href.split('#').next().unwrap_or("").trim();
    let decoded = percent_decode(no_frag);
    let combined = if decoded.starts_with('/') || base_dir.is_empty() {
        decoded.trim_start_matches('/').to_string()
    } else {
        format!("{base_dir}/{decoded}")
    };

    let mut stack: Vec<&str> = Vec::new();
    for seg in combined.split('/') {
        match seg {
            "" | "." => {}
            ".." => {
                stack.pop();
            }
            s => stack.push(s),
        }
    }
    stack.join("/")
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

pub fn ext_from_media_or_path(media_type: Option<&str>, path: &str, bytes: &[u8]) -> &'static str {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        return "png";
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return "jpg";
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return "gif";
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return "webp";
    }
    if let Some(mt) = media_type {
        let lower = mt.to_ascii_lowercase();
        if lower.contains("png") {
            return "png";
        }
        if lower.contains("jpeg") || lower.contains("jpg") {
            return "jpg";
        }
        if lower.contains("gif") {
            return "gif";
        }
        if lower.contains("webp") {
            return "webp";
        }
        if lower.contains("svg") {
            return "svg";
        }
    }
    match Path::new(path)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .as_deref()
    {
        Some("png") => "png",
        Some("gif") => "gif",
        Some("webp") => "webp",
        Some("svg") => "svg",
        _ => "jpg",
    }
}

/// Inspects PNG, GIF, JPEG, or WebP headers for intrinsic pixel `(width, height)`.
pub fn extract_image_dimensions(bytes: &[u8]) -> Option<(u32, u32)> {
    // PNG
    if bytes.len() >= 24 && bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        let w = u32::from_be_bytes([bytes[16], bytes[17], bytes[18], bytes[19]]);
        let h = u32::from_be_bytes([bytes[20], bytes[21], bytes[22], bytes[23]]);
        return (w > 0 && h > 0).then_some((w, h));
    }
    // GIF
    if bytes.len() >= 10 && (bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a")) {
        let w = u16::from_le_bytes([bytes[6], bytes[7]]) as u32;
        let h = u16::from_le_bytes([bytes[8], bytes[9]]) as u32;
        return (w > 0 && h > 0).then_some((w, h));
    }
    // JPEG SOF markers
    if bytes.len() >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        let mut i = 2usize;
        while i + 4 < bytes.len() {
            if bytes[i] != 0xFF {
                i += 1;
                continue;
            }
            while i < bytes.len() && bytes[i] == 0xFF {
                i += 1;
            }
            if i >= bytes.len() {
                break;
            }
            let marker = bytes[i];
            i += 1;
            if marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (0xD0..=0xD7).contains(&marker)
            {
                continue;
            }
            if i + 2 > bytes.len() {
                break;
            }
            let seg_len = u16::from_be_bytes([bytes[i], bytes[i + 1]]) as usize;
            if matches!(marker, 0xC0..=0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF)
                && i + 7 < bytes.len()
            {
                let h = u16::from_be_bytes([bytes[i + 3], bytes[i + 4]]) as u32;
                let w = u16::from_be_bytes([bytes[i + 5], bytes[i + 6]]) as u32;
                return (w > 0 && h > 0).then_some((w, h));
            }
            if seg_len < 2 {
                break;
            }
            i += seg_len;
        }
    }
    // WebP VP8X / VP8 / VP8L
    if bytes.len() >= 30 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        if &bytes[12..16] == b"VP8X" {
            let w = 1 + (bytes[24] as u32 | ((bytes[25] as u32) << 8) | ((bytes[26] as u32) << 16));
            let h = 1 + (bytes[27] as u32 | ((bytes[28] as u32) << 8) | ((bytes[29] as u32) << 16));
            return (w > 0 && h > 0).then_some((w, h));
        }
        if &bytes[12..16] == b"VP8 " && bytes[23..26] == [0x9D, 0x01, 0x2A] {
            let w = (u16::from_le_bytes([bytes[26], bytes[27]]) & 0x3FFF) as u32;
            let h = (u16::from_le_bytes([bytes[28], bytes[29]]) & 0x3FFF) as u32;
            return (w > 0 && h > 0).then_some((w, h));
        }
    }
    None
}

/// Shared chapter accumulator eliminating duplicated chapter-chunking, TOC,
/// and manifest boilerplate across plain-text, `.doc`, and `.mobi` parsers.
pub struct ChapterAccumulator {
    book_title: String,
    cur_title: String,
    cur_blocks: Vec<SemanticBlock>,
    cur_words: u32,
    part_counter: u32,
    max_words_per_chapter: u32,
    chapters: Vec<ChapterDoc>,
    chapter_metas: Vec<ChapterMeta>,
    toc: Vec<TocNode>,
}

impl ChapterAccumulator {
    pub fn new(book_title: &str, max_words_per_chapter: u32) -> Self {
        Self {
            book_title: book_title.to_string(),
            cur_title: book_title.to_string(),
            cur_blocks: Vec::new(),
            cur_words: 0,
            part_counter: 1,
            max_words_per_chapter,
            chapters: Vec::new(),
            chapter_metas: Vec::new(),
            toc: Vec::new(),
        }
    }

    pub fn next_block_id(&self) -> u32 {
        self.cur_blocks.len() as u32 + 1
    }

    pub fn has_prose(&self) -> bool {
        self.cur_blocks
            .iter()
            .any(|b| matches!(b, SemanticBlock::Paragraph { .. }))
    }

    pub fn has_body_content(&self) -> bool {
        self.cur_blocks
            .iter()
            .any(|b| !matches!(b, SemanticBlock::Heading { .. }))
    }

    pub fn flush(&mut self, next_default_title: Option<String>) {
        if self.cur_blocks.is_empty() {
            return;
        }
        let chapter_index = self.chapters.len() as u32;
        let blocks = std::mem::take(&mut self.cur_blocks);
        let word_count = count_blocks_words(&blocks);
        let first_id = blocks.first().map(SemanticBlock::id).unwrap_or(1);
        let file_name = format!("ch_{:04}.json", chapter_index + 1);
        self.chapters.push(ChapterDoc {
            chapter_index,
            title: self.cur_title.clone(),
            word_count,
            blocks,
            footnotes: HashMap::new(),
        });
        self.chapter_metas.push(ChapterMeta {
            chapter_index,
            title: self.cur_title.clone(),
            word_count,
            start_source_page: chapter_index + 1,
            file_name,
        });
        self.toc.push(TocNode {
            title: self.cur_title.clone(),
            level: 1,
            chapter_index,
            target_block_id: first_id,
            children: Vec::new(),
        });
        self.cur_words = 0;
        if let Some(title) = next_default_title {
            self.cur_title = title;
        }
    }

    pub fn push_heading(&mut self, level: u8, text: String, split_before: bool) {
        self.push_heading_styled(level, text, None, split_before);
    }

    pub fn push_heading_styled(
        &mut self,
        level: u8,
        text: String,
        style: Option<crate::model::BlockStyle>,
        split_before: bool,
    ) {
        if level <= 2 && split_before {
            self.flush(None);
            self.part_counter = 1;
        }
        if self.cur_blocks.is_empty() {
            self.cur_title = text.clone();
        }
        self.cur_words += text.split_whitespace().count() as u32;
        let id = self.next_block_id();
        self.cur_blocks.push(SemanticBlock::Heading {
            id,
            level,
            text,
            style,
            source_map: Vec::new(),
        });
    }

    pub fn push_paragraph(
        &mut self,
        text: String,
        spans: Vec<InlineSpan>,
        indent: bool,
    ) {
        self.push_paragraph_styled(text, spans, indent, None);
    }

    pub fn push_paragraph_styled(
        &mut self,
        text: String,
        spans: Vec<InlineSpan>,
        indent: bool,
        style: Option<crate::model::BlockStyle>,
    ) {
        let words = text.split_whitespace().count() as u32;
        if self.cur_words >= self.max_words_per_chapter {
            self.part_counter += 1;
            let next_title = format!("{} (Part {})", self.book_title, self.part_counter);
            self.flush(Some(next_title));
        }
        self.cur_words += words;
        let id = self.next_block_id();
        self.cur_blocks.push(SemanticBlock::Paragraph {
            id,
            text,
            spans,
            indent,
            style,
            source_map: Vec::new(),
        });
    }

    pub fn push_block(&mut self, mut block: SemanticBlock, words: u32) {
        block.set_id(self.next_block_id());
        self.cur_words += words;
        self.cur_blocks.push(block);
    }

    pub fn push_scene_break(&mut self) {
        if !self.cur_blocks.is_empty() {
            let id = self.next_block_id();
            self.cur_blocks.push(SemanticBlock::SceneBreak {
                id,
                glyph: Some("* * *".to_string()),
            });
        }
    }

    pub fn page_break(&mut self) {
        if self.has_body_content() {
            let next_num = self.chapters.len() + 2;
            self.flush(Some(format!("Chapter {next_num}")));
            self.part_counter = 1;
        }
    }

    pub fn finish(
        mut self,
        book_id: &str,
        author: Option<String>,
        language_hint: Option<&str>,
        source_format: BookSourceFormat,
        cover_rel_path: Option<String>,
        assets: Vec<ExtractedAsset>,
    ) -> Result<IngestedBook> {
        self.flush(None);
        if self.chapters.is_empty() {
            bail!("Document contains no readable text.");
        }
        let (language, is_rtl) = detect_language_and_rtl(
            language_hint,
            self.chapters
                .iter()
                .take(3)
                .flat_map(|c| c.blocks.iter().map(SemanticBlock::text)),
            false,
        );
        let total_words: u32 = self.chapters.iter().map(|c| c.word_count).sum();
        let total_chapters = self.chapters.len() as u32;
        Ok(IngestedBook {
            compiled: CompiledBook {
                manifest: BookManifest {
                    schema_version: 1,
                    book_id: book_id.to_string(),
                    title: self.book_title,
                    author,
                    language,
                    is_rtl,
                    source_format,
                    total_source_pages: total_chapters,
                    total_words,
                    strategy_used: SplitStrategyUsed::Tier2TypographicHeadings,
                    reflow_config: ReflowConfig::default(),
                    toc: self.toc,
                    chapters: self.chapter_metas,
                },
                chapters: self.chapters,
            },
            cover_rel_path,
            assets,
        })
    }
}
