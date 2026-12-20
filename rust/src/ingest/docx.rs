use super::{
    count_blocks_words, decode_xml_entity, ext_from_media_or_path, extract_image_dimensions,
    normalize_zip_path, sanitize_title, ExtractedAsset, IngestedBook, RichTextBuilder,
};
use crate::lang::detect_language_and_rtl;
use crate::model::{
    BookManifest, BookSourceFormat, ChapterDoc, ChapterMeta, FootnotePayload, HybridKind, NormRect,
    ReflowConfig, SemanticBlock, SpanStyle, SplitStrategyUsed, TocNode,
};
use crate::pipeline::chapters::CompiledBook;
use anyhow::{bail, Context, Result};
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use zip::ZipArchive;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ParaRole {
    Paragraph,
    Heading(u8),
    Blockquote,
    Code,
}

#[derive(Debug, Clone)]
struct StyleDef {
    name: String,
    based_on: Option<String>,
}

#[derive(Debug, Default)]
struct RunFormat {
    bold: bool,
    italic: bool,
    mono: bool,
    sup: bool,
}

impl RunFormat {
    fn span_style(&self) -> SpanStyle {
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

enum RawDocBlock {
    Heading { level: u8, text: String },
    Paragraph {
        text: String,
        spans: Vec<crate::model::InlineSpan>,
        indent: bool,
    },
    Blockquote {
        text: String,
        spans: Vec<crate::model::InlineSpan>,
    },
    Code { text: String },
    Figure {
        asset_rel_path: String,
        aspect_ratio: f32,
        caption: Option<String>,
    },
    SceneBreak,
    FootnoteUsed(String),
}

/// Parses an unencrypted OOXML `.docx` document into Kadambari's canonical bundle.
pub fn parse_docx_book(book_id: &str, path: &Path, fallback_title: &str) -> Result<IngestedBook> {
    let file = File::open(path).with_context(|| format!("Failed opening {}", path.display()))?;
    let mut zip = ZipArchive::new(file).context("Invalid DOCX archive (not a valid ZIP file)")?;

    if zip.by_name("EncryptedPackage").is_ok() {
        bail!("Password-protected Word documents cannot be opened offline.");
    }

    let doc_xml = read_zip_string(&mut zip, "word/document.xml")
        .context("Missing word/document.xml inside DOCX archive")?;

    let (core_title, core_author, core_lang) = read_zip_string(&mut zip, "docProps/core.xml")
        .ok()
        .map(|xml| parse_core_metadata(&xml))
        .unwrap_or_default();

    let rels = read_zip_string(&mut zip, "word/_rels/document.xml.rels")
        .ok()
        .map(|xml| parse_rels(&xml))
        .unwrap_or_default();

    let style_roles = read_zip_string(&mut zip, "word/styles.xml")
        .ok()
        .map(|xml| parse_styles_roles(&xml))
        .unwrap_or_default();

    let footnote_texts = read_zip_string(&mut zip, "word/footnotes.xml")
        .ok()
        .map(|xml| parse_footnotes(&xml))
        .unwrap_or_default();

    let mut assets: Vec<ExtractedAsset> = Vec::new();
    let mut cover_rel_path: Option<String> = None;
    let raw_blocks = parse_document_xml(
        &doc_xml,
        &mut zip,
        &rels,
        &style_roles,
        &mut assets,
        &mut cover_rel_path,
    );

    let first_h1 = raw_blocks.iter().find_map(|b| match b {
        RawDocBlock::Heading { level: 1, text } => Some(text.clone()),
        _ => None,
    });
    let title = sanitize_title(
        core_title
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or(first_h1.as_deref())
            .unwrap_or(""),
        fallback_title,
    );
    let author = core_author
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let language = core_lang
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("en")
        .to_string();

    let has_chapter_headings = raw_blocks
        .iter()
        .any(|b| matches!(b, RawDocBlock::Heading { level, .. } if *level <= 2));

    let (chapters, chapter_metas, toc) = build_chapters_from_blocks(
        raw_blocks,
        &footnote_texts,
        has_chapter_headings,
        &title,
    );

    let total_words: u32 = chapter_metas.iter().map(|c| c.word_count).sum();
    let total_source_pages = chapters.len() as u32;
    let strategy_used = if has_chapter_headings {
        SplitStrategyUsed::Tier2TypographicHeadings
    } else {
        SplitStrategyUsed::Tier3MonolithicChunks
    };

    let (resolved_language, is_rtl) = detect_language_and_rtl(
        Some(&language),
        chapters
            .iter()
            .flat_map(|ch| ch.blocks.iter().map(SemanticBlock::text)),
        doc_xml.contains("<w:bidi") || doc_xml.contains("<w:rtl"),
    );

    Ok(IngestedBook {
        compiled: CompiledBook {
            manifest: BookManifest {
                schema_version: 1,
                book_id: book_id.to_string(),
                title,
                author,
                language: resolved_language,
                is_rtl,
                source_format: BookSourceFormat::Docx,
                total_source_pages,
                total_words,
                strategy_used,
                reflow_config: ReflowConfig::default(),
                toc,
                chapters: chapter_metas,
            },
            chapters,
        },
        cover_rel_path,
        assets,
    })
}

fn parse_core_metadata(xml: &str) -> (Option<String>, Option<String>, Option<String>) {
    let mut reader = Reader::from_str(xml);
    let mut active: Option<&'static str> = None;
    let mut buf = String::new();
    let mut title = None;
    let mut author = None;
    let mut lang = None;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                active = match e.local_name().as_ref() {
                    "title" => Some("title"),
                    "creator" => Some("creator"),
                    "language" => Some("language"),
                    _ => None,
                };
                buf.clear();
            }
            Ok(Event::Text(t)) if active.is_some() => {
                buf.push_str(&t);
            }
            Ok(Event::GeneralRef(r)) if active.is_some() => push_ref(&r, &mut buf),
            Ok(Event::End(_)) if active.is_some() => {
                let v = buf.trim().to_string();
                if !v.is_empty() {
                    match active {
                        Some("title") if title.is_none() => title = Some(v),
                        Some("creator") if author.is_none() => author = Some(v),
                        Some("language") if lang.is_none() => lang = Some(v),
                        _ => {}
                    }
                }
                active = None;
                buf.clear();
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    (title, author, lang)
}

fn parse_rels(xml: &str) -> HashMap<String, String> {
    let mut rels = HashMap::new();
    let mut reader = Reader::from_str(xml);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e) | Event::Empty(e))
                if e.local_name().as_ref() == "Relationship" =>
            {
                if let (Some(id), Some(target)) = (attr_val(&e, "Id"), attr_val(&e, "Target")) {
                    let norm = normalize_zip_path("word", &target);
                    rels.insert(id, norm);
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    rels
}

fn parse_styles_roles(xml: &str) -> HashMap<String, ParaRole> {
    let mut defs: HashMap<String, StyleDef> = HashMap::new();
    let mut reader = Reader::from_str(xml);
    let mut cur_id: Option<String> = None;
    let mut cur_name: Option<String> = None;
    let mut cur_based_on: Option<String> = None;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) if e.local_name().as_ref() == "style" => {
                cur_id = attr_val(&e, "styleId");
                cur_name = None;
                cur_based_on = None;
            }
            Ok(Event::Empty(e) | Event::Start(e)) if cur_id.is_some() => {
                match e.local_name().as_ref() {
                    "name" => cur_name = attr_val(&e, "val"),
                    "basedOn" => cur_based_on = attr_val(&e, "val"),
                    _ => {}
                }
            }
            Ok(Event::End(e)) if e.local_name().as_ref() == "style" => {
                if let Some(id) = cur_id.take() {
                    let name = cur_name.take().unwrap_or_else(|| id.clone());
                    defs.insert(
                        id,
                        StyleDef {
                            name,
                            based_on: cur_based_on.take(),
                        },
                    );
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    let mut roles = HashMap::new();
    for id in defs.keys() {
        roles.insert(id.clone(), resolve_style_role(id, &defs, 0));
    }
    roles
}

fn resolve_style_role(id: &str, defs: &HashMap<String, StyleDef>, depth: u8) -> ParaRole {
    if let Some(role) = classify_style_name(id) {
        return role;
    }
    if depth >= 6 {
        return ParaRole::Paragraph;
    }
    if let Some(def) = defs.get(id) {
        if let Some(role) = classify_style_name(&def.name) {
            return role;
        }
        if let Some(parent) = &def.based_on {
            return resolve_style_role(parent, defs, depth + 1);
        }
    }
    ParaRole::Paragraph
}

fn classify_style_name(raw: &str) -> Option<ParaRole> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower == "title" || lower == "heading1" || lower == "heading 1" || lower == "chapter" {
        return Some(ParaRole::Heading(1));
    }
    if lower == "subtitle" || lower == "heading2" || lower == "heading 2" {
        return Some(ParaRole::Heading(2));
    }
    if lower.starts_with("heading") {
        let lvl = lower
            .trim_start_matches("heading")
            .trim()
            .parse::<u8>()
            .unwrap_or(3)
            .clamp(1, 6);
        return Some(ParaRole::Heading(lvl));
    }
    if lower.contains("quote") {
        return Some(ParaRole::Blockquote);
    }
    if lower.contains("code") || lower.contains("preformatted") {
        return Some(ParaRole::Code);
    }
    None
}

fn parse_footnotes(xml: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    let mut reader = Reader::from_str(xml);
    let mut active_id: Option<String> = None;
    let mut buf = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) if e.local_name().as_ref() == "footnote" => {
                let kind = attr_val(&e, "type");
                if !matches!(
                    kind.as_deref(),
                    Some("separator" | "continuationSeparator")
                ) {
                    active_id = attr_val(&e, "id");
                    buf.clear();
                }
            }
            Ok(Event::Text(t)) if active_id.is_some() => {
                buf.push_str(&t);
            }
            Ok(Event::GeneralRef(r)) if active_id.is_some() => push_ref(&r, &mut buf),
            Ok(Event::Empty(e)) if active_id.is_some() && e.local_name().as_ref() == "br" => {
                buf.push(' ');
            }
            Ok(Event::End(e)) if e.local_name().as_ref() == "footnote" => {
                if let Some(id) = active_id.take() {
                    let clean = buf.split_whitespace().collect::<Vec<_>>().join(" ");
                    if !clean.is_empty() {
                        map.insert(id, clean);
                    }
                }
                buf.clear();
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    map
}

struct DocxParserState<'a, 'z> {
    zip: &'z mut ZipArchive<File>,
    rels: &'a HashMap<String, String>,
    style_roles: &'a HashMap<String, ParaRole>,
    assets: &'a mut Vec<ExtractedAsset>,
    cover_rel_path: &'a mut Option<String>,
    extracted_rel_by_zip: HashMap<String, String>,
    next_img_idx: u32,
    out: Vec<RawDocBlock>,
    in_table: bool,
    in_tr: bool,
    table_row_builder: Option<RichTextBuilder>,
    tr_cell_count: usize,
    in_p: bool,
    p_role: ParaRole,
    is_list_item: bool,
    p_builder: RichTextBuilder,
    used_footnotes: Vec<String>,
    in_r: bool,
    in_r_pr: bool,
    in_t: bool,
    run_fmt: RunFormat,
}

impl<'a, 'z> DocxParserState<'a, 'z> {
    fn push_run_text(&mut self, raw: &str) {
        let style = self.run_fmt.span_style();
        if let Some(tb) = self.table_row_builder.as_mut() {
            tb.push_str(raw, style);
        } else if self.in_p {
            self.p_builder.push_str(raw, style);
        }
    }

    fn apply_run_prop(&mut self, tag: &str, e: &BytesStart<'_>) {
        match tag {
            "b" => self.run_fmt.bold = attr_val(e, "val").as_deref() != Some("0"),
            "i" => self.run_fmt.italic = attr_val(e, "val").as_deref() != Some("0"),
            "vertAlign" if attr_val(e, "val").as_deref() == Some("superscript") => {
                self.run_fmt.sup = true;
            }
            "rFonts" => {
                if let Some(f) = attr_val(e, "ascii").or_else(|| attr_val(e, "hAnsi")) {
                    let lower = f.to_ascii_lowercase();
                    if lower.contains("mono")
                        || lower.contains("courier")
                        || lower.contains("consolas")
                        || lower.contains("menlo")
                    {
                        self.run_fmt.mono = true;
                    }
                }
            }
            _ => {}
        }
    }

    fn apply_p_prop(&mut self, tag: &str, e: &BytesStart<'_>) {
        if tag == "pStyle" {
            if let Some(val) = attr_val(e, "val") {
                self.p_role = self
                    .style_roles
                    .get(&val)
                    .copied()
                    .or_else(|| classify_style_name(&val))
                    .unwrap_or(ParaRole::Paragraph);
            }
        } else if tag == "numPr" {
            self.is_list_item = true;
        }
    }

    fn handle_image(&mut self, e: &BytesStart<'_>) {
        if let Some(fig) = try_extract_docx_image(
            e,
            self.zip,
            self.rels,
            &mut self.extracted_rel_by_zip,
            self.assets,
            &mut self.next_img_idx,
            self.cover_rel_path,
        ) {
            self.out.push(fig);
        }
    }

    fn on_start(&mut self, e: &BytesStart<'_>) {
        let tag = e.local_name();
        match tag.as_ref() {
            "tbl" => self.in_table = true,
            "tr" if self.in_table => {
                self.in_tr = true;
                self.tr_cell_count = 0;
                self.table_row_builder = Some(RichTextBuilder::new(false));
            }
            "tc" if self.in_tr => {
                if self.tr_cell_count > 0 {
                    if let Some(tb) = self.table_row_builder.as_mut() {
                        tb.push_str(" | ", SpanStyle::Normal);
                    }
                }
                self.tr_cell_count += 1;
            }
            "p" if !self.in_tr => {
                self.in_p = true;
                self.p_role = ParaRole::Paragraph;
                self.is_list_item = false;
                self.p_builder = RichTextBuilder::new(false);
                self.used_footnotes.clear();
            }
            t @ ("pStyle" | "numPr") if self.in_p => self.apply_p_prop(t, e),
            "r" if self.in_p || self.in_tr => {
                self.in_r = true;
                self.run_fmt = RunFormat::default();
            }
            "rPr" if self.in_r => self.in_r_pr = true,
            t @ ("b" | "i" | "vertAlign" | "rFonts") if self.in_r_pr => self.apply_run_prop(t, e),
            "t" | "delText" if self.in_r => self.in_t = true,
            "blip" | "imagedata" => self.handle_image(e),
            _ => {}
        }
    }

    fn on_empty(&mut self, e: &BytesStart<'_>) {
        let tag = e.local_name();
        match tag.as_ref() {
            t @ ("pStyle" | "numPr") if self.in_p => self.apply_p_prop(t, e),
            t @ ("b" | "i" | "vertAlign" | "rFonts") if self.in_r_pr => self.apply_run_prop(t, e),
            "tab" if self.in_r => self.push_run_text(" "),
            "br" if self.in_r || self.in_p => {
                if attr_val(e, "type").as_deref() == Some("page") {
                    self.out.push(RawDocBlock::SceneBreak);
                } else if self.in_p {
                    self.p_builder.push_newline();
                }
            }
            "footnoteReference" if self.in_r => {
                if let Some(fid) = attr_val(e, "id") {
                    let marker = format!("[{fid}]");
                    let span_style = SpanStyle::FootnoteRef {
                        footnote_id: fid.clone(),
                    };
                    if let Some(tb) = self.table_row_builder.as_mut() {
                        tb.push_str(&marker, span_style);
                    } else if self.in_p {
                        self.p_builder.push_str(&marker, span_style);
                    }
                    self.used_footnotes.push(fid);
                }
            }
            "blip" | "imagedata" => self.handle_image(e),
            _ => {}
        }
    }

    fn on_end(&mut self, local_tag: &str) {
        match local_tag {
            "t" | "delText" => self.in_t = false,
            "rPr" => self.in_r_pr = false,
            "r" => self.in_r = false,
            "p" if self.in_tr => {
                if let Some(tb) = self.table_row_builder.as_mut() {
                    tb.push_str(" ", SpanStyle::Normal);
                }
            }
            "tr" if self.in_table => {
                self.in_tr = false;
                if let Some(tb) = self.table_row_builder.take() {
                    let (text, spans) = tb.finish();
                    if !text.trim().is_empty() {
                        self.out.push(RawDocBlock::Paragraph {
                            text,
                            spans,
                            indent: false,
                        });
                    }
                }
            }
            "tbl" => self.in_table = false,
            "p" if self.in_p => self.flush_paragraph(),
            _ => {}
        }
    }

    fn flush_paragraph(&mut self) {
        self.in_p = false;
        let taken = std::mem::replace(&mut self.p_builder, RichTextBuilder::new(false));
        let (mut text, mut spans) = taken.finish();
        if text.trim().is_empty() {
            return;
        }
        match self.p_role {
            ParaRole::Heading(level) => self.out.push(RawDocBlock::Heading { level, text }),
            ParaRole::Blockquote => self.out.push(RawDocBlock::Blockquote { text, spans }),
            ParaRole::Code => self.out.push(RawDocBlock::Code { text }),
            ParaRole::Paragraph => {
                if self.is_list_item {
                    let prefix = "• ";
                    let shift = prefix.encode_utf16().count() as u32;
                    for sp in &mut spans {
                        sp.start += shift;
                        sp.end += shift;
                    }
                    text = format!("{prefix}{text}");
                }
                self.out.push(RawDocBlock::Paragraph {
                    text,
                    spans,
                    indent: !self.is_list_item,
                });
            }
        }
        for fid in self.used_footnotes.drain(..) {
            self.out.push(RawDocBlock::FootnoteUsed(fid));
        }
    }
}

fn parse_document_xml(
    xml: &str,
    zip: &mut ZipArchive<File>,
    rels: &HashMap<String, String>,
    style_roles: &HashMap<String, ParaRole>,
    assets: &mut Vec<ExtractedAsset>,
    cover_rel_path: &mut Option<String>,
) -> Vec<RawDocBlock> {
    let mut state = DocxParserState {
        zip,
        rels,
        style_roles,
        assets,
        cover_rel_path,
        extracted_rel_by_zip: HashMap::new(),
        next_img_idx: 1,
        out: Vec::new(),
        in_table: false,
        in_tr: false,
        table_row_builder: None,
        tr_cell_count: 0,
        in_p: false,
        p_role: ParaRole::Paragraph,
        is_list_item: false,
        p_builder: RichTextBuilder::new(false),
        used_footnotes: Vec::new(),
        in_r: false,
        in_r_pr: false,
        in_t: false,
        run_fmt: RunFormat::default(),
    };
    let mut reader = Reader::from_str(xml);

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => state.on_start(&e),
            Ok(Event::Empty(e)) => state.on_empty(&e),
            Ok(Event::Text(t)) if state.in_t => state.push_run_text(&t),
            Ok(Event::GeneralRef(r)) if state.in_t => {
                let mut s = String::new();
                push_ref(&r, &mut s);
                state.push_run_text(&s);
            }
            Ok(Event::End(e)) => state.on_end(e.local_name().as_ref()),
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    state.out
}

fn try_extract_docx_image(
    e: &BytesStart<'_>,
    zip: &mut ZipArchive<File>,
    rels: &HashMap<String, String>,
    extracted_rel_by_zip: &mut HashMap<String, String>,
    assets: &mut Vec<ExtractedAsset>,
    next_img_idx: &mut u32,
    cover_rel_path: &mut Option<String>,
) -> Option<RawDocBlock> {
    let rid = attr_val(e, "embed").or_else(|| attr_val(e, "id"))?;
    let zip_path = rels.get(&rid)?;
    let bytes = read_zip_bytes(zip, zip_path).ok()?;
    let dims = extract_image_dimensions(&bytes);
    if let Some((w, h)) = dims {
        if w < 16 || h < 16 {
            return None;
        }
    }
    let ext = ext_from_media_or_path(None, zip_path, &bytes);
    if ext == "svg" {
        return None;
    }

    if cover_rel_path.is_none() && bytes.len() > 8 * 1024 {
        let cover_name = format!("cover.{ext}");
        assets.push(ExtractedAsset {
            rel_path: cover_name.clone(),
            bytes: bytes.clone(),
        });
        *cover_rel_path = Some(cover_name);
    }

    let rel_path = if let Some(existing) = extracted_rel_by_zip.get(zip_path) {
        existing.clone()
    } else {
        let rel = format!("assets/img_{:04}.{ext}", *next_img_idx);
        *next_img_idx += 1;
        assets.push(ExtractedAsset {
            rel_path: rel.clone(),
            bytes,
        });
        extracted_rel_by_zip.insert(zip_path.clone(), rel.clone());
        rel
    };

    let aspect_ratio = dims
        .map(|(w, h)| (w as f32 / (h.max(1) as f32)).clamp(0.25, 4.0))
        .unwrap_or(1.4);

    Some(RawDocBlock::Figure {
        asset_rel_path: rel_path,
        aspect_ratio,
        caption: None,
    })
}

fn build_chapters_from_blocks(
    raw_blocks: Vec<RawDocBlock>,
    footnote_texts: &HashMap<String, String>,
    has_chapter_headings: bool,
    book_title: &str,
) -> (Vec<ChapterDoc>, Vec<ChapterMeta>, Vec<TocNode>) {
    let mut chapters: Vec<ChapterDoc> = Vec::new();
    let mut metas: Vec<ChapterMeta> = Vec::new();
    let mut toc: Vec<TocNode> = Vec::new();

    let mut cur_blocks: Vec<SemanticBlock> = Vec::new();
    let mut cur_footnotes: HashMap<String, FootnotePayload> = HashMap::new();
    let mut cur_title: Option<String> = None;
    let mut cur_words: u32 = 0;
    let mut next_block_id: u32 = 1;

    let flush_chapter = |chapters: &mut Vec<ChapterDoc>,
                         metas: &mut Vec<ChapterMeta>,
                         toc: &mut Vec<TocNode>,
                         cur_blocks: &mut Vec<SemanticBlock>,
                         cur_footnotes: &mut HashMap<String, FootnotePayload>,
                         cur_title: &mut Option<String>,
                         cur_words: &mut u32,
                         next_block_id: &mut u32| {
        if cur_blocks.is_empty() {
            return;
        }
        let ch_idx = chapters.len() as u32;
        let title = cur_title.take().unwrap_or_else(|| {
            if ch_idx == 0 {
                book_title.to_string()
            } else {
                format!("Section {}", ch_idx + 1)
            }
        });
        let blocks = std::mem::take(cur_blocks);
        let footnotes = std::mem::take(cur_footnotes);
        let wc = count_blocks_words(&blocks);
        let first_id = blocks[0].id();

        if !has_chapter_headings || !toc.iter().any(|t| t.chapter_index == ch_idx) {
            toc.push(TocNode {
                title: title.clone(),
                level: 1,
                chapter_index: ch_idx,
                target_block_id: first_id,
                children: Vec::new(),
            });
        }

        metas.push(ChapterMeta {
            chapter_index: ch_idx,
            title: title.clone(),
            word_count: wc,
            start_source_page: ch_idx,
            file_name: format!("chapters/ch_{:04}.json.zst", ch_idx + 1),
        });
        chapters.push(ChapterDoc {
            chapter_index: ch_idx,
            title,
            word_count: wc,
            blocks,
            footnotes,
        });
        *cur_words = 0;
        *next_block_id = 1;
    };

    for item in raw_blocks {
        match item {
            RawDocBlock::FootnoteUsed(fid) => {
                if let Some(txt) = footnote_texts.get(&fid) {
                    let ch_idx = chapters.len() as u32;
                    cur_footnotes.insert(
                        fid.clone(),
                        FootnotePayload {
                            marker: format!("[{fid}]"),
                            text: txt.clone(),
                            source_page: ch_idx,
                        },
                    );
                }
            }
            RawDocBlock::Heading { level, text } => {
                let split_here = has_chapter_headings && level <= 2 && cur_words >= 40;
                if split_here {
                    flush_chapter(
                        &mut chapters,
                        &mut metas,
                        &mut toc,
                        &mut cur_blocks,
                        &mut cur_footnotes,
                        &mut cur_title,
                        &mut cur_words,
                        &mut next_block_id,
                    );
                }
                let id = next_block_id;
                next_block_id += 1;
                if cur_title.is_none() {
                    cur_title = Some(text.clone());
                }
                let ch_idx = chapters.len() as u32;
                let node = TocNode {
                    title: text.clone(),
                    level,
                    chapter_index: ch_idx,
                    target_block_id: id,
                    children: Vec::new(),
                };
                if level > 1 {
                    if let Some(parent) = toc.last_mut() {
                        parent.children.push(node);
                    } else {
                        toc.push(node);
                    }
                } else {
                    toc.push(node);
                }
                cur_words += text.split_whitespace().count() as u32;
                cur_blocks.push(SemanticBlock::Heading {
                    id,
                    level,
                    text,
                    style: None,
                    source_map: Vec::new(),
                });
            }
            RawDocBlock::Paragraph { text, spans, indent } => {
                let wc = text.split_whitespace().count() as u32;
                if !has_chapter_headings && cur_words >= 2500 {
                    flush_chapter(
                        &mut chapters,
                        &mut metas,
                        &mut toc,
                        &mut cur_blocks,
                        &mut cur_footnotes,
                        &mut cur_title,
                        &mut cur_words,
                        &mut next_block_id,
                    );
                }
                let id = next_block_id;
                next_block_id += 1;
                cur_words += wc;
                cur_blocks.push(SemanticBlock::Paragraph {
                    id,
                    text,
                    spans,
                    indent,
                    style: None,
                    source_map: Vec::new(),
                });
            }
            RawDocBlock::Blockquote { text, spans } => {
                let id = next_block_id;
                next_block_id += 1;
                cur_words += text.split_whitespace().count() as u32;
                cur_blocks.push(SemanticBlock::Blockquote {
                    id,
                    text,
                    spans,
                    style: None,
                    source_map: Vec::new(),
                });
            }
            RawDocBlock::Code { text } => {
                let id = next_block_id;
                next_block_id += 1;
                cur_words += text.split_whitespace().count() as u32;
                cur_blocks.push(SemanticBlock::CodeBlock {
                    id,
                    text,
                    preserve_newlines: true,
                    source_map: Vec::new(),
                });
            }
            RawDocBlock::Figure {
                asset_rel_path,
                aspect_ratio,
                caption,
            } => {
                let id = next_block_id;
                next_block_id += 1;
                cur_blocks.push(SemanticBlock::HybridFigure {
                    id,
                    kind: HybridKind::Figure,
                    source_page: chapters.len() as u32,
                    crop_rect: NormRect::full_page(),
                    aspect_ratio,
                    invert_in_dark_mode: false,
                    caption,
                    asset_rel_path: Some(asset_rel_path),
                    source_map: Vec::new(),
                });
            }
            RawDocBlock::SceneBreak => {
                let id = next_block_id;
                next_block_id += 1;
                cur_blocks.push(SemanticBlock::SceneBreak {
                    id,
                    glyph: Some("* * *".to_string()),
                });
            }
        }
    }

    flush_chapter(
        &mut chapters,
        &mut metas,
        &mut toc,
        &mut cur_blocks,
        &mut cur_footnotes,
        &mut cur_title,
        &mut cur_words,
        &mut next_block_id,
    );

    if chapters.is_empty() {
        let fallback_blocks = vec![SemanticBlock::Paragraph {
            id: 1,
            text: "No readable paragraphs were found in this Word document.".to_string(),
            spans: Vec::new(),
            indent: false,
            style: None,
            source_map: Vec::new(),
        }];
        let wc = count_blocks_words(&fallback_blocks);
        chapters.push(ChapterDoc {
            chapter_index: 0,
            title: book_title.to_string(),
            word_count: wc,
            blocks: fallback_blocks,
            footnotes: HashMap::new(),
        });
        metas.push(ChapterMeta {
            chapter_index: 0,
            title: book_title.to_string(),
            word_count: wc,
            start_source_page: 0,
            file_name: "chapters/ch_0001.json.zst".to_string(),
        });
        toc.push(TocNode {
            title: book_title.to_string(),
            level: 1,
            chapter_index: 0,
            target_block_id: 1,
            children: Vec::new(),
        });
    }

    (chapters, metas, toc)
}

fn attr_val(e: &BytesStart<'_>, name: &str) -> Option<String> {
    e.attributes().flatten().find_map(|a| {
        (a.key.local_name().as_ref() == name)
            .then(|| {
                a.normalized_value(quick_xml::XmlVersion::Implicit1_0)
                    .ok()
                    .map(|v| v.into_owned())
            })
            .flatten()
    })
}

fn push_ref(r: &quick_xml::events::BytesRef<'_>, out: &mut String) {
    if let Ok(Some(ch)) = r.resolve_char_ref() {
        out.push(ch);
    } else if let Some(s) = decode_xml_entity(r.as_ref()) {
        out.push_str(&s);
    }
}

fn read_zip_bytes(zip: &mut ZipArchive<File>, target: &str) -> Result<Vec<u8>> {
    if let Ok(mut entry) = zip.by_name(target) {
        let mut buf = Vec::with_capacity(entry.size() as usize);
        entry.read_to_end(&mut buf)?;
        return Ok(buf);
    }
    let lower_target = target.to_ascii_lowercase();
    let matched = (0..zip.len()).find_map(|i| {
        zip.by_index(i).ok().and_then(|e| {
            e.name()
                .eq_ignore_ascii_case(&lower_target)
                .then(|| e.name().to_string())
        })
    });
    if let Some(exact) = matched {
        let mut entry = zip.by_name(&exact)?;
        let mut buf = Vec::with_capacity(entry.size() as usize);
        entry.read_to_end(&mut buf)?;
        return Ok(buf);
    }
    bail!("Entry not found in DOCX archive: {target}")
}

fn read_zip_string(zip: &mut ZipArchive<File>, target: &str) -> Result<String> {
    let bytes = read_zip_bytes(zip, target)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ingest::sniff_book_format;
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    #[test]
    fn sniffs_ole2_legacy_doc_cleanly() {
        let dir = std::env::temp_dir().join("kadambari_test_legacy_doc");
        let _ = std::fs::create_dir_all(&dir);
        let p = dir.join("legacy.doc");
        std::fs::write(&p, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0]).unwrap();
        assert_eq!(sniff_book_format(&p).unwrap(), BookSourceFormat::Doc);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_synthetic_docx_with_headings_spans_table_and_footnote() {
        let dir = std::env::temp_dir().join("kadambari_test_docx");
        let _ = std::fs::create_dir_all(&dir);
        let docx_path = dir.join("sample.docx");

        {
            let f = File::create(&docx_path).unwrap();
            let mut zw = ZipWriter::new(f);
            let opt = SimpleFileOptions::default();

            zw.start_file("[Content_Types].xml", opt).unwrap();
            zw.write_all(b"<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>").unwrap();

            zw.start_file("docProps/core.xml", opt).unwrap();
            zw.write_all(
                br#"<?xml version="1.0" encoding="UTF-8"?>
                <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">
                  <dc:title>Design Spec</dc:title>
                  <dc:creator>Grace Hopper</dc:creator>
                  <dc:language>en</dc:language>
                </cp:coreProperties>"#,
            )
            .unwrap();

            zw.start_file("word/footnotes.xml", opt).unwrap();
            zw.write_all(
                br#"<?xml version="1.0" encoding="UTF-8"?>
                <w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
                  <w:footnote w:id="1"><w:p><w:r><w:t>Compiler remark.</w:t></w:r></w:p></w:footnote>
                </w:footnotes>"#,
            )
            .unwrap();

            zw.start_file("word/document.xml", opt).unwrap();
            zw.write_all(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>
                <w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">
                  <w:body>
                    <w:p><w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr><w:r><w:t>Introduction</w:t></w:r></w:p>
                    <w:p>
                      <w:r><w:t>Rocket 🚀 </w:t></w:r>
                      <w:r><w:rPr><w:i/></w:rPr><w:t>launch</w:t></w:r>
                      <w:r><w:footnoteReference w:id=\"1\"/></w:r>
                    </w:p>
                    <w:p><w:pPr><w:numPr><w:ilvl w:val=\"0\"/></w:numPr></w:pPr><w:r><w:t>Bullet item</w:t></w:r></w:p>
                    <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Col A</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Col B</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
                  </w:body>
                </w:document>"
                    .as_bytes(),
            )
            .unwrap();
            zw.finish().unwrap();
        }

        assert_eq!(sniff_book_format(&docx_path).unwrap(), BookSourceFormat::Docx);
        let parsed = parse_docx_book("d-1", &docx_path, "Fallback").unwrap();
        assert_eq!(parsed.compiled.manifest.title, "Design Spec");
        assert_eq!(
            parsed.compiled.manifest.author.as_deref(),
            Some("Grace Hopper")
        );
        assert_eq!(
            parsed.compiled.manifest.source_format,
            BookSourceFormat::Docx
        );

        let ch = &parsed.compiled.chapters[0];
        assert!(matches!(&ch.blocks[0], SemanticBlock::Heading { text, .. } if text == "Introduction"));
        let SemanticBlock::Paragraph { text, spans, .. } = &ch.blocks[1] else {
            panic!("Expected paragraph");
        };
        assert_eq!(text, "Rocket 🚀 launch[1]");
        let italic_span = spans.iter().find(|s| s.style == SpanStyle::Italic).unwrap();
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let sliced =
            String::from_utf16(&utf16[italic_span.start as usize..italic_span.end as usize])
                .unwrap();
        assert_eq!(sliced, "launch");
        assert_eq!(ch.footnotes["1"].text, "Compiler remark.");
        assert_eq!(ch.blocks[2].text(), "• Bullet item");
        assert_eq!(ch.blocks[3].text(), "Col A | Col B");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
