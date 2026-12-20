use crate::model::{BlockAlign, BlockStyle};

/// Computed CSS properties relevant to book reflow typography.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ComputedStyle {
    pub align: Option<BlockAlign>,
    pub font_scale: Option<f32>,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    /// ARGB `0xFFRRGGBB`.
    pub color: Option<u32>,
    pub text_indent: Option<bool>,
    pub space_before_em: Option<f32>,
    pub space_after_em: Option<f32>,
}

impl ComputedStyle {
    /// Applies inheritable properties from a parent container onto a child.
    pub fn inherit_from(parent: &Self) -> Self {
        Self {
            align: parent.align,
            font_scale: parent.font_scale,
            bold: parent.bold,
            italic: parent.italic,
            color: parent.color,
            text_indent: parent.text_indent,
            space_before_em: None,
            space_after_em: None,
        }
    }

    pub fn merge_from(&mut self, other: &Self) {
        if other.align.is_some() {
            self.align = other.align;
        }
        if other.font_scale.is_some() {
            self.font_scale = other.font_scale;
        }
        if other.bold.is_some() {
            self.bold = other.bold;
        }
        if other.italic.is_some() {
            self.italic = other.italic;
        }
        if other.color.is_some() {
            self.color = other.color;
        }
        if other.text_indent.is_some() {
            self.text_indent = other.text_indent;
        }
        if other.space_before_em.is_some() {
            self.space_before_em = other.space_before_em;
        }
        if other.space_after_em.is_some() {
            self.space_after_em = other.space_after_em;
        }
    }

    pub fn to_block_style(&self) -> Option<BlockStyle> {
        let bs = BlockStyle {
            align: self.align,
            font_scale: self.font_scale.filter(|s| (*s - 1.0).abs() > 0.04),
            bold: self.bold,
            italic: self.italic,
            color: self.color,
            space_before_em: self.space_before_em,
            space_after_em: self.space_after_em,
        };
        if bs.is_empty() {
            None
        } else {
            Some(bs)
        }
    }
}

#[derive(Debug, Clone)]
pub struct DomNode {
    pub tag: String,
    pub classes: Vec<String>,
    pub id: Option<String>,
    pub style: ComputedStyle,
}

#[derive(Debug, Clone)]
struct SimpleSelector {
    tag: Option<String>,
    classes: Vec<String>,
    id: Option<String>,
}

impl SimpleSelector {
    fn matches(&self, node: &DomNode) -> bool {
        if let Some(tag) = &self.tag {
            if tag != "*" && node.tag != *tag {
                return false;
            }
        }
        if let Some(id) = &self.id {
            if node.id.as_deref() != Some(id.as_str()) {
                return false;
            }
        }
        self.classes
            .iter()
            .all(|cls| node.classes.iter().any(|c| c == cls))
    }

    fn specificity(&self) -> u32 {
        u32::from(self.id.is_some()) * 100
            + (self.classes.len() as u32) * 10
            + u32::from(self.tag.as_deref().is_some_and(|t| t != "*"))
    }
}

#[derive(Debug, Clone)]
struct CssRule {
    chain: Vec<SimpleSelector>,
    specificity: u32,
    order: u32,
    style: ComputedStyle,
}

/// Minimal offline CSS cascade matcher supporting EPUB/MOBI typography rules.
#[derive(Debug, Default, Clone)]
pub struct Stylesheet {
    rules: Vec<CssRule>,
    next_order: u32,
}

impl Stylesheet {
    pub fn parse_and_append(&mut self, css: &str) {
        let cleaned = strip_css_comments(css);
        let bytes = cleaned.as_bytes();
        let mut i = 0;

        while i < bytes.len() {
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i >= bytes.len() {
                break;
            }
            if bytes[i] == b'@' {
                i = skip_at_rule(&cleaned, i);
                continue;
            }
            let Some(open_rel) = cleaned[i..].find('{') else {
                break;
            };
            let open = i + open_rel;
            let selectors_raw = cleaned[i..open].trim();
            let Some(close) = find_matching_brace(&cleaned, open) else {
                break;
            };
            let decls_raw = cleaned[open + 1..close].trim();
            let style = parse_declarations(decls_raw);
            if has_any_style(&style) {
                for sel_str in selectors_raw.split(',') {
                    let chain = parse_selector_chain(sel_str);
                    if chain.is_empty() {
                        continue;
                    }
                    let specificity = chain.iter().map(SimpleSelector::specificity).sum();
                    self.rules.push(CssRule {
                        chain,
                        specificity,
                        order: self.next_order,
                        style: style.clone(),
                    });
                    self.next_order += 1;
                }
            }
            i = close + 1;
        }
    }

    pub fn compute_style(&self, stack: &[DomNode], inline_style: Option<&str>) -> ComputedStyle {
        let mut out = if let Some(parent) = stack.len().checked_sub(2).and_then(|idx| stack.get(idx)) {
            ComputedStyle::inherit_from(&parent.style)
        } else {
            ComputedStyle::default()
        };

        let Some(current) = stack.last() else {
            return out;
        };

        let mut matched: Vec<&CssRule> = self
            .rules
            .iter()
            .filter(|rule| matches_chain(&rule.chain, stack, current))
            .collect();
        matched.sort_by_key(|r| (r.specificity, r.order));
        for rule in matched {
            out.merge_from(&rule.style);
        }

        if let Some(raw) = inline_style {
            let inline = parse_declarations(raw);
            out.merge_from(&inline);
        }
        out
    }
}

fn matches_chain(chain: &[SimpleSelector], stack: &[DomNode], current: &DomNode) -> bool {
    let Some(last_sel) = chain.last() else {
        return false;
    };
    if !last_sel.matches(current) {
        return false;
    }
    if chain.len() == 1 {
        return true;
    }
    let mut anc_idx = stack.len().saturating_sub(1);
    for sel in chain[..chain.len() - 1].iter().rev() {
        let mut found = false;
        while anc_idx > 0 {
            anc_idx -= 1;
            if sel.matches(&stack[anc_idx]) {
                found = true;
                break;
            }
        }
        if !found {
            return false;
        }
    }
    true
}

fn strip_css_comments(css: &str) -> String {
    let mut out = String::with_capacity(css.len());
    let mut rest = css;
    while let Some(start) = rest.find("/*") {
        out.push_str(&rest[..start]);
        let after = &rest[start + 2..];
        let Some(end) = after.find("*/") else {
            return out;
        };
        rest = &after[end + 2..];
    }
    out.push_str(rest);
    out
}

fn skip_at_rule(css: &str, start: usize) -> usize {
    let rest = &css[start..];
    let semi = rest.find(';');
    let brace = rest.find('{');
    match (semi, brace) {
        (Some(s), Some(b)) if s < b => start + s + 1,
        (_, Some(b)) => find_matching_brace(css, start + b).map_or(css.len(), |c| c + 1),
        (Some(s), None) => start + s + 1,
        (None, None) => css.len(),
    }
}

fn find_matching_brace(css: &str, open_idx: usize) -> Option<usize> {
    let mut depth = 0usize;
    for (offset, ch) in css[open_idx..].char_indices() {
        match ch {
            '{' => depth += 1,
            '}' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    return Some(open_idx + offset);
                }
            }
            _ => {}
        }
    }
    None
}

fn parse_selector_chain(raw: &str) -> Vec<SimpleSelector> {
    let mut chain = Vec::new();
    for token in raw.split(|c: char| c.is_ascii_whitespace() || c == '>') {
        let tok = token.trim();
        if tok.is_empty() || tok.contains(':') || tok.contains('[') || tok == "+" || tok == "~" {
            continue;
        }
        if let Some(sel) = parse_simple_selector(tok) {
            chain.push(sel);
        }
    }
    chain
}

fn parse_simple_selector(tok: &str) -> Option<SimpleSelector> {
    let mut tag: Option<String> = None;
    let mut classes = Vec::new();
    let mut id: Option<String> = None;

    let mut chars = tok.char_indices().peekable();
    let mut mode = 't';
    let mut buf = String::new();

    let flush = |mode: char,
                 buf: &mut String,
                 tag: &mut Option<String>,
                 classes: &mut Vec<String>,
                 id: &mut Option<String>| {
        if buf.is_empty() {
            return;
        }
        let val = std::mem::take(buf).to_ascii_lowercase();
        match mode {
            '.' => classes.push(val),
            '#' => *id = Some(val),
            _ => *tag = Some(val),
        }
    };

    while let Some((_, ch)) = chars.next() {
        if ch == '.' || ch == '#' {
            flush(mode, &mut buf, &mut tag, &mut classes, &mut id);
            mode = ch;
        } else {
            buf.push(ch);
        }
    }
    flush(mode, &mut buf, &mut tag, &mut classes, &mut id);

    if tag.is_none() && classes.is_empty() && id.is_none() {
        return None;
    }
    Some(SimpleSelector { tag, classes, id })
}

pub fn parse_declarations(raw: &str) -> ComputedStyle {
    let mut style = ComputedStyle::default();
    for decl in raw.split(';') {
        let Some((name, val)) = decl.split_once(':') else {
            continue;
        };
        let prop = name.trim().to_ascii_lowercase();
        let val = val
            .split("!important")
            .next()
            .unwrap_or("")
            .trim();
        if val.is_empty() {
            continue;
        }
        apply_declaration(&mut style, &prop, val);
    }
    style
}

fn apply_declaration(style: &mut ComputedStyle, prop: &str, val: &str) {
    let lower = val.to_ascii_lowercase();
    match prop {
        "text-align" => match lower.as_str() {
            "center" => style.align = Some(BlockAlign::Center),
            "left" | "start" => style.align = Some(BlockAlign::Start),
            "right" | "end" => style.align = Some(BlockAlign::End),
            "justify" => style.align = Some(BlockAlign::Justify),
            _ => {}
        },
        "font-weight" => {
            if lower == "bold" || lower == "bolder" {
                style.bold = Some(true);
            } else if lower == "normal" || lower == "lighter" {
                style.bold = Some(false);
            } else if let Ok(w) = lower.parse::<u16>() {
                style.bold = Some(w >= 600);
            }
        }
        "font-style" => match lower.as_str() {
            "italic" | "oblique" => style.italic = Some(true),
            "normal" => style.italic = Some(false),
            _ => {}
        },
        "font-size" => {
            if let Some(scale) = parse_font_scale(&lower) {
                style.font_scale = Some(scale);
            }
        }
        "color" => {
            if let Some(argb) = parse_css_color(&lower) {
                style.color = Some(argb);
            }
        }
        "text-indent" => {
            if let Some(em) = parse_length_em(&lower) {
                style.text_indent = Some(em > 0.15);
            }
        }
        "margin-top" => {
            if let Some(em) = parse_length_em(&lower) {
                style.space_before_em = Some(em.clamp(0.0, 4.0));
            }
        }
        "margin-bottom" => {
            if let Some(em) = parse_length_em(&lower) {
                style.space_after_em = Some(em.clamp(0.0, 4.0));
            }
        }
        "margin" => {
            let parts: Vec<&str> = lower.split_whitespace().collect();
            let (top, bottom) = match parts.as_slice() {
                [all] => (Some(*all), Some(*all)),
                [vert, _] => (Some(*vert), Some(*vert)),
                [t, _, b] | [t, _, b, _] => (Some(*t), Some(*b)),
                _ => (None, None),
            };
            if let Some(em) = top.and_then(parse_length_em) {
                style.space_before_em = Some(em.clamp(0.0, 4.0));
            }
            if let Some(em) = bottom.and_then(parse_length_em) {
                style.space_after_em = Some(em.clamp(0.0, 4.0));
            }
        }
        _ => {}
    }
}

fn has_any_style(s: &ComputedStyle) -> bool {
    s.align.is_some()
        || s.font_scale.is_some()
        || s.bold.is_some()
        || s.italic.is_some()
        || s.color.is_some()
        || s.text_indent.is_some()
        || s.space_before_em.is_some()
        || s.space_after_em.is_some()
}

pub fn parse_font_scale(val: &str) -> Option<f32> {
    let scale = match val {
        "xx-small" => 0.72,
        "x-small" => 0.78,
        "small" | "smaller" => 0.88,
        "medium" => 1.0,
        "large" | "larger" => 1.2,
        "x-large" => 1.5,
        "xx-large" => 1.9,
        _ => {
            if let Some(v) = val.strip_suffix('%') {
                v.trim().parse::<f32>().ok()? / 100.0
            } else if let Some(v) = val.strip_suffix("rem") {
                v.trim().parse::<f32>().ok()?
            } else if let Some(v) = val.strip_suffix("em") {
                v.trim().parse::<f32>().ok()?
            } else if let Some(v) = val.strip_suffix("pt") {
                v.trim().parse::<f32>().ok()? / 12.0
            } else if let Some(v) = val.strip_suffix("px") {
                v.trim().parse::<f32>().ok()? / 16.0
            } else {
                return None;
            }
        }
    };
    Some(scale.clamp(0.72, 2.4))
}

pub fn parse_length_em(val: &str) -> Option<f32> {
    if val == "0" {
        return Some(0.0);
    }
    if val == "auto" {
        return None;
    }
    let em = if let Some(v) = val.strip_suffix("rem") {
        v.trim().parse::<f32>().ok()?
    } else if let Some(v) = val.strip_suffix("em") {
        v.trim().parse::<f32>().ok()?
    } else if let Some(v) = val.strip_suffix("pt") {
        v.trim().parse::<f32>().ok()? / 12.0
    } else if let Some(v) = val.strip_suffix("px") {
        v.trim().parse::<f32>().ok()? / 16.0
    } else if let Some(v) = val.strip_suffix('%') {
        v.trim().parse::<f32>().ok()? / 30.0
    } else if let Some(v) = val.strip_suffix("in") {
        v.trim().parse::<f32>().ok()? * 6.0
    } else {
        return None;
    };
    Some(em)
}

/// Parses `#rgb`, `#rrggbb`, `rgb(r,g,b)`, `rgba(r,g,b,a)`, and common CSS named colors.
pub fn parse_css_color(raw: &str) -> Option<u32> {
    let val = raw.trim().to_ascii_lowercase();
    if let Some(hex) = val.strip_prefix('#') {
        return match hex.len() {
            3 => {
                let mut rgb = 0u32;
                for ch in hex.chars() {
                    let d = ch.to_digit(16)?;
                    rgb = (rgb << 8) | (d * 17);
                }
                Some(0xFF00_0000 | rgb)
            }
            6 => u32::from_str_radix(hex, 16).ok().map(|rgb| 0xFF00_0000 | rgb),
            _ => None,
        };
    }
    if let Some(inner) = val
        .strip_prefix("rgb(")
        .or_else(|| val.strip_prefix("rgba("))
        .and_then(|s| s.strip_suffix(')'))
    {
        let parts: Vec<&str> = inner.split(',').map(str::trim).collect();
        if parts.len() >= 3 {
            let r = parts[0].parse::<u32>().ok()?.min(255);
            let g = parts[1].parse::<u32>().ok()?.min(255);
            let b = parts[2].parse::<u32>().ok()?.min(255);
            return Some(0xFF00_0000 | (r << 16) | (g << 8) | b);
        }
    }
    let named = match val.as_str() {
        "black" => 0xFF00_0000,
        "white" => 0xFFFF_FFFF,
        "red" => 0xFFCC_0000,
        "darkred" | "maroon" => 0xFF8B_0000,
        "crimson" => 0xFFDC_143C,
        "firebrick" => 0xFFB2_2222,
        "indianred" => 0xFFCD_5C5C,
        "orangered" => 0xFFFF_4500,
        "orange" => 0xFFE6_7E22,
        "gold" => 0xFFD4_A017,
        "brown" | "saddlebrown" => 0xFF8B_4513,
        "sienna" => 0xFFA0_522D,
        "green" => 0xFF22_8B22,
        "darkgreen" => 0xFF00_6400,
        "teal" => 0xFF00_8080,
        "blue" => 0xFF1D_4ED8,
        "darkblue" | "navy" => 0xFF00_0080,
        "royalblue" => 0xFF41_69E1,
        "steelblue" => 0xFF46_82B4,
        "purple" => 0xFF80_0080,
        "indigo" => 0xFF4B_0082,
        "gray" | "grey" => 0xFF80_8080,
        "darkgray" | "darkgrey" | "dimgray" | "dimgrey" => 0xFF69_6969,
        _ => return None,
    };
    Some(named)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cascade_and_inline_overrides() {
        let mut sheet = Stylesheet::default();
        sheet.parse_and_append(
            r#"
            /* comment */
            @media screen { p { color: green; } }
            p { text-align: justify; text-indent: 1.5em; margin: 0; }
            p.title, .book-title {
                text-align: center;
                font-size: 1.6em;
                font-weight: bold;
                color: #c62828;
                text-indent: 0;
                margin-top: 1.2em;
                margin-bottom: 1em;
            }
            "#,
        );
        let stack = vec![
            DomNode {
                tag: "body".into(),
                classes: vec![],
                id: None,
                style: ComputedStyle::default(),
            },
            DomNode {
                tag: "p".into(),
                classes: vec!["title".into()],
                id: None,
                style: ComputedStyle::default(),
            },
        ];
        let s = sheet.compute_style(&stack, Some("font-style: italic"));
        assert_eq!(s.align, Some(BlockAlign::Center));
        assert_eq!(s.bold, Some(true));
        assert_eq!(s.italic, Some(true));
        assert_eq!(s.color, Some(0xFFC6_2828));
        assert_eq!(s.text_indent, Some(false));
        assert_eq!(s.space_before_em, Some(1.2));
        assert_eq!(s.space_after_em, Some(1.0));
        assert!((s.font_scale.unwrap() - 1.6).abs() < 0.01);
    }
}
