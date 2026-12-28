//! CSS selector parser and right-to-left matcher over the arena DOM.

use crate::dom::{Document, NodeKind};

#[derive(Clone, Copy, PartialEq, Debug)]
enum Kind {
    Universal,
    Tag,
    Id,
    Class,
    Attribute,
    Pseudo,
    Nth,
    Not,
    Is,
    Has,
}

#[derive(Clone, Debug)]
struct Simple {
    kind: Kind,
    name: String,
    value: String,
    op: char,
    insensitive: bool,
    a: i64,
    b: i64,
    list: Vec<Complex>,
}

#[derive(Clone, Debug)]
struct Compound {
    simples: Vec<Simple>,
}

/// `combs[i]` joins `parts[i]` and `parts[i + 1]`; `lead` relates a `:has()` argument to its anchor.
#[derive(Clone, Debug)]
struct Complex {
    lead: char,
    parts: Vec<Compound>,
    combs: Vec<char>,
}

fn simple(kind: Kind, name: String) -> Simple {
    Simple { kind: kind, name: name, value: String::new(), op: ' ', insensitive: false, a: 0, b: 0, list: Vec::new() }
}

struct Parser {
    s: Vec<char>,
    i: usize,
    depth: usize,
    ok: bool,
}

impl Parser {
    fn peek(&self) -> char {
        if self.i < self.s.len() { self.s[self.i] } else { '\0' }
    }

    fn skip_ws(&mut self) -> bool {
        let start = self.i;
        while self.i < self.s.len() && self.s[self.i].is_whitespace() {
            self.i += 1;
        }
        self.i > start
    }

    fn escape(&mut self, out: &mut String) {
        self.i += 1;
        let mut cp: u32 = 0;
        let mut digits = 0;
        while digits < 6 && self.i < self.s.len() {
            match self.s[self.i].to_digit(16) {
                Some(d) => {
                    cp = cp * 16 + d;
                    digits += 1;
                    self.i += 1;
                }
                None => break,
            }
        }
        if digits > 0 {
            if let Some(c) = char::from_u32(cp) {
                out.push(c);
            }
            if self.peek() == ' ' {
                self.i += 1;
            }
        } else if self.i < self.s.len() {
            out.push(self.s[self.i]);
            self.i += 1;
        }
    }

    fn ident(&mut self) -> String {
        let mut out = String::new();
        while self.i < self.s.len() {
            let c = self.s[self.i];
            if c == '\\' {
                self.escape(&mut out);
            } else if c.is_alphanumeric() || c == '-' || c == '_' || (c as u32) >= 128 {
                out.push(c);
                self.i += 1;
            } else {
                break;
            }
        }
        if out.is_empty() {
            self.ok = false;
        }
        out
    }

    fn string_or_ident(&mut self) -> String {
        let q = self.peek();
        if q != '"' && q != '\'' {
            return self.ident();
        }
        self.i += 1;
        let mut out = String::new();
        while self.i < self.s.len() && self.s[self.i] != q {
            if self.s[self.i] == '\\' {
                self.escape(&mut out);
            } else {
                out.push(self.s[self.i]);
                self.i += 1;
            }
        }
        if self.peek() != q {
            self.ok = false;
        }
        self.i += 1;
        out
    }

    fn expect(&mut self, c: char) {
        self.skip_ws();
        if self.peek() == c {
            self.i += 1;
        } else {
            self.ok = false;
        }
    }

    fn list(&mut self, relative: bool) -> Vec<Complex> {
        let mut out: Vec<Complex> = Vec::new();
        self.depth += 1;
        if self.depth > 16 {
            self.ok = false;
        }
        while self.ok {
            out.push(self.complex(relative));
            self.skip_ws();
            if self.peek() != ',' {
                break;
            }
            self.i += 1;
        }
        self.depth -= 1;
        out
    }

    fn complex(&mut self, relative: bool) -> Complex {
        let mut cx = Complex { lead: ' ', parts: Vec::new(), combs: Vec::new() };
        self.skip_ws();
        if relative && (self.peek() == '>' || self.peek() == '+' || self.peek() == '~') {
            cx.lead = self.peek();
            self.i += 1;
            self.skip_ws();
        }
        while self.ok {
            cx.parts.push(self.compound());
            let ws = self.skip_ws();
            let c = self.peek();
            if c == '>' || c == '+' || c == '~' {
                self.i += 1;
                self.skip_ws();
                cx.combs.push(c);
            } else if c == ',' || c == ')' || c == '\0' {
                break;
            } else if ws {
                cx.combs.push(' ');
            } else {
                self.ok = false;
            }
        }
        cx
    }

    fn compound(&mut self) -> Compound {
        let mut out: Vec<Simple> = Vec::new();
        while self.ok {
            let c = self.peek();
            if c == '*' {
                self.i += 1;
                out.push(simple(Kind::Universal, String::new()));
            } else if c == '#' {
                self.i += 1;
                let n = self.ident();
                out.push(simple(Kind::Id, n));
            } else if c == '.' {
                self.i += 1;
                let n = self.ident();
                out.push(simple(Kind::Class, n));
            } else if c == '[' {
                self.i += 1;
                out.push(self.attribute());
            } else if c == ':' {
                self.i += 1;
                out.push(self.pseudo());
            } else if c.is_alphabetic() || c == '\\' || c == '-' || c == '_' {
                let n = self.ident().to_lowercase();
                out.push(simple(Kind::Tag, n));
            } else {
                break;
            }
        }
        if out.is_empty() {
            self.ok = false;
        }
        Compound { simples: out }
    }

    fn attribute(&mut self) -> Simple {
        self.skip_ws();
        let mut s = simple(Kind::Attribute, self.ident().to_lowercase());
        self.skip_ws();
        let c = self.peek();
        if c == '=' {
            s.op = '=';
            self.i += 1;
        } else if c == '~' || c == '|' || c == '^' || c == '$' || c == '*' {
            s.op = c;
            self.i += 1;
            if self.peek() == '=' {
                self.i += 1;
            } else {
                self.ok = false;
            }
        }
        if s.op != ' ' {
            self.skip_ws();
            s.value = self.string_or_ident();
            self.skip_ws();
            let f = self.peek();
            if f == 'i' || f == 'I' {
                s.insensitive = true;
                s.value = s.value.to_lowercase();
                self.i += 1;
            } else if f == 's' || f == 'S' {
                self.i += 1;
            }
        }
        self.expect(']');
        s
    }

    fn integer(&mut self, text: &str) -> i64 {
        let t = if text.starts_with("+") { &text[1..] } else { text };
        match t.parse::<i64>() {
            Ok(v) => {
                if v > 1000000 || v < -1000000 {
                    self.ok = false;
                    return 0;
                }
                v
            }
            Err(_) => {
                self.ok = false;
                0
            }
        }
    }

    fn nth(&mut self, s: &mut Simple) {
        self.expect('(');
        let mut arg = String::new();
        while self.i < self.s.len() && self.s[self.i] != ')' {
            if !self.s[self.i].is_whitespace() {
                arg.push(self.s[self.i].to_ascii_lowercase());
            }
            self.i += 1;
        }
        self.expect(')');
        if arg == "odd" {
            s.a = 2;
            s.b = 1;
        } else if arg == "even" {
            s.a = 2;
        } else if arg.contains("n") {
            let mut parts = arg.split("n");
            let a = parts.next().unwrap_or("").to_string();
            let b = parts.next().unwrap_or("").to_string();
            s.a = if a.is_empty() || a == "+" { 1 } else if a == "-" { -1 } else { self.integer(&a) };
            s.b = if b.is_empty() { 0 } else { self.integer(&b) };
        } else {
            s.b = self.integer(&arg);
        }
    }

    fn pseudo(&mut self) -> Simple {
        let name = self.ident().to_lowercase();
        match name.as_str() {
            "first-child" | "last-child" | "only-child" | "first-of-type" | "last-of-type" | "only-of-type" | "empty" | "checked" | "disabled" | "enabled" | "root" | "scope" => simple(Kind::Pseudo, name),
            "nth-child" | "nth-last-child" | "nth-of-type" | "nth-last-of-type" => {
                let mut s = simple(Kind::Nth, name);
                self.nth(&mut s);
                s
            }
            "not" | "is" | "where" | "has" => {
                let kind = if name == "not" { Kind::Not } else if name == "has" { Kind::Has } else { Kind::Is };
                let relative = kind == Kind::Has;
                let mut s = simple(kind, name);
                self.expect('(');
                s.list = self.list(relative);
                self.expect(')');
                s
            }
            "contains" => {
                let mut s = simple(Kind::Pseudo, name);
                self.expect('(');
                self.skip_ws();
                s.value = self.string_or_ident();
                self.expect(')');
                s
            }
            _ => {
                self.ok = false;
                simple(Kind::Pseudo, name)
            }
        }
    }
}

/// None for a selector that does not parse.
fn compile(selector: &str) -> Option<Vec<Complex>> {
    let mut p = Parser { s: selector.chars().collect(), i: 0, depth: 0, ok: true };
    let list = p.list(false);
    if p.ok && p.i == p.s.len() && !list.is_empty() { Some(list) } else { None }
}

pub fn is_valid_selector(selector: &str) -> bool {
    compile(selector).is_some()
}

fn element_parent(doc: &Document, id: usize) -> Option<usize> {
    match doc.nodes[id].parent {
        Some(p) => if doc.nodes[p].kind == NodeKind::Element { Some(p) } else { None },
        None => None,
    }
}

/// Element siblings of `id`, itself included.
fn siblings(doc: &Document, id: usize, same_tag: bool) -> Vec<usize> {
    let mut out: Vec<usize> = Vec::new();
    match doc.nodes[id].parent {
        Some(p) => {
            for c in doc.nodes[p].children.iter() {
                let n = &doc.nodes[*c];
                if n.kind == NodeKind::Element && (!same_tag || n.tag == doc.nodes[id].tag) {
                    out.push(*c);
                }
            }
        }
        None => out.push(id),
    }
    out
}

/// Position of `id` among its element siblings and how many there are, without a list.
fn place(doc: &Document, id: usize, same_tag: bool) -> (usize, usize) {
    let mut at: usize = 0;
    let mut len: usize = 0;
    match doc.nodes[id].parent {
        Some(p) => {
            for c in doc.nodes[p].children.iter() {
                let n = &doc.nodes[*c];
                if n.kind == NodeKind::Element && (!same_tag || n.tag == doc.nodes[id].tag) {
                    if *c == id {
                        at = len;
                    }
                    len += 1;
                }
            }
        }
        None => len = 1,
    }
    (at, len)
}

fn position(list: &Vec<usize>, id: usize) -> usize {
    for (i, x) in list.iter().enumerate() {
        if *x == id {
            return i;
        }
    }
    0
}

fn attr_matches(doc: &Document, id: usize, s: &Simple) -> bool {
    let actual = match doc.get_attr_str(id, &s.name) {
        Some(v) => v,
        None => return false,
    };
    if s.op == ' ' {
        return true;
    }
    let lower = if s.insensitive { actual.to_lowercase() } else { String::new() };
    let v: &str = if s.insensitive { lower.as_str() } else { actual };
    // Already lower-cased by the parser when insensitive.
    let w: &str = s.value.as_str();
    match s.op {
        '=' => v == w,
        '~' => v.split_whitespace().any(|t| t == w),
        '|' => v.strip_prefix(w).map_or(false, |rest| rest.is_empty() || rest.starts_with("-")),
        '^' => !w.is_empty() && v.starts_with(w),
        '$' => !w.is_empty() && v.ends_with(w),
        '*' => !w.is_empty() && v.contains(w),
        _ => false,
    }
}

fn is_disabled(doc: &Document, id: usize) -> bool {
    let tag = doc.nodes[id].tag.clone();
    if !matches!(tag.as_str(), "button" | "input" | "select" | "textarea" | "option" | "optgroup" | "fieldset") {
        return false;
    }
    if doc.has_attr(id, "disabled") {
        return true;
    }
    let mut child = id;
    while let Some(p) = element_parent(doc, child) {
        let t = &doc.nodes[p].tag;
        if tag == "option" || tag == "optgroup" {
            return tag == "option" && t == "optgroup" && doc.has_attr(p, "disabled");
        }
        if t == "fieldset" && doc.has_attr(p, "disabled") {
            let legend = doc.nodes[p].children.iter().find(|n| doc.nodes[**n].tag == "legend");
            if legend != Some(&child) { return true; }
        }
        child = p;
    }
    false
}

fn pseudo_matches(doc: &Document, id: usize, s: &Simple, scope: usize) -> bool {
    let tag = doc.nodes[id].tag.as_str();
    match s.name.as_str() {
        "root" => element_parent(doc, id).is_none(),
        "scope" => if scope == doc.root { element_parent(doc, id).is_none() } else { id == scope },
        "first-child" => place(doc, id, false).0 == 0,
        "last-child" => {
            let (at, len) = place(doc, id, false);
            at + 1 == len
        }
        "only-child" => place(doc, id, false).1 == 1,
        "first-of-type" => place(doc, id, true).0 == 0,
        "last-of-type" => {
            let (at, len) = place(doc, id, true);
            at + 1 == len
        }
        "only-of-type" => place(doc, id, true).1 == 1,
        "empty" => doc.nodes[id].children.iter().all(|c| doc.nodes[*c].kind == NodeKind::Comment),
        "checked" => {
            if tag == "option" {
                doc.has_attr(id, "selected")
            } else {
                let kind = doc.get_attr(id, "type").unwrap_or(String::new()).to_lowercase();
                tag == "input" && (kind == "checkbox" || kind == "radio") && doc.has_attr(id, "checked")
            }
        }
        "disabled" => is_disabled(doc, id),
        "enabled" => matches!(tag, "button" | "input" | "select" | "textarea" | "option" | "optgroup" | "fieldset") && !is_disabled(doc, id),
        "contains" => doc.text_content(id).contains(&s.value),
        _ => false,
    }
}

fn nth_matches(doc: &Document, id: usize, s: &Simple) -> bool {
    let (at, len) = place(doc, id, s.name.ends_with("of-type"));
    let index: i64 = if s.name.starts_with("nth-last") { (len - at) as i64 } else { (at + 1) as i64 };
    if s.a == 0 {
        return index == s.b;
    }
    let diff = index - s.b;
    diff % s.a == 0 && diff / s.a >= 0
}

fn has_matches(doc: &Document, anchor: usize, list: &Vec<Complex>, root: usize) -> bool {
    for cx in list.iter() {
        let scope = if cx.lead == '+' || cx.lead == '~' {
            match doc.nodes[anchor].parent {
                Some(p) => p,
                None => anchor,
            }
        } else {
            anchor
        };
        for cand in doc.descendants(scope) {
            if doc.nodes[cand].kind == NodeKind::Element && match_at(doc, cand, cx, cx.parts.len() - 1, Some(anchor), root) {
                return true;
            }
        }
    }
    false
}

fn simple_matches(doc: &Document, id: usize, s: &Simple, scope: usize) -> bool {
    match s.kind {
        Kind::Universal => true,
        Kind::Tag => doc.nodes[id].tag.eq_ignore_ascii_case(&s.name),
        Kind::Id => doc.get_attr_str(id, "id") == Some(s.name.as_str()),
        Kind::Class => doc.has_class(id, &s.name),
        Kind::Attribute => attr_matches(doc, id, s),
        Kind::Pseudo => pseudo_matches(doc, id, s, scope),
        Kind::Nth => nth_matches(doc, id, s),
        Kind::Not => !list_matches(doc, id, &s.list, scope),
        Kind::Is => list_matches(doc, id, &s.list, scope),
        Kind::Has => has_matches(doc, id, &s.list, scope),
    }
}

/// Elements standing in relation `comb` to the left of `id`, nearest first.
fn related(doc: &Document, id: usize, comb: char) -> Vec<usize> {
    let mut out: Vec<usize> = Vec::new();
    if comb == '>' || comb == ' ' {
        let mut cur = element_parent(doc, id);
        while let Some(p) = cur {
            out.push(p);
            if comb == '>' {
                break;
            }
            cur = element_parent(doc, p);
        }
    } else {
        let l = siblings(doc, id, false);
        let mut i = position(&l, id);
        while i > 0 {
            i -= 1;
            out.push(l[i]);
            if comb == '+' {
                break;
            }
        }
    }
    out
}

fn match_at(doc: &Document, id: usize, cx: &Complex, k: usize, anchor: Option<usize>, scope: usize) -> bool {
    for s in cx.parts[k].simples.iter() {
        if !simple_matches(doc, id, s, scope) {
            return false;
        }
    }
    if k == 0 {
        return match anchor {
            Some(a) => related(doc, id, cx.lead).contains(&a),
            None => true,
        };
    }
    for other in related(doc, id, cx.combs[k - 1]) {
        if match_at(doc, other, cx, k - 1, anchor, scope) {
            return true;
        }
    }
    false
}

fn list_matches(doc: &Document, id: usize, list: &Vec<Complex>, scope: usize) -> bool {
    for cx in list.iter() {
        if match_at(doc, id, cx, cx.parts.len() - 1, None, scope) {
            return true;
        }
    }
    false
}

pub fn matches_selector(doc: &Document, node_id: usize, selector: &str) -> bool {
    if !doc.is_element(node_id) {
        return false;
    }
    match compile(selector) {
        Some(list) => list_matches(doc, node_id, &list, node_id),
        None => false,
    }
}

/// First matching descendant of `root` in document order; None also for an invalid selector.
pub fn query_selector(doc: &Document, root: usize, selector: &str) -> Option<usize> {
    match compile(selector) {
        Some(list) => first_match(doc, root, &list),
        None => None,
    }
}

/// Walks in document order and stops at the first match.
fn first_match(doc: &Document, root: usize, list: &Vec<Complex>) -> Option<usize> {
    if root >= doc.nodes.len() {
        return None;
    }
    let mut stack: Vec<usize> = Vec::new();
    for c in doc.nodes[root].children.iter().rev() {
        stack.push(*c);
    }
    while let Some(n) = stack.pop() {
        if doc.nodes[n].kind == NodeKind::Element && list_matches(doc, n, list, root) {
            return Some(n);
        }
        for c in doc.nodes[n].children.iter().rev() {
            stack.push(*c);
        }
    }
    None
}

/// The first match, or every match, from one parse; None for an invalid selector.
pub fn try_query(doc: &Document, root: usize, selector: &str, all: bool) -> Option<Vec<usize>> {
    let list = compile(selector)?;
    let mut out: Vec<usize> = Vec::new();
    if all {
        for n in doc.descendants(root) {
            if doc.nodes[n].kind == NodeKind::Element && list_matches(doc, n, &list, root) {
                out.push(n);
            }
        }
    } else if let Some(n) = first_match(doc, root, &list) {
        out.push(n);
    }
    Some(out)
}

pub fn query_selector_all(doc: &Document, root: usize, selector: &str) -> Vec<usize> {
    let mut out: Vec<usize> = Vec::new();
    if let Some(list) = compile(selector) {
        for n in doc.descendants(root) {
            if doc.nodes[n].kind == NodeKind::Element && list_matches(doc, n, &list, root) {
                out.push(n);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::html::parse_html;

    #[test]
    fn scoped_children_and_legend_exemption() {
        let d = parse_html("<section><p>yes</p><div><p>no</p></div></section><fieldset disabled><span></span><legend><i><input id=a></i></legend><legend><input id=b></legend><input id=c></fieldset>");
        let root = query_selector(&d, d.root, "section").unwrap();
        assert_eq!(query_selector_all(&d, root, ":is(:scope) > p").len(), 1);
        assert_eq!(ids(&d, "input:enabled"), "a");
        assert_eq!(ids(&d, "input:disabled"), "b,c");
    }

    fn ids(d: &Document, sel: &str) -> String {
        let mut out: Vec<String> = Vec::new();
        for n in query_selector_all(d, d.root, sel) {
            out.push(d.id_attr(n).unwrap_or(d.nodes[n].tag.clone()));
        }
        out.join(",")
    }

    fn page() -> Document {
        parse_html("<div id=m class='box big' data-k='en-US a'><p id=a>Hello</p><span id=s></span><p id=b class=x>World</p></div><form><fieldset disabled><input id=i1></fieldset><input id=i2 type=checkbox checked></form>")
    }

    #[test]
    fn basic_and_combinators() {
        let d = page();
        assert_eq!(ids(&d, "p"), "a,b");
        assert_eq!(ids(&d, "div.box.big#m"), "m");
        assert_eq!(ids(&d, "div > p.x"), "b");
        assert_eq!(ids(&d, "body p + span"), "s");
        assert_eq!(ids(&d, "#a ~ p"), "b");
        assert_eq!(ids(&d, "span, #a"), "a,s");
    }

    #[test]
    fn attributes() {
        let d = page();
        assert_eq!(ids(&d, "[data-k]"), "m");
        assert_eq!(ids(&d, "[data-k~=a]"), "m");
        assert_eq!(ids(&d, "[data-k|=en]"), "m");
        assert_eq!(ids(&d, "[data-k|=e]"), "");
        assert_eq!(ids(&d, "[data-k^='EN-' i]"), "m");
        assert_eq!(ids(&d, "[class$=big]"), "m");
        assert_eq!(ids(&d, "[class*=\"ox b\"]"), "m");
    }

    #[test]
    fn pseudo_classes() {
        let d = page();
        assert_eq!(ids(&d, "div > :first-child"), "a");
        assert_eq!(ids(&d, "div > :last-child"), "b");
        assert_eq!(ids(&d, "div > :nth-child(2n+1)"), "a,b");
        assert_eq!(ids(&d, "div > :nth-child(-n + 2)"), "a,s");
        assert_eq!(ids(&d, "span:empty"), "s");
        assert_eq!(ids(&d, "p:not(.x)"), "a");
        assert_eq!(ids(&d, ":is(#a, #s):where(p)"), "a");
        assert_eq!(ids(&d, "div:has(> p.x)"), "m");
        assert_eq!(ids(&d, "p:has(+ span)"), "a");
        assert_eq!(ids(&d, "p:contains('orl')"), "b");
        assert_eq!(ids(&d, ":disabled"), "fieldset,i1");
        assert_eq!(ids(&d, "input:enabled:checked"), "i2");
        assert_eq!(ids(&d, ":root"), "html");
    }

    #[test]
    fn invalid_selectors_match_nothing() {
        let d = page();
        for bad in ["", "p >", "p,,a", "[x", ":hover", "p)", "..x"] {
            assert!(!is_valid_selector(bad), "{}", bad);
        }
        assert_eq!(ids(&d, "p >"), "");
        assert!(query_selector(&d, d.root, "#m").is_some());
    }
}
