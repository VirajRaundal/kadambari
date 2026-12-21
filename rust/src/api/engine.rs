use crate::api::library::try_get_library_db;
use crate::backend::lopdf_extract::{clean_human_title, sanitize_metadata_text, LopdfBackend};
use crate::backend::PdfBackend;
use crate::frb_generated::StreamSink;
use crate::ingest::{
    doc::parse_doc_book, docx::parse_docx_book, epub::parse_epub_book, mobi::parse_mobi_book,
    sniff_book_format, txt::parse_txt_book, IngestedBook,
};
use crate::model::{BookManifest, BookSourceFormat, CachedBookGeometry, ReflowConfig};
use crate::pipeline::compiler::{
    compile_geometry_to_bundle, get_dehyphen_dict, load_dehyphen_fst_from_bytes,
    load_dehyphen_fst_from_file, write_bundle_atomically,
};
use crate::pipeline::ocr_ingest::{synthesize_raw_page_from_ocr, OcrPageInput};
use crate::pipeline::triage::should_queue_ocr;
use crate::storage::catalog::{
    find_live_book_by_sha256, list_library_books, record_repaired_book_stats,
    record_reflow_recompile, upsert_imported_book, BookCatalogItem, ImportBookInput,
};
use anyhow::{Context, Result};
use flutter_rust_bridge::frb;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

static ACTIVE_GEOM_CACHE: OnceLock<Mutex<Option<(String, CachedBookGeometry)>>> = OnceLock::new();

fn cached_geometry_slot() -> &'static Mutex<Option<(String, CachedBookGeometry)>> {
    ACTIVE_GEOM_CACHE.get_or_init(|| Mutex::new(None))
}

fn store_active_geometry(book_id: &str, geom: &CachedBookGeometry) {
    if let Ok(mut guard) = cached_geometry_slot().lock() {
        *guard = Some((book_id.to_string(), geom.clone()));
    }
}

fn load_or_extract_geometry(
    book_id: &str,
    source_pdf: &Path,
    title_fallback: &str,
) -> Result<CachedBookGeometry> {
    if let Ok(guard) = cached_geometry_slot().lock() {
        if let Some((cached_id, geom)) = guard.as_ref() {
            if cached_id == book_id {
                return Ok(geom.clone());
            }
        }
    }
    let geom = extract_cached_geometry_from_pdf(source_pdf, title_fallback)?;
    store_active_geometry(book_id, &geom);
    Ok(geom)
}

#[derive(Debug, Clone)]
pub struct ImportProgress {
    pub stage: String,
    pub current_page: u32,
    pub total_pages: u32,
    pub book_id: String,
    pub pending_ocr_pages: Vec<u32>,
}

#[derive(Debug, Clone)]
pub struct RepairedBookTask {
    pub book_id: String,
    pub needs_cover: bool,
    pub pending_ocr_pages: Vec<u32>,
}

#[frb]
pub fn init_dehyphen_dictionary(fst_zst_path: String) -> Result<()> {
    load_dehyphen_fst_from_file(Path::new(&fst_zst_path))
}

#[frb]
pub fn init_dehyphen_dictionary_bytes(compressed_bytes: Vec<u8>) -> Result<()> {
    load_dehyphen_fst_from_bytes(&compressed_bytes)
}

#[frb]
pub fn import_book(
    file_path: String,
    books_root_dir: String,
    sink: StreamSink<ImportProgress>,
) -> Result<String> {
    let src_path = Path::new(&file_path);
    let content_sha256 = sha256_streaming_64kb(src_path)?;

    if let Some(db) = try_get_library_db() {
        if let Some(existing_id) = find_live_book_by_sha256(db, &content_sha256)? {
            let _ = sink.add(ImportProgress {
                stage: "dedup_existing".to_string(),
                current_page: 0,
                total_pages: 0,
                book_id: existing_id.clone(),
                pending_ocr_pages: Vec::new(),
            });
            return Ok(existing_id);
        }
    }

    let format = sniff_book_format(src_path)?;
    match format {
        BookSourceFormat::Pdf => {
            import_pdf_internal(src_path, content_sha256, &books_root_dir, &sink)
        }
        BookSourceFormat::Epub
        | BookSourceFormat::Docx
        | BookSourceFormat::Doc
        | BookSourceFormat::Txt
        | BookSourceFormat::Mobi => {
            import_structured_book(src_path, format, content_sha256, &books_root_dir, &sink)
        }
    }
}

#[frb]
pub fn import_pdf_book(
    pdf_path: String,
    books_root_dir: String,
    sink: StreamSink<ImportProgress>,
) -> Result<String> {
    import_book(pdf_path, books_root_dir, sink)
}

fn import_structured_book(
    src_path: &Path,
    format: BookSourceFormat,
    content_sha256: String,
    books_root_dir: &str,
    sink: &StreamSink<ImportProgress>,
) -> Result<String> {
    let book_id = uuid::Uuid::now_v7().to_string();
    let book_dir = Path::new(books_root_dir).join(&book_id);
    fs::create_dir_all(&book_dir)?;

    let fallback_title = src_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();

    let _ = sink.add(ImportProgress {
        stage: "extracting".to_string(),
        current_page: 0,
        total_pages: 1,
        book_id: book_id.clone(),
        pending_ocr_pages: Vec::new(),
    });

    let ingested: IngestedBook = match format {
        BookSourceFormat::Epub => parse_epub_book(&book_id, src_path, &fallback_title)?,
        BookSourceFormat::Docx => parse_docx_book(&book_id, src_path, &fallback_title)?,
        BookSourceFormat::Doc => parse_doc_book(&book_id, src_path, &fallback_title)?,
        BookSourceFormat::Txt => parse_txt_book(&book_id, src_path, &fallback_title)?,
        BookSourceFormat::Mobi => parse_mobi_book(&book_id, src_path, &fallback_title)?,
        BookSourceFormat::Pdf => unreachable!(),
    };

    for asset in &ingested.assets {
        let dest = book_dir.join(&asset.rel_path);
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::write(&dest, &asset.bytes)?;
    }

    let _ = sink.add(ImportProgress {
        stage: "compiling".to_string(),
        current_page: 1,
        total_pages: 1,
        book_id: book_id.clone(),
        pending_ocr_pages: Vec::new(),
    });

    write_bundle_atomically(&book_dir, &ingested.compiled, true)?;

    if let Some(kadambari_db) = try_get_library_db() {
        let manifest = &ingested.compiled.manifest;
        upsert_imported_book(
            kadambari_db,
            &ImportBookInput {
                book_id: book_id.clone(),
                content_sha256,
                title: manifest.title.clone(),
                author: manifest.author.clone(),
                language: manifest.language.clone(),
                source_format: format.as_str().to_string(),
                total_source_pages: manifest.total_source_pages,
                total_chapters: ingested.compiled.chapters.len() as u32,
                total_words: manifest.total_words,
                cover_rel_path: ingested.cover_rel_path.clone(),
                source_pdf_archived: false,
                reflow_config_json: serde_json::to_string(&manifest.reflow_config)?,
            },
        )?;
        kadambari_db.replace_book_fts_index(&book_id, &ingested.compiled.chapters)?;
        kadambari_db.checkpoint_wal()?;
    }

    let _ = sink.add(ImportProgress {
        stage: "complete".to_string(),
        current_page: ingested.compiled.chapters.len() as u32,
        total_pages: ingested.compiled.chapters.len() as u32,
        book_id: book_id.clone(),
        pending_ocr_pages: Vec::new(),
    });

    Ok(book_id)
}

fn import_pdf_internal(
    src_path: &Path,
    content_sha256: String,
    books_root_dir: &str,
    sink: &StreamSink<ImportProgress>,
) -> Result<String> {

    let book_id = uuid::Uuid::now_v7().to_string();
    let book_dir = Path::new(&books_root_dir).join(&book_id);
    fs::create_dir_all(&book_dir)?;

    let sandbox_pdf = book_dir.join("source.pdf");
    fs::copy(src_path, &sandbox_pdf)
        .with_context(|| format!("Failed copying PDF into {}", sandbox_pdf.display()))?;

    let backend = LopdfBackend::open(&sandbox_pdf)?;
    let total_pages = backend.page_count()?;
    let fallback_title = src_path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled")
        .to_string();
    let (title, author) = backend.extract_title_and_author(&fallback_title);
    let outline = backend.extract_outline().unwrap_or_default();

    let _ = sink.add(ImportProgress {
        stage: "extracting".to_string(),
        current_page: 0,
        total_pages,
        book_id: book_id.clone(),
        pending_ocr_pages: Vec::new(),
    });

    let dict = get_dehyphen_dict();
    let mut pages = Vec::with_capacity(total_pages as usize);
    let mut pending_ocr_pages = Vec::new();
    let mut total_non_ws_chars = 0usize;

    for p in 0..total_pages {
        let raw_page = backend.extract_page_geometry(p)?;
        total_non_ws_chars += raw_page
            .spans
            .iter()
            .map(|s| s.text.chars().filter(|c| !c.is_whitespace()).count())
            .sum::<usize>();
        if should_queue_ocr(&raw_page, backend.decryption_failed(), dict) {
            pending_ocr_pages.push(p);
        }
        pages.push(raw_page);

        if p % 5 == 0 || p + 1 == total_pages {
            let _ = sink.add(ImportProgress {
                stage: "extracting".to_string(),
                current_page: p + 1,
                total_pages,
                book_id: book_id.clone(),
                pending_ocr_pages: Vec::new(),
            });
        }
    }
    drop(backend);

    if pending_ocr_pages.is_empty() && total_non_ws_chars < 20 && total_pages > 0 {
        pending_ocr_pages.extend(0..total_pages);
    }

    let geom = CachedBookGeometry {
        schema_version: 1,
        total_source_pages: total_pages,
        title: title.clone(),
        author: author.clone(),
        language: "en".to_string(),
        outline,
        pages,
    };

    store_active_geometry(&book_id, &geom);

    let _ = sink.add(ImportProgress {
        stage: "compiling".to_string(),
        current_page: total_pages,
        total_pages,
        book_id: book_id.clone(),
        pending_ocr_pages: Vec::new(),
    });

    let config = ReflowConfig::default();
    let db = try_get_library_db();
    let compiled = compile_geometry_to_bundle(
        None,
        &book_id,
        &book_dir,
        &geom,
        &config,
        false,
    )?;

    if let Some(kadambari_db) = db {
        upsert_imported_book(
            kadambari_db,
            &ImportBookInput {
                book_id: book_id.clone(),
                content_sha256,
                title,
                author,
                language: compiled.manifest.language.clone(),
                source_format: compiled.manifest.source_format.as_str().to_string(),
                total_source_pages: total_pages,
                total_chapters: compiled.chapters.len() as u32,
                total_words: compiled.manifest.total_words,
                cover_rel_path: Some("cover.jpg".to_string()),
                source_pdf_archived: true,
                reflow_config_json: serde_json::to_string(&config)?,
            },
        )?;
        kadambari_db.replace_book_fts_index(&book_id, &compiled.chapters)?;
        kadambari_db.checkpoint_wal()?;
    }

    let _ = sink.add(ImportProgress {
        stage: "complete".to_string(),
        current_page: total_pages,
        total_pages,
        book_id: book_id.clone(),
        pending_ocr_pages,
    });

    Ok(book_id)
}

#[frb]
pub fn recompile_book_reflow(
    book_id: String,
    books_root_dir: String,
    reflow_config_json: String,
) -> Result<u32> {
    let book_dir = Path::new(&books_root_dir).join(&book_id);
    let source_pdf = book_dir.join("source.pdf");
    anyhow::ensure!(
        source_pdf.exists(),
        "Cannot recompile reflow: missing {}",
        source_pdf.display()
    );
    let mut geom = load_or_extract_geometry(&book_id, &source_pdf, "Untitled")?;
    apply_saved_ocr_overlay(&book_dir, &mut geom)?;

    let config: ReflowConfig =
        serde_json::from_str(&reflow_config_json).context("Invalid ReflowConfig JSON")?;
    let db = try_get_library_db();

    let compiled = compile_geometry_to_bundle(
        db,
        &book_id,
        &book_dir,
        &geom,
        &config,
        true,
    )?;

    if let Some(kadambari_db) = db {
        record_reflow_recompile(
            kadambari_db,
            &book_id,
            compiled.chapters.len() as u32,
            compiled.manifest.total_words,
            &reflow_config_json,
        )
    } else {
        Ok(1)
    }
}

#[frb]
pub fn commit_ocr_batch_and_recompile(
    book_id: String,
    books_root_dir: String,
    batch: Vec<OcrPageInput>,
    trigger_incremental_compile: bool,
) -> Result<u32> {
    let book_dir = Path::new(&books_root_dir).join(&book_id);
    let source_pdf = book_dir.join("source.pdf");
    anyhow::ensure!(
        source_pdf.exists(),
        "Cannot commit OCR batch: missing {}",
        source_pdf.display()
    );

    let mut overlay = load_saved_ocr_overlay(&book_dir).unwrap_or_default();
    for item in batch {
        let page_index = item.page_index;
        let synth = synthesize_raw_page_from_ocr(item);
        overlay.insert(page_index, synth);
    }
    save_ocr_overlay(&book_dir, &overlay)?;

    if !trigger_incremental_compile {
        return Ok(0);
    }

    let mut geom = load_or_extract_geometry(&book_id, &source_pdf, "Untitled")?;
    for (page_idx, synth) in overlay {
        let idx = page_idx as usize;
        if idx < geom.pages.len() {
            geom.pages[idx] = synth;
        }
    }

    let manifest_path = book_dir.join("manifest.json");
    let config = if manifest_path.exists() {
        serde_json::from_str::<crate::model::BookManifest>(&fs::read_to_string(&manifest_path)?)
            .map(|m| m.reflow_config)
            .unwrap_or_default()
    } else {
        ReflowConfig::default()
    };

    let db = try_get_library_db();
    let compiled = compile_geometry_to_bundle(
        db,
        &book_id,
        &book_dir,
        &geom,
        &config,
        true,
    )?;

    if let Some(kadambari_db) = db {
        record_reflow_recompile(
            kadambari_db,
            &book_id,
            compiled.chapters.len() as u32,
            compiled.manifest.total_words,
            &serde_json::to_string(&config)?,
        )
    } else {
        Ok(1)
    }
}

/// Repairs previously imported book bundles affected by missing directories (re-import after
/// tombstone), garbled encrypted `/Info` titles, raw filename slugs, TeX `OT1` encoding issues,
/// or zero-word protected PDFs that need offline OCR.
#[frb]
pub fn repair_library_bundles(books_root_dir: String) -> Result<Vec<RepairedBookTask>> {
    let Some(db) = try_get_library_db() else {
        return Ok(Vec::new());
    };
    let root = Path::new(&books_root_dir);
    let books = list_library_books(db)?;
    let live_ids: HashSet<String> = books.iter().map(|b| b.book_id.clone()).collect();
    let mut orphans = collect_unowned_book_dirs(root, &live_ids);
    let mut tasks = Vec::new();

    for book in &books {
        let task = repair_single_book_entry(db, root, book, &mut orphans)?;
        if let Some(t) = task {
            tasks.push(t);
        }
    }
    Ok(tasks)
}

#[frb]
pub fn ensure_book_bundle_ready(book_id: String, books_root_dir: String) -> Result<bool> {
    let root = Path::new(&books_root_dir);
    let book_dir = root.join(&book_id);
    if book_dir.join("manifest.json").exists() && book_dir.join("chapters/ch_0001.json.zst").exists()
    {
        return Ok(true);
    }
    let Some(db) = try_get_library_db() else {
        return Ok(false);
    };
    let books = list_library_books(db)?;
    let Some(book) = books.iter().find(|b| b.book_id == book_id) else {
        return Ok(false);
    };
    let live_ids: HashSet<String> = books.iter().map(|b| b.book_id.clone()).collect();
    let mut orphans = collect_unowned_book_dirs(root, &live_ids);
    let _ = repair_single_book_entry(db, root, book, &mut orphans)?;
    Ok(book_dir.join("manifest.json").exists())
}

struct OrphanBundleDir {
    path: PathBuf,
    title_norm: Option<String>,
    total_source_pages: Option<u32>,
    manifest_book_id: Option<String>,
}

fn collect_unowned_book_dirs(root: &Path, live_ids: &HashSet<String>) -> Vec<OrphanBundleDir> {
    let Ok(entries) = fs::read_dir(root) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if live_ids.contains(name) {
            continue;
        }
        let manifest = fs::read_to_string(path.join("manifest.json"))
            .ok()
            .and_then(|raw| serde_json::from_str::<BookManifest>(&raw).ok());
        let has_pdf = path.join("source.pdf").exists();
        if manifest.is_none() && !has_pdf {
            continue;
        }
        out.push(OrphanBundleDir {
            path,
            title_norm: manifest.as_ref().map(|m| m.title.trim().to_ascii_lowercase()),
            total_source_pages: manifest.as_ref().map(|m| m.total_source_pages),
            manifest_book_id: manifest.map(|m| m.book_id),
        });
    }
    out
}

fn adopt_matching_orphan_dir(
    book: &BookCatalogItem,
    book_dir: &Path,
    orphans: &mut Vec<OrphanBundleDir>,
) -> bool {
    let book_title_norm = book.title.trim().to_ascii_lowercase();
    let idx = orphans.iter().position(|o| {
        if o.manifest_book_id.as_deref() == Some(book.book_id.as_str()) {
            return true;
        }
        o.total_source_pages == Some(book.total_source_pages)
            && o.title_norm.as_deref() == Some(book_title_norm.as_str())
    });
    let Some(found_idx) = idx else {
        return false;
    };
    let orphan = orphans.remove(found_idx);
    if book_dir.exists() {
        let _ = fs::remove_dir_all(book_dir);
    }
    if fs::rename(&orphan.path, book_dir).is_err() {
        return false;
    }
    let manifest_path = book_dir.join("manifest.json");
    if let Ok(raw) = fs::read_to_string(&manifest_path) {
        if let Ok(mut manifest) = serde_json::from_str::<BookManifest>(&raw) {
            if manifest.book_id != book.book_id {
                manifest.book_id = book.book_id.clone();
                if let Ok(encoded) = serde_json::to_vec(&manifest) {
                    let _ = fs::write(&manifest_path, encoded);
                }
            }
        }
    }
    true
}

fn repair_single_book_entry(
    db: &crate::storage::db::KadambariDb,
    root: &Path,
    book: &BookCatalogItem,
    orphans: &mut Vec<OrphanBundleDir>,
) -> Result<Option<RepairedBookTask>> {
    let book_dir = root.join(&book.book_id);
    if book.source_format != "pdf" {
        return Ok(None);
    }
    let manifest_path = book_dir.join("manifest.json");
    let ch1_path = book_dir.join("chapters/ch_0001.json.zst");
    let source_pdf = book_dir.join("source.pdf");

    if !manifest_path.exists() || !source_pdf.exists() {
        let _ = adopt_matching_orphan_dir(book, &book_dir, orphans);
    }

    if !source_pdf.exists() {
        return Ok(None);
    }

    let missing_bundle = !manifest_path.exists() || !ch1_path.exists() || book.total_chapters == 0;
    let corrupt_title = sanitize_metadata_text(&book.title, true).is_none();
    let unclean_title = clean_human_title(&book.title) != book.title;
    let needs_title_fix = corrupt_title || unclean_title;
    let has_replacement_glyph = fs::read(&ch1_path)
        .ok()
        .and_then(|c| zstd::decode_all(c.as_slice()).ok())
        .is_some_and(|raw| raw.windows(3).any(|w| w == [0xEF, 0xBF, 0xBD]));
    let overlay = load_saved_ocr_overlay(&book_dir);
    let no_words_yet = book.total_words == 0 && overlay.as_ref().is_none_or(|m| m.is_empty());

    let needs_cover = !book_dir.join("cover.jpg").exists();
    if !missing_bundle && !needs_title_fix && !has_replacement_glyph && !no_words_yet {
        return Ok(needs_cover.then(|| RepairedBookTask {
            book_id: book.book_id.clone(),
            needs_cover: true,
            pending_ocr_pages: Vec::new(),
        }));
    }

    let backend = LopdfBackend::open(&source_pdf)?;
    let total_pages = backend.page_count()?;
    let (pdf_title, pdf_author) = backend.extract_title_and_author("Untitled");
    let valid_pdf_title = sanitize_metadata_text(&pdf_title, true).map(|t| clean_human_title(&t));

    let repaired_title = if corrupt_title {
        valid_pdf_title.unwrap_or_else(|| "Imported PDF".to_string())
    } else if is_raw_slug_title(&book.title) {
        valid_pdf_title.unwrap_or_else(|| clean_human_title(&book.title))
    } else if unclean_title {
        clean_human_title(&book.title)
    } else {
        book.title.clone()
    };

    let repaired_author = book
        .author
        .as_deref()
        .and_then(|a| sanitize_metadata_text(a, false))
        .or(pdf_author);

    let outline = backend.extract_outline().unwrap_or_default();
    let dict = get_dehyphen_dict();
    let saved_overlay = overlay.unwrap_or_default();
    let mut pages = Vec::with_capacity(total_pages as usize);
    let mut pending_ocr_pages = Vec::new();
    let mut total_non_ws_chars = 0usize;

    for p in 0..total_pages {
        if let Some(synth) = saved_overlay.get(&p) {
            total_non_ws_chars += synth
                .spans
                .iter()
                .map(|s| s.text.chars().filter(|c| !c.is_whitespace()).count())
                .sum::<usize>();
            pages.push(synth.clone());
            continue;
        }
        let raw_page = backend.extract_page_geometry(p)?;
        total_non_ws_chars += raw_page
            .spans
            .iter()
            .map(|s| s.text.chars().filter(|c| !c.is_whitespace()).count())
            .sum::<usize>();
        if should_queue_ocr(&raw_page, backend.decryption_failed(), dict) {
            pending_ocr_pages.push(p);
        }
        pages.push(raw_page);
    }
    drop(backend);

    if pending_ocr_pages.is_empty() && total_non_ws_chars < 20 && total_pages > 0 {
        pending_ocr_pages.extend(0..total_pages);
    }

    let geom = CachedBookGeometry {
        schema_version: 1,
        total_source_pages: total_pages,
        title: repaired_title.clone(),
        author: repaired_author.clone(),
        language: "en".to_string(),
        outline,
        pages,
    };

    let config: ReflowConfig = fs::read_to_string(&manifest_path)
        .ok()
        .and_then(|raw| serde_json::from_str::<BookManifest>(&raw).ok())
        .map(|m| m.reflow_config)
        .unwrap_or_default();
    let was_non_empty = book.total_words > 0 && ch1_path.exists();
    let compiled = compile_geometry_to_bundle(
        Some(db),
        &book.book_id,
        &book_dir,
        &geom,
        &config,
        was_non_empty,
    )?;

    record_repaired_book_stats(
        db,
        &book.book_id,
        &repaired_title,
        repaired_author.as_deref(),
        compiled.chapters.len() as u32,
        compiled.manifest.total_words,
    )?;

    if needs_cover || !pending_ocr_pages.is_empty() {
        Ok(Some(RepairedBookTask {
            book_id: book.book_id.clone(),
            needs_cover,
            pending_ocr_pages,
        }))
    } else {
        Ok(None)
    }
}

fn is_raw_slug_title(title: &str) -> bool {
    let t = title.trim();
    !t.contains(' ') && (t.contains('-') || t.contains('_')) && t == t.to_ascii_lowercase()
}

fn extract_cached_geometry_from_pdf(
    pdf_path: &Path,
    title_fallback: &str,
) -> Result<CachedBookGeometry> {
    let backend = LopdfBackend::open(pdf_path)?;
    let total_pages = backend.page_count()?;
    let (title, author) = backend.extract_title_and_author(title_fallback);
    let outline = backend.extract_outline().unwrap_or_default();

    let mut pages = Vec::with_capacity(total_pages as usize);
    for p in 0..total_pages {
        pages.push(backend.extract_page_geometry(p)?);
    }

    Ok(CachedBookGeometry {
        schema_version: 1,
        total_source_pages: total_pages,
        title,
        author,
        language: "en".to_string(),
        outline,
        pages,
    })
}

fn load_saved_ocr_overlay(
    book_dir: &Path,
) -> Option<std::collections::HashMap<u32, crate::model::RawPage>> {
    let path = book_dir.join("ocr_overlay.json.zst");
    let compressed = fs::read(path).ok()?;
    let raw = zstd::decode_all(compressed.as_slice()).ok()?;
    serde_json::from_slice(&raw).ok()
}

fn save_ocr_overlay(
    book_dir: &Path,
    overlay: &std::collections::HashMap<u32, crate::model::RawPage>,
) -> Result<()> {
    if overlay.is_empty() {
        return Ok(());
    }
    let json = serde_json::to_vec(overlay)?;
    let compressed = zstd::encode_all(json.as_slice(), 6)?;
    let path = book_dir.join("ocr_overlay.json.zst");
    let tmp = book_dir.join("ocr_overlay.json.zst.tmp");
    fs::write(&tmp, &compressed)?;
    fs::rename(&tmp, &path)?;
    Ok(())
}

fn apply_saved_ocr_overlay(book_dir: &Path, geom: &mut CachedBookGeometry) -> Result<()> {
    if let Some(overlay) = load_saved_ocr_overlay(book_dir) {
        for (page_idx, synth) in overlay {
            let idx = page_idx as usize;
            if idx < geom.pages.len() {
                geom.pages[idx] = synth;
            }
        }
    }
    Ok(())
}

fn sha256_streaming_64kb(path: &Path) -> Result<String> {
    let mut reader = BufReader::with_capacity(64 * 1024, File::open(path)?);
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(digest.len() * 2);
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(hex, "{b:02x}");
    }
    Ok(hex)
}
