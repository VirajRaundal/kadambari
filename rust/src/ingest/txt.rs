use super::{count_blocks_words, sanitize_title, IngestedBook, RichTextBuilder};
use crate::lang::detect_language_and_rtl;
use crate::model::{
    BookManifest, BookSourceFormat, ChapterDoc, ChapterMeta, InlineSpan, ReflowConfig,
    SemanticBlock, SpanStyle, SplitStrategyUsed, TocNode,
};
use crate::pipeline::chapters::CompiledBook;
use anyhow::{bail, Context, Result};
use std::collections::HashMap;
use std::fs;
use std::path::Path;

const MAX_WORDS_PER_TXT_CHAPTER: u32 = 3_500;

/// Windows-1252 0x80..0x9F Unicode mapping table.
const CP1252_HIGH: [char; 32] = [
    '\u{20AC}', '\u{0081}', '\u{201A}', '\u{0192}', '\u{201E}', '\u{2026}', '\u{2020}', '\u{2021}',
    '\u{02C6}', '\u{2030}', '\u{0160}', '\u{2039}', '\u{0152}', '\u{008D}', '\u{017D}', '\u{008F}',
    '\u{0090}', '\u{2018}', '\u{2019}', '\u{201C}', '\u{201D}', '\u{2022}', '\u{2013}', '\u{2014}',
    '\u{02DC}', '\u{2122}', '\u{0161}', '\u{203A}', '\u{0153}', '\u{009D}', '\u{017E}', '\u{0178}',
];

/// Decodes raw Windows-1252 / Latin-1 bytes to a UTF-8 `String`.
pub fn decode_cp1252(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len());
    for &b in bytes {
        if (0x80..=0x9F).contains(&b) {
            out.push(CP1252_HIGH[(b - 0x80) as usize]);
        } else {
            out.push(b as char);
        }
    }
    out
}

/// Decodes raw plain-text bytes handling UTF-8 BOM, UTF-16LE/BE BOM, UTF-8, and CP1252 fallback.
pub fn decode_text_bytes(bytes: &[u8]) -> String {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(&bytes[3..]).into_owned();
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        return decode_utf16_le(&bytes[2..]);
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        return decode_utf16_be(&bytes[2..]);
    }
    if let Ok(utf8) = std::str::from_utf8(bytes) {
        return utf8.to_string();
    }
    decode_cp1252(bytes)
}

pub fn decode_utf16_le(bytes: &[u8]) -> String {
    let units: Vec<u16> = bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| u16::from_le_bytes(*c))
        .collect();
    String::from_utf16_lossy(&units)
}

fn decode_utf16_be(bytes: &[u8]) -> String {
    let units: Vec<u16> = bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| u16::from_be_bytes(*c))
        .collect();
    String::from_utf16_lossy(&units)
}

/// Parses a plain-text `.txt` book into Vellum's canonical bundle.
pub fn parse_txt_book(book_id: &str, path: &Path, fallback_title: &str) -> Result<IngestedBook> {
    let bytes = fs::read(path).with_context(|| format!("Failed reading {}", path.display()))?;
    if looks_binary(&bytes) {
        bail!("This file appears to contain binary data rather than readable plain text.");
    }
    let text = decode_text_bytes(&bytes);
    ingest_plain_text(
        book_id,
        &text,
        None,
        None,
        fallback_title,
        BookSourceFormat::Txt,
    )
}

fn looks_binary(bytes: &[u8]) -> bool {
    if bytes.starts_with(&[0xFF, 0xFE]) || bytes.starts_with(&[0xFE, 0xFF]) {
        return false;
    }
    let sample = &bytes[..bytes.len().min(1024)];
    let nul_count = sample.iter().filter(|&&b| b == 0).count();
    nul_count > 8
}

#[derive(Debug, Clone)]
pub enum PlainBlockKind {
    Heading { level: u8, text: String },
    Paragraph { text: String, spans: Vec<InlineSpan> },
    SceneBreak,
}

/// Converts plain text into Vellum's canonical structured chapters & manifest.
pub fn ingest_plain_text(
    book_id: &str,
    raw_text: &str,
    metadata_title: Option<&str>,
    metadata_author: Option<&str>,
    fallback_title: &str,
    source_format: BookSourceFormat,
) -> Result<IngestedBook> {
    let normalized = raw_text.replace("\r\n", "\n").replace('\r', "\n");
    let (header_title, header_author, body_start) = extract_header_meta(&normalized);
    let blocks = parse_plain_blocks(&normalized[body_start..]);
    if blocks.is_empty() {
        bail!("Document contains no readable text.");
    }
    let title = sanitize_title(
        metadata_title
            .or(header_title.as_deref())
            .unwrap_or(""),
        fallback_title,
    );
    let author = metadata_author
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .or(header_author);

    build_book_from_plain_blocks(book_id, &title, author, source_format, blocks)
}

/// Shared structured builder converting heading/paragraph blocks into split Vellum chapters.
pub fn build_book_from_plain_blocks(
    book_id: &str,
    title: &str,
    author: Option<String>,
    source_format: BookSourceFormat,
    blocks: Vec<PlainBlockKind>,
) -> Result<IngestedBook> {
    let mut chapters: Vec<ChapterDoc> = Vec::new();
    let mut chapter_metas: Vec<ChapterMeta> = Vec::new();
    let mut toc: Vec<TocNode> = Vec::new();

    let mut cur_title = title.to_string();
    let mut cur_blocks: Vec<SemanticBlock> = Vec::new();
    let mut cur_words: u32 = 0;
    let mut next_block_id: u32 = 1;
    let mut part_counter: u32 = 1;

    let flush_chapter = |chapters: &mut Vec<ChapterDoc>,
                         chapter_metas: &mut Vec<ChapterMeta>,
                         toc: &mut Vec<TocNode>,
                         cur_title: &str,
                         cur_blocks: &mut Vec<SemanticBlock>| {
        if cur_blocks.is_empty() {
            return;
        }
        let chapter_index = chapters.len() as u32;
        let blocks = std::mem::take(cur_blocks);
        let word_count = count_blocks_words(&blocks);
        let first_block_id = blocks.first().map(SemanticBlock::id).unwrap_or(1);
        let file_name = format!("ch_{:04}.json", chapter_index + 1);
        chapters.push(ChapterDoc {
            chapter_index,
            title: cur_title.to_string(),
            word_count,
            blocks,
            footnotes: HashMap::new(),
        });
        chapter_metas.push(ChapterMeta {
            chapter_index,
            title: cur_title.to_string(),
            word_count,
            start_source_page: chapter_index + 1,
            file_name,
        });
        toc.push(TocNode {
            title: cur_title.to_string(),
            level: 1,
            chapter_index,
            target_block_id: first_block_id,
            children: Vec::new(),
        });
    };

    for blk in blocks {
        match blk {
            PlainBlockKind::Heading { level, text } => {
                let has_prose = cur_blocks
                    .iter()
                    .any(|b| matches!(b, SemanticBlock::Paragraph { .. }));
                if level <= 2 && has_prose {
                    flush_chapter(
                        &mut chapters,
                        &mut chapter_metas,
                        &mut toc,
                        &cur_title,
                        &mut cur_blocks,
                    );
                    cur_words = 0;
                    part_counter = 1;
                    next_block_id = 1;
                }
                if cur_blocks.is_empty() {
                    cur_title = text.clone();
                }
                cur_words += text.split_whitespace().count() as u32;
                cur_blocks.push(SemanticBlock::Heading {
                    id: next_block_id,
                    level,
                    text,
                    source_map: Vec::new(),
                });
                next_block_id += 1;
            }
            PlainBlockKind::Paragraph { text, spans } => {
                let words = text.split_whitespace().count() as u32;
                if cur_words >= MAX_WORDS_PER_TXT_CHAPTER {
                    flush_chapter(
                        &mut chapters,
                        &mut chapter_metas,
                        &mut toc,
                        &cur_title,
                        &mut cur_blocks,
                    );
                    part_counter += 1;
                    cur_title = format!("{title} (Part {part_counter})");
                    cur_words = 0;
                    next_block_id = 1;
                }
                cur_words += words;
                cur_blocks.push(SemanticBlock::Paragraph {
                    id: next_block_id,
                    text,
                    spans,
                    indent: true,
                    source_map: Vec::new(),
                });
                next_block_id += 1;
            }
            PlainBlockKind::SceneBreak => {
                if !cur_blocks.is_empty() {
                    cur_blocks.push(SemanticBlock::SceneBreak {
                        id: next_block_id,
                        glyph: Some("* * *".to_string()),
                    });
                    next_block_id += 1;
                }
            }
        }
    }
    flush_chapter(
        &mut chapters,
        &mut chapter_metas,
        &mut toc,
        &cur_title,
        &mut cur_blocks,
    );

    if chapters.is_empty() {
        bail!("Document contains no readable text.");
    }

    let (language, is_rtl) = detect_language_and_rtl(
        None,
        chapters
            .iter()
            .take(3)
            .flat_map(|c| c.blocks.iter().map(SemanticBlock::text)),
        false,
    );
    let total_words: u32 = chapters.iter().map(|c| c.word_count).sum();
    let total_chapters = chapters.len() as u32;

    Ok(IngestedBook {
        compiled: CompiledBook {
            manifest: BookManifest {
                schema_version: 1,
                book_id: book_id.to_string(),
                title: title.to_string(),
                author,
                language,
                is_rtl,
                source_format,
                total_source_pages: total_chapters,
                total_words,
                strategy_used: SplitStrategyUsed::Tier2TypographicHeadings,
                reflow_config: ReflowConfig::default(),
                toc,
                chapters: chapter_metas,
            },
            chapters,
        },
        cover_rel_path: None,
        assets: Vec::new(),
    })
}

fn extract_header_meta(text: &str) -> (Option<String>, Option<String>, usize) {
    let mut title = None;
    let mut author = None;
    let mut offset = 0usize;
    let mut consumed_end = 0usize;
    let mut saw_meta = false;

    for line in text.split_inclusive('\n').take(25) {
        let trimmed = line.trim();
        let line_len = line.len();
        if let Some(rest) = trimmed.strip_prefix("Title:") {
            let clean = rest.trim();
            if !clean.is_empty() && title.is_none() {
                title = Some(clean.to_string());
                saw_meta = true;
                consumed_end = offset + line_len;
            }
        } else if let Some(rest) = trimmed.strip_prefix("Author:") {
            let clean = rest.trim();
            if !clean.is_empty() && author.is_none() {
                author = Some(clean.to_string());
                saw_meta = true;
                consumed_end = offset + line_len;
            }
        } else if trimmed.is_empty() && saw_meta {
            consumed_end = offset + line_len;
            break;
        } else if !trimmed.is_empty() {
            break;
        }
        offset += line_len;
    }
    (title, author, if saw_meta { consumed_end } else { 0 })
}

fn parse_plain_blocks(text: &str) -> Vec<PlainBlockKind> {
    let mut blocks = Vec::new();
    let lines: Vec<&str> = text.lines().collect();
    let mut i = 0;

    while i < lines.len() {
        let raw = lines[i];
        if raw.contains('\x0C') {
            let cleaned = raw.replace('\x0C', "").trim().to_string();
            if !cleaned.is_empty() {
                blocks.push(PlainBlockKind::Heading {
                    level: 1,
                    text: cleaned,
                });
            }
            i += 1;
            continue;
        }
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            i += 1;
            continue;
        }

        if is_scene_break(trimmed) {
            blocks.push(PlainBlockKind::SceneBreak);
            i += 1;
            continue;
        }

        // Underlined Markdown heading (`Heading\n=====` or `Subheading\n-----`)
        if i + 1 < lines.len() {
            let next_t = lines[i + 1].trim();
            if next_t.len() >= 3
                && (next_t.chars().all(|c| c == '=') || next_t.chars().all(|c| c == '-'))
                && trimmed.chars().count() <= 90
            {
                let level = if next_t.starts_with('=') { 1 } else { 2 };
                blocks.push(PlainBlockKind::Heading {
                    level,
                    text: trimmed.to_string(),
                });
                i += 2;
                continue;
            }
        }

        // ATX Markdown heading (`# Heading`)
        if let Some((level, heading_text)) = parse_atx_heading(trimmed) {
            blocks.push(PlainBlockKind::Heading {
                level,
                text: heading_text.to_string(),
            });
            i += 1;
            continue;
        }

        // Standalone Chapter / Part / Prologue line preceded by blank line or file start
        let prev_blank = i == 0 || lines[i - 1].trim().is_empty();
        let next_blank = i + 1 == lines.len() || lines[i + 1].trim().is_empty();
        if prev_blank && next_blank && is_chapter_heading_line(trimmed) {
            blocks.push(PlainBlockKind::Heading {
                level: 1,
                text: trimmed.to_string(),
            });
            i += 1;
            continue;
        }

        // Accumulate paragraph until blank line, form feed, or scene break
        let mut para_lines: Vec<&str> = Vec::new();
        while i < lines.len() {
            let cur = lines[i].trim();
            if cur.is_empty() || cur.contains('\x0C') || is_scene_break(cur) {
                break;
            }
            if parse_atx_heading(cur).is_some() {
                break;
            }
            para_lines.push(cur);
            i += 1;
        }

        let mut builder = RichTextBuilder::new(false);
        for (idx, line) in para_lines.iter().enumerate() {
            if idx > 0 {
                builder.push_str(" ", SpanStyle::Normal);
            }
            builder.push_str(line, SpanStyle::Normal);
        }
        let (para_text, spans) = builder.finish();
        if !para_text.is_empty() {
            blocks.push(PlainBlockKind::Paragraph {
                text: para_text,
                spans,
            });
        }
    }

    blocks
}

fn parse_atx_heading(line: &str) -> Option<(u8, &str)> {
    let hashes = line.bytes().take_while(|&b| b == b'#').count();
    if !(1..=6).contains(&hashes) {
        return None;
    }
    let rest = line[hashes..].trim();
    if rest.is_empty() || !line[hashes..].starts_with(' ') {
        return None;
    }
    Some((hashes.min(4) as u8, rest))
}

fn is_scene_break(line: &str) -> bool {
    let non_space: Vec<char> = line.chars().filter(|c| !c.is_whitespace()).collect();
    non_space.len() >= 3
        && non_space.len() <= 16
        && non_space.iter().all(|c| matches!(c, '*' | '-' | '_' | '~' | '•'))
}

fn is_chapter_heading_line(line: &str) -> bool {
    let char_len = line.chars().count();
    if char_len == 0 || char_len > 80 {
        return false;
    }
    let lower = line.to_ascii_lowercase();
    let prefixes = [
        "chapter ", "part ", "book ", "prologue", "epilogue", "introduction", "preface", "act ",
    ];
    prefixes.iter().any(|p| lower.starts_with(p) || lower == p.trim())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_txt_with_chapters_scene_breaks_and_rtl() {
        let dir = std::env::temp_dir().join("vellum_test_txt");
        let _ = fs::create_dir_all(&dir);
        let path = dir.join("novel.txt");
        fs::write(
            &path,
            "Title: Starlit Horizon\nAuthor: Elena Vance\n\n\
             Chapter 1: Departure\n\n\
             The engine hummed in the dark.\nIt was time to leave.\n\n\
             * * *\n\n\
             Nobody looked back.\n\n\
             Chapter 2: Arrival\n\n\
             Dawn broke over the ridge.\n",
        )
        .unwrap();

        let parsed = parse_txt_book("txt-1", &path, "Fallback").unwrap();
        assert_eq!(parsed.compiled.manifest.source_format, BookSourceFormat::Txt);
        assert_eq!(parsed.compiled.manifest.title, "Starlit Horizon");
        assert_eq!(parsed.compiled.manifest.author.as_deref(), Some("Elena Vance"));
        assert_eq!(parsed.compiled.chapters.len(), 2);
        assert_eq!(parsed.compiled.chapters[0].title, "Chapter 1: Departure");
        assert_eq!(parsed.compiled.chapters[1].title, "Chapter 2: Arrival");
        assert!(!parsed.compiled.manifest.is_rtl);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn decodes_utf16le_bom_and_cp1252_cleanly() {
        // CP1252 em-dash (0x97) and curly quotes (0x93 / 0x94)
        let cp = b"Chapter 1\r\n\r\n\x93Hello\x94\x97world.";
        assert_eq!(decode_text_bytes(cp), "Chapter 1\r\n\r\n“Hello”—world.");

        let mut utf16 = vec![0xFFu8, 0xFE];
        for u in "Chapter 1\n\nनमस्ते दुनिया".encode_utf16() {
            utf16.extend_from_slice(&u.to_le_bytes());
        }
        let decoded = decode_text_bytes(&utf16);
        assert!(decoded.contains("नमस्ते दुनिया"));
    }
}
