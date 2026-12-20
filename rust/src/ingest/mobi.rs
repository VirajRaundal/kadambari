use super::css::{parse_css_color, ComputedStyle, DomNode, Stylesheet};
use super::txt::{decode_cp1252, ingest_plain_text};
use super::{
    decode_xml_entity, ext_from_media_or_path, extract_image_dimensions, sanitize_title,
    ChapterAccumulator, ExtractedAsset, IngestedBook, RichTextBuilder,
};
use crate::model::{
    BlockAlign, BlockStyle, BookSourceFormat, HybridKind, InlineSpan, NormRect, SemanticBlock,
    SpanStyle,
};
use anyhow::{bail, Context, Result};
use std::collections::HashMap;
use std::fs;
use std::path::Path;

const MAX_WORDS_PER_MOBI_CHAPTER: u32 = 3_500;

struct ExthMeta {
    title: Option<String>,
    author: Option<String>,
    language: Option<String>,
    cover_offset: Option<u32>,
}

/// Parses an unencrypted Mobipocket (`.mobi` / `.prc` / non-DRM `.azw`) ebook.
pub fn parse_mobi_book(book_id: &str, path: &Path, fallback_title: &str) -> Result<IngestedBook> {
    let bytes = fs::read(path).with_context(|| format!("Failed reading {}", path.display()))?;
    let records = parse_pdb_records(&bytes)?;
    if records.len() < 2 {
        bail!("Invalid MOBI archive (fewer than 2 PalmDB records).");
    }

    let rec0 = records[0];
    if rec0.len() < 16 {
        bail!("Truncated PalmDOC header inside MOBI file.");
    }

    let compression = be_u16(rec0, 0);
    let text_record_count = be_u16(rec0, 8) as usize;
    let encryption = be_u16(rec0, 12);
    if encryption != 0 {
        bail!("DRM-protected MOBI/AZW ebooks cannot be opened offline.");
    }

    let has_mobi_hdr = rec0.len() >= 36 && &rec0[16..20] == b"MOBI";
    let mut text_encoding = 1252u32;
    let mut first_image_index = usize::MAX;
    let mut huff_offset = 0usize;
    let mut huff_count = 0usize;
    let mut extra_data_flags = 0u16;
    let mut mobi_title: Option<String> = None;
    let mut mobi_author: Option<String> = None;
    let mut mobi_lang: Option<String> = None;
    let mut cover_offset: Option<u32> = None;

    if has_mobi_hdr {
        let header_len = be_u32(rec0, 20) as usize;
        text_encoding = be_u32(rec0, 28);
        let full_name_off = be_u32(rec0, 84) as usize;
        let full_name_len = be_u32(rec0, 88) as usize;
        if full_name_len > 0 && full_name_off + full_name_len <= rec0.len() {
            let name_raw = &rec0[full_name_off..full_name_off + full_name_len];
            let name_str = decode_mobi_bytes(name_raw, text_encoding);
            if !name_str.trim().is_empty() {
                mobi_title = Some(name_str.trim().to_string());
            }
        }
        let locale = be_u32(rec0, 92);
        mobi_lang = lcid_to_bcp47(locale);
        let img_idx = be_u32(rec0, 108) as usize;
        if img_idx < records.len() {
            first_image_index = img_idx;
        }
        huff_offset = be_u32(rec0, 112) as usize;
        huff_count = be_u32(rec0, 116) as usize;
        let exth_flags = be_u32(rec0, 128);
        if (exth_flags & 0x40) != 0 {
            let exth_start = 16 + header_len;
            if exth_start + 12 <= rec0.len() {
                let exth = parse_exth(&rec0[exth_start..], text_encoding);
                if let Some(t) = exth.title {
                    mobi_title = Some(t);
                }
                mobi_author = exth.author;
                if let Some(l) = exth.language {
                    mobi_lang = Some(l);
                }
                cover_offset = exth.cover_offset;
            }
        }
        if header_len >= 0xE4 && rec0.len() >= 244 {
            extra_data_flags = be_u16(rec0, 242);
        }
    } else {
        // Legacy PalmDOC `.prc`: header bytes 0..32 contain database title
        let db_name = bytes[..32]
            .split(|&b| b == 0)
            .next()
            .map(decode_cp1252)
            .unwrap_or_default();
        if !db_name.trim().is_empty() {
            mobi_title = Some(db_name.trim().to_string());
        }
    }

    let huff_ctx = if compression == 17480 {
        Some(HuffCdicDecoder::from_records(&records, huff_offset, huff_count)?)
    } else {
        None
    };

    let end_rec = (1 + text_record_count).min(records.len());
    let mut raw_text_bytes = Vec::with_capacity(text_record_count * 4096);
    for rec in &records[1..end_rec] {
        let stripped = strip_extra_data(rec, extra_data_flags);
        match compression {
            1 => raw_text_bytes.extend_from_slice(stripped),
            2 => decompress_palmdoc_lz77(stripped, &mut raw_text_bytes),
            17480 => {
                if let Some(decoder) = &huff_ctx {
                    decoder.decompress_record(stripped, &mut raw_text_bytes)?;
                }
            }
            other => bail!("Unsupported MOBI compression scheme ({other})."),
        }
    }

    let decoded_html = decode_mobi_bytes(&raw_text_bytes, text_encoding);
    let title = sanitize_title(mobi_title.as_deref().unwrap_or(""), fallback_title);

    // Extract images starting at `first_image_index` (1-based `recindex` in HTML tags)
    let mut assets: Vec<ExtractedAsset> = Vec::new();
    let mut image_by_recindex: HashMap<u32, (String, f32)> = HashMap::new();
    let mut cover_rel_path: Option<String> = None;

    if first_image_index < records.len() {
        for (rel_idx, rec) in records[first_image_index..].iter().enumerate() {
            if !is_supported_image(rec) {
                continue;
            }
            let ext = ext_from_media_or_path(None, "", rec);
            let rel_path = format!("assets/mobi_{:04}.{ext}", rel_idx + 1);
            let aspect = extract_image_dimensions(rec)
                .map(|(w, h)| w as f32 / (h.max(1) as f32))
                .unwrap_or(1.4);
            if cover_offset == Some(rel_idx as u32) {
                cover_rel_path = Some(rel_path.clone());
            }
            image_by_recindex.insert((rel_idx + 1) as u32, (rel_path.clone(), aspect));
            assets.push(ExtractedAsset {
                rel_path,
                bytes: rec.to_vec(),
            });
        }
        if cover_rel_path.is_none() {
            cover_rel_path = assets.first().map(|a| a.rel_path.clone());
        }
    }

    // If pure PalmDOC plain text without HTML tags, delegate cleanly to shared plain-text pipeline
    if !decoded_html.contains('<') {
        return ingest_plain_text(
            book_id,
            &decoded_html,
            Some(&title),
            mobi_author.as_deref(),
            fallback_title,
            BookSourceFormat::Mobi,
        );
    }

    build_mobi_chapters(
        book_id,
        &title,
        mobi_author,
        mobi_lang.as_deref(),
        &decoded_html,
        &image_by_recindex,
        cover_rel_path,
        assets,
    )
}

fn parse_pdb_records(bytes: &[u8]) -> Result<Vec<&[u8]>> {
    if bytes.len() < 78 {
        bail!("File is too small to be a valid PalmDB / MOBI container.");
    }
    let num_records = be_u16(bytes, 76) as usize;
    let table_end = 78usize.checked_add(num_records * 8).context("Invalid record count")?;
    if table_end > bytes.len() {
        bail!("Truncated PalmDB record table in MOBI file.");
    }
    let mut offsets = Vec::with_capacity(num_records);
    for i in 0..num_records {
        offsets.push(be_u32(bytes, 78 + i * 8) as usize);
    }
    let mut recs = Vec::with_capacity(num_records);
    for i in 0..num_records {
        let start = offsets[i];
        let end = offsets.get(i + 1).copied().unwrap_or(bytes.len());
        if start > end || end > bytes.len() {
            recs.push(&[][..]);
        } else {
            recs.push(&bytes[start..end]);
        }
    }
    Ok(recs)
}

fn parse_exth(data: &[u8], encoding: u32) -> ExthMeta {
    let mut meta = ExthMeta {
        title: None,
        author: None,
        language: None,
        cover_offset: None,
    };
    if data.len() < 12 || &data[0..4] != b"EXTH" {
        return meta;
    }
    let count = be_u32(data, 8) as usize;
    let mut pos = 12usize;
    for _ in 0..count.min(256) {
        if pos + 8 > data.len() {
            break;
        }
        let rec_type = be_u32(data, pos);
        let rec_len = be_u32(data, pos + 4) as usize;
        if rec_len < 8 || pos + rec_len > data.len() {
            break;
        }
        let payload = &data[pos + 8..pos + rec_len];
        match rec_type {
            100 => {
                let s = decode_mobi_bytes(payload, encoding).trim().to_string();
                if !s.is_empty() && meta.author.is_none() {
                    meta.author = Some(s);
                }
            }
            503 => {
                let s = decode_mobi_bytes(payload, encoding).trim().to_string();
                if !s.is_empty() {
                    meta.title = Some(s);
                }
            }
            524 => {
                let s = decode_mobi_bytes(payload, encoding).trim().to_string();
                if !s.is_empty() {
                    meta.language = Some(s);
                }
            }
            201 if payload.len() >= 4 => {
                let val = be_u32(payload, 0);
                if val != u32::MAX {
                    meta.cover_offset = Some(val);
                }
            }
            _ => {}
        }
        pos += rec_len;
    }
    meta
}

fn strip_extra_data(mut rec: &[u8], flags: u16) -> &[u8] {
    let trailing_entries = flags >> 1;
    for bit in (0..15).rev() {
        if (trailing_entries & (1 << bit)) != 0 {
            let mut size = 0usize;
            let mut shift = 0u32;
            let mut len_bytes = 0usize;
            for &b in rec.iter().rev().take(4) {
                len_bytes += 1;
                size |= ((b & 0x7F) as usize) << shift;
                shift += 7;
                if (b & 0x80) != 0 {
                    break;
                }
            }
            if size >= len_bytes && size <= rec.len() {
                rec = &rec[..rec.len() - size];
            } else {
                break;
            }
        }
    }
    if (flags & 0x01) != 0 && !rec.is_empty() {
        let overlap = ((rec[rec.len() - 1] & 0x03) as usize) + 1;
        if overlap <= rec.len() {
            rec = &rec[..rec.len() - overlap];
        }
    }
    rec
}

/// Standard PalmDOC LZ77 decompression (`compression == 2`).
fn decompress_palmdoc_lz77(src: &[u8], out: &mut Vec<u8>) {
    let mut i = 0usize;
    while i < src.len() {
        let b = src[i];
        i += 1;
        match b {
            0x00 => out.push(0x00),
            0x01..=0x08 => {
                let count = (b as usize).min(src.len().saturating_sub(i));
                out.extend_from_slice(&src[i..i + count]);
                i += count;
            }
            0x09..=0x7F => out.push(b),
            0x80..=0xBF => {
                if i >= src.len() {
                    break;
                }
                let next = src[i];
                i += 1;
                let combined = (((b as usize) << 8) | (next as usize)) & 0x3FFF;
                let distance = combined >> 3;
                let length = (combined & 0x07) + 3;
                if distance == 0 || distance > out.len() {
                    continue;
                }
                for _ in 0..length {
                    let ch = out[out.len() - distance];
                    out.push(ch);
                }
            }
            0xC0..=0xFF => {
                out.push(b' ');
                out.push(b ^ 0x80);
            }
        }
    }
}

struct HuffCdicDecoder<'a> {
    dict1: [u32; 256],
    dict2: [u64; 32],
    cdics: Vec<&'a [u8]>,
    entry_bits: usize,
}

impl<'a> HuffCdicDecoder<'a> {
    fn from_records(records: &[&'a [u8]], huff_offset: usize, huff_count: usize) -> Result<Self> {
        let huff = records
            .get(huff_offset)
            .copied()
            .filter(|r| r.len() >= 24 && &r[0..4] == b"HUFF")
            .context("Missing HUFF compression table in MOBI file")?;

        let off1 = be_u32(huff, 16) as usize;
        let off2 = be_u32(huff, 20) as usize;
        if off1 + 256 * 4 > huff.len() || off2 + 64 * 4 > huff.len() {
            bail!("Truncated HUFF lookup table in MOBI file.");
        }

        let mut dict1 = [0u32; 256];
        for (i, slot) in dict1.iter_mut().enumerate() {
            *slot = be_u32(huff, off1 + i * 4);
        }
        let mut dict2 = [0u64; 32];
        for (i, slot) in dict2.iter_mut().enumerate() {
            let min_val = be_u32(huff, off2 + i * 8) as u64;
            let max_val = be_u32(huff, off2 + i * 8 + 4) as u64;
            *slot = (min_val << 32) | max_val;
        }

        let mut cdics = Vec::new();
        let mut entry_bits = 0usize;
        for idx in 1..huff_count {
            let Some(cdic) = records.get(huff_offset + idx).copied() else {
                break;
            };
            if cdic.len() >= 16 && &cdic[0..4] == b"CDIC" {
                if entry_bits == 0 {
                    entry_bits = be_u32(cdic, 12) as usize;
                }
                cdics.push(cdic);
            }
        }
        if cdics.is_empty() || entry_bits == 0 || entry_bits >= 32 {
            bail!("Missing CDIC dictionary records for HUFF/CDIC MOBI.");
        }

        Ok(Self {
            dict1,
            dict2,
            cdics,
            entry_bits,
        })
    }

    fn decompress_record(&self, src: &[u8], out: &mut Vec<u8>) -> Result<()> {
        self.decode_slice(src, out, 0)
    }

    fn decode_slice(&self, src: &[u8], out: &mut Vec<u8>, depth: usize) -> Result<()> {
        if depth > 32 {
            bail!("HUFF/CDIC recursion limit exceeded.");
        }
        let mut bits_left = src.len() * 8;
        let mut bit_pos = 0usize;

        while bits_left > 0 {
            let val = read_u64_be_bits(src, bit_pos);
            let top = (val >> 56) as usize;
            let d1 = self.dict1[top];
            let mut codelen = (d1 & 0x1F) as usize;
            let term = (d1 & 0x80) != 0;
            let mut maxcode = (d1 >> 8) as u64;

            if !term {
                while codelen < 32 {
                    let pair = self.dict2[codelen];
                    maxcode = pair & 0xFFFF_FFFF;
                    let code = val >> (64 - codelen);
                    if code >= (pair >> 32) {
                        break;
                    }
                    codelen += 1;
                }
            }
            if codelen == 0 || codelen > bits_left {
                break;
            }
            let code = val >> (64 - codelen);
            let slice_idx = maxcode.saturating_sub(code) as usize;
            bit_pos += codelen;
            bits_left -= codelen;

            let cdic_idx = slice_idx >> self.entry_bits;
            let entry_idx = slice_idx & ((1 << self.entry_bits) - 1);
            let Some(cdic) = self.cdics.get(cdic_idx).copied() else {
                break;
            };
            let off_pos = 16 + entry_idx * 2;
            if off_pos + 2 > cdic.len() {
                break;
            }
            let entry_off = 16 + be_u16(cdic, off_pos) as usize;
            if entry_off + 2 > cdic.len() {
                break;
            }
            let blen_raw = be_u16(cdic, entry_off);
            let flag = (blen_raw & 0x8000) != 0;
            let blen = (blen_raw & 0x7FFF) as usize;
            let Some(slice) = cdic.get(entry_off + 2..entry_off + 2 + blen) else {
                break;
            };
            if flag {
                out.extend_from_slice(slice);
            } else {
                self.decode_slice(slice, out, depth + 1)?;
            }
        }
        Ok(())
    }
}

fn read_u64_be_bits(src: &[u8], bit_pos: usize) -> u64 {
    let byte_idx = bit_pos / 8;
    let bit_off = bit_pos % 8;
    let mut raw = 0u64;
    for j in 0..9 {
        let b = src.get(byte_idx + j).copied().unwrap_or(0) as u64;
        if j < 8 {
            raw = (raw << 8) | b;
        } else if bit_off > 0 {
            raw = (raw << bit_off) | (b >> (8 - bit_off));
        }
    }
    if bit_off > 0 && src.get(byte_idx + 8).is_none() {
        raw <<= bit_off;
    }
    raw
}

enum MobiParsedElement {
    PageBreak,
    SceneBreak,
    Heading { level: u8, text: String, style: Option<BlockStyle> },
    Paragraph { text: String, spans: Vec<InlineSpan>, indent: bool, style: Option<BlockStyle> },
    Blockquote { text: String, spans: Vec<InlineSpan>, style: Option<BlockStyle> },
    Code { text: String },
    Image { recindex: u32 },
}

#[allow(clippy::too_many_arguments)]
fn build_mobi_chapters(
    book_id: &str,
    title: &str,
    author: Option<String>,
    language_hint: Option<&str>,
    html: &str,
    image_by_recindex: &HashMap<u32, (String, f32)>,
    cover_rel_path: Option<String>,
    assets: Vec<ExtractedAsset>,
) -> Result<IngestedBook> {
    let mut acc = ChapterAccumulator::new(title, MAX_WORDS_PER_MOBI_CHAPTER);
    for el in scan_mobi_html(html) {
        match el {
            MobiParsedElement::PageBreak => acc.page_break(),
            MobiParsedElement::Heading { level, text, style } => {
                let split = acc.has_body_content();
                acc.push_heading_styled(level, text, style, split);
            }
            MobiParsedElement::Paragraph { text, spans, indent, style } => {
                acc.push_paragraph_styled(text, spans, indent, style);
            }
            MobiParsedElement::Blockquote { text, spans, style } => {
                let words = text.split_whitespace().count() as u32;
                acc.push_block(
                    SemanticBlock::Blockquote {
                        id: 0,
                        text,
                        spans,
                        style,
                        source_map: Vec::new(),
                    },
                    words,
                );
            }
            MobiParsedElement::Code { text } => {
                let words = text.split_whitespace().count() as u32;
                acc.push_block(
                    SemanticBlock::CodeBlock {
                        id: 0,
                        text,
                        preserve_newlines: true,
                        source_map: Vec::new(),
                    },
                    words,
                );
            }
            MobiParsedElement::SceneBreak => acc.push_scene_break(),
            MobiParsedElement::Image { recindex } => {
                if let Some((rel_path, aspect_ratio)) = image_by_recindex.get(&recindex) {
                    acc.push_block(
                        SemanticBlock::HybridFigure {
                            id: 0,
                            kind: HybridKind::Figure,
                            source_page: 0,
                            crop_rect: NormRect::full_page(),
                            asset_rel_path: Some(rel_path.clone()),
                            aspect_ratio: *aspect_ratio,
                            invert_in_dark_mode: false,
                            caption: None,
                            source_map: Vec::new(),
                        },
                        0,
                    );
                }
            }
        }
    }
    acc.finish(
        book_id,
        author,
        language_hint,
        BookSourceFormat::Mobi,
        cover_rel_path,
        assets,
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ActiveContainer {
    Paragraph,
    Heading(u8),
    Blockquote,
    Code,
}

#[derive(Default, Clone, Copy)]
struct InlineFlags {
    bold: bool,
    italic: bool,
    mono: bool,
    sup: bool,
}

impl InlineFlags {
    fn span_style(self) -> SpanStyle {
        if self.mono {
            return SpanStyle::Monospace;
        }
        if self.sup && !self.bold && !self.italic {
            return SpanStyle::Superscript;
        }
        match (self.bold, self.italic) {
            (true, true) => SpanStyle::BoldItalic,
            (true, false) => SpanStyle::Bold,
            (false, true) => SpanStyle::Italic,
            (false, false) => SpanStyle::Normal,
        }
    }
}

/// Lenient HTML 3.2/4 + Mobipocket `<mbp:*>` scanner handling unclosed `<p>`, `<br>`, `<img>`,
/// inline `<style>`, `<center>`, `align`, `class`, `style`, and `<font color>`.
fn scan_mobi_html(html: &str) -> Vec<MobiParsedElement> {
    let mut elements = Vec::new();
    let mut flags = InlineFlags::default();
    let mut skip_depth = 0usize;
    let mut in_style = false;
    let mut style_buf = String::new();
    let mut stylesheet = Stylesheet::default();
    let mut dom_stack: Vec<DomNode> = Vec::new();
    let mut container: Option<(ActiveContainer, ComputedStyle)> = None;
    let mut builder = RichTextBuilder::new(false);

    let flush_active =
        |container: &mut Option<(ActiveContainer, ComputedStyle)>,
         builder: &mut RichTextBuilder,
         elements: &mut Vec<MobiParsedElement>| {
            let cur = container.take();
            let old = std::mem::replace(builder, RichTextBuilder::new(false));
            let (text, spans) = old.finish();
            if text.trim().is_empty() {
                return;
            }
            let (kind, computed) =
                cur.unwrap_or((ActiveContainer::Paragraph, ComputedStyle::default()));
            let style = computed.to_block_style();
            let is_display_like = matches!(
                computed.align,
                Some(BlockAlign::Center | BlockAlign::End)
            ) || computed.bold == Some(true)
                || computed.font_scale.is_some_and(|s| s >= 1.15)
                || computed.color.is_some();
            let indent = computed.text_indent.unwrap_or(!is_display_like);
            match kind {
                ActiveContainer::Heading(level) => {
                    elements.push(MobiParsedElement::Heading { level, text, style });
                }
                ActiveContainer::Blockquote => {
                    elements.push(MobiParsedElement::Blockquote { text, spans, style });
                }
                ActiveContainer::Code => {
                    elements.push(MobiParsedElement::Code { text });
                }
                ActiveContainer::Paragraph => {
                    elements.push(MobiParsedElement::Paragraph {
                        text,
                        spans,
                        indent,
                        style,
                    });
                }
            }
        };

    let bytes = html.as_bytes();
    let mut pos = 0usize;
    while pos < bytes.len() {
        if bytes[pos] == b'<' {
            let Some(rel_end) = html[pos..].find('>') else {
                break;
            };
            let raw_tag = html[pos + 1..pos + rel_end].trim();
            pos += rel_end + 1;

            if raw_tag.starts_with('!') || raw_tag.starts_with('?') {
                continue;
            }
            let is_closing = raw_tag.starts_with('/');
            let is_self_closing = raw_tag.ends_with('/');
            let inner = raw_tag.trim_start_matches('/').trim_end_matches('/').trim();
            let tag_name = inner
                .split(|c: char| c.is_whitespace() || c == '/')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();

            if is_closing {
                if tag_name == "style" && in_style {
                    in_style = false;
                    if !style_buf.trim().is_empty() {
                        stylesheet.parse_and_append(&style_buf);
                    }
                    style_buf.clear();
                    skip_depth = skip_depth.saturating_sub(1);
                    continue;
                }
                if matches!(tag_name.as_str(), "head" | "script" | "title") {
                    skip_depth = skip_depth.saturating_sub(1);
                    continue;
                }
                if skip_depth > 0 {
                    continue;
                }
                match tag_name.as_str() {
                    "b" | "strong" => flags.bold = false,
                    "i" | "em" | "cite" => flags.italic = false,
                    "code" | "tt" | "kbd" => flags.mono = false,
                    "sup" => flags.sup = false,
                    "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "p" | "div" | "blockquote"
                    | "pre" | "li" | "center" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                    }
                    _ => {}
                }
                if let Some(idx) = dom_stack.iter().rposition(|n| n.tag == tag_name) {
                    dom_stack.truncate(idx);
                }
            } else {
                if tag_name == "style" {
                    in_style = true;
                    style_buf.clear();
                    skip_depth += 1;
                    continue;
                }
                if matches!(tag_name.as_str(), "head" | "script" | "title") {
                    skip_depth += 1;
                    continue;
                }
                if skip_depth > 0 {
                    continue;
                }

                let is_void = is_self_closing
                    || matches!(tag_name.as_str(), "br" | "hr" | "img" | "mbp:pagebreak");
                let computed = compute_mobi_tag_style(
                    &stylesheet,
                    &mut dom_stack,
                    &tag_name,
                    inner,
                    is_void,
                );

                match tag_name.as_str() {
                    "mbp:pagebreak" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        elements.push(MobiParsedElement::PageBreak);
                    }
                    "hr" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        elements.push(MobiParsedElement::SceneBreak);
                    }
                    "br" => builder.push_newline(),
                    "img" => {
                        if let Some(recindex) = extract_img_recindex(inner) {
                            flush_active(&mut container, &mut builder, &mut elements);
                            elements.push(MobiParsedElement::Image { recindex });
                        }
                    }
                    "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        let lvl = tag_name[1..2].parse::<u8>().unwrap_or(2).min(4);
                        container = Some((ActiveContainer::Heading(lvl), computed));
                    }
                    "blockquote" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        container = Some((ActiveContainer::Blockquote, computed));
                    }
                    "pre" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        container = Some((ActiveContainer::Code, computed));
                        builder = RichTextBuilder::new(true);
                    }
                    "p" | "div" | "li" | "center" => {
                        flush_active(&mut container, &mut builder, &mut elements);
                        container = Some((ActiveContainer::Paragraph, computed));
                    }
                    "b" | "strong" => flags.bold = true,
                    "i" | "em" | "cite" => flags.italic = true,
                    "code" | "tt" | "kbd" => flags.mono = true,
                    "sup" => flags.sup = true,
                    _ => {}
                }
            }
        } else {
            let rel_next = html[pos..].find('<').unwrap_or(html.len() - pos);
            let text_chunk = &html[pos..pos + rel_next];
            pos += rel_next;
            if in_style {
                style_buf.push_str(text_chunk);
                continue;
            }
            if skip_depth > 0 {
                continue;
            }
            if container.is_none() && !text_chunk.trim().is_empty() {
                let st = dom_stack.last().map(|n| n.style.clone()).unwrap_or_default();
                container = Some((ActiveContainer::Paragraph, st));
            }
            let decoded = decode_html_entities(text_chunk);
            builder.push_str(&decoded, flags.span_style());
        }
    }

    flush_active(&mut container, &mut builder, &mut elements);
    elements
}

fn compute_mobi_tag_style(
    stylesheet: &Stylesheet,
    dom_stack: &mut Vec<DomNode>,
    tag_name: &str,
    inner: &str,
    is_void: bool,
) -> ComputedStyle {
    let classes = extract_html_attr(inner, "class")
        .map(|c| c.split_whitespace().map(|s| s.to_ascii_lowercase()).collect())
        .unwrap_or_default();
    let id = extract_html_attr(inner, "id").map(|s| s.to_ascii_lowercase());
    let inline_css = extract_html_attr(inner, "style");
    dom_stack.push(DomNode {
        tag: tag_name.to_string(),
        classes,
        id,
        style: ComputedStyle::default(),
    });
    let mut st = stylesheet.compute_style(dom_stack, inline_css.as_deref());
    if tag_name == "center" {
        st.align = Some(BlockAlign::Center);
    } else if let Some(al) = extract_html_attr(inner, "align") {
        match al.trim().to_ascii_lowercase().as_str() {
            "center" => st.align = Some(BlockAlign::Center),
            "left" | "start" => st.align = Some(BlockAlign::Start),
            "right" | "end" => st.align = Some(BlockAlign::End),
            "justify" => st.align = Some(BlockAlign::Justify),
            _ => {}
        }
    }
    if tag_name == "font" {
        if let Some(col) = extract_html_attr(inner, "color").and_then(|c| parse_css_color(&c)) {
            st.color = Some(col);
        }
    }
    if let Some(top) = dom_stack.last_mut() {
        top.style = st.clone();
    }
    if is_void {
        dom_stack.pop();
    }
    st
}

fn extract_html_attr(tag_inner: &str, name: &str) -> Option<String> {
    let lower = tag_inner.to_ascii_lowercase();
    let needle = format!("{name}=");
    let mut search_from = 0;
    while let Some(rel) = lower[search_from..].find(&needle) {
        let idx = search_from + rel;
        let prev_ok = idx == 0 || tag_inner.as_bytes()[idx - 1].is_ascii_whitespace();
        if !prev_ok {
            search_from = idx + needle.len();
            continue;
        }
        let after = tag_inner[idx + needle.len()..].trim_start();
        let first = after.chars().next()?;
        if first == '"' || first == '\'' {
            let rest = &after[1..];
            let end = rest.find(first)?;
            return Some(rest[..end].to_string());
        }
        return Some(
            after
                .chars()
                .take_while(|c| !c.is_ascii_whitespace())
                .collect(),
        );
    }
    None
}

fn extract_img_recindex(tag_inner: &str) -> Option<u32> {
    let lower = tag_inner.to_ascii_lowercase();
    let idx = lower.find("recindex=")?;
    let after = tag_inner[idx + 9..].trim_start_matches(['"', '\'', ' ']);
    let digits: String = after.chars().take_while(|c| c.is_ascii_digit()).collect();
    digits.parse::<u32>().ok().filter(|&n| n > 0)
}

fn decode_html_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut pos = 0usize;
    while let Some(rel_amp) = input[pos..].find('&') {
        out.push_str(&input[pos..pos + rel_amp]);
        let rest = &input[pos + rel_amp + 1..];
        if let Some(semi) = rest.find(';').filter(|&s| s <= 12) {
            let entity = &rest[..semi];
            if let Some(num_ch) = decode_numeric_entity(entity) {
                out.push(num_ch);
            } else if let Some(named) = decode_xml_entity(entity) {
                out.push_str(&named);
            } else {
                out.push('&');
                out.push_str(entity);
                out.push(';');
            }
            pos += rel_amp + 1 + semi + 1;
        } else {
            out.push('&');
            pos += rel_amp + 1;
        }
    }
    out.push_str(&input[pos..]);
    out
}

fn decode_numeric_entity(entity: &str) -> Option<char> {
    if let Some(hex) = entity.strip_prefix("#x").or_else(|| entity.strip_prefix("#X")) {
        u32::from_str_radix(hex, 16).ok().and_then(char::from_u32)
    } else if let Some(dec) = entity.strip_prefix('#') {
        dec.parse::<u32>().ok().and_then(char::from_u32)
    } else {
        None
    }
}

fn decode_mobi_bytes(bytes: &[u8], encoding: u32) -> String {
    if encoding == 65001 {
        String::from_utf8_lossy(bytes).into_owned()
    } else {
        decode_cp1252(bytes)
    }
}

fn lcid_to_bcp47(locale: u32) -> Option<String> {
    let primary = locale & 0xFF;
    let code = match primary {
        0x01 => "ar",
        0x07 => "de",
        0x09 => "en",
        0x0A => "es",
        0x0C => "fr",
        0x10 => "it",
        0x16 => "pt",
        0x19 => "ru",
        0x20 => "ur",
        0x39 => "hi",
        0x45 => "bn",
        0x49 => "ta",
        0x4A => "te",
        0x4B => "kn",
        0x4C => "ml",
        0x4E => "mr",
        _ => return None,
    };
    Some(code.to_string())
}

fn is_supported_image(bytes: &[u8]) -> bool {
    bytes.starts_with(&[0xFF, 0xD8, 0xFF])
        || bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A])
        || bytes.starts_with(b"GIF87a")
        || bytes.starts_with(b"GIF89a")
        || (bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP")
}

fn be_u16(bytes: &[u8], off: usize) -> u16 {
    bytes
        .get(off..off + 2)
        .map(|s| u16::from_be_bytes([s[0], s[1]]))
        .unwrap_or(0)
}

fn be_u32(bytes: &[u8], off: usize) -> u32 {
    bytes
        .get(off..off + 4)
        .map(|s| u32::from_be_bytes([s[0], s[1], s[2], s[3]]))
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ingest::sniff_book_format;

    #[test]
    fn parses_synthetic_palmdoc_mobi_with_exth_and_cover() {
        let dir = std::env::temp_dir().join("kadambari_test_mobi");
        let _ = fs::create_dir_all(&dir);
        let path = dir.join("sample.mobi");

        // Build Record 1: uncompressed HTML with heading, bold/italic, pagebreak, and image recindex=1
        let html = "<html><body><h1>Prologue</h1><p>Welcome <b>aboard</b> the <i>ship</i>.<mbp:pagebreak><h1>Chapter 1</h1><p>Journey begins.<img recindex=\"1\"></body></html>";
        let rec1 = html.as_bytes().to_vec();

        // Record 2: minimal valid 1x1 PNG image
        let rec2: Vec<u8> = vec![
            0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, b'I', b'H', b'D', b'R',
            0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0, 0, 0, 0, 0,
        ];

        // Build Record 0: 16-byte PalmDOC + 232-byte MOBI + EXTH (Author=Ada, Title=Ocean)
        let title_bytes = b"Ocean Odyssey";
        let author_bytes = b"Ada Lovelace";
        let mut exth = Vec::new();
        exth.extend_from_slice(b"EXTH");
        let exth_recs_len = (8 + author_bytes.len()) + (8 + title_bytes.len()) + (8 + 4);
        exth.extend_from_slice(&(12 + exth_recs_len as u32).to_be_bytes());
        exth.extend_from_slice(&3u32.to_be_bytes());
        exth.extend_from_slice(&100u32.to_be_bytes());
        exth.extend_from_slice(&(8 + author_bytes.len() as u32).to_be_bytes());
        exth.extend_from_slice(author_bytes);
        exth.extend_from_slice(&503u32.to_be_bytes());
        exth.extend_from_slice(&(8 + title_bytes.len() as u32).to_be_bytes());
        exth.extend_from_slice(title_bytes);
        exth.extend_from_slice(&201u32.to_be_bytes()); // CoverOffset = 0
        exth.extend_from_slice(&12u32.to_be_bytes());
        exth.extend_from_slice(&0u32.to_be_bytes());

        let mobi_hdr_len = 232usize;
        let mut rec0 = vec![0u8; 16 + mobi_hdr_len + exth.len()];
        rec0[0..2].copy_from_slice(&1u16.to_be_bytes()); // compression = none
        rec0[4..8].copy_from_slice(&(rec1.len() as u32).to_be_bytes());
        rec0[8..10].copy_from_slice(&1u16.to_be_bytes()); // 1 text record
        rec0[10..12].copy_from_slice(&4096u16.to_be_bytes());
        rec0[16..20].copy_from_slice(b"MOBI");
        rec0[20..24].copy_from_slice(&(mobi_hdr_len as u32).to_be_bytes());
        rec0[28..32].copy_from_slice(&65001u32.to_be_bytes()); // UTF-8
        rec0[92..96].copy_from_slice(&0x0409u32.to_be_bytes()); // en
        rec0[108..112].copy_from_slice(&2u32.to_be_bytes()); // first_image_index = record 2
        rec0[128..132].copy_from_slice(&0x40u32.to_be_bytes()); // has EXTH
        rec0[16 + mobi_hdr_len..].copy_from_slice(&exth);

        // PalmDB header (78 bytes + 3 * 8 bytes)
        let num_records = 3u16;
        let table_len = 78 + (num_records as usize) * 8;
        let off0 = table_len as u32;
        let off1 = off0 + rec0.len() as u32;
        let off2 = off1 + rec1.len() as u32;
        let mut pdb = vec![0u8; table_len];
        pdb[60..68].copy_from_slice(b"BOOKMOBI");
        pdb[76..78].copy_from_slice(&num_records.to_be_bytes());
        pdb[78..82].copy_from_slice(&off0.to_be_bytes());
        pdb[86..90].copy_from_slice(&off1.to_be_bytes());
        pdb[94..98].copy_from_slice(&off2.to_be_bytes());
        pdb.extend_from_slice(&rec0);
        pdb.extend_from_slice(&rec1);
        pdb.extend_from_slice(&rec2);
        fs::write(&path, &pdb).unwrap();

        assert_eq!(sniff_book_format(&path).unwrap(), BookSourceFormat::Mobi);
        let parsed = parse_mobi_book("m-1", &path, "Fallback").unwrap();
        assert_eq!(parsed.compiled.manifest.source_format, BookSourceFormat::Mobi);
        assert_eq!(parsed.compiled.manifest.title, "Ocean Odyssey");
        assert_eq!(parsed.compiled.manifest.author.as_deref(), Some("Ada Lovelace"));
        assert_eq!(parsed.compiled.chapters.len(), 2);
        assert!(parsed.cover_rel_path.is_some());
        assert_eq!(parsed.assets.len(), 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn decompresses_palmdoc_lz77_sequences() {
        // literal "abcd", then back-ref dist=4 len=3 (0x8020 = dist 4, len 0+3=3) -> "abcdabc"
        let src = [0x04, b'a', b'b', b'c', b'd', 0x80, 0x20, 0xC0 | b'!'];
        let mut out = Vec::new();
        decompress_palmdoc_lz77(&src, &mut out);
        assert_eq!(out, b"abcdabc a");
    }
}
