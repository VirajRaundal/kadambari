use anyhow::{bail, Context, Result};
use flutter_rust_bridge::frb;
use std::sync::{Mutex, OnceLock};

#[derive(Debug, Clone)]
pub struct DictSense {
    pub part_of_speech: String,
    pub definition: String,
    pub example: Option<String>,
    pub synonyms: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct DictionaryEntry {
    pub headword: String,
    pub queried_word: String,
    pub ipa: Option<String>,
    pub etymology: Option<String>,
    pub senses: Vec<DictSense>,
}

struct EntryBlockMeta {
    first_word_lower: String,
    offset: usize,
    len: usize,
    start_idx: u32,
}

struct InfBlockMeta {
    first_form_lower: String,
    offset: usize,
    len: usize,
}

struct DecodedSense {
    pos_id: u8,
    definition: String,
    synonyms: String,
}

struct DecodedEntry {
    word: String,
    word_lower: String,
    ipa: String,
    senses: Vec<DecodedSense>,
}

struct KdictStore {
    raw: Vec<u8>,
    pos_table: Vec<String>,
    entry_index: Vec<EntryBlockMeta>,
    inf_index: Vec<InfBlockMeta>,
    cached_entry_block: Mutex<Option<(usize, Vec<DecodedEntry>)>>,
}

static DICT_STORE: OnceLock<KdictStore> = OnceLock::new();

#[frb]
pub fn init_offline_dictionary_bytes(kdict_bytes: Vec<u8>) -> Result<()> {
    if DICT_STORE.get().is_some() {
        return Ok(());
    }
    let store = KdictStore::parse(kdict_bytes)?;
    let _ = DICT_STORE.set(store);
    Ok(())
}

#[frb]
pub fn lookup_offline_word(raw_word: String) -> Result<Option<DictionaryEntry>> {
    let cleaned = normalize_lookup_word(&raw_word);
    if cleaned.is_empty() {
        return Ok(None);
    }
    let Some(store) = DICT_STORE.get() else {
        return Ok(None);
    };

    let found = store.lookup_with_variants(&cleaned).or_else(|| {
        if cleaned.contains('-') {
            cleaned
                .split('-')
                .map(str::trim)
                .filter(|part| part.len() >= 2)
                .find_map(|part| store.lookup_with_variants(part))
        } else {
            None
        }
    });

    Ok(found.map(|(headword, ipa, senses)| DictionaryEntry {
        headword,
        queried_word: cleaned,
        ipa,
        etymology: None,
        senses,
    }))
}

type EntryPayload = (String, Option<String>, Vec<DictSense>);

impl KdictStore {
    fn parse(raw: Vec<u8>) -> Result<Self> {
        if raw.len() < 24 || &raw[..4] != b"KDCT" {
            bail!("Invalid kdict header");
        }
        let version = read_u32(&raw, 4)?;
        if version != 1 {
            bail!("Unsupported kdict version: {version}");
        }
        let pos_off = read_u32(&raw, 8)? as usize;
        let entry_idx_off = read_u32(&raw, 12)? as usize;
        let inf_idx_off = read_u32(&raw, 16)? as usize;

        let mut cur = pos_off;
        let pos_count = *raw.get(cur).context("Truncated POS count")? as usize;
        cur += 1;
        let mut pos_table = Vec::with_capacity(pos_count);
        for _ in 0..pos_count {
            pos_table.push(read_vstr(&raw, &mut cur)?);
        }

        cur = entry_idx_off;
        let entry_blocks = read_u32_cursor(&raw, &mut cur)? as usize;
        let mut entry_index = Vec::with_capacity(entry_blocks);
        for _ in 0..entry_blocks {
            let first_word_lower = read_vstr(&raw, &mut cur)?;
            let offset = read_u32_cursor(&raw, &mut cur)? as usize;
            let len = read_u32_cursor(&raw, &mut cur)? as usize;
            let start_idx = read_u32_cursor(&raw, &mut cur)?;
            if offset.checked_add(len).is_none_or(|end| end > raw.len()) {
                bail!("Corrupt kdict entry block bounds");
            }
            entry_index.push(EntryBlockMeta {
                first_word_lower,
                offset,
                len,
                start_idx,
            });
        }

        cur = inf_idx_off;
        let inf_blocks = read_u32_cursor(&raw, &mut cur)? as usize;
        let mut inf_index = Vec::with_capacity(inf_blocks);
        for _ in 0..inf_blocks {
            let first_form_lower = read_vstr(&raw, &mut cur)?;
            let offset = read_u32_cursor(&raw, &mut cur)? as usize;
            let len = read_u32_cursor(&raw, &mut cur)? as usize;
            if offset.checked_add(len).is_none_or(|end| end > raw.len()) {
                bail!("Corrupt kdict inflection block bounds");
            }
            inf_index.push(InfBlockMeta {
                first_form_lower,
                offset,
                len,
            });
        }

        Ok(Self {
            raw,
            pos_table,
            entry_index,
            inf_index,
            cached_entry_block: Mutex::new(None),
        })
    }

    fn lookup_with_variants(&self, word: &str) -> Option<EntryPayload> {
        self.lookup_exact(word)
            .or_else(|| self.lookup_inflection(word))
            .or_else(|| {
                candidate_english_stems(word)
                    .into_iter()
                    .find_map(|stem| self.lookup_exact(&stem).or_else(|| self.lookup_inflection(&stem)))
            })
    }

    fn lookup_exact(&self, target_lower: &str) -> Option<EntryPayload> {
        if self.entry_index.is_empty() {
            return None;
        }
        let b_idx = self
            .entry_index
            .partition_point(|b| b.first_word_lower.as_str() <= target_lower)
            .saturating_sub(1);
        self.with_entry_block(b_idx, |entries| {
            let e_idx = entries.binary_search_by(|e| e.word_lower.as_str().cmp(target_lower)).ok()?;
            Some(self.materialize(&entries[e_idx]))
        })
    }

    fn lookup_by_index(&self, global_idx: u32) -> Option<EntryPayload> {
        if self.entry_index.is_empty() {
            return None;
        }
        let b_idx = self
            .entry_index
            .partition_point(|b| b.start_idx <= global_idx)
            .saturating_sub(1);
        let local_idx = (global_idx - self.entry_index[b_idx].start_idx) as usize;
        self.with_entry_block(b_idx, |entries| {
            entries.get(local_idx).map(|e| self.materialize(e))
        })
    }

    fn lookup_inflection(&self, form_lower: &str) -> Option<EntryPayload> {
        if self.inf_index.is_empty() {
            return None;
        }
        let b_idx = self
            .inf_index
            .partition_point(|b| b.first_form_lower.as_str() <= form_lower)
            .saturating_sub(1);
        let meta = &self.inf_index[b_idx];
        let decoded = zstd::decode_all(&self.raw[meta.offset..meta.offset + meta.len]).ok()?;
        let mut cur = 0usize;
        while cur < decoded.len() {
            let form = read_vstr(&decoded, &mut cur).ok()?;
            let entry_idx = read_varint(&decoded, &mut cur).ok()? as u32;
            let ord = form.to_lowercase().as_str().cmp(form_lower);
            if ord == std::cmp::Ordering::Equal {
                return self.lookup_by_index(entry_idx);
            }
            if ord == std::cmp::Ordering::Greater {
                break;
            }
        }
        None
    }

    fn with_entry_block<F, R>(&self, b_idx: usize, f: F) -> Option<R>
    where
        F: FnOnce(&[DecodedEntry]) -> Option<R>,
    {
        let mut cache = self.cached_entry_block.lock().ok()?;
        let need_load = !matches!(cache.as_ref(), Some((cached_idx, _)) if *cached_idx == b_idx);
        if need_load {
            let meta = self.entry_index.get(b_idx)?;
            let decoded = zstd::decode_all(&self.raw[meta.offset..meta.offset + meta.len]).ok()?;
            let entries = decode_entry_block(&decoded).ok()?;
            *cache = Some((b_idx, entries));
        }
        let (_, entries) = cache.as_ref()?;
        f(entries)
    }

    fn materialize(&self, entry: &DecodedEntry) -> EntryPayload {
        let ipa = if entry.ipa.is_empty() {
            None
        } else {
            Some(entry.ipa.clone())
        };
        let senses = entry
            .senses
            .iter()
            .take(12)
            .map(|s| {
                let pos = self
                    .pos_table
                    .get(s.pos_id as usize)
                    .cloned()
                    .unwrap_or_default();
                let synonyms = s
                    .synonyms
                    .split(',')
                    .map(|t| t.trim().to_string())
                    .filter(|t| !t.is_empty())
                    .take(6)
                    .collect();
                DictSense {
                    part_of_speech: pos,
                    definition: s.definition.clone(),
                    example: None,
                    synonyms,
                }
            })
            .collect();
        (entry.word.clone(), ipa, senses)
    }
}

fn decode_entry_block(buf: &[u8]) -> Result<Vec<DecodedEntry>> {
    let mut cur = 0usize;
    let mut entries = Vec::with_capacity(1024);
    while cur < buf.len() {
        let word = read_vstr(buf, &mut cur)?;
        let word_lower = word.to_lowercase();
        let ipa = read_vstr(buf, &mut cur)?;
        let sense_count = read_varint(buf, &mut cur)? as usize;
        let mut senses = Vec::with_capacity(sense_count);
        for _ in 0..sense_count {
            let pos_id = *buf.get(cur).context("Truncated sense pos")?;
            cur += 1;
            let definition = read_vstr(buf, &mut cur)?;
            let synonyms = read_vstr(buf, &mut cur)?;
            senses.push(DecodedSense {
                pos_id,
                definition,
                synonyms,
            });
        }
        entries.push(DecodedEntry {
            word,
            word_lower,
            ipa,
            senses,
        });
    }
    Ok(entries)
}

fn read_u32(buf: &[u8], off: usize) -> Result<u32> {
    let slice: [u8; 4] = buf
        .get(off..off + 4)
        .context("Truncated u32")?
        .try_into()?;
    Ok(u32::from_le_bytes(slice))
}

fn read_u32_cursor(buf: &[u8], cur: &mut usize) -> Result<u32> {
    let val = read_u32(buf, *cur)?;
    *cur += 4;
    Ok(val)
}

fn read_varint(buf: &[u8], cur: &mut usize) -> Result<u64> {
    let mut val = 0u64;
    let mut shift = 0u32;
    loop {
        let byte = *buf.get(*cur).context("Truncated varint")?;
        *cur += 1;
        val |= u64::from(byte & 0x7F) << shift;
        if byte & 0x80 == 0 {
            return Ok(val);
        }
        shift += 7;
        if shift >= 64 {
            bail!("Varint overflow");
        }
    }
}

fn read_vstr(buf: &[u8], cur: &mut usize) -> Result<String> {
    let len = read_varint(buf, cur)? as usize;
    let slice = buf.get(*cur..*cur + len).context("Truncated vstr")?;
    *cur += len;
    Ok(std::str::from_utf8(slice)?.to_string())
}

fn normalize_lookup_word(raw_word: &str) -> String {
    let mut out = String::with_capacity(raw_word.len());
    for ch in raw_word.trim().chars() {
        match ch {
            '\u{00AD}' | '\u{200B}' | '\u{200C}' | '\u{200D}' | '\u{FEFF}' => {}
            '\u{2018}' | '\u{2019}' | '\u{02BC}' => out.push('\''),
            '\u{2010}' | '\u{2011}' | '\u{2012}' | '\u{2013}' | '\u{2014}' => out.push('-'),
            _ => {
                if let Some(lig) = crate::model::expand_ligature(ch) {
                    out.push_str(lig);
                } else {
                    out.push(ch);
                }
            }
        }
    }
    out.trim_matches(|c: char| !c.is_alphabetic() && c != '-' && c != '\'')
        .to_lowercase()
}

fn candidate_english_stems(word: &str) -> Vec<String> {
    let mut out = Vec::new();
    if let Some(s) = word.strip_suffix("'s").or_else(|| word.strip_suffix("’s")) {
        out.push(s.into());
    }
    if let Some(s) = word.strip_suffix("ies") {
        out.push(format!("{s}y"));
    }
    if let Some(s) = word.strip_suffix("ied") {
        out.push(format!("{s}y"));
    }
    if let Some(s) = word.strip_suffix("ing") {
        out.push(s.into());
        out.push(format!("{s}e"));
        if s.len() >= 3 && s.as_bytes()[s.len() - 1] == s.as_bytes()[s.len() - 2] {
            out.push(s[..s.len() - 1].into());
        }
    }
    if let Some(s) = word.strip_suffix("ed") {
        out.push(s.into());
        out.push(format!("{s}e"));
    }
    if let Some(s) = word.strip_suffix("ally") {
        out.push(format!("{s}al"));
        out.push(s.into());
    }
    if let Some(s) = word.strip_suffix("ly") {
        out.push(s.into());
    }
    if let Some(s) = word.strip_suffix("ness") {
        out.push(s.into());
    }
    if let Some(s) = word.strip_suffix("es") {
        out.push(s.into());
    }
    if let Some(s) = word.strip_suffix('s') {
        out.push(s.into());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loads_real_kdict_and_resolves_direct_inflection_stem_and_missing() -> Result<()> {
        let bytes = std::fs::read("../assets/dictionaries/kadambari_en.kdict")?;
        init_offline_dictionary_bytes(bytes)?;

        let direct = lookup_offline_word("  \"Study,\" ".into())?.expect("study entry");
        assert_eq!(direct.headword.to_lowercase(), "study");
        assert!(!direct.senses.is_empty());

        let infl = lookup_offline_word("Studied".into())?.expect("studied entry");
        assert!(!infl.senses.is_empty());
        assert_eq!(infl.queried_word, "studied");

        let stemmed = lookup_offline_word("studying".into())?.expect("studying entry");
        assert!(!stemmed.senses.is_empty());

        let doubled = lookup_offline_word("untrammelledly".into());
        assert!(doubled.is_ok());

        let plural = lookup_offline_word("ephemerally".into())?.expect("ephemerally entry");
        assert!(!plural.senses.is_empty());

        let rare = lookup_offline_word("ephemeral".into())?.expect("ephemeral entry");
        assert_eq!(rare.headword.to_lowercase(), "ephemeral");

        assert!(lookup_offline_word("xyznotaword123".into())?.is_none());
        Ok(())
    }
}
