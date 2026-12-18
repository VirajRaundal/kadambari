use super::txt::{decode_cp1252, decode_text_bytes, decode_utf16_le, ingest_plain_text};
use super::{decode_xml_entity, IngestedBook};
use crate::model::BookSourceFormat;
use anyhow::{bail, Context, Result};
use quick_xml::events::Event;
use quick_xml::Reader;
use std::fs;
use std::path::Path;

const OLE2_MAGIC: [u8; 8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
const FREESECT: u32 = 0xFFFF_FFFF;
const ENDOFCHAIN: u32 = 0xFFFF_FFFE;
#[cfg(test)]
const FATSECT: u32 = 0xFFFF_FFFD;
const DIFSECT: u32 = 0xFFFF_FFFC;

/// Parses `.doc` files: OLE2 MS-DOC binary (Word 97–2003), RTF, Word 2003 XML, or HTML saved as `.doc`.
pub fn parse_doc_book(book_id: &str, path: &Path, fallback_title: &str) -> Result<IngestedBook> {
    let bytes = fs::read(path).with_context(|| format!("Failed reading {}", path.display()))?;

    if bytes.starts_with(&OLE2_MAGIC) {
        let raw_text = extract_ms_doc_text(&bytes)?;
        return ingest_plain_text(
            book_id,
            &raw_text,
            None,
            None,
            fallback_title,
            BookSourceFormat::Doc,
        );
    }

    let trimmed_start = bytes.iter().position(|b| !b.is_ascii_whitespace()).unwrap_or(0);
    let head = &bytes[trimmed_start..bytes.len().min(trimmed_start + 64)];

    if head.starts_with(b"{\\rtf") {
        let text = extract_rtf_text(&bytes);
        return ingest_plain_text(
            book_id,
            &text,
            None,
            None,
            fallback_title,
            BookSourceFormat::Doc,
        );
    }

    if head.starts_with(b"<?xml") || head.starts_with(b"<w:wordDocument") || head.starts_with(b"<html")
        || head.starts_with(b"<!DOCTYPE") || head.starts_with(b"<HTML")
    {
        let text = extract_xml_or_html_text(&decode_text_bytes(&bytes));
        return ingest_plain_text(
            book_id,
            &text,
            None,
            None,
            fallback_title,
            BookSourceFormat::Doc,
        );
    }

    // Plain text saved with a .doc extension
    let text = decode_text_bytes(&bytes);
    ingest_plain_text(
        book_id,
        &text,
        None,
        None,
        fallback_title,
        BookSourceFormat::Doc,
    )
}

#[derive(Debug, Clone)]
struct Ole2DirEntry {
    name: String,
    obj_type: u8,
    sect_start: u32,
    size: u64,
}

struct Ole2Container<'a> {
    data: &'a [u8],
    sector_size: usize,
    mini_sector_size: usize,
    mini_cutoff: u64,
    fat: Vec<u32>,
    mini_fat: Vec<u32>,
    mini_stream: Vec<u8>,
    entries: Vec<Ole2DirEntry>,
}

impl<'a> Ole2Container<'a> {
    fn open(data: &'a [u8]) -> Result<Self> {
        if data.len() < 512 || !data.starts_with(&OLE2_MAGIC) {
            bail!("Invalid OLE2 compound document header.");
        }
        let sector_shift = le_u16(data, 0x1E)? as u32;
        let mini_shift = le_u16(data, 0x20)? as u32;
        let sector_size = 1usize
            .checked_shl(sector_shift)
            .filter(|&s| s == 512 || s == 4096)
            .context("Unsupported OLE2 sector size")?;
        let mini_sector_size = 1usize
            .checked_shl(mini_shift)
            .filter(|&s| s >= 16 && s <= sector_size)
            .context("Unsupported OLE2 mini-sector size")?;

        let fat_sector_count = le_u32(data, 0x2C)? as usize;
        let dir_start = le_u32(data, 0x30)?;
        let mini_cutoff = le_u32(data, 0x38)? as u64;
        let mini_fat_start = le_u32(data, 0x3C)?;
        let mini_fat_count = le_u32(data, 0x40)? as usize;
        let difat_start = le_u32(data, 0x44)?;
        let difat_count = le_u32(data, 0x48)? as usize;

        // Collect FAT sector IDs (109 inline + optional DIFAT chain)
        let mut fat_sectors = Vec::with_capacity(fat_sector_count.min(4096));
        for i in 0..109 {
            let s = le_u32(data, 0x4C + i * 4)?;
            if s != FREESECT && s != ENDOFCHAIN {
                fat_sectors.push(s);
            }
        }
        let mut cur_difat = difat_start;
        for _ in 0..difat_count {
            if cur_difat >= DIFSECT {
                break;
            }
            let Some(sec) = read_sector_slice(data, sector_size, cur_difat) else {
                break;
            };
            let entries_per_sec = sector_size / 4 - 1;
            for i in 0..entries_per_sec {
                let s = le_u32(sec, i * 4).unwrap_or(FREESECT);
                if s != FREESECT && s != ENDOFCHAIN {
                    fat_sectors.push(s);
                }
            }
            cur_difat = le_u32(sec, entries_per_sec * 4).unwrap_or(ENDOFCHAIN);
        }

        let mut fat = Vec::with_capacity(fat_sectors.len() * (sector_size / 4));
        for s in fat_sectors.into_iter().take(fat_sector_count.max(1)) {
            if let Some(sec) = read_sector_slice(data, sector_size, s) {
                for chunk in sec.as_chunks::<4>().0 {
                    fat.push(u32::from_le_bytes(*chunk));
                }
            }
        }

        let dir_bytes = read_chain(data, sector_size, &fat, dir_start, None);
        let mut entries = Vec::new();
        for chunk in dir_bytes.as_chunks::<128>().0 {
            let name_len = (le_u16(chunk, 0x40).unwrap_or(0) as usize).min(64);
            let obj_type = chunk[0x42];
            if obj_type == 0 || name_len < 2 {
                continue;
            }
            let name = decode_utf16_le(&chunk[..name_len])
                .trim_end_matches('\0')
                .to_string();
            let sect_start = le_u32(chunk, 0x74).unwrap_or(ENDOFCHAIN);
            let size = if sector_size == 512 {
                le_u32(chunk, 0x78).unwrap_or(0) as u64
            } else {
                u64::from_le_bytes([
                    chunk[0x78],
                    chunk[0x79],
                    chunk[0x7A],
                    chunk[0x7B],
                    chunk[0x7C],
                    chunk[0x7D],
                    chunk[0x7E],
                    chunk[0x7F],
                ])
            };
            entries.push(Ole2DirEntry {
                name,
                obj_type,
                sect_start,
                size,
            });
        }

        let mini_fat_bytes = if mini_fat_count > 0 && mini_fat_start < DIFSECT {
            read_chain(data, sector_size, &fat, mini_fat_start, None)
        } else {
            Vec::new()
        };
        let mut mini_fat = Vec::with_capacity(mini_fat_bytes.len() / 4);
        for chunk in mini_fat_bytes.as_chunks::<4>().0 {
            mini_fat.push(u32::from_le_bytes(*chunk));
        }

        let mini_stream = entries
            .iter()
            .find(|e| e.obj_type == 5)
            .map(|root| {
                read_chain(
                    data,
                    sector_size,
                    &fat,
                    root.sect_start,
                    Some(root.size as usize),
                )
            })
            .unwrap_or_default();

        Ok(Self {
            data,
            sector_size,
            mini_sector_size,
            mini_cutoff,
            fat,
            mini_fat,
            mini_stream,
            entries,
        })
    }

    fn read_stream(&self, name: &str) -> Option<Vec<u8>> {
        let entry = self
            .entries
            .iter()
            .find(|e| e.obj_type == 2 && e.name.eq_ignore_ascii_case(name))?;
        if entry.size == 0 || entry.sect_start >= DIFSECT {
            return Some(Vec::new());
        }
        if entry.size < self.mini_cutoff && !self.mini_stream.is_empty() {
            Some(read_mini_chain(
                &self.mini_stream,
                self.mini_sector_size,
                &self.mini_fat,
                entry.sect_start,
                entry.size as usize,
            ))
        } else {
            Some(read_chain(
                self.data,
                self.sector_size,
                &self.fat,
                entry.sect_start,
                Some(entry.size as usize),
            ))
        }
    }
}

fn read_sector_slice(data: &[u8], sector_size: usize, sector: u32) -> Option<&[u8]> {
    let start = (sector as usize).checked_add(1)?.checked_mul(sector_size)?;
    let end = start.checked_add(sector_size)?;
    data.get(start..end)
}

fn read_chain(
    data: &[u8],
    sector_size: usize,
    fat: &[u32],
    start: u32,
    limit: Option<usize>,
) -> Vec<u8> {
    let mut out = Vec::new();
    let mut cur = start;
    let max_steps = fat.len().min(500_000);
    for _ in 0..max_steps {
        if cur >= DIFSECT || cur as usize >= fat.len() {
            break;
        }
        let Some(sec) = read_sector_slice(data, sector_size, cur) else {
            break;
        };
        out.extend_from_slice(sec);
        if let Some(lim) = limit {
            if out.len() >= lim {
                out.truncate(lim);
                break;
            }
        }
        cur = fat[cur as usize];
    }
    if let Some(lim) = limit {
        out.truncate(lim);
    }
    out
}

fn read_mini_chain(
    mini_stream: &[u8],
    mini_sector_size: usize,
    mini_fat: &[u32],
    start: u32,
    limit: usize,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(limit.min(mini_stream.len()));
    let mut cur = start;
    let max_steps = mini_fat.len().min(500_000);
    for _ in 0..max_steps {
        if cur >= DIFSECT || cur as usize >= mini_fat.len() {
            break;
        }
        let off = (cur as usize).saturating_mul(mini_sector_size);
        let Some(slice) = mini_stream.get(off..off + mini_sector_size) else {
            break;
        };
        out.extend_from_slice(slice);
        if out.len() >= limit {
            out.truncate(limit);
            break;
        }
        cur = mini_fat[cur as usize];
    }
    out.truncate(limit);
    out
}

fn extract_ms_doc_text(bytes: &[u8]) -> Result<String> {
    let ole = Ole2Container::open(bytes)?;
    let word_doc = ole
        .read_stream("WordDocument")
        .context("Missing WordDocument stream inside .doc file")?;
    if word_doc.len() < 32 {
        bail!("Truncated WordDocument header inside .doc file.");
    }

    let flags = le_u16(&word_doc, 0x0A)?;
    if (flags & 0x0100) != 0 {
        bail!("Password-protected .doc files cannot be opened offline.");
    }

    let n_fib = le_u16(&word_doc, 0x02)?;
    let table_name = if (flags & 0x0200) != 0 { "1Table" } else { "0Table" };
    let table_opt = ole.read_stream(table_name);

    // Word 6 / 95 legacy fallback when nFib < 0x00C1 or missing Clx
    let raw_text = if n_fib < 0x00C1 || table_opt.is_none() {
        let fc_min = le_u32(&word_doc, 0x18).unwrap_or(0) as usize;
        let fc_mac = le_u32(&word_doc, 0x1C).unwrap_or(0) as usize;
        if fc_mac <= fc_min || fc_mac > word_doc.len() {
            bail!("Unsupported legacy Word .doc structure.");
        }
        decode_cp1252(&word_doc[fc_min..fc_mac])
    } else {
        let table = table_opt.unwrap_or_default();
        extract_word97_piece_text(&word_doc, &table)?
    };

    Ok(clean_ms_doc_controls(&raw_text))
}

fn extract_word97_piece_text(word_doc: &[u8], table: &[u8]) -> Result<String> {
    if word_doc.len() < 0x01AA {
        bail!("Truncated Word 97–2003 FIB header.");
    }
    let ccp_text = le_u32(word_doc, 0x004C)? as usize;

    // Locate FibRgFcLcb97.fcClx dynamically via csw + cslw (0x01A2 in standard Word 97–2003)
    let csw = le_u16(word_doc, 0x20)? as usize;
    let cslw_off = 0x22 + csw * 2;
    let cslw = le_u16(word_doc, cslw_off).unwrap_or(22) as usize;
    let fc_lcb_base = cslw_off + 2 + cslw * 4 + 2;
    let fc_clx_off = fc_lcb_base + 33 * 8;
    let (fc_clx, lcb_clx) = if fc_clx_off + 8 <= word_doc.len() {
        (
            le_u32(word_doc, fc_clx_off)? as usize,
            le_u32(word_doc, fc_clx_off + 4)? as usize,
        )
    } else {
        (
            le_u32(word_doc, 0x01A2)? as usize,
            le_u32(word_doc, 0x01A6)? as usize,
        )
    };

    if lcb_clx == 0 || fc_clx + lcb_clx > table.len() {
        let fc_min = le_u32(word_doc, 0x18).unwrap_or(0) as usize;
        let fc_mac = le_u32(word_doc, 0x1C).unwrap_or(0) as usize;
        if fc_mac > fc_min && fc_mac <= word_doc.len() {
            return Ok(decode_cp1252(&word_doc[fc_min..fc_mac]));
        }
        bail!("Missing Clx piece table in .doc document.");
    }

    let clx = &table[fc_clx..fc_clx + lcb_clx];
    let mut pos = 0usize;
    while pos < clx.len() && clx[pos] == 0x01 {
        if pos + 3 > clx.len() {
            break;
        }
        let cb_grpprl = le_u16(clx, pos + 1)? as usize;
        pos += 3 + cb_grpprl;
    }

    if pos >= clx.len() || clx[pos] != 0x02 || pos + 5 > clx.len() {
        bail!("Missing Pcdt piece descriptor inside .doc Clx table.");
    }
    let lcb_pcdt = le_u32(clx, pos + 1)? as usize;
    let pcdt = clx
        .get(pos + 5..pos + 5 + lcb_pcdt)
        .context("Truncated Pcdt piece table")?;
    if pcdt.len() < 16 {
        return Ok(String::new());
    }

    let num_pieces = (pcdt.len() - 4) / 12;
    let pcd_table_start = (num_pieces + 1) * 4;
    let mut out = String::new();
    let mut total_cps = 0usize;

    for i in 0..num_pieces {
        let cp_start = le_u32(pcdt, i * 4)? as usize;
        let cp_end = le_u32(pcdt, (i + 1) * 4)? as usize;
        if cp_end <= cp_start {
            continue;
        }
        if ccp_text > 0 && cp_start >= ccp_text {
            break;
        }
        let effective_end = if ccp_text > 0 {
            cp_end.min(ccp_text)
        } else {
            cp_end
        };
        let chars_wanted = effective_end.saturating_sub(cp_start);
        if chars_wanted == 0 {
            continue;
        }

        let pcd_off = pcd_table_start + i * 8;
        let fc_raw = le_u32(pcdt, pcd_off + 2)?;
        let is_compressed = (fc_raw & 0x4000_0000) != 0;
        let fc = (fc_raw & 0x3FFF_FFFF) as usize;

        if is_compressed {
            let byte_off = fc / 2;
            let byte_end = byte_off.saturating_add(chars_wanted).min(word_doc.len());
            if byte_off < byte_end {
                out.push_str(&decode_cp1252(&word_doc[byte_off..byte_end]));
            }
        } else {
            let byte_off = fc;
            let byte_end = byte_off
                .saturating_add(chars_wanted * 2)
                .min(word_doc.len());
            if byte_off + 1 < byte_end {
                out.push_str(&decode_utf16_le(&word_doc[byte_off..byte_end]));
            }
        }
        total_cps += chars_wanted;
        if ccp_text > 0 && total_cps >= ccp_text {
            break;
        }
    }

    Ok(out)
}

fn clean_ms_doc_controls(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut chars = raw.chars().peekable();
    let mut field_depth = 0usize;
    let mut show_field_result = false;

    while let Some(ch) = chars.next() {
        match ch {
            // MS-DOC field codes: \x13 <instruction> [\x14 <visible display text>] \x15
            '\x13' => {
                field_depth += 1;
                show_field_result = false;
            }
            '\x14' if field_depth > 0 => {
                show_field_result = true;
            }
            '\x15' if field_depth > 0 => {
                field_depth -= 1;
                show_field_result = field_depth > 0;
            }
            _ if field_depth > 0 && !show_field_result => {}
            '\r' => {
                if !out.ends_with("\n\n") {
                    out.push_str("\n\n");
                }
            }
            '\x0B' => out.push('\n'),
            '\x0C' => out.push_str("\n\n"),
            '\x07' => {
                if chars.peek() == Some(&'\x07') {
                    chars.next();
                    out.push_str("\n\n");
                } else {
                    out.push_str("  ");
                }
            }
            '\x01'..='\x08' | '\x0E'..='\x1F' => {}
            other => out.push(other),
        }
    }
    out
}

/// Lightweight RTF text extractor for `.doc` files that wrap RTF content.
fn extract_rtf_text(bytes: &[u8]) -> String {
    let mut out = String::new();
    let mut skip_depth: Option<usize> = None;
    let mut depth = 0usize;
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        match b {
            b'{' => {
                depth += 1;
                if bytes.get(i + 1..i + 3) == Some(b"\\*") && skip_depth.is_none() {
                    skip_depth = Some(depth);
                }
                i += 1;
            }
            b'}' => {
                if skip_depth == Some(depth) {
                    skip_depth = None;
                }
                depth = depth.saturating_sub(1);
                i += 1;
            }
            b'\\' => {
                i += 1;
                if i >= bytes.len() {
                    break;
                }
                let next = bytes[i];
                match next {
                    b'\\' | b'{' | b'}' => {
                        if skip_depth.is_none() {
                            out.push(next as char);
                        }
                        i += 1;
                    }
                    b'\'' if i + 2 < bytes.len() => {
                        if skip_depth.is_none() {
                            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                                if let Ok(val) = u8::from_str_radix(hex, 16) {
                                    out.push_str(&decode_cp1252(&[val]));
                                }
                            }
                        }
                        i += 3;
                    }
                    b'~' => {
                        if skip_depth.is_none() {
                            out.push(' ');
                        }
                        i += 1;
                    }
                    b'-' => {
                        i += 1;
                    }
                    _ if next.is_ascii_alphabetic() => {
                        let (word, param, next_i) = parse_rtf_control_word(bytes, i);
                        i = next_i;
                        if is_ignored_rtf_group(word) && skip_depth.is_none() {
                            skip_depth = Some(depth);
                        } else if skip_depth.is_none() {
                            i = apply_rtf_control_word(word, param, bytes, i, &mut out);
                        }
                    }
                    _ => i += 1,
                }
            }
            b'\r' | b'\n' => i += 1,
            other => {
                if skip_depth.is_none() {
                    out.push_str(&decode_cp1252(&[other]));
                }
                i += 1;
            }
        }
    }
    out
}

fn parse_rtf_control_word(bytes: &[u8], start: usize) -> (&str, i32, usize) {
    let mut i = start;
    while i < bytes.len() && bytes[i].is_ascii_alphabetic() {
        i += 1;
    }
    let word = std::str::from_utf8(&bytes[start..i]).unwrap_or("");
    let neg = bytes.get(i) == Some(&b'-');
    if neg {
        i += 1;
    }
    let num_start = i;
    while i < bytes.len() && bytes[i].is_ascii_digit() {
        i += 1;
    }
    let param = if i > num_start {
        let val = std::str::from_utf8(&bytes[num_start..i])
            .ok()
            .and_then(|s| s.parse::<i32>().ok())
            .unwrap_or(0);
        if neg { -val } else { val }
    } else {
        0
    };
    if bytes.get(i) == Some(&b' ') {
        i += 1;
    }
    (word, param, i)
}

fn is_ignored_rtf_group(word: &str) -> bool {
    matches!(
        word,
        "fonttbl" | "colortbl" | "stylesheet" | "info" | "pict" | "object" | "header" | "footer"
    )
}

fn apply_rtf_control_word(
    word: &str,
    param: i32,
    bytes: &[u8],
    mut i: usize,
    out: &mut String,
) -> usize {
    match word {
        "par" | "sect" | "page" => out.push_str("\n\n"),
        "line" => out.push('\n'),
        "tab" => out.push(' '),
        "emdash" => out.push('—'),
        "endash" => out.push('–'),
        "lquote" => out.push('‘'),
        "rquote" => out.push('’'),
        "ldblquote" => out.push('“'),
        "rdblquote" => out.push('”'),
        "u" => {
            let cp = if param < 0 {
                (param + 65536) as u32
            } else {
                param as u32
            };
            if let Some(ch) = char::from_u32(cp) {
                out.push(ch);
            }
            if i < bytes.len() && bytes[i] != b'\\' && bytes[i] != b'}' {
                i += 1;
            }
        }
        _ => {}
    }
    i
}

/// Extracts readable paragraphs from Word 2003 XML (`<w:wordDocument>`) or HTML saved as `.doc`.
fn extract_xml_or_html_text(src: &str) -> String {
    let mut reader = Reader::from_str(src);
    reader.config_mut().trim_text(false);
    let mut buf = Vec::new();
    let mut out = String::new();
    let mut skip_depth = 0usize;

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(e)) => {
                let name = e.local_name().as_ref().to_ascii_lowercase();
                if matches!(name.as_str(), "style" | "script" | "head" | "bindata") {
                    skip_depth += 1;
                } else if skip_depth == 0 && matches!(name.as_str(), "h1" | "h2" | "h3") {
                    out.push_str("\n\n# ");
                }
            }
            Ok(Event::End(e)) => {
                let name = e.local_name().as_ref().to_ascii_lowercase();
                if matches!(name.as_str(), "style" | "script" | "head" | "bindata") {
                    skip_depth = skip_depth.saturating_sub(1);
                } else if skip_depth == 0
                    && matches!(name.as_str(), "p" | "div" | "h1" | "h2" | "h3" | "h4" | "li" | "tr")
                {
                    out.push_str("\n\n");
                }
            }
            Ok(Event::Empty(e)) => {
                let name = e.local_name().as_ref().to_ascii_lowercase();
                if skip_depth == 0 && matches!(name.as_str(), "br" | "cr") {
                    out.push('\n');
                }
            }
            Ok(Event::Text(t)) if skip_depth == 0 => {
                out.push_str(t.as_ref());
            }
            Ok(Event::GeneralRef(g)) if skip_depth == 0 => {
                if let Some(ch) = decode_xml_entity(g.as_ref()) {
                    out.push_str(&ch);
                }
            }
            Ok(Event::Eof) => break,
            Err(_) => {
                // Fallback HTML tag stripper if malformed XML
                return strip_html_tags(src);
            }
            _ => {}
        }
        buf.clear();
    }
    out
}

fn strip_html_tags(src: &str) -> String {
    let mut out = String::with_capacity(src.len() / 2);
    let mut in_tag = false;
    for ch in src.chars() {
        match ch {
            '<' => {
                in_tag = true;
                out.push(' ');
            }
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    out
}

fn le_u16(bytes: &[u8], off: usize) -> Result<u16> {
    let slice = bytes.get(off..off + 2).context("OLE2 out-of-bounds u16")?;
    Ok(u16::from_le_bytes([slice[0], slice[1]]))
}

fn le_u32(bytes: &[u8], off: usize) -> Result<u32> {
    let slice = bytes.get(off..off + 4).context("OLE2 out-of-bounds u32")?;
    Ok(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ingest::sniff_book_format;

    #[test]
    fn parses_synthetic_ole2_ms_doc_binary() {
        let dir = std::env::temp_dir().join("kadambari_test_doc");
        let _ = fs::create_dir_all(&dir);
        let doc_path = dir.join("legacy.doc");

        // Build WordDocument stream: FIB (>= 0x1AA) + body text at 0x200
        let body = "Chapter 1\rFirst paragraph with field \x13HYPERLINK \"x\"\x14link text\x15 inside.\r";
        let cp_count = body.chars().count() as u32;
        let mut word_doc = vec![0u8; 0x200 + body.len()];
        word_doc[0x00..0x02].copy_from_slice(&0xA5ECu16.to_le_bytes());
        word_doc[0x02..0x04].copy_from_slice(&0x00C1u16.to_le_bytes());
        word_doc[0x0A..0x0C].copy_from_slice(&0x0200u16.to_le_bytes()); // fWhichTblStm = 1Table
        word_doc[0x20..0x22].copy_from_slice(&14u16.to_le_bytes());
        word_doc[0x3E..0x40].copy_from_slice(&22u16.to_le_bytes());
        word_doc[0x40 + 0x0C..0x40 + 0x10].copy_from_slice(&cp_count.to_le_bytes()); // ccpText at 0x4C
        let text_fc_compressed = 0x4000_0000u32 | (0x200u32 * 2);
        // 1Table with Clx at offset 0
        let mut table1 = vec![0u8; 4096];
        table1[0] = 0x02; // Pcdt
        let pcdt_len = 16u32; // 2 CPs (8 bytes) + 1 PCD (8 bytes)
        table1[1..5].copy_from_slice(&pcdt_len.to_le_bytes());
        table1[5..9].copy_from_slice(&0u32.to_le_bytes());
        table1[9..13].copy_from_slice(&cp_count.to_le_bytes());
        table1[15..19].copy_from_slice(&text_fc_compressed.to_le_bytes());
        word_doc[0x01A2..0x01A6].copy_from_slice(&0u32.to_le_bytes());
        word_doc[0x01A6..0x01AA].copy_from_slice(&(5 + pcdt_len).to_le_bytes());
        word_doc[0x200..0x200 + body.len()].copy_from_slice(body.as_bytes());
        // Pad WordDocument to >= 4096 bytes so standard FAT is used
        word_doc.resize(4096, 0);

        // Assemble minimal 512-byte-sector OLE2 file:
        // Sector 0 = FAT, Sector 1 = Dir, Sectors 2..9 = WordDocument (8 sectors), Sectors 10..17 = 1Table (8 sectors)
        let mut ole = vec![0u8; 512 * 19]; // header + 18 sectors
        ole[0..8].copy_from_slice(&OLE2_MAGIC);
        ole[0x1E..0x20].copy_from_slice(&9u16.to_le_bytes());
        ole[0x20..0x22].copy_from_slice(&6u16.to_le_bytes());
        ole[0x2C..0x30].copy_from_slice(&1u32.to_le_bytes()); // 1 FAT sector
        ole[0x30..0x34].copy_from_slice(&1u32.to_le_bytes()); // Dir at sector 1
        ole[0x38..0x3C].copy_from_slice(&4096u32.to_le_bytes());
        ole[0x3C..0x40].copy_from_slice(&ENDOFCHAIN.to_le_bytes());
        ole[0x44..0x48].copy_from_slice(&ENDOFCHAIN.to_le_bytes());
        for i in 0..109 {
            let val = if i == 0 { 0u32 } else { FREESECT };
            ole[0x4C + i * 4..0x4C + i * 4 + 4].copy_from_slice(&val.to_le_bytes());
        }

        // Write FAT in sector 0 (offset 512)
        let write_fat_entry = |buf: &mut [u8], idx: usize, val: u32| {
            let off = 512 + idx * 4;
            buf[off..off + 4].copy_from_slice(&val.to_le_bytes());
        };
        write_fat_entry(&mut ole, 0, FATSECT);
        write_fat_entry(&mut ole, 1, ENDOFCHAIN);
        for s in 2..9 {
            write_fat_entry(&mut ole, s, (s + 1) as u32);
        }
        write_fat_entry(&mut ole, 9, ENDOFCHAIN);
        for s in 10..17 {
            write_fat_entry(&mut ole, s, (s + 1) as u32);
        }
        write_fat_entry(&mut ole, 17, ENDOFCHAIN);

        // Write Directory entries in sector 1 (offset 1024)
        let write_dir_entry =
            |buf: &mut [u8], slot: usize, name: &str, obj_type: u8, start: u32, size: u32| {
                let off = 1024 + slot * 128;
                let utf16: Vec<u16> = name.encode_utf16().chain(std::iter::once(0)).collect();
                for (j, u) in utf16.iter().enumerate() {
                    buf[off + j * 2..off + j * 2 + 2].copy_from_slice(&u.to_le_bytes());
                }
                buf[off + 0x40..off + 0x42]
                    .copy_from_slice(&((utf16.len() * 2) as u16).to_le_bytes());
                buf[off + 0x42] = obj_type;
                buf[off + 0x74..off + 0x78].copy_from_slice(&start.to_le_bytes());
                buf[off + 0x78..off + 0x7C].copy_from_slice(&size.to_le_bytes());
            };
        write_dir_entry(&mut ole, 0, "Root Entry", 5, ENDOFCHAIN, 0);
        write_dir_entry(&mut ole, 1, "WordDocument", 2, 2, 4096);
        write_dir_entry(&mut ole, 2, "1Table", 2, 10, 4096);

        ole[512 + 2 * 512..512 + 10 * 512].copy_from_slice(&word_doc);
        ole[512 + 10 * 512..512 + 18 * 512].copy_from_slice(&table1);
        fs::write(&doc_path, &ole).unwrap();

        assert_eq!(sniff_book_format(&doc_path).unwrap(), BookSourceFormat::Doc);
        let parsed = parse_doc_book("doc-1", &doc_path, "Legacy Title").unwrap();
        assert_eq!(parsed.compiled.manifest.source_format, BookSourceFormat::Doc);
        let ch_text: String = parsed.compiled.chapters[0]
            .blocks
            .iter()
            .filter_map(|b| match b {
                crate::model::SemanticBlock::Paragraph { text, .. } => Some(text.as_str()),
                _ => None,
            })
            .collect();
        assert!(ch_text.contains("link text"));
        assert!(!ch_text.contains("HYPERLINK"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn parses_rtf_saved_as_doc() {
        let dir = std::env::temp_dir().join("kadambari_test_rtf_doc");
        let _ = fs::create_dir_all(&dir);
        let path = dir.join("essay.doc");
        fs::write(
            &path,
            br#"{\rtf1\ansi{\fonttbl{\f0 Times;}}Chapter 1\par Hello\emdash world! \'93Quoted\u8221?}"#,
        )
        .unwrap();

        assert_eq!(sniff_book_format(&path).unwrap(), BookSourceFormat::Doc);
        let parsed = parse_doc_book("doc-2", &path, "Essay").unwrap();
        assert_eq!(parsed.compiled.manifest.source_format, BookSourceFormat::Doc);
        assert!(parsed.compiled.manifest.total_words >= 4);
        let _ = fs::remove_dir_all(&dir);
    }
}
