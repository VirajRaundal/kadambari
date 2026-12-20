use super::css::{parse_css_color, ComputedStyle, DomNode, Stylesheet};
use super::{
    count_blocks_words, decode_xml_entity, ext_from_media_or_path, extract_image_dimensions,
    normalize_zip_path, sanitize_title, ExtractedAsset, IngestedBook, RichTextBuilder,
};
use crate::lang::detect_language_and_rtl;
use crate::model::{
    BlockAlign, BookManifest, BookSourceFormat, ChapterDoc, ChapterMeta, FootnotePayload,
    HybridKind, NormRect, ReflowConfig, SemanticBlock, SpanStyle, SplitStrategyUsed, TocNode,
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

#[derive(Debug, Clone)]
struct ManifestItem {
    href: String,
    media_type: String,
    properties: String,
}

#[derive(Debug, Clone)]
struct RawTocEntry {
    title: String,
    level: u8,
    href: String,
}

#[derive(Debug, Default)]
struct OpfPackage {
    title: Option<String>,
    author: Option<String>,
    language: Option<String>,
    cover_meta_id: Option<String>,
    ncx_id: Option<String>,
    spine_rtl: bool,
    manifest: HashMap<String, ManifestItem>,
    spine_idrefs: Vec<String>,
}

/// Parses an unencrypted EPUB 2 / EPUB 3 archive into Kadambari's canonical bundle.
pub fn parse_epub_book(book_id: &str, path: &Path, fallback_title: &str) -> Result<IngestedBook> {
    let file = File::open(path).with_context(|| format!("Failed opening {}", path.display()))?;
    let mut zip = ZipArchive::new(file).context("Invalid EPUB archive (not a valid ZIP file)")?;

    check_epub_drm(&mut zip)?;

    let opf_path = locate_opf_path(&mut zip)?;
    let opf_dir = parent_dir(&opf_path);
    let opf_xml = read_zip_string(&mut zip, &opf_path)
        .with_context(|| format!("Missing EPUB package document at {opf_path}"))?;
    let opf = parse_opf(&opf_xml, &opf_dir)?;

    let title = sanitize_title(opf.title.as_deref().unwrap_or(""), fallback_title);
    let author = opf
        .author
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let language = opf
        .language
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("en")
        .to_string();

    let toc_entries = parse_toc_entries(&mut zip, &opf);
    let toc_title_by_path = index_toc_titles(&toc_entries);

    let mut assets: Vec<ExtractedAsset> = Vec::new();
    let mut extracted_asset_paths: HashMap<String, String> = HashMap::new();
    let mut css_cache: HashMap<String, String> = HashMap::new();
    let mut next_img_idx: u32 = 1;
    let mut cover_rel_path = extract_cover_image(&mut zip, &opf, &mut assets);
    let mut xhtml_rtl_hint = opf.spine_rtl;

    let mut chapters: Vec<ChapterDoc> = Vec::new();
    let mut chapter_metas: Vec<ChapterMeta> = Vec::new();
    let mut chapter_by_zip_path: HashMap<String, (u32, u32)> = HashMap::new();
    let mut block_ids_by_path_frag: HashMap<String, (u32, u32)> = HashMap::new();

    for idref in &opf.spine_idrefs {
        let Some(item) = opf.manifest.get(idref) else {
            continue;
        };
        if !is_html_media(&item.media_type, &item.href) {
            continue;
        }
        let is_nav_doc = item.properties.split_whitespace().any(|p| p == "nav");
        let Ok(xhtml) = read_zip_string(&mut zip, &item.href) else {
            continue;
        };
        let doc_dir = parent_dir(&item.href);

        let chapter_idx = chapters.len() as u32;
        let mut ctx = XhtmlParseCtx {
            zip: &mut zip,
            doc_dir: &doc_dir,
            chapter_idx,
            extracted_asset_paths: &mut extracted_asset_paths,
            css_cache: &mut css_cache,
            assets: &mut assets,
            next_img_idx: &mut next_img_idx,
            cover_rel_path: &mut cover_rel_path,
            skip_nav_only: is_nav_doc,
        };
        let parsed = parse_xhtml_chapter(&xhtml, &mut ctx);
        xhtml_rtl_hint |= parsed.doc_rtl_hint;
        if parsed.blocks.is_empty() {
            continue;
        }

        let first_block_id = parsed.blocks[0].id();
        chapter_by_zip_path.insert(item.href.clone(), (chapter_idx, first_block_id));
        for (frag, block_id) in parsed.anchor_ids {
            block_ids_by_path_frag.insert(format!("{}#{frag}", item.href), (chapter_idx, block_id));
        }

        let derived_title = toc_title_by_path
            .get(&item.href)
            .cloned()
            .or_else(|| parsed.first_heading.clone())
            .unwrap_or_else(|| format!("Chapter {}", chapter_idx + 1));
        let word_count = count_blocks_words(&parsed.blocks);

        chapter_metas.push(ChapterMeta {
            chapter_index: chapter_idx,
            title: derived_title.clone(),
            word_count,
            start_source_page: chapter_idx,
            file_name: format!("chapters/ch_{:04}.json.zst", chapter_idx + 1),
        });
        chapters.push(ChapterDoc {
            chapter_index: chapter_idx,
            title: derived_title,
            word_count,
            blocks: parsed.blocks,
            footnotes: parsed.footnotes,
        });
    }

    if chapters.is_empty() {
        let placeholder_blocks = vec![SemanticBlock::Paragraph {
            id: 1,
            text: "No readable text blocks were found in this EPUB archive.".to_string(),
            spans: Vec::new(),
            indent: false,
            style: None,
            source_map: Vec::new(),
        }];
        let word_count = count_blocks_words(&placeholder_blocks);
        chapter_metas.push(ChapterMeta {
            chapter_index: 0,
            title: title.clone(),
            word_count,
            start_source_page: 0,
            file_name: "chapters/ch_0001.json.zst".to_string(),
        });
        chapters.push(ChapterDoc {
            chapter_index: 0,
            title: title.clone(),
            word_count,
            blocks: placeholder_blocks,
            footnotes: HashMap::new(),
        });
    }

    let total_words: u32 = chapter_metas.iter().map(|c| c.word_count).sum();
    let mut toc = build_toc_tree(
        &toc_entries,
        &chapter_by_zip_path,
        &block_ids_by_path_frag,
    );
    if toc.is_empty() {
        toc = chapter_metas
            .iter()
            .map(|c| TocNode {
                title: c.title.clone(),
                level: 1,
                chapter_index: c.chapter_index,
                target_block_id: chapters[c.chapter_index as usize].blocks[0].id(),
                children: Vec::new(),
            })
            .collect();
    }

    let total_source_pages = chapters.len() as u32;
    let strategy_used = if toc_entries.is_empty() {
        SplitStrategyUsed::Tier2TypographicHeadings
    } else {
        SplitStrategyUsed::Tier1PdfOutline
    };

    let (resolved_language, is_rtl) = detect_language_and_rtl(
        Some(&language),
        chapters
            .iter()
            .flat_map(|ch| ch.blocks.iter().map(SemanticBlock::text)),
        xhtml_rtl_hint,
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
                source_format: BookSourceFormat::Epub,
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

fn check_epub_drm(zip: &mut ZipArchive<File>) -> Result<()> {
    if zip.by_name("META-INF/rights.xml").is_ok() {
        bail!("This EPUB is DRM-protected (ADEPT/rights.xml) and cannot be decrypted offline.");
    }
    if let Ok(enc_xml) = read_zip_string(zip, "META-INF/encryption.xml") {
        let mut reader = Reader::from_str(&enc_xml);
        let mut has_non_font_encryption = false;
        let mut current_uri: Option<String> = None;
        let mut is_font_obfuscation = false;
        loop {
            match reader.read_event() {
                Ok(Event::Start(e) | Event::Empty(e)) => {
                    match e.local_name().as_ref() {
                        "EncryptionMethod" => {
                            let alg = attr_val(&e, "Algorithm").unwrap_or_default();
                            if alg.contains("idpf.org/2008/embedding")
                                || alg.contains("ns.adobe.com/pdf/enc#rc4")
                            {
                                is_font_obfuscation = true;
                            }
                        }
                        "CipherReference" => {
                            current_uri = attr_val(&e, "URI");
                        }
                        "EncryptedData" => {
                            is_font_obfuscation = false;
                            current_uri = None;
                        }
                        _ => {}
                    }
                }
                Ok(Event::End(e)) if e.local_name().as_ref() == "EncryptedData" => {
                    let uri_lower = current_uri.as_deref().unwrap_or("").to_ascii_lowercase();
                    let is_font = is_font_obfuscation
                        || uri_lower.ends_with(".ttf")
                        || uri_lower.ends_with(".otf")
                        || uri_lower.ends_with(".woff")
                        || uri_lower.ends_with(".woff2");
                    if !is_font {
                        has_non_font_encryption = true;
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
        if has_non_font_encryption {
            bail!("This EPUB uses DRM encryption and cannot be opened offline.");
        }
    }
    Ok(())
}

fn locate_opf_path(zip: &mut ZipArchive<File>) -> Result<String> {
    if let Ok(container) = read_zip_string(zip, "META-INF/container.xml") {
        let mut reader = Reader::from_str(&container);
        loop {
            match reader.read_event() {
                Ok(Event::Start(e) | Event::Empty(e))
                    if e.local_name().as_ref() == "rootfile" =>
                {
                    if let Some(full_path) = attr_val(&e, "full-path") {
                        return Ok(normalize_zip_path("", &full_path));
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
    }
    for i in 0..zip.len() {
        if let Ok(entry) = zip.by_index(i) {
            if entry.name().to_ascii_lowercase().ends_with(".opf") {
                return Ok(entry.name().to_string());
            }
        }
    }
    bail!("Invalid EPUB: could not find META-INF/container.xml or OPF package file")
}

fn parse_opf(xml: &str, opf_dir: &str) -> Result<OpfPackage> {
    let mut opf = OpfPackage::default();
    let mut reader = Reader::from_str(xml);
    let mut active_meta_tag: Option<&'static str> = None;
    let mut text_buf = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.local_name().as_ref() {
                "title" => {
                    active_meta_tag = Some("title");
                    text_buf.clear();
                }
                "creator" => {
                    active_meta_tag = Some("creator");
                    text_buf.clear();
                }
                "language" => {
                    active_meta_tag = Some("language");
                    text_buf.clear();
                }
                "spine" => {
                    if let Some(toc_id) = attr_val(&e, "toc") {
                        opf.ncx_id = Some(toc_id);
                    }
                    if attr_val(&e, "page-progression-direction")
                        .as_deref()
                        .is_some_and(|d| d.eq_ignore_ascii_case("rtl"))
                    {
                        opf.spine_rtl = true;
                    }
                }
                "item" => register_manifest_item(&e, opf_dir, &mut opf),
                "itemref" => {
                    if let Some(idref) = attr_val(&e, "idref") {
                        opf.spine_idrefs.push(idref);
                    }
                }
                _ => {}
            },
            Ok(Event::Empty(e)) => match e.local_name().as_ref() {
                "meta" => {
                    if attr_val(&e, "name").as_deref() == Some("cover") {
                        if let Some(content) = attr_val(&e, "content") {
                            opf.cover_meta_id = Some(content);
                        }
                    }
                }
                "item" => register_manifest_item(&e, opf_dir, &mut opf),
                "itemref" => {
                    if let Some(idref) = attr_val(&e, "idref") {
                        opf.spine_idrefs.push(idref);
                    }
                }
                _ => {}
            },
            Ok(Event::Text(t)) if active_meta_tag.is_some() => {
                text_buf.push_str(&t);
            }
            Ok(Event::GeneralRef(r)) if active_meta_tag.is_some() => {
                push_general_ref(&r, &mut text_buf);
            }
            Ok(Event::End(e)) => {
                if matches!(
                    e.local_name().as_ref(),
                    "title" | "creator" | "language"
                ) {
                    let val = text_buf.trim().to_string();
                    if !val.is_empty() {
                        match active_meta_tag {
                            Some("title") if opf.title.is_none() => opf.title = Some(val),
                            Some("creator") if opf.author.is_none() => opf.author = Some(val),
                            Some("language") if opf.language.is_none() => opf.language = Some(val),
                            _ => {}
                        }
                    }
                    active_meta_tag = None;
                    text_buf.clear();
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    Ok(opf)
}

fn register_manifest_item(e: &BytesStart<'_>, opf_dir: &str, opf: &mut OpfPackage) {
    let Some(id) = attr_val(e, "id") else {
        return;
    };
    let Some(href) = attr_val(e, "href") else {
        return;
    };
    let media_type = attr_val(e, "media-type").unwrap_or_default();
    let properties = attr_val(e, "properties").unwrap_or_default();
    opf.manifest.insert(
        id,
        ManifestItem {
            href: normalize_zip_path(opf_dir, &href),
            media_type,
            properties,
        },
    );
}

fn parse_toc_entries(zip: &mut ZipArchive<File>, opf: &OpfPackage) -> Vec<RawTocEntry> {
    if let Some(nav_item) = opf
        .manifest
        .values()
        .find(|it| it.properties.split_whitespace().any(|p| p == "nav"))
    {
        if let Ok(nav_xml) = read_zip_string(zip, &nav_item.href) {
            let nav_dir = parent_dir(&nav_item.href);
            let entries = parse_nav_xhtml(&nav_xml, &nav_dir);
            if !entries.is_empty() {
                return entries;
            }
        }
    }

    let ncx_item = opf
        .ncx_id
        .as_deref()
        .and_then(|id| opf.manifest.get(id))
        .or_else(|| {
            opf.manifest
                .values()
                .find(|it| it.media_type.contains("ncx") || it.href.ends_with(".ncx"))
        });

    if let Some(ncx) = ncx_item {
        if let Ok(ncx_xml) = read_zip_string(zip, &ncx.href) {
            let ncx_dir = parent_dir(&ncx.href);
            return parse_ncx(&ncx_xml, &ncx_dir);
        }
    }

    Vec::new()
}

fn parse_nav_xhtml(xml: &str, nav_dir: &str) -> Vec<RawTocEntry> {
    let mut entries = Vec::new();
    let mut reader = Reader::from_str(xml);
    let mut in_toc_nav = false;
    let mut ol_depth: u8 = 0;
    let mut active_href: Option<String> = None;
    let mut label = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let local = e.local_name();
                if local.as_ref() == "nav" {
                    let is_toc = e.attributes().flatten().any(|a| {
                        let k = a.key.as_ref();
                        let v = a.value.as_ref();
                        (k.ends_with("type") && v.contains("toc"))
                            || (k == "role" && v.contains("doc-toc"))
                    });
                    if is_toc {
                        in_toc_nav = true;
                        ol_depth = 0;
                    }
                } else if in_toc_nav && local.as_ref() == "ol" {
                    ol_depth = ol_depth.saturating_add(1);
                } else if in_toc_nav && local.as_ref() == "a" {
                    active_href = attr_val(&e, "href").map(|h| resolve_href_with_frag(nav_dir, &h));
                    label.clear();
                }
            }
            Ok(Event::Text(t)) if active_href.is_some() => {
                label.push_str(&t);
            }
            Ok(Event::GeneralRef(r)) if active_href.is_some() => {
                push_general_ref(&r, &mut label);
            }
            Ok(Event::End(e)) => {
                let local = e.local_name();
                if in_toc_nav && local.as_ref() == "a" {
                    if let Some(href) = active_href.take() {
                        let clean = label.split_whitespace().collect::<Vec<_>>().join(" ");
                        if !clean.is_empty() {
                            entries.push(RawTocEntry {
                                title: clean,
                                level: ol_depth.clamp(1, 4),
                                href,
                            });
                        }
                    }
                    label.clear();
                } else if in_toc_nav && local.as_ref() == "ol" {
                    ol_depth = ol_depth.saturating_sub(1);
                } else if in_toc_nav && local.as_ref() == "nav" {
                    break;
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    entries
}

fn parse_ncx(xml: &str, ncx_dir: &str) -> Vec<RawTocEntry> {
    let mut entries = Vec::new();
    let mut reader = Reader::from_str(xml);
    let mut depth: u8 = 0;
    let mut in_text = false;
    let mut pending_title: Option<String> = None;
    let mut title_buf = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.local_name().as_ref() {
                "navPoint" => {
                    depth = depth.saturating_add(1);
                    pending_title = None;
                }
                "text" if depth > 0 => {
                    in_text = true;
                    title_buf.clear();
                }
                "content" if depth > 0 => {
                    if let Some(src) = attr_val(&e, "src") {
                        let title = pending_title.take().unwrap_or_default();
                        if !title.is_empty() {
                            entries.push(RawTocEntry {
                                title,
                                level: depth.min(4),
                                href: resolve_href_with_frag(ncx_dir, &src),
                            });
                        }
                    }
                }
                _ => {}
            },
            Ok(Event::Empty(e)) if depth > 0 && e.local_name().as_ref() == "content" => {
                if let Some(src) = attr_val(&e, "src") {
                    let title = pending_title.take().unwrap_or_default();
                    if !title.is_empty() {
                        entries.push(RawTocEntry {
                            title,
                            level: depth.min(4),
                            href: resolve_href_with_frag(ncx_dir, &src),
                        });
                    }
                }
            }
            Ok(Event::Text(t)) if in_text => {
                title_buf.push_str(&t);
            }
            Ok(Event::GeneralRef(r)) if in_text => {
                push_general_ref(&r, &mut title_buf);
            }
            Ok(Event::End(e)) => match e.local_name().as_ref() {
                "text" => {
                    in_text = false;
                    let clean = title_buf.split_whitespace().collect::<Vec<_>>().join(" ");
                    if !clean.is_empty() {
                        pending_title = Some(clean);
                    }
                    title_buf.clear();
                }
                "navPoint" => {
                    depth = depth.saturating_sub(1);
                }
                _ => {}
            },
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    entries
}

fn index_toc_titles(entries: &[RawTocEntry]) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for entry in entries {
        let base = entry.href.split('#').next().unwrap_or("");
        if !base.is_empty() {
            map.entry(base.to_string())
                .or_insert_with(|| entry.title.clone());
        }
    }
    map
}

fn build_toc_tree(
    entries: &[RawTocEntry],
    chapter_by_path: &HashMap<String, (u32, u32)>,
    block_by_frag: &HashMap<String, (u32, u32)>,
) -> Vec<TocNode> {
    let mut resolved: Vec<TocNode> = Vec::new();
    for entry in entries {
        let target = block_by_frag.get(&entry.href).copied().or_else(|| {
            let base = entry.href.split('#').next().unwrap_or("");
            chapter_by_path.get(base).copied()
        });
        let Some((chapter_index, target_block_id)) = target else {
            continue;
        };
        let node = TocNode {
            title: entry.title.clone(),
            level: entry.level,
            chapter_index,
            target_block_id,
            children: Vec::new(),
        };
        if node.level > 1 {
            if let Some(parent) = resolved.last_mut() {
                parent.children.push(node);
                continue;
            }
        }
        resolved.push(node);
    }
    resolved
}

fn extract_cover_image(
    zip: &mut ZipArchive<File>,
    opf: &OpfPackage,
    assets: &mut Vec<ExtractedAsset>,
) -> Option<String> {
    let cover_item = opf
        .manifest
        .values()
        .find(|it| it.properties.split_whitespace().any(|p| p == "cover-image"))
        .or_else(|| {
            opf.cover_meta_id
                .as_deref()
                .and_then(|id| opf.manifest.get(id))
        })
        .or_else(|| {
            opf.manifest.values().find(|it| {
                it.media_type.starts_with("image/")
                    && it.href.to_ascii_lowercase().contains("cover")
            })
        });

    let item = cover_item?;
    let bytes = read_zip_bytes(zip, &item.href).ok()?;
    if bytes.is_empty() {
        return None;
    }
    let ext = ext_from_media_or_path(Some(&item.media_type), &item.href, &bytes);
    if ext == "svg" {
        return None;
    }
    let rel_path = format!("cover.{ext}");
    assets.push(ExtractedAsset {
        rel_path: rel_path.clone(),
        bytes,
    });
    Some(rel_path)
}

struct XhtmlParseCtx<'a> {
    zip: &'a mut ZipArchive<File>,
    doc_dir: &'a str,
    chapter_idx: u32,
    extracted_asset_paths: &'a mut HashMap<String, String>,
    css_cache: &'a mut HashMap<String, String>,
    assets: &'a mut Vec<ExtractedAsset>,
    next_img_idx: &'a mut u32,
    cover_rel_path: &'a mut Option<String>,
    skip_nav_only: bool,
}

struct ParsedXhtmlChapter {
    blocks: Vec<SemanticBlock>,
    footnotes: HashMap<String, FootnotePayload>,
    first_heading: Option<String>,
    anchor_ids: Vec<(String, u32)>,
    doc_rtl_hint: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BlockKind {
    Heading(u8),
    Paragraph,
    Blockquote,
    Code,
    ListItem { ordered: bool, index: u32 },
}

#[derive(Debug, Clone, Default)]
struct InlineFlags {
    bold: u16,
    italic: u16,
    code: u16,
    sup: u16,
    footnote_ref: Option<String>,
}

impl InlineFlags {
    fn current_style(&self) -> SpanStyle {
        if let Some(fid) = &self.footnote_ref {
            return SpanStyle::FootnoteRef {
                footnote_id: fid.clone(),
            };
        }
        if self.code > 0 {
            return SpanStyle::Monospace;
        }
        if self.sup > 0 && self.bold == 0 && self.italic == 0 {
            return SpanStyle::Superscript;
        }
        match (self.bold > 0, self.italic > 0) {
            (true, true) => SpanStyle::BoldItalic,
            (true, false) => SpanStyle::Bold,
            (false, true) => SpanStyle::Italic,
            (false, false) => SpanStyle::Normal,
        }
    }
}

struct ActiveBlock {
    kind: BlockKind,
    builder: RichTextBuilder,
    pending_anchors: Vec<String>,
    computed: ComputedStyle,
}

struct ActiveFootnote {
    id: String,
    marker: String,
    builder: RichTextBuilder,
}

struct XhtmlState<'a, 'b> {
    ctx: &'a mut XhtmlParseCtx<'b>,
    stylesheet: Stylesheet,
    dom_stack: Vec<DomNode>,
    span_style_stack: Vec<(bool, bool)>,
    blocks: Vec<SemanticBlock>,
    footnotes: HashMap<String, FootnotePayload>,
    anchor_ids: Vec<(String, u32)>,
    first_heading: Option<String>,
    next_block_id: u32,
    skip_depth: usize,
    list_stack: Vec<(bool, u32)>,
    active_block: Option<ActiveBlock>,
    active_footnote: Option<ActiveFootnote>,
    fn_depth: usize,
    inline: InlineFlags,
    link_stack: Vec<bool>,
    pending_anchors: Vec<String>,
    in_table_row: bool,
    table_row_cells: usize,
    in_body: bool,
    doc_rtl_hint: bool,
}

impl<'a, 'b> XhtmlState<'a, 'b> {
    fn current_computed(&self) -> ComputedStyle {
        self.dom_stack
            .last()
            .map(|n| n.style.clone())
            .unwrap_or_default()
    }

    fn push_dom_node(&mut self, e: &BytesStart<'_>, tag: &str) {
        let classes = attr_val(e, "class")
            .map(|c| {
                c.split_whitespace()
                    .map(|s| s.to_ascii_lowercase())
                    .collect()
            })
            .unwrap_or_default();
        let id = attr_val(e, "id").map(|s| s.to_ascii_lowercase());
        let inline_attr = attr_val(e, "style");

        self.dom_stack.push(DomNode {
            tag: tag.to_string(),
            classes,
            id,
            style: ComputedStyle::default(),
        });
        let mut computed = self
            .stylesheet
            .compute_style(&self.dom_stack, inline_attr.as_deref());
        if tag == "center" {
            computed.align = Some(BlockAlign::Center);
        } else if let Some(align_attr) = attr_val(e, "align") {
            match align_attr.trim().to_ascii_lowercase().as_str() {
                "center" => computed.align = Some(BlockAlign::Center),
                "left" | "start" => computed.align = Some(BlockAlign::Start),
                "right" | "end" => computed.align = Some(BlockAlign::End),
                "justify" => computed.align = Some(BlockAlign::Justify),
                _ => {}
            }
        }
        if tag == "font" {
            if let Some(color_attr) = attr_val(e, "color") {
                if let Some(argb) = parse_css_color(&color_attr) {
                    computed.color = Some(argb);
                }
            }
        }
        if let Some(top) = self.dom_stack.last_mut() {
            top.style = computed;
        }
    }

    fn pop_dom_node(&mut self, tag: &str) {
        if let Some(idx) = self.dom_stack.iter().rposition(|n| n.tag == tag) {
            self.dom_stack.truncate(idx);
        }
    }

    fn flush(&mut self) {
        flush_active_block(
            &mut self.active_block,
            &mut self.blocks,
            &mut self.next_block_id,
            &mut self.first_heading,
            &mut self.anchor_ids,
        );
    }

    fn start_block(&mut self, kind: BlockKind, preserve_ws: bool) {
        self.flush();
        let computed = self.current_computed();
        self.active_block = Some(ActiveBlock {
            kind,
            builder: RichTextBuilder::new(preserve_ws),
            pending_anchors: std::mem::take(&mut self.pending_anchors),
            computed,
        });
    }

    fn push_figure(&mut self, e: &BytesStart<'_>, tag: &str) {
        if let Some(fig) = try_emit_figure(e, tag, self.next_block_id, self.ctx) {
            self.flush();
            for a in self.pending_anchors.drain(..) {
                self.anchor_ids.push((a, self.next_block_id));
            }
            self.next_block_id += 1;
            self.blocks.push(fig);
        }
    }

    fn on_start(&mut self, e: &BytesStart<'_>) {
        let tag = e.local_name().as_ref().to_ascii_lowercase();
        if matches!(tag.as_str(), "html" | "body")
            && attr_val(e, "dir")
                .as_deref()
                .is_some_and(|d| d.eq_ignore_ascii_case("rtl"))
        {
            self.doc_rtl_hint = true;
        }
        if !self.in_body {
            if tag == "body" {
                self.in_body = true;
            }
            return;
        }
        if self.skip_depth > 0 {
            self.skip_depth += 1;
            return;
        }
        if matches!(tag.as_str(), "head" | "script" | "style" | "title")
            || (self.ctx.skip_nav_only && tag == "nav")
        {
            self.skip_depth = 1;
            return;
        }
        if let Some(el_id) = attr_val(e, "id") {
            if !el_id.is_empty() {
                self.pending_anchors.push(el_id);
            }
        }
        if self.fn_depth > 0 {
            self.fn_depth += 1;
            return;
        }
        if is_footnote_container(e, &tag) {
            self.flush();
            let fid = attr_val(e, "id").unwrap_or_else(|| format!("fn_{}", self.next_block_id));
            self.active_footnote = Some(ActiveFootnote {
                id: fid,
                marker: String::new(),
                builder: RichTextBuilder::new(false),
            });
            self.fn_depth = 1;
            return;
        }
        self.push_dom_node(e, &tag);
        self.dispatch_start_tag(e, &tag);
    }

    fn dispatch_start_tag(&mut self, e: &BytesStart<'_>, tag: &str) {
        match tag {
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                let lvl = tag[1..].parse::<u8>().unwrap_or(2).clamp(1, 6);
                self.start_block(BlockKind::Heading(lvl), false);
            }
            "blockquote" => self.start_block(BlockKind::Blockquote, false),
            "pre" => self.start_block(BlockKind::Code, true),
            "ul" => {
                self.flush();
                self.list_stack.push((false, 0));
            }
            "ol" => {
                self.flush();
                self.list_stack.push((true, 0));
            }
            "li" => {
                self.flush();
                let (ordered, idx) = if let Some(top) = self.list_stack.last_mut() {
                    top.1 += 1;
                    (top.0, top.1)
                } else {
                    (false, 1)
                };
                self.start_block(BlockKind::ListItem { ordered, index: idx }, false);
            }
            "p" => {
                if self
                    .active_block
                    .as_ref()
                    .is_some_and(|b| matches!(b.kind, BlockKind::Paragraph))
                {
                    self.flush();
                }
                if self.active_block.is_none() {
                    self.start_block(BlockKind::Paragraph, false);
                }
            }
            "tr" => {
                self.in_table_row = true;
                self.table_row_cells = 0;
                self.start_block(BlockKind::Paragraph, false);
            }
            "td" | "th" if self.in_table_row => {
                if self.table_row_cells > 0 {
                    if let Some(b) = self.active_block.as_mut() {
                        b.builder.push_str(" | ", SpanStyle::Normal);
                    }
                }
                self.table_row_cells += 1;
            }
            "div" | "section" | "article" | "header" | "figure" | "figcaption" | "center" => {
                self.flush();
            }
            "strong" | "b" => self.inline.bold = self.inline.bold.saturating_add(1),
            "em" | "i" => self.inline.italic = self.inline.italic.saturating_add(1),
            "span" => {
                let s = self.current_computed();
                let add_b = s.bold == Some(true) && self.active_block.is_some();
                let add_i = s.italic == Some(true) && self.active_block.is_some();
                if add_b {
                    self.inline.bold = self.inline.bold.saturating_add(1);
                }
                if add_i {
                    self.inline.italic = self.inline.italic.saturating_add(1);
                }
                self.span_style_stack.push((add_b, add_i));
            }
            "code" | "tt" | "kbd" => self.inline.code = self.inline.code.saturating_add(1),
            "sup" => self.inline.sup = self.inline.sup.saturating_add(1),
            "a" => {
                if let Some(fid) = detect_footnote_ref(e) {
                    self.inline.footnote_ref = Some(fid);
                    self.link_stack.push(true);
                } else {
                    self.link_stack.push(false);
                }
            }
            "img" | "image" => self.push_figure(e, tag),
            _ => {}
        }
    }

    fn on_empty(&mut self, e: &BytesStart<'_>) {
        if !self.in_body || self.skip_depth > 0 {
            return;
        }
        let tag = e.local_name().as_ref().to_ascii_lowercase();
        match tag.as_str() {
            "br" => {
                if let Some(fn_blk) = self.active_footnote.as_mut() {
                    fn_blk.builder.push_newline();
                } else if let Some(b) = self.active_block.as_mut() {
                    b.builder.push_newline();
                }
            }
            "hr" => {
                self.flush();
                self.blocks.push(SemanticBlock::SceneBreak {
                    id: self.next_block_id,
                    glyph: Some("* * *".to_string()),
                });
                self.next_block_id += 1;
            }
            "img" | "image" => self.push_figure(e, &tag),
            _ => {}
        }
    }

    fn on_end(&mut self, local_tag: &[u8]) {
        if !self.in_body {
            return;
        }
        if self.skip_depth > 0 {
            self.skip_depth -= 1;
            return;
        }
        if self.fn_depth > 0 {
            self.fn_depth -= 1;
            if self.fn_depth == 0 {
                if let Some(fn_blk) = self.active_footnote.take() {
                    let (txt, _) = fn_blk.builder.finish();
                    if !txt.trim().is_empty() {
                        let marker = if fn_blk.marker.is_empty() {
                            fn_blk.id.clone()
                        } else {
                            fn_blk.marker
                        };
                        self.footnotes.insert(
                            fn_blk.id,
                            FootnotePayload {
                                marker,
                                text: txt,
                                source_page: self.ctx.chapter_idx,
                            },
                        );
                    }
                }
            }
            return;
        }

        let tag = String::from_utf8_lossy(local_tag).to_ascii_lowercase();
        match tag.as_str() {
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "p" | "blockquote" | "pre" | "li"
            | "div" | "section" | "article" | "figcaption" | "center" | "body" => self.flush(),
            "ul" | "ol" => {
                self.list_stack.pop();
            }
            "tr" => {
                self.in_table_row = false;
                self.flush();
            }
            "strong" | "b" => self.inline.bold = self.inline.bold.saturating_sub(1),
            "em" | "i" => self.inline.italic = self.inline.italic.saturating_sub(1),
            "span" => {
                if let Some((rem_b, rem_i)) = self.span_style_stack.pop() {
                    if rem_b {
                        self.inline.bold = self.inline.bold.saturating_sub(1);
                    }
                    if rem_i {
                        self.inline.italic = self.inline.italic.saturating_sub(1);
                    }
                }
            }
            "code" | "tt" | "kbd" => self.inline.code = self.inline.code.saturating_sub(1),
            "sup" => self.inline.sup = self.inline.sup.saturating_sub(1),
            "a" if self.link_stack.pop() == Some(true) => {
                self.inline.footnote_ref = None;
            }
            _ => {}
        }
        self.pop_dom_node(&tag);
    }
}

fn load_chapter_stylesheet(xhtml: &str, ctx: &mut XhtmlParseCtx<'_>) -> Stylesheet {
    let mut reader = Reader::from_str(xhtml);
    let mut in_style = false;
    let mut style_buf = String::new();
    let mut pending_hrefs: Vec<String> = Vec::new();
    let mut inline_styles: Vec<String> = Vec::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let tag = e.local_name().as_ref().to_ascii_lowercase();
                if tag == "style" {
                    in_style = true;
                    style_buf.clear();
                } else if tag == "link" {
                    if let Some(href) = extract_stylesheet_href(&e) {
                        pending_hrefs.push(href);
                    }
                }
            }
            Ok(Event::Empty(e)) => {
                if e.local_name().as_ref().eq_ignore_ascii_case("link") {
                    if let Some(href) = extract_stylesheet_href(&e) {
                        pending_hrefs.push(href);
                    }
                }
            }
            Ok(Event::Text(t)) if in_style => style_buf.push_str(&t),
            Ok(Event::CData(c)) if in_style => {
                style_buf.push_str(c.as_ref());
            }
            Ok(Event::End(e)) if in_style && e.local_name().as_ref().eq_ignore_ascii_case("style") => {
                in_style = false;
                if !style_buf.trim().is_empty() {
                    inline_styles.push(std::mem::take(&mut style_buf));
                }
                style_buf.clear();
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    let mut full = Stylesheet::default();
    for href in pending_hrefs {
        let zip_path = normalize_zip_path(ctx.doc_dir, &href);
        let css_text = if let Some(cached) = ctx.css_cache.get(&zip_path) {
            cached.clone()
        } else {
            let loaded = read_zip_string(ctx.zip, &zip_path).unwrap_or_default();
            ctx.css_cache.insert(zip_path, loaded.clone());
            loaded
        };
        if !css_text.trim().is_empty() {
            full.parse_and_append(&css_text);
        }
    }
    for css in inline_styles {
        full.parse_and_append(&css);
    }
    full
}

fn extract_stylesheet_href(e: &BytesStart<'_>) -> Option<String> {
    let rel = attr_val(e, "rel")?.to_ascii_lowercase();
    if !rel.contains("stylesheet") {
        return None;
    }
    let href = attr_val(e, "href")?;
    let clean = href.split('#').next().unwrap_or(&href).trim();
    if clean.is_empty() || clean.starts_with("http://") || clean.starts_with("https://") {
        return None;
    }
    Some(clean.to_string())
}

fn parse_xhtml_chapter(xhtml: &str, ctx: &mut XhtmlParseCtx<'_>) -> ParsedXhtmlChapter {
    let stylesheet = load_chapter_stylesheet(xhtml, ctx);
    let in_body = !xhtml.contains("<body") && !xhtml.contains("<BODY");
    let mut state = XhtmlState {
        ctx,
        stylesheet,
        dom_stack: Vec::new(),
        span_style_stack: Vec::new(),
        blocks: Vec::new(),
        footnotes: HashMap::new(),
        anchor_ids: Vec::new(),
        first_heading: None,
        next_block_id: 1,
        skip_depth: 0,
        list_stack: Vec::new(),
        active_block: None,
        active_footnote: None,
        fn_depth: 0,
        inline: InlineFlags::default(),
        link_stack: Vec::new(),
        pending_anchors: Vec::new(),
        in_table_row: false,
        table_row_cells: 0,
        in_body,
        doc_rtl_hint: false,
    };

    let mut reader = Reader::from_str(xhtml);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => state.on_start(&e),
            Ok(Event::Empty(e)) => state.on_empty(&e),
            Ok(Event::Text(t)) if state.in_body && state.skip_depth == 0 => {
                let computed = state.current_computed();
                handle_text_chunk(
                    &t,
                    &state.inline,
                    &computed,
                    &mut state.active_footnote,
                    &mut state.active_block,
                    &mut state.pending_anchors,
                );
            }
            Ok(Event::GeneralRef(r)) if state.in_body && state.skip_depth == 0 => {
                let mut s = String::new();
                push_general_ref(&r, &mut s);
                let computed = state.current_computed();
                handle_text_chunk(
                    &s,
                    &state.inline,
                    &computed,
                    &mut state.active_footnote,
                    &mut state.active_block,
                    &mut state.pending_anchors,
                );
            }
            Ok(Event::End(e)) => state.on_end(e.local_name().as_ref().as_bytes()),
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    state.flush();
    ParsedXhtmlChapter {
        blocks: state.blocks,
        footnotes: state.footnotes,
        first_heading: state.first_heading,
        anchor_ids: state.anchor_ids,
        doc_rtl_hint: state.doc_rtl_hint,
    }
}

fn handle_text_chunk(
    raw: &str,
    inline: &InlineFlags,
    computed: &ComputedStyle,
    active_footnote: &mut Option<ActiveFootnote>,
    active_block: &mut Option<ActiveBlock>,
    pending_anchors: &mut Vec<String>,
) {
    if let Some(fn_blk) = active_footnote.as_mut() {
        fn_blk.builder.push_str(raw, inline.current_style());
        return;
    }
    if active_block.is_none() {
        if raw.trim().is_empty() {
            return;
        }
        *active_block = Some(ActiveBlock {
            kind: BlockKind::Paragraph,
            builder: RichTextBuilder::new(false),
            pending_anchors: std::mem::take(pending_anchors),
            computed: computed.clone(),
        });
    }
    if let Some(blk) = active_block.as_mut() {
        blk.builder.push_str(raw, inline.current_style());
    }
}

fn flush_active_block(
    slot: &mut Option<ActiveBlock>,
    out: &mut Vec<SemanticBlock>,
    next_id: &mut u32,
    first_heading: &mut Option<String>,
    anchor_ids: &mut Vec<(String, u32)>,
) {
    let Some(blk) = slot.take() else {
        return;
    };
    let is_code = matches!(blk.kind, BlockKind::Code);
    let (mut text, mut spans) = blk.builder.finish();
    if text.trim().is_empty() {
        return;
    }

    let id = *next_id;
    *next_id += 1;
    for frag in blk.pending_anchors {
        anchor_ids.push((frag, id));
    }

    let style = blk.computed.to_block_style();
    let is_display_like = matches!(
        blk.computed.align,
        Some(BlockAlign::Center | BlockAlign::End)
    ) || blk.computed.bold == Some(true)
        || blk.computed.font_scale.is_some_and(|s| s >= 1.15)
        || blk.computed.color.is_some();
    let default_indent = blk.computed.text_indent.unwrap_or(!is_display_like);

    let block = match blk.kind {
        BlockKind::Heading(level) => {
            if first_heading.is_none() {
                *first_heading = Some(text.clone());
            }
            SemanticBlock::Heading {
                id,
                level,
                text,
                style,
                source_map: Vec::new(),
            }
        }
        BlockKind::Blockquote => SemanticBlock::Blockquote {
            id,
            text,
            spans,
            style,
            source_map: Vec::new(),
        },
        BlockKind::Code => SemanticBlock::CodeBlock {
            id,
            text,
            preserve_newlines: is_code,
            source_map: Vec::new(),
        },
        BlockKind::ListItem { ordered, index } => {
            let prefix = if ordered {
                format!("{index}. ")
            } else {
                "• ".to_string()
            };
            let shift = prefix.encode_utf16().count() as u32;
            for sp in &mut spans {
                sp.start += shift;
                sp.end += shift;
            }
            text = format!("{prefix}{text}");
            SemanticBlock::Paragraph {
                id,
                text,
                spans,
                indent: false,
                style,
                source_map: Vec::new(),
            }
        }
        BlockKind::Paragraph => SemanticBlock::Paragraph {
            id,
            text,
            spans,
            indent: default_indent,
            style,
            source_map: Vec::new(),
        },
    };
    out.push(block);
}

fn try_emit_figure(
    e: &BytesStart<'_>,
    tag: &str,
    block_id: u32,
    ctx: &mut XhtmlParseCtx<'_>,
) -> Option<SemanticBlock> {
    let raw_src = if tag == "image" {
        attr_val(e, "href").or_else(|| {
            e.attributes().flatten().find_map(|a| {
                a.key
                    .as_ref()
                    .ends_with("href")
                    .then(|| a.value.to_string())
            })
        })
    } else {
        attr_val(e, "src")
    }?;

    let zip_img_path = normalize_zip_path(ctx.doc_dir, &raw_src);
    let caption = attr_val(e, "alt")
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    let bytes = read_zip_bytes(ctx.zip, &zip_img_path).ok()?;
    let dims = extract_image_dimensions(&bytes);
    if let Some((w, h)) = dims {
        if w < 16 || h < 16 {
            return None;
        }
    }
    let ext = ext_from_media_or_path(None, &zip_img_path, &bytes);
    if ext == "svg" {
        return None;
    }

    if ctx.cover_rel_path.is_none() && bytes.len() > 8 * 1024 {
        let cover_name = format!("cover.{ext}");
        ctx.assets.push(ExtractedAsset {
            rel_path: cover_name.clone(),
            bytes: bytes.clone(),
        });
        *ctx.cover_rel_path = Some(cover_name);
    }

    let rel_path = if let Some(existing) = ctx.extracted_asset_paths.get(&zip_img_path) {
        existing.clone()
    } else {
        let rel = format!("assets/img_{:04}.{ext}", *ctx.next_img_idx);
        *ctx.next_img_idx += 1;
        ctx.assets.push(ExtractedAsset {
            rel_path: rel.clone(),
            bytes,
        });
        ctx.extracted_asset_paths.insert(zip_img_path, rel.clone());
        rel
    };

    let aspect_ratio = dims
        .map(|(w, h)| (w as f32 / (h.max(1) as f32)).clamp(0.25, 4.0))
        .unwrap_or(1.4);

    Some(SemanticBlock::HybridFigure {
        id: block_id,
        kind: HybridKind::Figure,
        source_page: ctx.chapter_idx,
        crop_rect: NormRect::full_page(),
        aspect_ratio,
        invert_in_dark_mode: false,
        caption,
        asset_rel_path: Some(rel_path),
        source_map: Vec::new(),
    })
}

fn is_footnote_container(e: &BytesStart<'_>, tag: &str) -> bool {
    if !matches!(tag, "aside" | "div" | "section" | "li") {
        return false;
    }
    e.attributes().flatten().any(|a| {
        let k = a.key.as_ref();
        let v = a.value.as_ref();
        (k.ends_with("type") && (v.contains("footnote") || v.contains("rearnote")))
            || (k == "role" && v.contains("doc-footnote"))
    })
}

fn detect_footnote_ref(e: &BytesStart<'_>) -> Option<String> {
    let is_ref = e.attributes().flatten().any(|a| {
        let k = a.key.as_ref();
        let v = a.value.as_ref();
        (k.ends_with("type") && v.contains("noteref"))
            || (k == "role" && v.contains("doc-noteref"))
    });
    if !is_ref {
        return None;
    }
    let href = attr_val(e, "href")?;
    let frag = href.split('#').nth(1)?.trim();
    (!frag.is_empty()).then(|| frag.to_string())
}

fn is_html_media(media_type: &str, href: &str) -> bool {
    let mt = media_type.to_ascii_lowercase();
    let lower = href.to_ascii_lowercase();
    mt.contains("xhtml")
        || mt.contains("html")
        || lower.ends_with(".xhtml")
        || lower.ends_with(".html")
        || lower.ends_with(".htm")
}

fn resolve_href_with_frag(base_dir: &str, raw: &str) -> String {
    let mut parts = raw.splitn(2, '#');
    let path_part = parts.next().unwrap_or("");
    let frag_part = parts.next();
    let norm = normalize_zip_path(base_dir, path_part);
    match frag_part.filter(|f| !f.is_empty()) {
        Some(f) => format!("{norm}#{f}"),
        None => norm,
    }
}

fn parent_dir(path: &str) -> String {
    match path.rsplit_once('/') {
        Some((dir, _)) => dir.to_string(),
        None => String::new(),
    }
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

fn push_general_ref(r: &quick_xml::events::BytesRef<'_>, out: &mut String) {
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
    let matched_name = (0..zip.len()).find_map(|i| {
        zip.by_index(i).ok().and_then(|e| {
            e.name()
                .eq_ignore_ascii_case(&lower_target)
                .then(|| e.name().to_string())
        })
    });
    if let Some(exact) = matched_name {
        let mut entry = zip.by_name(&exact)?;
        let mut buf = Vec::with_capacity(entry.size() as usize);
        entry.read_to_end(&mut buf)?;
        return Ok(buf);
    }
    bail!("Entry not found in EPUB archive: {target}")
}

fn read_zip_string(zip: &mut ZipArchive<File>, target: &str) -> Result<String> {
    let bytes = read_zip_bytes(zip, target)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    fn tiny_png() -> Vec<u8> {
        let mut bytes = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
        bytes.extend_from_slice(&13u32.to_be_bytes());
        bytes.extend_from_slice(b"IHDR");
        bytes.extend_from_slice(&24u32.to_be_bytes());
        bytes.extend_from_slice(&36u32.to_be_bytes());
        bytes.extend_from_slice(&[8, 2, 0, 0, 0, 0, 0, 0, 0]);
        bytes
    }

    #[test]
    fn parses_synthetic_epub_with_utf16_spans_footnotes_and_images() {
        let dir = std::env::temp_dir().join("kadambari_test_epub");
        let _ = std::fs::create_dir_all(&dir);
        let epub_path = dir.join("sample.epub");

        {
            let f = File::create(&epub_path).unwrap();
            let mut zw = ZipWriter::new(f);
            let opt = SimpleFileOptions::default();

            zw.start_file("META-INF/container.xml", opt).unwrap();
            zw.write_all(
                br#"<?xml version="1.0"?>
                <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
                </container>"#,
            )
            .unwrap();

            zw.start_file("OEBPS/content.opf", opt).unwrap();
            zw.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?>
                <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
                  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:title>Synthetic Novel</dc:title>
                    <dc:creator>Ada Lovelace</dc:creator>
                    <dc:language>en</dc:language>
                  </metadata>
                  <manifest>
                    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                    <item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>
                    <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
                  </manifest>
                  <spine><itemref idref="c1"/></spine>
                </package>"#,
            )
            .unwrap();

            zw.start_file("OEBPS/nav.xhtml", opt).unwrap();
            zw.write_all(
                br#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
                <body><nav epub:type="toc"><ol><li><a href="text/ch1.xhtml">Act I</a></li></ol></nav></body></html>"#,
            )
            .unwrap();

            zw.start_file("OEBPS/images/cover.png", opt).unwrap();
            zw.write_all(&tiny_png()).unwrap();

            zw.start_file("OEBPS/text/ch1.xhtml", opt).unwrap();
            zw.write_all(
                "<?xml version=\"1.0\" encoding=\"utf-8\"?>
                <html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">
                <body>
                  <h1>Act I</h1>
                  <p>Hi 😊 <strong>bold</strong> and <a epub:type=\"noteref\" href=\"#fn1\">[1]</a>!</p>
                  <img src=\"../images/cover.png\" alt=\"Illustration\" />
                  <aside epub:type=\"footnote\" id=\"fn1\"><p>Note text here.</p></aside>
                </body></html>"
                    .as_bytes(),
            )
            .unwrap();
            zw.finish().unwrap();
        }

        let parsed = parse_epub_book("b-1", &epub_path, "Fallback").unwrap();
        assert_eq!(parsed.compiled.manifest.title, "Synthetic Novel");
        assert_eq!(
            parsed.compiled.manifest.author.as_deref(),
            Some("Ada Lovelace")
        );
        assert_eq!(
            parsed.compiled.manifest.source_format,
            BookSourceFormat::Epub
        );
        assert_eq!(parsed.cover_rel_path.as_deref(), Some("cover.png"));
        assert_eq!(parsed.compiled.chapters.len(), 1);
        assert_eq!(parsed.compiled.manifest.toc[0].title, "Act I");

        let ch = &parsed.compiled.chapters[0];
        assert!(ch.footnotes.contains_key("fn1"));
        assert_eq!(ch.footnotes["fn1"].text, "Note text here.");

        let SemanticBlock::Paragraph { text, spans, .. } = &ch.blocks[1] else {
            panic!("Expected paragraph");
        };
        assert_eq!(text, "Hi 😊 bold and [1]!");
        let bold_span = spans
            .iter()
            .find(|s| s.style == SpanStyle::Bold)
            .expect("bold span");
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let sliced = String::from_utf16(&utf16[bold_span.start as usize..bold_span.end as usize])
            .unwrap();
        assert_eq!(sliced, "bold");

        let SemanticBlock::HybridFigure {
            asset_rel_path,
            caption,
            ..
        } = &ch.blocks[2]
        else {
            panic!("Expected HybridFigure");
        };
        assert_eq!(asset_rel_path.as_deref(), Some("assets/img_0001.png"));
        assert_eq!(caption.as_deref(), Some("Illustration"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn preserves_epub_css_alignment_color_size_and_indent() {
        use std::io::Write;
        use zip::write::SimpleFileOptions;

        let dir = std::env::temp_dir().join(format!("kadambari_epub_css_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let epub_path = dir.join("styled.epub");
        {
            let file = File::create(&epub_path).unwrap();
            let mut zw = zip::ZipWriter::new(file);
            let opts = SimpleFileOptions::default();

            zw.start_file("META-INF/container.xml", opts).unwrap();
            zw.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            ).unwrap();
            zw.start_file("OEBPS/content.opf", opts).unwrap();
            zw.write_all(
                br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Rama</dc:title><dc:language>en</dc:language></metadata><manifest><item id="css" href="styles/book.css" media-type="text/css"/><item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="ch1"/></spine></package>"#,
            ).unwrap();
            zw.start_file("OEBPS/styles/book.css", opts).unwrap();
            zw.write_all(
                br#"
                p.title { text-align: center; font-size: 1.8em; font-weight: bold; color: #cc2222; margin-top: 1.5em; margin-bottom: 1em; }
                p.author { text-align: center; font-weight: bold; }
                p.prose { text-align: justify; text-indent: 1.5em; }
                "#,
            ).unwrap();
            zw.start_file("OEBPS/text/ch1.xhtml", opts).unwrap();
            zw.write_all(
                br#"<html><head><link rel="stylesheet" href="../styles/book.css"/><style>.sub { text-align: center; }</style></head><body>
                <p class="author">Arthur C. Clarke</p>
                <p class="title">Rendezvous with Rama</p>
                <p class="sub">1</p>
                <p class="prose">Sooner or later, it was bound to happen.</p>
                </body></html>"#,
            ).unwrap();
            zw.finish().unwrap();
        }

        let parsed = parse_epub_book("b-css", &epub_path, "Fallback").unwrap();
        let blocks = &parsed.compiled.chapters[0].blocks;
        assert_eq!(blocks.len(), 4);

        let SemanticBlock::Paragraph { style: author_s, indent: author_ind, .. } = &blocks[0] else {
            panic!("expected author paragraph");
        };
        assert_eq!(author_s.as_ref().and_then(|s| s.align), Some(BlockAlign::Center));
        assert_eq!(author_s.as_ref().and_then(|s| s.bold), Some(true));
        assert!(!author_ind);

        let SemanticBlock::Paragraph { style: title_s, indent: title_ind, .. } = &blocks[1] else {
            panic!("expected title paragraph");
        };
        let ts = title_s.as_ref().unwrap();
        assert_eq!(ts.align, Some(BlockAlign::Center));
        assert_eq!(ts.bold, Some(true));
        assert_eq!(ts.color, Some(0xFFCC_2222));
        assert!((ts.font_scale.unwrap() - 1.8).abs() < 0.01);
        assert_eq!(ts.space_before_em, Some(1.5));
        assert!(!title_ind);

        let SemanticBlock::Paragraph { style: sub_s, .. } = &blocks[2] else {
            panic!("expected sub paragraph");
        };
        assert_eq!(sub_s.as_ref().and_then(|s| s.align), Some(BlockAlign::Center));

        let SemanticBlock::Paragraph { indent: prose_ind, .. } = &blocks[3] else {
            panic!("expected prose paragraph");
        };
        assert!(prose_ind);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
