//! HTML5 tokenizer and tree builder (WHATWG-inspired, scripting disabled) plus URL resolution.

use crate::dom::{Attr, Document, NodeKind};

const MAX_DEPTH: usize = 512;

fn named_entity(name: &str) -> Option<u32> {
    // The common ones first, before the Latin-1 scan.
    match name {
        "amp" => return Some(38),
        "lt" => return Some(60),
        "gt" => return Some(62),
        "quot" => return Some(34),
        "apos" => return Some(39),
        "nbsp" => return Some(160),
        _ => {}
    }
    let latin1 = "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml";
    for (i, n) in latin1.split_whitespace().enumerate() {
        if n == name {
            return Some(160 + i as u32);
        }
    }
    let cp: u32 = match name {
        "amp" | "AMP" => 38,
        "lt" | "LT" => 60,
        "gt" | "GT" => 62,
        "quot" | "QUOT" => 34,
        "apos" => 39,
        "COPY" => 169,
        "REG" => 174,
        "trade" => 8482,
        "hellip" => 8230,
        "mdash" => 8212,
        "ndash" => 8211,
        "lsquo" => 8216,
        "rsquo" => 8217,
        "sbquo" => 8218,
        "ldquo" => 8220,
        "rdquo" => 8221,
        "bdquo" => 8222,
        "lsaquo" => 8249,
        "rsaquo" => 8250,
        "bull" => 8226,
        "dagger" => 8224,
        "Dagger" => 8225,
        "permil" => 8240,
        "prime" => 8242,
        "Prime" => 8243,
        "euro" => 8364,
        "larr" => 8592,
        "uarr" => 8593,
        "rarr" => 8594,
        "darr" => 8595,
        "harr" => 8596,
        "lArr" => 8656,
        "rArr" => 8658,
        "minus" => 8722,
        "lowast" => 8727,
        "radic" => 8730,
        "infin" => 8734,
        "asymp" => 8776,
        "ne" => 8800,
        "equiv" => 8801,
        "le" => 8804,
        "ge" => 8805,
        "sum" => 8721,
        "prod" => 8719,
        "int" => 8747,
        "part" => 8706,
        "nabla" => 8711,
        "isin" => 8712,
        "ensp" => 8194,
        "emsp" => 8195,
        "thinsp" => 8201,
        "zwnj" => 8204,
        "zwj" => 8205,
        "lrm" => 8206,
        "rlm" => 8207,
        "OElig" => 338,
        "oelig" => 339,
        "Scaron" => 352,
        "scaron" => 353,
        "Yuml" => 376,
        "fnof" => 402,
        "circ" => 710,
        "tilde" => 732,
        "alpha" => 945,
        "beta" => 946,
        "gamma" => 947,
        "delta" => 948,
        "epsilon" => 949,
        "theta" => 952,
        "lambda" => 955,
        "mu" => 956,
        "pi" => 960,
        "sigma" => 963,
        "omega" => 969,
        "Delta" => 916,
        "Sigma" => 931,
        "Omega" => 937,
        "star" => 9734,
        "starf" => 9733,
        "check" => 10003,
        "cross" => 10007,
        "hearts" => 9829,
        _ => return None,
    };
    Some(cp)
}

/// Numeric references in 0x80..0x9F mean windows-1252 characters.
fn fix_codepoint(cp: u32) -> u32 {
    let table: [u32; 32] = [8364, 129, 8218, 402, 8222, 8230, 8224, 8225, 710, 8240, 352, 8249, 338, 141, 381, 143, 144, 8216, 8217, 8220, 8221, 8226, 8211, 8212, 732, 8482, 353, 8250, 339, 157, 382, 376];
    if cp >= 128 && cp <= 159 {
        table[(cp - 128) as usize]
    } else if cp == 0 || cp > 1114111 || (cp >= 55296 && cp <= 57343) {
        65533
    } else {
        cp
    }
}

fn char_of(cp: u32) -> char {
    match char::from_u32(cp) {
        Some(c) => c,
        None => '\u{FFFD}',
    }
}

fn decode_with(input: &str, in_attr: bool) -> String {
    if !input.contains("&") {
        return input.to_string();
    }
    let s: Vec<char> = input.chars().collect();
    let n = s.len();
    let mut out = String::new();
    let mut i: usize = 0;
    while i < n {
        if s[i] != '&' {
            out.push(s[i]);
            i += 1;
            continue;
        }
        let mut j = i + 1;
        if j < n && s[j] == '#' {
            j += 1;
            let mut radix: u32 = 10;
            if j < n && (s[j] == 'x' || s[j] == 'X') {
                radix = 16;
                j += 1;
            }
            let mut cp: u32 = 0;
            let mut digits = 0;
            while j < n {
                match s[j].to_digit(radix) {
                    Some(d) => {
                        if cp <= 1114111 {
                            cp = cp * radix + d;
                        }
                        digits += 1;
                        j += 1;
                    }
                    None => break,
                }
            }
            if digits == 0 {
                out.push('&');
                i += 1;
                continue;
            }
            if j < n && s[j] == ';' {
                j += 1;
            }
            out.push(char_of(fix_codepoint(cp)));
            i = j;
            continue;
        }
        let mut name = String::new();
        while j < n && s[j].is_ascii_alphanumeric() && name.len() < 32 {
            name.push(s[j]);
            j += 1;
        }
        let semi = j < n && s[j] == ';';
        if semi {
            if let Some(cp) = named_entity(&name) {
                out.push(char_of(cp));
                i = j + 1;
                continue;
            }
        } else if matches!(name.as_str(), "amp" | "lt" | "gt" | "quot" | "nbsp" | "copy" | "reg") {
            if !(in_attr && j < n && s[j] == '=') {
                if let Some(cp) = named_entity(&name) {
                    out.push(char_of(cp));
                    i = j;
                    continue;
                }
            }
        }
        out.push('&');
        i += 1;
    }
    out
}

pub fn decode_entities(input: &str) -> String {
    decode_with(input, false)
}

fn is_space(c: char) -> bool {
    c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '\x0c'
}

fn is_head_tag(tag: &str) -> bool {
    matches!(tag, "base" | "link" | "meta" | "title" | "style" | "script" | "noscript" | "template")
}

fn closes_p(tag: &str) -> bool {
    matches!(tag, "address" | "article" | "aside" | "blockquote" | "details" | "dialog" | "dir" | "div" | "dl" | "fieldset" | "figcaption" | "figure" | "footer" | "form" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "header" | "hgroup" | "hr" | "main" | "menu" | "nav" | "ol" | "p" | "pre" | "section" | "summary" | "table" | "ul" | "li" | "dt" | "dd")
}

fn is_heading(tag: &str) -> bool {
    matches!(tag, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
}

struct Builder {
    doc: Document,
    stack: Vec<usize>,
    html: usize,
    head: usize,
    body: usize,
}

impl Builder {
    fn current(&self) -> usize {
        match self.stack.last() {
            Some(id) => *id,
            None => self.doc.root,
        }
    }

    fn current_tag(&self) -> &str {
        self.doc.nodes[self.current()].tag.as_str()
    }

    fn ensure_html(&mut self, attrs: Vec<Attr>) {
        if self.html == 0 {
            let root = self.doc.root;
            self.html = self.doc.append(root, NodeKind::Element, "html", "", attrs);
            self.stack.clear();
            self.stack.push(self.html);
        } else {
            self.merge_attrs(self.html, attrs);
        }
    }

    fn merge_attrs(&mut self, id: usize, attrs: Vec<Attr>) {
        for a in attrs {
            if self.doc.nodes[id].attrs.len() < MAX_ATTRS && !self.doc.has_attr(id, &a.name) {
                self.doc.nodes[id].attrs.push(a);
            }
        }
    }

    fn ensure_head(&mut self, attrs: Vec<Attr>) {
        self.ensure_html(Vec::new());
        if self.head == 0 && self.body == 0 {
            self.head = self.doc.append(self.html, NodeKind::Element, "head", "", attrs);
            self.stack.push(self.head);
        }
    }

    fn ensure_body(&mut self, attrs: Vec<Attr>) {
        if self.body == 0 {
            self.ensure_head(Vec::new());
            self.stack.clear();
            self.stack.push(self.html);
            self.body = self.doc.append(self.html, NodeKind::Element, "body", "", attrs);
            self.stack.push(self.body);
        } else {
            self.merge_attrs(self.body, attrs);
        }
    }

    /// Pop up to and including the nearest `targets` element, unless a `stops` element comes first.
    fn close_in_scope(&mut self, targets: &[&str], stops: &[&str]) -> bool {
        let mut i = self.stack.len();
        while i > 0 {
            i -= 1;
            let tag = self.doc.nodes[self.stack[i]].tag.as_str();
            if targets.contains(&tag) {
                self.stack.truncate(i);
                return true;
            }
            if stops.contains(&tag) || tag == "html" || tag == "body" {
                return false;
            }
        }
        false
    }

    fn implicit_close(&mut self, tag: &str) {
        let p_stops = ["table", "td", "th", "caption", "button", "template", "svg", "math"];
        if closes_p(tag) {
            self.close_in_scope(&["p"], &p_stops);
        }
        if tag == "li" {
            self.close_in_scope(&["li"], &["ul", "ol", "menu", "table", "template"]);
        } else if tag == "dt" || tag == "dd" {
            self.close_in_scope(&["dt", "dd"], &["dl", "table", "template"]);
        } else if tag == "tr" {
            self.close_in_scope(&["tr"], &["table", "thead", "tbody", "tfoot", "template"]);
        } else if tag == "td" || tag == "th" {
            self.close_in_scope(&["td", "th"], &["tr", "table", "template"]);
        } else if tag == "thead" || tag == "tbody" || tag == "tfoot" {
            self.close_in_scope(&["thead", "tbody", "tfoot", "caption", "colgroup"], &["table", "template"]);
        } else if tag == "option" {
            self.close_in_scope(&["option"], &["select", "datalist", "optgroup"]);
        } else if tag == "optgroup" {
            self.close_in_scope(&["option"], &["select", "optgroup"]);
            self.close_in_scope(&["optgroup"], &["select"]);
        } else if tag == "a" {
            self.close_in_scope(&["a"], &["table", "td", "th", "div", "li", "template"]);
        } else if tag == "button" {
            self.close_in_scope(&["button"], &["form", "table", "template"]);
        } else if is_heading(tag) && is_heading(self.current_tag()) {
            self.stack.pop();
        }
    }

    fn start_tag(&mut self, tag: &str, attrs: Vec<Attr>, self_closing: bool) {
        if tag == "html" {
            self.ensure_html(attrs);
            return;
        }
        if tag == "head" {
            self.ensure_head(attrs);
            return;
        }
        if tag == "body" {
            self.ensure_body(attrs);
            return;
        }
        if self.body == 0 && is_head_tag(tag) {
            if self.head == 0 {
                self.ensure_head(Vec::new());
            }
        } else if self.body == 0 && !self.stack.iter().any(|x| {
            let t = &self.doc.nodes[*x].tag;
            t == "template" || t == "noscript"
        }) {
            self.ensure_body(Vec::new());
        }
        self.implicit_close(tag);
        let id = self.doc.append(self.current(), NodeKind::Element, tag, "", attrs);
        let foreign = tag == "svg" || tag == "math" || self.stack.iter().any(|x| {
            let t = &self.doc.nodes[*x].tag;
            t == "svg" || t == "math"
        });
        if !crate::dom::is_void_tag(tag) && !(self_closing && foreign) && self.stack.len() < MAX_DEPTH {
            self.stack.push(id);
        }
    }

    fn end_tag(&mut self, tag: &str) {
        if tag == "html" || tag == "body" {
            return;
        }
        if tag == "br" {
            self.start_tag("br", Vec::new(), false);
            return;
        }
        let mut i = self.stack.len();
        while i > 0 {
            i -= 1;
            let t = self.doc.nodes[self.stack[i]].tag.as_str();
            if t == tag || (is_heading(tag) && is_heading(t)) {
                self.stack.truncate(i);
                return;
            }
            // A stray end tag never closes across a table or list boundary.
            let table_part = matches!(tag, "table" | "tr" | "td" | "th" | "tbody" | "thead" | "tfoot" | "caption");
            if (t == "table" && !table_part) || ((t == "ul" || t == "ol") && tag == "li") {
                break;
            }
        }
        if tag == "p" {
            self.start_tag("p", Vec::new(), false);
            self.stack.pop();
        }
    }

    fn text(&mut self, text: &str) {
        if text.is_empty() {
            return;
        }
        let blank = text.chars().all(|c| is_space(c));
        if self.body == 0 {
            let cur = self.current();
            let inside = cur != self.doc.root && cur != self.html && cur != self.head;
            if !inside {
                if blank {
                    return;
                }
                self.ensure_body(Vec::new());
            }
        }
        let parent = self.current();
        let last = match self.doc.nodes[parent].children.last() {
            Some(c) => *c,
            None => 0,
        };
        if last != 0 && self.doc.nodes[last].kind == NodeKind::Text {
            self.doc.nodes[last].text.push_str(text);
        } else {
            self.doc.append(parent, NodeKind::Text, "", text, Vec::new());
        }
    }

    fn leaf(&mut self, kind: NodeKind, text: &str) {
        let parent = self.current();
        self.doc.append(parent, kind, "", text, Vec::new());
    }
}

fn slice_string(s: &Vec<char>, a: usize, b: usize) -> String {
    let mut out = String::new();
    let mut i = a;
    while i < b && i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out
}

fn starts_at(s: &Vec<char>, at: usize, lit: &str) -> bool {
    let mut i = at;
    for c in lit.chars() {
        if i >= s.len() || s[i].to_ascii_lowercase() != c {
            return false;
        }
        i += 1;
    }
    true
}

/// `lit` starts with punctuation, so most positions are ruled out by one compare.
fn find_from(s: &Vec<char>, from: usize, lit: &str) -> usize {
    let first = lit.chars().next().unwrap_or('<');
    let mut i = from;
    while i < s.len() {
        if s[i] == first && starts_at(s, i, lit) {
            return i;
        }
        i += 1;
    }
    s.len()
}

pub fn parse_html(input: &str) -> Document {
    let mut s: Vec<char> = Vec::new();
    let mut prev_cr = false;
    for c in input.chars() {
        if c == '\r' {
            s.push('\n');
        } else if !(c == '\n' && prev_cr) && c != '\u{FEFF}' && c != '\0' {
            s.push(c);
        }
        prev_cr = c == '\r';
    }
    let n = s.len();
    let mut b = Builder { doc: Document::new(), stack: Vec::new(), html: 0, head: 0, body: 0 };
    let mut pending = String::new();
    let mut i: usize = 0;
    while i < n {
        let c = s[i];
        if c != '<' || i + 1 >= n {
            pending.push(c);
            i += 1;
            continue;
        }
        let d = s[i + 1];
        let is_end = d == '/' && i + 2 < n && s[i + 2].is_ascii_alphabetic();
        if !(d.is_ascii_alphabetic() || is_end || d == '!' || d == '?' || d == '/') {
            pending.push(c);
            i += 1;
            continue;
        }
        if !pending.is_empty() {
            let t = decode_entities(&pending);
            b.text(&t);
            pending = String::new();
        }
        if d == '!' && starts_at(&s, i, "<!--") {
            // "<!-->" closes immediately, so the search starts at the dashes.
            let end = find_from(&s, i + 2, "-->");
            b.leaf(NodeKind::Comment, &slice_string(&s, i + 4, end));
            i = end + 3;
            continue;
        }
        if d == '!' || d == '?' || (d == '/' && !is_end) {
            let end = find_from(&s, i + 1, ">");
            if starts_at(&s, i, "<!doctype") {
                let body = slice_string(&s, i + 9, end);
                b.leaf(NodeKind::Doctype, body.trim());
            } else if !(d == '/' && end == i + 2) {
                b.leaf(NodeKind::Comment, &slice_string(&s, i + 2, end));
            }
            i = end + 1;
            continue;
        }
        let mut j = if is_end { i + 2 } else { i + 1 };
        let mut tag = String::new();
        while j < n && !is_space(s[j]) && s[j] != '/' && s[j] != '>' {
            tag.push(s[j].to_ascii_lowercase());
            j += 1;
        }
        let mut attrs: Vec<Attr> = Vec::new();
        // Only a tag with many attributes pays for a set of their names.
        let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
        let mut self_closing = false;
        let mut closed = false;
        while j < n {
            if s[j] == '>' {
                closed = true;
                j += 1;
                break;
            }
            if is_space(s[j]) {
                j += 1;
                continue;
            }
            if s[j] == '/' {
                self_closing = j + 1 < n && s[j + 1] == '>';
                j += 1;
                continue;
            }
            let mut name = String::new();
            name.push(s[j].to_ascii_lowercase());
            j += 1;
            while j < n && !is_space(s[j]) && s[j] != '/' && s[j] != '>' && s[j] != '=' {
                name.push(s[j].to_ascii_lowercase());
                j += 1;
            }
            while j < n && is_space(s[j]) {
                j += 1;
            }
            let mut value = String::new();
            if j < n && s[j] == '=' {
                j += 1;
                while j < n && is_space(s[j]) {
                    j += 1;
                }
                if j < n && (s[j] == '"' || s[j] == '\'') {
                    let q = s[j];
                    j += 1;
                    while j < n && s[j] != q {
                        value.push(s[j]);
                        j += 1;
                    }
                    j += 1;
                } else {
                    while j < n && !is_space(s[j]) && s[j] != '>' {
                        value.push(s[j]);
                        j += 1;
                    }
                }
            }
            let fresh = if attrs.len() < 8 {
                !attrs.iter().any(|a| a.name == name)
            } else {
                if seen.is_empty() {
                    for a in attrs.iter() {
                        seen.insert(a.name.clone());
                    }
                }
                seen.insert(name.clone())
            };
            if attrs.len() < MAX_ATTRS && fresh {
                let value = if value.contains("&") { decode_with(&value, true) } else { value };
                attrs.push(Attr { name: name, value: value });
            }
        }
        i = j;
        // A tag cut off by end of input is dropped.
        if !closed {
            break;
        }
        if is_end {
            b.end_tag(&tag);
            continue;
        }
        b.start_tag(&tag, attrs, self_closing);
        let rcdata = tag == "title" || tag == "textarea";
        let foreign_self_closed = self_closing && b.current_tag() != tag;
        if (rcdata || crate::dom::is_raw_text_tag(&tag)) && !foreign_self_closed {
            let close = format!("</{}", tag);
            let mut end = find_from(&s, i, &close);
            while end < n {
                let after = end + close.len();
                if after >= n || is_space(s[after]) || s[after] == '>' || s[after] == '/' {
                    break;
                }
                end = find_from(&s, end + 1, &close);
            }
            if tag == "textarea" && i < end && s[i] == '\n' {
                i += 1;
            }
            let raw = slice_string(&s, i, end);
            if rcdata {
                b.text(&decode_entities(&raw));
            } else {
                b.text(&raw);
            }
            if end < n {
                b.end_tag(&tag);
                i = find_from(&s, end, ">") + 1;
            } else {
                i = n;
            }
        } else if (tag == "pre" || tag == "listing") && i < n && s[i] == '\n' {
            i += 1;
        }
    }
    if !pending.is_empty() {
        let t = decode_entities(&pending);
        b.text(&t);
    }
    b.ensure_body(Vec::new());
    b.doc
}

/// Attributes kept per element; the rest are dropped.
const MAX_ATTRS: usize = 512;

/// Length of the scheme including ':' or 0 when `u` has none.
fn scheme_len(u: &str) -> usize {
    let mut i: usize = 0;
    for c in u.chars() {
        if c == ':' {
            return if i == 0 { 0 } else { i + 1 };
        }
        let ok = c.is_ascii_alphabetic() || (i > 0 && (c.is_ascii_digit() || c == '+' || c == '-' || c == '.'));
        if !ok {
            return 0;
        }
        i += 1;
    }
    0
}

fn remove_dot_segments(path: &str) -> String {
    let parts: Vec<String> = path.split("/").map(|p| p.to_string()).collect();
    let mut out: Vec<String> = Vec::new();
    let count = parts.len();
    for (i, p) in parts.iter().enumerate() {
        let last = i + 1 == count;
        if p == "." || p.eq_ignore_ascii_case("%2e") {
            if last {
                out.push(String::new());
            }
        } else if p == ".." || p.eq_ignore_ascii_case("%2e%2e") || p.eq_ignore_ascii_case(".%2e") || p.eq_ignore_ascii_case("%2e.") {
            if out.len() > 1 {
                out.pop();
            }
            if last {
                out.push(String::new());
            }
        } else {
            out.push(p.clone());
        }
    }
    out.join("/")
}

// Keep authority, query and fragment out of dot-segment normalization.
fn normalize_hierarchical(scheme: &str, rest: &str) -> String {
    if !rest.starts_with("//") { return format!("{}{}", scheme, rest); }
    let end = rest.find(|c| c == '?' || c == '#').unwrap_or(rest.len());
    let start = rest[2..end].find('/').map(|i| i + 2).unwrap_or(end);
    format!("{}{}{}{}", scheme, &rest[..start], remove_dot_segments(&rest[start..end]), &rest[end..])
}

/// RFC 3986 reference resolution for the URLs found in pages.
pub fn resolve_url(base: &str, href: &str) -> String {
    let h: String = href.trim().chars().filter(|c| *c != '\n' && *c != '\t' && *c != '\r').collect();
    let h = h.replace(" ", "%20");
    let encoded_base = base.replace(" ", "%20");
    let base = encoded_base.as_str();
    let absolute = scheme_len(&h);
    if absolute > 0 {
        return normalize_hierarchical(&h[..absolute], &h[absolute..]);
    }
    let sl = scheme_len(base);
    if sl == 0 {
        return h;
    }
    let no_frag = base.split("#").next().unwrap_or("").to_string();
    if h.is_empty() {
        return no_frag;
    }
    if h.starts_with("#") {
        return format!("{}{}", no_frag, h);
    }
    let scheme: String = base.chars().take(sl).collect();
    let rest: String = no_frag.chars().skip(sl).collect();
    if h.starts_with("//") {
        return normalize_hierarchical(&scheme, &h);
    }
    if !rest.starts_with("//") {
        // Opaque bases such as data: or about: cannot resolve relative references.
        return h;
    }
    let mut authority = String::new();
    let mut path = String::new();
    let mut in_path = false;
    for c in rest.chars().skip(2) {
        if !in_path && (c == '/' || c == '?') {
            in_path = true;
        }
        if in_path {
            path.push(c);
        } else {
            authority.push(c);
        }
    }
    let base_path = path.split("?").next().unwrap_or("").to_string();
    let origin = format!("{}//{}", scheme, authority);
    if h.starts_with("?") {
        let p = if base_path.is_empty() { "/".to_string() } else { base_path };
        return format!("{}{}{}", origin, p, h);
    }
    let mut ref_path = String::new();
    let mut suffix = String::new();
    let mut in_suffix = false;
    for c in h.chars() {
        if c == '?' || c == '#' {
            in_suffix = true;
        }
        if in_suffix {
            suffix.push(c);
        } else {
            ref_path.push(c);
        }
    }
    let merged = if ref_path.starts_with("/") {
        ref_path
    } else {
        let mut segs: Vec<String> = base_path.split("/").map(|p| p.to_string()).collect();
        segs.pop();
        let dir = segs.join("/");
        format!("{}/{}", dir, ref_path)
    };
    format!("{}{}{}", origin, remove_dot_segments(&merged), suffix)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entities() {
        assert_eq!(decode_entities("a &amp; b &lt;c&gt; &#65;&#x42; &eacute; &copy 2"), "a & b <c> AB é © 2");
        assert_eq!(decode_entities("&#150; &#0; &bogus; & &#;"), "– \u{FFFD} &bogus; & &#;");
        assert_eq!(decode_with("?a=1&lt=2", true), "?a=1&lt=2");
    }

    #[test]
    fn builds_implied_structure() {
        let d = parse_html("<!DOCTYPE html><title>A &amp; B</title><p>one<p>two<ul><li>x<li>y</ul>");
        assert_eq!(d.title(), "A & B");
        let body = d.body_or_root();
        assert_eq!(d.inner_html(body), "<p>one</p><p>two</p><ul><li>x</li><li>y</li></ul>");
        assert!(d.outer_html(d.root).starts_with("<!DOCTYPE html><html><head><title>"));
    }

    #[test]
    fn raw_text_tables_and_attributes() {
        let d = parse_html("<script>if (a</b) x=\"<p>\";</script><table><tr><td>1<td>2</tr></table><input value='a&quot;b' disabled><!--c-->");
        let s = d.first_by_tag("script").unwrap();
        assert_eq!(d.text_content(s), "if (a</b) x=\"<p>\";");
        let t = d.first_by_tag("table").unwrap();
        assert_eq!(d.inner_html(t), "<tr><td>1</td><td>2</td></tr>");
        let input = d.first_by_tag("input").unwrap();
        assert_eq!(d.get_attr(input, "value"), Some("a\"b".to_string()));
        assert_eq!(d.get_attr(input, "disabled"), Some(String::new()));
    }

    #[test]
    fn survives_junk() {
        let d = parse_html("</div></p><<a <b x=");
        assert!(d.nodes.len() > 3);
        parse_html("<!-->x<!");
        parse_html("<textarea>\n<b></textarea");
    }

    #[test]
    fn urls() {
        let base = "https://example.test/a/b/c.html?q=1#f";
        assert_eq!(resolve_url(base, "//cdn.test/x/../a b?q=c%20d"), "https://cdn.test/a%20b?q=c%20d");
        assert_eq!(resolve_url(base, "../a b"), "https://example.test/a/a%20b");
        assert_eq!(resolve_url(base, "https://example.test/a/%2E%2E/b"), "https://example.test/b");
        assert_eq!(resolve_url(base, "%2e/.%2E/%2e./%2F/%2eX?%2E#%2e"), "https://example.test/%2F/%2eX?%2E#%2e");
        assert_eq!(resolve_url(base, "%2E%2e"), "https://example.test/a/");
        assert_eq!(resolve_url(base, "d.html"), "https://example.test/a/b/d.html");
        assert_eq!(resolve_url(base, "../x"), "https://example.test/a/x");
        assert_eq!(resolve_url(base, "/r?z"), "https://example.test/r?z");
        assert_eq!(resolve_url(base, "?n=2"), "https://example.test/a/b/c.html?n=2");
        assert_eq!(resolve_url(base, "#top"), "https://example.test/a/b/c.html?q=1#top");
        assert_eq!(resolve_url(base, "//cdn.test/i.png"), "https://cdn.test/i.png");
        assert_eq!(resolve_url(base, "mailto:a@b.test"), "mailto:a@b.test");
        assert_eq!(resolve_url("https://example.test", "p"), "https://example.test/p");
        assert_eq!(resolve_url(base, ""), "https://example.test/a/b/c.html?q=1");
    }
}

#[test]
fn attribute_floods_are_capped() {
    let mut html = String::from("<div id=x id=y");
    for i in 0..80000 {
        html.push_str(format!(" a{} a0", i).as_str());
    }
    html.push_str(">t</div>");
    let started = std::time::Instant::now();
    let doc = parse_html(html.as_str());
    assert!(started.elapsed().as_secs() < 3);
    let most = doc.nodes.iter().map(|n| n.attrs.len()).max().unwrap();
    assert_eq!(most, MAX_ATTRS);
}
