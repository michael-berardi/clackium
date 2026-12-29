//! Page extraction: Markdown, text, links, metadata, tables, declarative specs and static snapshots.

use crate::dom::{Document, NodeKind};
use crate::html::resolve_url;

pub struct ExtractOptions {
    pub base_url: String,
    pub main_only: bool,
    pub include_links: bool,
    pub include_images: bool,
}

struct Ctx {
    base: String,
    main_only: bool,
    links: bool,
    images: bool,
    plain: bool,
}

fn attr(doc: &Document, id: usize, name: &str) -> String {
    doc.get_attr(id, name).unwrap_or(String::new())
}

fn squash(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn elements(doc: &Document, root: usize) -> Vec<usize> {
    doc.descendants(root).into_iter().filter(|n| doc.nodes[*n].kind == NodeKind::Element).collect::<Vec<usize>>()
}

// Split only at top-level semicolons: strings, comments and functions may
// contain declaration-like text. Important declarations win over normal ones.
fn hidden_style(raw: &str) -> bool {
    let mut hidden = [false; 2];
    let mut important = [false; 2];
    let mut decl = String::new();
    let mut quote = None;
    let mut depth = 0;
    let mut chars = raw.chars().chain(std::iter::once(';')).peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            decl.push(c);
            if let Some(next) = chars.next() { decl.push(next); }
            continue;
        }
        if quote.is_some() {
            if quote == Some(c) { quote = None; }
        } else if c == '/' && chars.peek() == Some(&'*') {
            chars.next();
            while let Some(x) = chars.next() {
                if x == '*' && chars.peek() == Some(&'/') { chars.next(); break; }
            }
            decl.push(' ');
            continue;
        } else if c == '\'' || c == '"' { quote = Some(c); }
        else if matches!(c, '(' | '[' | '{') { depth += 1; }
        else if matches!(c, ')' | ']' | '}') && depth > 0 { depth -= 1; }
        else if c == ';' && depth == 0 {
            if let Some((key, val)) = decl.split_once(':') {
                let index = match key.trim() { "display" => 0, "visibility" => 1, _ => 2 };
                let (value, priority) = match val.split_once('!') {
                    Some((v, p)) => (v.trim(), p.trim() == "important"),
                    None => (val.trim(), false),
                };
                if index < 2 && !value.is_empty() && (priority || !important[index]) {
                    important[index] = priority;
                    hidden[index] = if index == 0 { value == "none" } else { value == "hidden" };
                }
            }
            decl.clear();
            continue;
        }
        decl.push(c.to_ascii_lowercase());
    }
    hidden[0] || hidden[1]
}

fn is_hidden(doc: &Document, id: usize) -> bool {
    let tag = &doc.nodes[id].tag;
    if matches!(tag.as_str(), "head" | "script" | "style" | "noscript" | "template" | "svg" | "iframe" | "object" | "canvas" | "title" | "meta" | "link") {
        return true;
    }
    if doc.has_attr(id, "hidden") || doc.get_attr_str(id, "aria-hidden") == Some("true") {
        return true;
    }
    if tag == "input" && doc.get_attr_str(id, "type").map_or(false, |t| t.eq_ignore_ascii_case("hidden")) {
        return true;
    }
    let raw = doc.get_attr_str(id, "style").unwrap_or("");
    if !raw.contains(":") {
        return false;
    }
    hidden_style(raw)
}

/// Words that ad code puts in a class or id and nothing else does.
fn ad_vendor(name: &str) -> bool {
    let n = name.to_ascii_lowercase();
    ["adsbygoogle", "div-gpt-ad", "google_ads_iframe", "taboola", "outbrain", "ob-widget", "revcontent", "rc-widget", "zergnet-widget", "dianomi", "adthrive-ad", "mv-ad-box", "ezoic-ad"]
        .iter().any(|v| n.starts_with(*v))
}

fn ad_label(text: &str) -> bool {
    let t = squash(text).trim_matches(|c: char| !c.is_alphanumeric()).to_lowercase();
    matches!(t.as_str(), "advertisement" | "advertisements" | "ad feedback" | "report this ad" | "article continues below advertisement"
        | "article continues below this ad" | "story continues below advertisement" | "article continues after advertisement"
        | "publicité" | "publicidad" | "anzeige" | "werbung" | "advertentie" | "pubblicità")
}

/// Drops ad slots, recommendation widgets, ad labels, and everything the page cleaner marked.
/// Works on static HTML too, where no script ran.
pub fn strip_ads(doc: &mut Document) {
    let mut gone: Vec<usize> = Vec::new();
    for id in elements(doc, 0) {
        let tag = doc.nodes[id].tag.clone();
        if tag == "html" || tag == "body" || tag == "main" { continue; }
        let shield_marked = doc.has_attr(id, "data-ck-ad")
            || doc.has_attr(id, "data-ck-shield-feed")
            || doc.has_attr(id, "data-ck-shield-cell")
            || doc.has_attr(id, "data-ck-shield-slot")
            || doc.has_attr(id, "data-ck-shield-wall");
        if shield_marked { gone.push(id); continue; }
        if tag == "article" { continue; }
        let vendor = false
            || ad_vendor(doc.get_attr_str(id, "id").unwrap_or(""))
            || doc.get_attr_str(id, "class").unwrap_or("").split_whitespace().any(|c| ad_vendor(c));
        // A label is a small element of its own, never a link, heading or part of a sentence.
        let small = matches!(tag.as_str(), "div" | "span" | "p" | "small" | "figcaption" | "label" | "strong" | "em" | "aside" | "section");
        if vendor || small && ad_label_node(doc, id) { gone.push(id); }
    }
    for id in gone {
        if let Some(p) = doc.nodes[id].parent {
            doc.nodes[p].children.retain(|c| *c != id);
        }
    }
}

fn ad_label_node(doc: &Document, id: usize) -> bool {
    let n = doc.nodes[id].children.len();
    if n == 0 || n > 6 { return false; }
    // Inside running text the word belongs to the sentence.
    if doc.nodes[id].tag == "span" || doc.nodes[id].tag == "strong" || doc.nodes[id].tag == "em" {
        if let Some(p) = doc.nodes[id].parent {
            if !ad_label(&doc.text_content(p)) && doc.nodes[p].children.iter().any(|c| doc.nodes[*c].kind == NodeKind::Text && !doc.nodes[*c].text.trim().is_empty()) { return false; }
        }
    }
    let t = doc.text_content(id);
    t.len() < 80 && ad_label(&t)
}

fn inside_hidden(doc: &Document, id: usize) -> bool {
    let mut cur = Some(id);
    while let Some(n) = cur {
        if doc.nodes[n].kind == NodeKind::Element && is_hidden(doc, n) {
            return true;
        }
        cur = doc.nodes[n].parent;
    }
    false
}

fn is_boilerplate(doc: &Document, id: usize) -> bool {
    let tag = &doc.nodes[id].tag;
    let role = attr(doc, id, "role");
    if tag == "nav" || tag == "aside" || tag == "footer" {
        return true;
    }
    if matches!(role.as_str(), "navigation" | "banner" | "contentinfo" | "complementary" | "search") {
        return true;
    }
    tag == "header" && doc.find_tag(id, "h1").is_none()
}

fn visible_len(doc: &Document, id: usize) -> usize {
    let mut total: usize = 0;
    for c in doc.nodes[id].children.iter() {
        let n = &doc.nodes[*c];
        if n.kind == NodeKind::Text {
            total += n.text.trim().len();
        } else if n.kind == NodeKind::Element && !is_hidden(doc, *c) {
            total += visible_len(doc, *c);
        }
    }
    total
}

/// The element that most likely holds the page's own content.
fn main_root(doc: &Document) -> usize {
    let body = doc.body_or_root();
    let all = elements(doc, body);
    for n in all.iter() {
        if (doc.nodes[*n].tag == "main" || attr(doc, *n, "role") == "main") && !inside_hidden(doc, *n) && visible_len(doc, *n) > 0 {
            return *n;
        }
    }
    let articles: Vec<usize> = all.iter().copied().filter(|n| doc.nodes[*n].tag == "article" && !inside_hidden(doc, *n)).collect::<Vec<usize>>();
    if articles.len() == 1 && visible_len(doc, articles[0]) >= 140 {
        return articles[0];
    }
    // Visible and linked text of every element in one pass, children before parents.
    let mut shown: Vec<usize> = vec![0; doc.nodes.len()];
    let mut anchored: Vec<usize> = vec![0; doc.nodes.len()];
    let mut order = all.clone();
    order.insert(0, body);
    for n in order.iter().rev() {
        let mut total: usize = 0;
        let mut linked: usize = 0;
        for c in doc.nodes[*n].children.iter() {
            let child = &doc.nodes[*c];
            if child.kind == NodeKind::Text {
                total += child.text.trim().len();
            } else if child.kind == NodeKind::Element {
                if !is_hidden(doc, *c) {
                    total += shown[*c];
                }
                linked += anchored[*c];
                if child.tag == "a" {
                    linked += shown[*c];
                }
            }
        }
        shown[*n] = total;
        anchored[*n] = linked;
    }
    let mut scores: Vec<f64> = Vec::new();
    for _ in 0..doc.nodes.len() {
        scores.push(0.0);
    }
    for n in all.iter() {
        let tag = &doc.nodes[*n].tag;
        if !(tag == "p" || tag == "pre" || tag == "blockquote") || inside_hidden(doc, *n) {
            continue;
        }
        let text = doc.text_content(*n);
        let len = text.trim().len();
        if len < 25 {
            continue;
        }
        let score = 1.0 + text.matches(",").count() as f64 + (len / 100).min(3) as f64;
        if let Some(p) = doc.nodes[*n].parent {
            scores[p] += score;
            if let Some(g) = doc.nodes[p].parent {
                scores[g] += score / 2.0;
            }
        }
    }
    let mut best = body;
    let mut best_score = 0.0;
    let mut candidates = all.clone();
    candidates.push(body);
    for n in candidates.iter() {
        if scores[*n] <= 0.0 {
            continue;
        }
        let mut score = scores[*n];
        let hint = format!("{} {}", attr(doc, *n, "class"), attr(doc, *n, "id")).to_lowercase();
        for bad in ["comment", "sidebar", "footer", "menu", "promo", "related", "share", "banner", "widget"] {
            if hint.contains(bad) {
                score = score * 0.25;
                break;
            }
        }
        let linked = anchored[*n];
        let total = shown[*n].max(1);
        score = score * (1.0 - (linked.min(total) as f64 / total as f64));
        scores[*n] = score;
        if score > best_score {
            best_score = score;
            best = *n;
        }
    }
    // Content split over sibling containers belongs to their parent.
    while best != body && best_score > 0.0 {
        let parent = match doc.nodes[best].parent {
            Some(p) => p,
            None => break,
        };
        if !doc.nodes[parent].children.iter().any(|c| *c != best && scores[*c] >= best_score * 0.25) {
            break;
        }
        best = parent;
    }
    best
}

fn escape_md(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        if c == '\\' || c == '*' || c == '`' || c == '[' || c == ']' {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

fn collapse(s: &str) -> String {
    let mut out = String::new();
    let mut space = false;
    for c in s.chars() {
        if c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '\x0c' {
            space = true;
        } else {
            if space {
                out.push(' ');
                space = false;
            }
            out.push(c);
        }
    }
    if space {
        out.push(' ');
    }
    out
}

/// Append inline text without doubling the space between neighbours.
fn glue(cur: &mut String, piece: &str) {
    if piece.starts_with(" ") && (cur.is_empty() || cur.ends_with(" ") || cur.ends_with("\n")) {
        cur.push_str(&piece[1..]);
    } else {
        cur.push_str(piece);
    }
}

fn flush(cur: &mut String, out: &mut Vec<String>, ctx: &Ctx) {
    let lines: Vec<String> = cur.split("\n").map(|l| l.trim().to_string()).filter(|l| !l.is_empty()).collect::<Vec<String>>();
    if !lines.is_empty() {
        out.push(lines.join(if ctx.plain { "\n" } else { "  \n" }));
    }
    *cur = String::new();
}

/// Wrap `inner` in Markdown markers, keeping its outer spaces outside them.
fn wrap(inner: &str, open: &str, close: &str) -> String {
    let t = inner.trim();
    if t.is_empty() {
        return inner.to_string();
    }
    let lead = if inner.starts_with(" ") { " " } else { "" };
    let trail = if inner.ends_with(" ") { " " } else { "" };
    format!("{}{}{}{}{}", lead, open, t, close, trail)
}

fn usable_url(u: &str) -> bool {
    let l = u.trim().to_lowercase();
    !l.is_empty() && !l.starts_with("javascript:") && !l.starts_with("data:") && !l.starts_with("vbscript:")
}

fn target(base: &str, href: &str) -> String {
    resolve_url(base, href).replace(" ", "%20").replace("(", "%28").replace(")", "%29")
}

fn inline_children(doc: &Document, id: usize, ctx: &Ctx) -> String {
    let mut out = String::new();
    for c in doc.nodes[id].children.iter() {
        let piece = inline_node(doc, *c, ctx);
        glue(&mut out, &piece);
    }
    out
}

fn inline_node(doc: &Document, id: usize, ctx: &Ctx) -> String {
    let n = &doc.nodes[id];
    if n.kind == NodeKind::Text {
        let t = collapse(&n.text);
        return if ctx.plain { t } else { escape_md(&t) };
    }
    if n.kind != NodeKind::Element || is_hidden(doc, id) || (ctx.main_only && is_boilerplate(doc, id)) {
        return String::new();
    }
    let tag = n.tag.clone();
    if tag == "br" {
        return "\n".to_string();
    }
    if tag == "img" {
        let alt = squash(&attr(doc, id, "alt"));
        if ctx.plain {
            return alt;
        }
        let src = attr(doc, id, "src");
        if !ctx.images || !usable_url(&src) {
            return String::new();
        }
        return format!("![{}]({})", escape_md(&alt), target(&ctx.base, &src));
    }
    if tag == "input" || tag == "select" || tag == "textarea" {
        return String::new();
    }
    if !ctx.plain && (tag == "code" || tag == "kbd" || tag == "samp") {
        let t = squash(&doc.text_content(id));
        if t.is_empty() {
            return String::new();
        }
        let fence = if t.contains("`") { "``" } else { "`" };
        return format!("{}{}{}", fence, t, fence);
    }
    let inner = inline_children(doc, id, ctx);
    if ctx.plain {
        return inner;
    }
    match tag.as_str() {
        "strong" | "b" => wrap(&inner, "**", "**"),
        "em" | "i" => wrap(&inner, "*", "*"),
        "del" | "s" | "strike" => wrap(&inner, "~~", "~~"),
        "a" => {
            let href = attr(doc, id, "href");
            if !ctx.links || !usable_url(&href) {
                return inner;
            }
            let label = if inner.trim().is_empty() { escape_md(&squash(&attr(doc, id, "aria-label"))) } else { squash(&inner) };
            if label.is_empty() {
                return String::new();
            }
            let lead = if inner.starts_with(" ") { " " } else { "" };
            let trail = if inner.ends_with(" ") { " " } else { "" };
            format!("{}[{}]({}){}", lead, label, target(&ctx.base, &href), trail)
        }
        _ => inner,
    }
}

fn is_block(tag: &str) -> bool {
    matches!(tag, "address" | "article" | "aside" | "blockquote" | "body" | "caption" | "dd" | "details" | "dialog" | "div" | "dl" | "dt" | "fieldset" | "figcaption" | "figure" | "footer" | "form" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "header" | "hr" | "html" | "li" | "main" | "menu" | "nav" | "ol" | "p" | "pre" | "section" | "summary" | "table" | "tbody" | "td" | "th" | "thead" | "tfoot" | "tr" | "ul")
}

/// Rows of `table` itself, not of tables nested inside it.
fn table_rows(doc: &Document, table: usize) -> Vec<usize> {
    let mut rows: Vec<usize> = Vec::new();
    for c in doc.nodes[table].children.iter() {
        let tag = &doc.nodes[*c].tag;
        if tag == "tr" {
            rows.push(*c);
        } else if tag == "thead" || tag == "tbody" || tag == "tfoot" {
            for r in doc.nodes[*c].children.iter() {
                if doc.nodes[*r].tag == "tr" {
                    rows.push(*r);
                }
            }
        }
    }
    rows
}

fn row_cells(doc: &Document, row: usize) -> Vec<usize> {
    doc.nodes[row].children.iter().copied().filter(|c| doc.nodes[*c].tag == "td" || doc.nodes[*c].tag == "th").collect::<Vec<usize>>()
}

fn colspan(doc: &Document, cell: usize) -> usize {
    attr(doc, cell, "colspan").trim().parse::<usize>().unwrap_or(1).max(1).min(100)
}

/// False when the table is only layout and was not rendered as a grid.
fn render_table(doc: &Document, id: usize, ctx: &Ctx, out: &mut Vec<String>) -> bool {
    if attr(doc, id, "role") == "presentation" || doc.find_tag(id, "table").is_some() {
        return false;
    }
    let mut grid: Vec<Vec<String>> = Vec::new();
    let mut width: usize = 0;
    for r in table_rows(doc, id) {
        if is_hidden(doc, r) {
            continue;
        }
        let mut row: Vec<String> = Vec::new();
        for cell in row_cells(doc, r) {
            let mut text = squash(&inline_children(doc, cell, ctx));
            if !ctx.plain {
                text = text.replace("|", "\\|");
            }
            row.push(text);
            for _ in 1..colspan(doc, cell) {
                row.push(String::new());
            }
        }
        width = width.max(row.len());
        grid.push(row);
    }
    if width < 2 {
        return false;
    }
    for c in doc.nodes[id].children.iter() {
        if doc.nodes[*c].tag == "caption" {
            let cap = squash(&inline_children(doc, *c, ctx));
            if !cap.is_empty() {
                out.push(cap);
            }
        }
    }
    let mut lines: Vec<String> = Vec::new();
    for (i, row) in grid.iter().enumerate() {
        let mut cells = row.clone();
        while cells.len() < width {
            cells.push(String::new());
        }
        if ctx.plain {
            lines.push(cells.join("\t"));
        } else {
            lines.push(format!("| {} |", cells.join(" | ")));
            if i == 0 {
                let mut rule = "|".to_string();
                for _ in 0..width {
                    rule.push_str(" --- |");
                }
                lines.push(rule);
            }
        }
    }
    out.push(lines.join("\n"));
    true
}

fn render_list(doc: &Document, id: usize, ctx: &Ctx, out: &mut Vec<String>) {
    let ordered = doc.nodes[id].tag == "ol";
    let mut number = attr(doc, id, "start").trim().parse::<i64>().unwrap_or(1);
    let mut items: Vec<String> = Vec::new();
    for c in doc.nodes[id].children.iter() {
        if doc.nodes[*c].kind != NodeKind::Element || is_hidden(doc, *c) {
            continue;
        }
        let mut parts: Vec<String> = Vec::new();
        if doc.nodes[*c].tag == "li" {
            render_children(doc, *c, ctx, &mut parts);
        } else {
            render_element(doc, *c, ctx, &mut parts);
        }
        if parts.is_empty() {
            continue;
        }
        let marker = if ordered { format!("{}. ", number) } else if ctx.plain { String::new() } else { "- ".to_string() };
        number += 1;
        let mut pad = String::new();
        for _ in 0..marker.len() {
            pad.push(' ');
        }
        let body = parts.join("\n");
        items.push(format!("{}{}", marker, body.replace("\n", &format!("\n{}", pad))));
    }
    if !items.is_empty() {
        out.push(items.join("\n"));
    }
}

fn render_element(doc: &Document, id: usize, ctx: &Ctx, out: &mut Vec<String>) {
    let tag = doc.nodes[id].tag.clone();
    match tag.as_str() {
        "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
            let text = squash(&inline_children(doc, id, ctx));
            if text.is_empty() {
                return;
            }
            if ctx.plain {
                out.push(text);
                return;
            }
            let level = tag[1..].parse::<usize>().unwrap_or(1);
            let mut hashes = String::new();
            for _ in 0..level {
                hashes.push('#');
            }
            out.push(format!("{} {}", hashes, text));
        }
        "pre" => {
            let code = doc.text_content(id);
            let body = code.trim_end();
            if body.is_empty() {
                return;
            }
            if ctx.plain {
                out.push(body.to_string());
                return;
            }
            let mut classes = attr(doc, id, "class");
            for c in doc.nodes[id].children.iter() {
                if doc.nodes[*c].tag == "code" {
                    classes = format!("{} {}", classes, attr(doc, *c, "class"));
                }
            }
            let mut lang = String::new();
            for cls in classes.split_whitespace() {
                if cls.starts_with("language-") {
                    lang = cls[9..].to_string();
                } else if cls.starts_with("lang-") {
                    lang = cls[5..].to_string();
                }
            }
            let mut fence = "```".to_string();
            while body.contains(&fence) {
                fence.push('`');
            }
            out.push(format!("{}{}\n{}\n{}", fence, lang, body, fence));
        }
        "blockquote" => {
            let mut parts: Vec<String> = Vec::new();
            render_children(doc, id, ctx, &mut parts);
            if parts.is_empty() {
                return;
            }
            let body = parts.join("\n\n");
            if ctx.plain {
                out.push(body);
                return;
            }
            let lines: Vec<String> = body.split("\n").map(|l| if l.is_empty() { ">".to_string() } else { format!("> {}", l) }).collect::<Vec<String>>();
            out.push(lines.join("\n"));
        }
        "ul" | "ol" | "menu" => render_list(doc, id, ctx, out),
        "hr" => {
            if !ctx.plain {
                out.push("---".to_string());
            }
        }
        "table" => {
            if !render_table(doc, id, ctx, out) {
                render_children(doc, id, ctx, out);
            }
        }
        _ => render_children(doc, id, ctx, out),
    }
}

fn render_children(doc: &Document, id: usize, ctx: &Ctx, out: &mut Vec<String>) {
    let mut cur = String::new();
    for c in doc.nodes[id].children.iter() {
        let n = &doc.nodes[*c];
        if n.kind == NodeKind::Element && is_block(&n.tag) {
            flush(&mut cur, out, ctx);
            if !is_hidden(doc, *c) && !(ctx.main_only && is_boilerplate(doc, *c)) {
                render_element(doc, *c, ctx, out);
            }
        } else if n.kind == NodeKind::Element && !n.children.is_empty() && !is_hidden(doc, *c) && n.children.iter().any(|k| is_block(&doc.nodes[*k].tag)) {
            // An inline element (often a link) wrapping block content.
            flush(&mut cur, out, ctx);
            render_children(doc, *c, ctx, out);
        } else {
            let piece = inline_node(doc, *c, ctx);
            glue(&mut cur, &piece);
        }
    }
    flush(&mut cur, out, ctx);
}

fn render_page(doc: &Document, ctx: &Ctx) -> String {
    let root = if ctx.main_only { main_root(doc) } else { doc.body_or_root() };
    let mut out: Vec<String> = Vec::new();
    render_element(doc, root, ctx, &mut out);
    out.join("\n\n")
}

/// The page's `<base href>` applied to `base_url`.
fn base_of(doc: &Document, base_url: &str) -> String {
    for n in elements(doc, doc.root) {
        if doc.nodes[n].tag == "base" && doc.has_attr(n, "href") {
            return resolve_url(base_url, &attr(doc, n, "href"));
        }
    }
    base_url.to_string()
}

pub fn to_markdown(doc: &Document, opts: &ExtractOptions) -> String {
    let ctx = Ctx { base: base_of(doc, &opts.base_url), main_only: opts.main_only, links: opts.include_links, images: opts.include_images, plain: false };
    render_page(doc, &ctx)
}

pub fn to_text(doc: &Document, main_only: bool) -> String {
    let ctx = Ctx { base: String::new(), main_only: main_only, links: false, images: false, plain: true };
    render_page(doc, &ctx)
}

pub fn extract_links_json(doc: &Document, base_url: &str) -> String {
    let base = base_of(doc, base_url);
    let mut links: Vec<serde_json::Value> = Vec::new();
    for n in elements(doc, doc.root) {
        let tag = &doc.nodes[n].tag;
        if !(tag == "a" || tag == "area") || !doc.has_attr(n, "href") {
            continue;
        }
        let href = attr(doc, n, "href");
        if !usable_url(&href) {
            continue;
        }
        let mut text = squash(&doc.text_content(n));
        if text.is_empty() {
            text = squash(&attr(doc, n, "aria-label"));
        }
        links.push(serde_json::json!({"url": resolve_url(&base, &href), "text": text, "rel": attr(doc, n, "rel"), "title": attr(doc, n, "title")}));
    }
    serde_json::to_string(&serde_json::Value::Array(links)).unwrap_or("[]".to_string())
}

pub fn extract_meta_json(doc: &Document, base_url: &str) -> String {
    let base = base_of(doc, base_url);
    let mut description = String::new();
    let mut canonical = String::new();
    let mut lang = String::new();
    let mut author = String::new();
    let mut robots = String::new();
    let mut og = serde_json::Map::new();
    let mut twitter = serde_json::Map::new();
    let mut json_ld: Vec<serde_json::Value> = Vec::new();
    let mut icons: Vec<serde_json::Value> = Vec::new();
    let mut feeds: Vec<serde_json::Value> = Vec::new();
    let mut alternates: Vec<serde_json::Value> = Vec::new();
    for n in elements(doc, doc.root) {
        let tag = doc.nodes[n].tag.clone();
        if tag == "html" {
            lang = attr(doc, n, "lang");
        } else if tag == "meta" {
            let mut name = attr(doc, n, "name").to_lowercase();
            if name.is_empty() {
                name = attr(doc, n, "property").to_lowercase();
            }
            let content = attr(doc, n, "content");
            if name == "description" {
                description = content;
            } else if name == "author" {
                author = content;
            } else if name == "robots" {
                robots = content;
            } else if name.starts_with("og:") {
                og.insert(name[3..].to_string(), serde_json::Value::String(content));
            } else if name.starts_with("twitter:") {
                twitter.insert(name[8..].to_string(), serde_json::Value::String(content));
            }
        } else if tag == "link" {
            let rel = attr(doc, n, "rel").to_lowercase();
            let href = attr(doc, n, "href");
            if href.is_empty() {
                continue;
            }
            let url = resolve_url(&base, &href);
            let kind = attr(doc, n, "type");
            if rel == "canonical" {
                canonical = url;
            } else if rel.split_whitespace().any(|r| r.ends_with("icon") || r.starts_with("apple-touch-icon")) {
                icons.push(serde_json::json!({"rel": rel.clone(), "href": url, "sizes": attr(doc, n, "sizes"), "type": kind}));
            } else if rel.split_whitespace().any(|r| r == "alternate") {
                if kind.contains("rss") || kind.contains("atom") || kind.contains("feed+json") {
                    feeds.push(serde_json::json!({"title": attr(doc, n, "title"), "href": url, "type": kind}));
                } else {
                    alternates.push(serde_json::json!({"href": url, "hreflang": attr(doc, n, "hreflang"), "type": kind, "media": attr(doc, n, "media")}));
                }
            }
        } else if tag == "script" && attr(doc, n, "type").to_lowercase() == "application/ld+json" {
            let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(doc.text_content(n).trim());
            if let Ok(v) = parsed {
                json_ld.push(v);
            }
        }
    }
    let meta = serde_json::json!({
        "title": doc.title(),
        "description": description,
        "canonical": canonical,
        "lang": lang,
        "author": author,
        "robots": robots,
        "open_graph": serde_json::Value::Object(og),
        "twitter": serde_json::Value::Object(twitter),
        "json_ld": serde_json::Value::Array(json_ld),
        "icons": serde_json::Value::Array(icons),
        "feeds": serde_json::Value::Array(feeds),
        "alternates": serde_json::Value::Array(alternates)
    });
    serde_json::to_string(&meta).unwrap_or("{}".to_string())
}

struct Table {
    caption: String,
    headers: Vec<String>,
    rows: Vec<Vec<String>>,
}

fn tables(doc: &Document) -> Vec<Table> {
    let mut out: Vec<Table> = Vec::new();
    for t in elements(doc, doc.root) {
        if doc.nodes[t].tag != "table" {
            continue;
        }
        let mut table = Table { caption: String::new(), headers: Vec::new(), rows: Vec::new() };
        for c in doc.nodes[t].children.iter() {
            if doc.nodes[*c].tag == "caption" {
                table.caption = squash(&doc.text_content(*c));
            }
        }
        for (i, r) in table_rows(doc, t).iter().enumerate() {
            let cells = row_cells(doc, *r);
            let mut row: Vec<String> = Vec::new();
            for cell in cells.iter() {
                let text = squash(&doc.text_content(*cell));
                for _ in 0..colspan(doc, *cell) {
                    row.push(text.clone());
                }
            }
            let in_head = match doc.nodes[*r].parent {
                Some(p) => doc.nodes[p].tag == "thead",
                None => false,
            };
            let all_th = !cells.is_empty() && cells.iter().all(|c| doc.nodes[*c].tag == "th");
            if i == 0 && (in_head || all_th) {
                table.headers = row;
            } else {
                table.rows.push(row);
            }
        }
        out.push(table);
    }
    out
}

fn string_array(items: &Vec<String>) -> serde_json::Value {
    serde_json::Value::Array(items.iter().map(|s| serde_json::Value::String(s.clone())).collect::<Vec<serde_json::Value>>())
}

pub fn extract_tables_json(doc: &Document) -> String {
    let mut list: Vec<serde_json::Value> = Vec::new();
    for t in tables(doc) {
        let rows: Vec<serde_json::Value> = t.rows.iter().map(|r| string_array(r)).collect::<Vec<serde_json::Value>>();
        list.push(serde_json::json!({"caption": t.caption.clone(), "headers": string_array(&t.headers), "rows": serde_json::Value::Array(rows)}));
    }
    serde_json::to_string(&serde_json::Value::Array(list)).unwrap_or("[]".to_string())
}

fn csv_line(row: &Vec<String>) -> String {
    let cells: Vec<String> = row.iter().map(|c| {
        // A leading formula character would be executed by spreadsheet programs.
        let risky = c.starts_with("=") || c.starts_with("@") || ((c.starts_with("+") || c.starts_with("-")) && c.replace(",", "").parse::<f64>().is_err());
        let v = if risky { format!("'{}", c) } else { c.clone() };
        if v.contains(",") || v.contains("\"") || v.contains("\n") {
            format!("\"{}\"", v.replace("\"", "\"\""))
        } else {
            v
        }
    }).collect::<Vec<String>>();
    cells.join(",")
}

pub fn extract_tables_csv(doc: &Document) -> String {
    let mut blocks: Vec<String> = Vec::new();
    for t in tables(doc) {
        let mut lines = String::new();
        if !t.headers.is_empty() {
            lines.push_str(&csv_line(&t.headers));
            lines.push_str("\r\n");
        }
        for r in t.rows.iter() {
            lines.push_str(&csv_line(r));
            lines.push_str("\r\n");
        }
        blocks.push(lines);
    }
    blocks.join("\r\n")
}

// Regular expressions with capture groups, for extraction specs. A bounded
// backtracker: each (instruction, position) pair is tried once, so no pattern
// can take exponential time.

#[derive(Clone, Copy, PartialEq)]
enum Op {
    Set,
    Split,
    Jump,
    Save,
    Begin,
    End,
    Boundary,
    Accept,
}

/// `x` and `y` are jump offsets relative to the instruction (`x` is the slot for Save).
#[derive(Clone)]
struct Inst {
    op: Op,
    x: i64,
    y: i64,
    negate: bool,
    ranges: Vec<(u32, u32)>,
}

fn inst(op: Op, x: i64, y: i64) -> Inst {
    Inst { op: op, x: x, y: y, negate: false, ranges: Vec::new() }
}

struct Regex {
    prog: Vec<Inst>,
    groups: usize,
}

struct RegexParser {
    s: Vec<char>,
    i: usize,
    groups: usize,
    depth: usize,
    ok: bool,
}

fn class_ranges(c: char) -> Vec<(u32, u32)> {
    match c {
        'd' => vec![(48, 57)],
        'w' => vec![(48, 57), (65, 90), (95, 95), (97, 122)],
        's' => vec![(9, 13), (32, 32), (160, 160)],
        'n' => vec![(10, 10)],
        't' => vec![(9, 9)],
        'r' => vec![(13, 13)],
        _ => vec![(c as u32, c as u32)],
    }
}

impl RegexParser {
    fn peek(&self) -> char {
        if self.i < self.s.len() { self.s[self.i] } else { '\0' }
    }

    fn alternation(&mut self) -> Vec<Inst> {
        let first = self.sequence();
        if self.peek() != '|' {
            return first;
        }
        self.i += 1;
        let rest = self.alternation();
        let mut out = vec![inst(Op::Split, 1, first.len() as i64 + 2)];
        let skip = rest.len() as i64 + 1;
        out.extend(first);
        out.push(inst(Op::Jump, skip, 0));
        out.extend(rest);
        out
    }

    fn sequence(&mut self) -> Vec<Inst> {
        let mut out: Vec<Inst> = Vec::new();
        while self.ok && self.i < self.s.len() && self.peek() != '|' && self.peek() != ')' {
            let atom = self.atom();
            let piece = self.repeat(atom);
            out.extend(piece);
            if out.len() > 4000 {
                self.ok = false;
            }
        }
        out
    }

    fn atom(&mut self) -> Vec<Inst> {
        let c = self.s[self.i];
        self.i += 1;
        if c == '^' {
            return vec![inst(Op::Begin, 0, 0)];
        }
        if c == '$' {
            return vec![inst(Op::End, 0, 0)];
        }
        if c == '(' {
            let mut slot: usize = 0;
            if self.peek() == '?' {
                self.i += 1;
                if self.peek() != ':' {
                    self.ok = false;
                }
                self.i += 1;
            } else {
                self.groups += 1;
                slot = self.groups;
            }
            self.depth += 1;
            if self.depth > 32 || slot > 20 {
                self.ok = false;
                return Vec::new();
            }
            let inner = self.alternation();
            self.depth -= 1;
            if self.peek() != ')' {
                self.ok = false;
            }
            self.i += 1;
            if slot == 0 {
                return inner;
            }
            let mut out = vec![inst(Op::Save, slot as i64 * 2, 0)];
            out.extend(inner);
            out.push(inst(Op::Save, slot as i64 * 2 + 1, 0));
            return out;
        }
        let mut set = inst(Op::Set, 0, 0);
        if c == '.' {
            set.negate = true;
            set.ranges = vec![(10, 10)];
        } else if c == '\\' {
            if self.i >= self.s.len() {
                self.ok = false;
                return Vec::new();
            }
            let e = self.s[self.i];
            self.i += 1;
            if e == 'b' {
                return vec![inst(Op::Boundary, 0, 0)];
            }
            set.negate = e == 'D' || e == 'W' || e == 'S';
            set.ranges = class_ranges(if set.negate { e.to_ascii_lowercase() } else { e });
        } else if c == '[' {
            if self.peek() == '^' {
                set.negate = true;
                self.i += 1;
            }
            let mut first = true;
            while self.i < self.s.len() && (first || self.s[self.i] != ']') {
                first = false;
                let mut lo = self.s[self.i];
                self.i += 1;
                if lo == '\\' && self.i < self.s.len() {
                    let e = self.s[self.i];
                    self.i += 1;
                    if e == 'd' || e == 'w' || e == 's' {
                        set.ranges.extend(class_ranges(e));
                        continue;
                    }
                    lo = if e == 'n' { '\n' } else if e == 't' { '\t' } else if e == 'r' { '\r' } else { e };
                }
                let mut hi = lo;
                if self.i + 1 < self.s.len() && self.s[self.i] == '-' && self.s[self.i + 1] != ']' {
                    hi = self.s[self.i + 1];
                    self.i += 2;
                }
                set.ranges.push((lo as u32, hi as u32));
            }
            if self.peek() != ']' {
                self.ok = false;
            }
            self.i += 1;
        } else if c == '*' || c == '+' || c == '?' {
            self.ok = false;
        } else {
            set.ranges = vec![(c as u32, c as u32)];
        }
        vec![set]
    }

    fn number(&mut self) -> usize {
        let mut v: usize = 0;
        while self.peek().is_ascii_digit() {
            v = v * 10 + (self.peek() as u32 - 48) as usize;
            self.i += 1;
            if v > 100 {
                self.ok = false;
                return 0;
            }
        }
        v
    }

    fn repeat(&mut self, atom: Vec<Inst>) -> Vec<Inst> {
        let q = self.peek();
        let mut lo: usize = 0;
        let mut hi: usize = 0;
        let mut unbounded = false;
        if q == '*' {
            unbounded = true;
            self.i += 1;
        } else if q == '+' {
            lo = 1;
            unbounded = true;
            self.i += 1;
        } else if q == '?' {
            hi = 1;
            self.i += 1;
        } else if q == '{' && self.i + 1 < self.s.len() && self.s[self.i + 1].is_ascii_digit() {
            self.i += 1;
            lo = self.number();
            hi = lo;
            if self.peek() == ',' {
                self.i += 1;
                if self.peek() == '}' {
                    unbounded = true;
                } else {
                    hi = self.number();
                }
            }
            if self.peek() != '}' || (!unbounded && hi < lo) {
                self.ok = false;
            }
            self.i += 1;
        } else {
            return atom;
        }
        let mut lazy = false;
        if self.peek() == '?' {
            lazy = true;
            self.i += 1;
        }
        let len = atom.len() as i64;
        if len * (lo.max(hi) as i64 + 1) > 4000 {
            self.ok = false;
            return Vec::new();
        }
        let mut out: Vec<Inst> = Vec::new();
        for _ in 0..lo {
            out.extend(atom.clone());
        }
        if unbounded {
            out.push(if lazy { inst(Op::Split, len + 2, 1) } else { inst(Op::Split, 1, len + 2) });
            out.extend(atom.clone());
            out.push(inst(Op::Jump, -(len + 1), 0));
        } else {
            for _ in lo..hi {
                out.push(if lazy { inst(Op::Split, len + 1, 1) } else { inst(Op::Split, 1, len + 1) });
                out.extend(atom.clone());
            }
        }
        out
    }
}

fn regex_compile(pattern: &str) -> Result<Regex, String> {
    let mut p = RegexParser { s: pattern.chars().collect(), i: 0, groups: 0, depth: 0, ok: pattern.len() <= 2000 };
    let mut prog = if p.ok { p.alternation() } else { Vec::new() };
    if !p.ok || p.i != p.s.len() {
        return Err(format!("invalid regex: {}", pattern));
    }
    prog.push(inst(Op::Accept, 0, 0));
    Ok(Regex { prog: prog, groups: p.groups })
}

fn is_word(text: &Vec<char>, i: usize) -> bool {
    i < text.len() && (text[i].is_ascii_alphanumeric() || text[i] == '_')
}

#[derive(Clone)]
struct Thread {
    pc: usize,
    pos: usize,
    caps: Vec<i64>,
}

/// Capture slots of the leftmost match starting at or after `from`.
fn regex_find(re: &Regex, text: &Vec<char>, from: usize) -> Result<Option<Vec<i64>>, String> {
    let width = text.len() + 1;
    if re.prog.len() > 4000000 / width {
        return Err("regex input too large".to_string());
    }
    let mut seen: Vec<bool> = Vec::new();
    for _ in 0..re.prog.len() * width {
        seen.push(false);
    }
    // Failure from a (pc, position) pair does not depend on where the match began,
    // so `seen` is shared by every start.
    for start in from..width {
        let mut caps: Vec<i64> = Vec::new();
        for _ in 0..(re.groups + 1) * 2 {
            caps.push(-1);
        }
        caps[0] = start as i64;
        let mut stack: Vec<Thread> = vec![Thread { pc: 0, pos: start, caps: caps }];
        while let Some(mut t) = stack.pop() {
            loop {
                let key = t.pc * width + t.pos;
                if seen[key] {
                    break;
                }
                seen[key] = true;
                let at = &re.prog[t.pc];
                let next = t.pc + 1;
                match at.op {
                    Op::Set => {
                        if t.pos >= text.len() {
                            break;
                        }
                        let cp = text[t.pos] as u32;
                        if at.ranges.iter().any(|r| cp >= r.0 && cp <= r.1) == at.negate {
                            break;
                        }
                        t.pos += 1;
                        t.pc = next;
                    }
                    Op::Split => {
                        stack.push(Thread { pc: (t.pc as i64 + at.y) as usize, pos: t.pos, caps: t.caps.clone() });
                        t.pc = (t.pc as i64 + at.x) as usize;
                    }
                    Op::Jump => {
                        t.pc = (t.pc as i64 + at.x) as usize;
                    }
                    Op::Save => {
                        t.caps[at.x as usize] = t.pos as i64;
                        t.pc = next;
                    }
                    Op::Begin => {
                        if t.pos != 0 {
                            break;
                        }
                        t.pc = next;
                    }
                    Op::End => {
                        if t.pos != text.len() {
                            break;
                        }
                        t.pc = next;
                    }
                    Op::Boundary => {
                        let before = t.pos > 0 && is_word(text, t.pos - 1);
                        if before == is_word(text, t.pos) {
                            break;
                        }
                        t.pc = next;
                    }
                    Op::Accept => {
                        t.caps[1] = t.pos as i64;
                        return Ok(Some(t.caps.clone()));
                    }
                }
            }
        }
    }
    Ok(None)
}

fn capture(text: &Vec<char>, caps: &Vec<i64>, group: usize) -> Option<String> {
    if group * 2 + 1 >= caps.len() || caps[group * 2] < 0 || caps[group * 2 + 1] < 0 {
        return None;
    }
    let mut out = String::new();
    for i in (caps[group * 2] as usize)..(caps[group * 2 + 1] as usize) {
        out.push(text[i]);
    }
    Some(out)
}

/// Replace every match; `$0`..`$9` in `with` name groups and `$$` is a dollar sign.
fn regex_replace(re: &Regex, input: &str, with: &str) -> Result<String, String> {
    let text: Vec<char> = input.chars().collect();
    let repl: Vec<char> = with.chars().collect();
    let mut out = String::new();
    let mut at: usize = 0;
    let mut matches = 0;
    while at <= text.len() {
        let found = regex_find(re, &text, at)?;
        let caps = match found {
            Some(c) => c,
            None => break,
        };
        let start = caps[0] as usize;
        let end = caps[1] as usize;
        for i in at..start {
            out.push(text[i]);
        }
        let mut i: usize = 0;
        while i < repl.len() {
            if repl[i] == '$' && i + 1 < repl.len() && repl[i + 1].is_ascii_digit() {
                out.push_str(&capture(&text, &caps, (repl[i + 1] as u32 - 48) as usize).unwrap_or(String::new()));
                i += 2;
            } else {
                out.push(repl[i]);
                i += if repl[i] == '$' && i + 1 < repl.len() && repl[i + 1] == '$' { 2 } else { 1 };
            }
        }
        if end == start {
            if start < text.len() {
                out.push(text[start]);
            }
            at = start + 1;
        } else {
            at = end;
        }
        matches += 1;
        if matches > 1000 {
            return Err("regex replaced too many matches".to_string());
        }
    }
    for i in at..text.len() {
        out.push(text[i]);
    }
    Ok(out)
}

/// Parse one amount. A lone separator before three digits can be a group
/// or a decimal point; do not guess its scale without another signal.
fn first_number(s: &str) -> Result<serde_json::Value, String> {
    let mut text = s.replace('٬', " ");
    for digits in ["٠١٢٣٤٥٦٧٨٩", "۰۱۲۳۴۵۶۷۸۹"] {
        for (i, c) in digits.chars().enumerate() {
            if text.contains(c) { text = text.replace(c, &i.to_string()); }
        }
    }
    let c: Vec<char> = text.chars().collect();
    let Some(mut i) = c.iter().position(|x| x.is_ascii_digit()) else { return Ok(serde_json::Value::Null); };
    let leading_dot = i > 0 && matches!(c[i-1], '.' | ',');
    if leading_dot { i -= 1; }
    // The sign may precede the currency symbol and its spacing.
    let mut prefix = i;
    while prefix > 0 && (c[prefix-1].is_whitespace() || matches!(c[prefix-1], '$' | '¢'..='¥' | '֏' | '฿' | '\u{20A0}'..='\u{20C0}' | '￥' | '＄')) {
        prefix -= 1;
    }
    let negative = prefix > 0 && matches!(c[prefix-1], '-' | '−');
    let mut groups = Vec::new();
    let mut separators = Vec::new();
    let mut digits = if leading_dot { "0".to_string() } else { String::new() };
    while i < c.len() {
        if c[i].is_ascii_digit() {
            digits.push(c[i]);
        } else if (matches!(c[i], '.' | ',' | '٫') || c[i].is_whitespace()) && i+1 < c.len() && c[i+1].is_ascii_digit() {
            groups.push(digits);
            digits = String::new();
            separators.push(if c[i].is_whitespace() { ' ' } else { c[i] });
        } else { break; }
        i += 1;
    }
    let mut fraction = String::new();
    if let Some(&last) = separators.last() {
        if last != ' ' && (separators.len() == 1 || separators[0] != last) {
            if separators.len() == 1 && last != '٫' && digits.len() == 3 && groups[0].len() <= 3 && groups[0] != "0" {
                return Err("ambiguous decimal or thousands separator".to_string());
            }
            separators.pop();
            fraction = format!(".{}", digits);
        } else {
            groups.push(digits);
        }
    } else {
        groups.push(digits);
    }
    if !separators.is_empty() && (groups[0].len() > 3 || separators[0] == '٫' || separators.iter().any(|x| *x != separators[0]) || groups.iter().skip(1).any(|g| g.len() != 3)) {
        return Err("invalid thousands grouping".to_string());
    }
    let num = format!("{}{}{}", if negative { "-" } else { "" }, groups.join(""), fraction);
    if let Ok(v) = num.parse::<i64>() { return Ok(serde_json::json!(v)); }
    match num.parse::<f64>() {
        Ok(v) if v.is_finite() => Ok(serde_json::json!(v)),
        _ => Err("invalid number".to_string()),
    }
}

fn spec_str(spec: &serde_json::Value, key: &str) -> Option<String> {
    match spec.get(key) {
        Some(v) => v.as_str().map(|s| s.to_string()),
        None => None,
    }
}

fn spec_bool(spec: &serde_json::Value, key: &str) -> bool {
    match spec.get(key) {
        Some(v) => v.as_bool().unwrap_or(false),
        None => false,
    }
}

fn spec_value(doc: &Document, node: usize, spec: &serde_json::Value, base: &str, depth: usize) -> Result<serde_json::Value, String> {
    if depth > 16 {
        return Err("spec nests too deeply".to_string());
    }
    let mut selector = String::new();
    let mut attr_name = String::new();
    if let Some(s) = spec.as_str() {
        selector = s.to_string();
        // "a.link@href" reads an attribute.
        if let Some(at) = s.rfind('@') {
            let tail = s[at + 1..].to_string();
            if !tail.is_empty() && tail.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == ':') {
                selector = s[..at].to_string();
                attr_name = tail;
            }
        }
    } else if spec.as_object().is_none() {
        return Err("a field spec must be a selector string or an object".to_string());
    } else {
        selector = spec_str(spec, "selector").unwrap_or(String::new());
        attr_name = spec_str(spec, "attr").unwrap_or(String::new());
    }
    let all = spec_bool(spec, "all") || spec_bool(spec, "list");
    let mut found: Vec<usize> = Vec::new();
    if selector.trim().is_empty() {
        found.push(node);
    } else {
        found = match crate::css::try_query(doc, node, &selector, all) {
            Some(f) => f,
            None => return Err(format!("invalid selector: {}", selector)),
        };
    }
    // Compiled for the first value that needs it, then shared by the rest.
    let mut re: Option<Regex> = None;
    let mut values: Vec<serde_json::Value> = Vec::new();
    for n in found {
        values.push(node_value(doc, n, spec, &attr_name, base, depth, &mut re)?);
        if !all {
            break;
        }
    }
    if all {
        return Ok(serde_json::Value::Array(values));
    }
    match values.pop() {
        Some(v) => Ok(v),
        None => Ok(serde_json::Value::Null),
    }
}

fn node_value(doc: &Document, n: usize, spec: &serde_json::Value, attr_name: &str, base: &str, depth: usize, cache: &mut Option<Regex>) -> Result<serde_json::Value, String> {
    if let Some(fields) = spec.get("fields") {
        return spec_fields(doc, n, fields, base, depth + 1);
    }
    let kind = spec_str(spec, "type").unwrap_or("text".to_string());
    if !matches!(kind.as_str(), "text" | "html" | "outer_html" | "markdown" | "number") {
        return Err(format!("unknown spec type: {}", kind));
    }
    let mut value = if !attr_name.is_empty() {
        match doc.get_attr(n, attr_name) {
            Some(v) => v,
            None => return Ok(serde_json::Value::Null),
        }
    } else if kind == "html" {
        doc.inner_html(n)
    } else if kind == "outer_html" {
        doc.outer_html(n)
    } else if kind == "markdown" {
        let ctx = Ctx { base: base.to_string(), main_only: false, links: true, images: true, plain: false };
        let mut out: Vec<String> = Vec::new();
        if doc.nodes[n].kind == NodeKind::Element && !is_block(&doc.nodes[n].tag) {
            out.push(inline_node(doc, n, &ctx).trim().to_string());
        } else {
            render_element(doc, n, &ctx, &mut out);
        }
        out.join("\n\n")
    } else {
        squash(&doc.text_content(n))
    };
    if let Some(pattern) = spec_str(spec, "regex") {
        if cache.is_none() {
            *cache = Some(regex_compile(&pattern)?);
        }
        let re = match cache {
            Some(re) => re,
            None => return Err(format!("invalid regex: {}", pattern)),
        };
        if let Some(with) = spec_str(spec, "replace") {
            value = regex_replace(&re, &value, &with)?;
        } else {
            let mut group: usize = if re.groups > 0 { 1 } else { 0 };
            if let Some(g) = spec.get("group") {
                match g.as_u64() {
                    Some(x) => group = x as usize,
                    None => return Err("group must be a non-negative integer".to_string()),
                }
            }
            if group > re.groups {
                return Err(format!("regex has no group {}", group));
            }
            let text: Vec<char> = value.chars().collect();
            value = match regex_find(&re, &text, 0)? {
                Some(caps) => match capture(&text, &caps, group) {
                    Some(v) => v,
                    None => return Ok(serde_json::Value::Null),
                },
                None => return Ok(serde_json::Value::Null),
            };
        }
    }
    if spec_bool(spec, "absolute") {
        value = resolve_url(base, &value);
    }
    if kind == "number" {
        return first_number(&value);
    }
    Ok(serde_json::Value::String(value))
}

fn spec_fields(doc: &Document, node: usize, fields: &serde_json::Value, base: &str, depth: usize) -> Result<serde_json::Value, String> {
    let map = match fields.as_object() {
        Some(m) => m,
        None => return Err("fields must be an object".to_string()),
    };
    let mut out = serde_json::Map::new();
    for (name, spec) in map.iter() {
        let v = spec_value(doc, node, spec, base, depth)?;
        out.insert(name.clone(), v);
    }
    Ok(serde_json::Value::Object(out))
}

/// A spec is either one field spec (it has a string `selector`, or `fields`)
/// or an object naming several field specs.
pub fn extract_spec_json(doc: &Document, spec_json: &str, base_url: &str) -> Result<String, String> {
    let parsed: Result<serde_json::Value, serde_json::Error> = serde_json::from_str(spec_json);
    let spec = match parsed {
        Ok(v) => v,
        Err(e) => return Err(format!("invalid spec JSON: {}", e)),
    };
    let base = base_of(doc, base_url);
    let single = spec.as_str().is_some() || spec_str(&spec, "selector").is_some() || spec.get("fields").is_some();
    let result = if single {
        spec_value(doc, doc.root, &spec, &base, 0)?
    } else {
        spec_fields(doc, doc.root, &spec, &base, 0)?
    };
    match serde_json::to_string(&result) {
        Ok(s) => Ok(s),
        Err(e) => Err(format!("cannot encode result: {}", e)),
    }
}

fn role_of(doc: &Document, id: usize) -> String {
    let explicit = attr(doc, id, "role");
    if !explicit.is_empty() {
        return explicit;
    }
    let tag = doc.nodes[id].tag.clone();
    let kind = attr(doc, id, "type").to_lowercase();
    let role = match tag.as_str() {
        "a" => "link",
        "button" | "summary" => "button",
        "select" => "combobox",
        "textarea" => "textbox",
        "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => "heading",
        "input" => match kind.as_str() {
            "checkbox" => "checkbox",
            "radio" => "radio",
            "button" | "submit" | "reset" | "image" => "button",
            "range" => "slider",
            "search" => "searchbox",
            "number" => "spinbutton",
            _ => "textbox",
        },
        _ => "generic",
    };
    role.to_string()
}

fn wants_ref(doc: &Document, id: usize) -> bool {
    let tag = &doc.nodes[id].tag;
    if matches!(tag.as_str(), "button" | "input" | "select" | "textarea" | "summary" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6") {
        return true;
    }
    if (tag == "a" && doc.has_attr(id, "href")) || doc.has_attr(id, "onclick") || doc.has_attr(id, "tabindex") {
        return true;
    }
    if doc.has_attr(id, "contenteditable") && attr(doc, id, "contenteditable") != "false" {
        return true;
    }
    matches!(attr(doc, id, "role").as_str(), "button" | "link" | "checkbox" | "radio" | "tab" | "menuitem" | "switch" | "combobox" | "textbox" | "option")
}

fn css_ident_ok(s: &str) -> bool {
    !s.is_empty() && !s.starts_with("-") && !s.chars().next().unwrap_or('0').is_ascii_digit() && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// A selector that finds exactly this element; `id_counts` tells which ids are unique.
fn css_path(doc: &Document, id: usize, id_counts: &Map<String, i64>) -> String {
    let mut parts: Vec<String> = Vec::new();
    let mut cur = id;
    loop {
        let own = attr(doc, cur, "id");
        if css_ident_ok(&own) && id_counts.get(&own).copied() == Some(1) {
            parts.push(format!("#{}", own));
            break;
        }
        let tag = doc.nodes[cur].tag.clone();
        let parent = match doc.nodes[cur].parent {
            Some(p) => p,
            None => break,
        };
        let mut index = 0;
        let mut total = 0;
        for c in doc.nodes[parent].children.iter() {
            if doc.nodes[*c].kind == NodeKind::Element && doc.nodes[*c].tag == tag {
                total += 1;
                if *c == cur {
                    index = total;
                }
            }
        }
        if total > 1 {
            parts.push(format!("{}:nth-of-type({})", tag, index));
        } else {
            parts.push(tag);
        }
        if doc.nodes[parent].kind != NodeKind::Element {
            break;
        }
        cur = parent;
    }
    parts.reverse();
    parts.join(" > ")
}

pub fn static_snapshot_json(doc: &Document, url: &str) -> String {
    let all = elements(doc, doc.root);
    let mut id_counts: Map<String, i64> = Map::new();
    let mut id_text: Map<String, String> = Map::new();
    let mut labels: Map<String, String> = Map::new();
    for n in all.iter() {
        let own = attr(doc, *n, "id");
        if !own.is_empty() {
            let count = id_counts.get(&own).copied().unwrap_or(0);
            id_counts.insert(own.clone(), count + 1);
            id_text.insert(own, squash(&doc.text_content(*n)));
        }
        if doc.nodes[*n].tag == "label" && doc.has_attr(*n, "for") {
            labels.insert(attr(doc, *n, "for"), squash(&doc.text_content(*n)));
        }
    }
    let base = base_of(doc, url);
    let mut nodes: Vec<serde_json::Value> = Vec::new();
    for n in all.iter() {
        let id = *n;
        if !wants_ref(doc, id) || inside_hidden(doc, id) {
            continue;
        }
        let tag = doc.nodes[id].tag.clone();
        let kind = attr(doc, id, "type").to_lowercase();
        let value = if kind == "password" {
            String::new()
        } else if tag == "textarea" {
            doc.text_content(id)
        } else if tag == "select" {
            let options: Vec<usize> = elements(doc, id).into_iter().filter(|o| doc.nodes[*o].tag == "option").collect::<Vec<usize>>();
            let mut chosen = String::new();
            for (i, o) in options.iter().enumerate() {
                if i == 0 || doc.has_attr(*o, "selected") {
                    chosen = doc.get_attr(*o, "value").unwrap_or(squash(&doc.text_content(*o)));
                }
            }
            chosen
        } else {
            attr(doc, id, "value")
        };
        let mut name = squash(&attr(doc, id, "aria-label"));
        if name.is_empty() {
            let mut parts: Vec<String> = Vec::new();
            for r in attr(doc, id, "aria-labelledby").split_whitespace() {
                if let Some(t) = id_text.get(r) {
                    parts.push(t.clone());
                }
            }
            name = parts.join(" ");
        }
        if name.is_empty() {
            if let Some(t) = labels.get(&attr(doc, id, "id")) {
                name = t.clone();
            }
        }
        let field = tag == "input" || tag == "select" || tag == "textarea";
        if name.is_empty() && field {
            let mut up = doc.nodes[id].parent;
            while let Some(p) = up {
                if doc.nodes[p].tag == "label" {
                    name = squash(&inline_children(doc, p, &Ctx { base: String::new(), main_only: false, links: false, images: false, plain: true }));
                    break;
                }
                up = doc.nodes[p].parent;
            }
        }
        if name.is_empty() && !field {
            name = squash(&doc.text_content(id));
        }
        if name.is_empty() && matches!(kind.as_str(), "button" | "submit" | "reset") {
            name = value.clone();
        }
        for fallback in ["alt", "placeholder", "title", "name"] {
            if name.is_empty() {
                name = squash(&attr(doc, id, fallback));
            }
        }
        if name.is_empty() {
            for c in elements(doc, id) {
                if name.is_empty() {
                    name = squash(&attr(doc, c, "alt"));
                }
            }
        }
        if name.chars().count() > 200 {
            name = name.chars().take(200).collect::<String>();
        }
        let href = if tag == "a" && doc.has_attr(id, "href") { resolve_url(&base, &attr(doc, id, "href")) } else { String::new() };
        let r = format!("@e{}", nodes.len() + 1);
        nodes.push(serde_json::json!({
            "ref": r,
            "role": role_of(doc, id),
            "name": name,
            "tag": tag,
            "type": kind,
            "value": value,
            "href": href,
            "selector": css_path(doc, id, &id_counts),
            "checked": crate::css::matches_selector(doc, id, ":checked"),
            "disabled": crate::css::matches_selector(doc, id, ":disabled")
        }));
    }
    let snap = serde_json::json!({"url": url.to_string(), "title": doc.title(), "nodes": serde_json::Value::Array(nodes)});
    serde_json::to_string(&snap).unwrap_or("{}".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::html::parse_html;

    fn opts(main_only: bool) -> ExtractOptions {
        ExtractOptions { base_url: "https://example.test/dir/page".to_string(), main_only: main_only, include_links: true, include_images: true }
    }

    fn spec(html: &str, spec_json: &str) -> String {
        match extract_spec_json(&parse_html(html), spec_json, "https://example.test/dir/page") {
            Ok(s) => s,
            Err(e) => format!("ERR {}", e),
        }
    }

    #[test]
    fn markdown_gfm() {
        let d = parse_html("<h1>Title</h1><p>Some <b>bold </b>and <a href=next>a link</a>.<script>x()</script></p><ul><li>one<ul><li>two</li></ul></li></ul><pre><code class=language-sh>ls -l\n</code></pre><table><tr><th>A<th>B</tr><tr><td>1|2<td><img src=/i.png alt=pic></tr></table><div style='display: none'>secret</div><blockquote><p>q</p></blockquote>");
        assert_eq!(to_markdown(&d, &opts(false)), "# Title\n\nSome **bold** and [a link](https://example.test/dir/next).\n\n- one\n  - two\n\n```sh\nls -l\n```\n\n| A | B |\n| --- | --- |\n| 1\\|2 | ![pic](https://example.test/i.png) |\n\n> q");
    }

    #[test]
    fn main_content_and_text() {
        let d = parse_html("<nav><a href=/>Home</a></nav><div class=sidebar><p>ads, ads, ads, and more ads here to skip</p></div><div id=story><p>The first paragraph, long enough to count, with commas, too.</p><p>The second paragraph, also long enough to be counted here.</p></div><footer>bye</footer>");
        assert_eq!(to_text(&d, true), "The first paragraph, long enough to count, with commas, too.\n\nThe second paragraph, also long enough to be counted here.");
        assert!(to_text(&d, false).contains("Home"));
        assert_eq!(to_text(&parse_html("<header>x</header><main><p>a<br>b</p></main>"), true), "a\nb");
    }

    #[test]
    fn main_content_can_be_the_body() {
        let d = parse_html("<div><p>The first block, long enough to count, with commas, too.</p></div><div><p>The second block, also long enough to be counted here.</p></div><div><p>The third block, which is just as long as the other two.</p></div>");
        let text = to_text(&d, true);
        assert!(text.contains("first block") && text.contains("third block"), "{}", text);
    }

    #[test]
    fn links_meta_tables() {
        let d = parse_html("<html lang=en><head><title>T</title><meta name=description content=D><meta property=og:title content=O><link rel=canonical href=/c><link rel=alternate type=application/rss+xml href=/f><link rel=icon href=/i.ico><script type=application/ld+json>{\"a\":1}</script></head><body><a href=x>X</a><a href='javascript:void(0)'>no</a><table><thead><tr><th>n<th>v</thead><tr><td>a,b<td>=1+1</tr></table>");
        assert_eq!(extract_links_json(&d, "https://example.test/"), "[{\"rel\":\"\",\"text\":\"X\",\"title\":\"\",\"url\":\"https://example.test/x\"}]");
        let meta = extract_meta_json(&d, "https://example.test/");
        for want in ["\"title\":\"T\"", "\"description\":\"D\"", "\"lang\":\"en\"", "\"canonical\":\"https://example.test/c\"", "\"open_graph\":{\"title\":\"O\"}", "\"json_ld\":[{\"a\":1}]", "https://example.test/f", "https://example.test/i.ico"] {
            assert!(meta.contains(want), "{} in {}", want, meta);
        }
        assert_eq!(extract_tables_json(&d), "[{\"caption\":\"\",\"headers\":[\"n\",\"v\"],\"rows\":[[\"a,b\",\"=1+1\"]]}]");
        assert_eq!(extract_tables_csv(&d), "n,v\r\n\"a,b\",'=1+1\r\n");
    }

    #[test]
    fn style_priority_and_localized_amounts() {
        assert!(!hidden_style("display:none;display:block;--display:none;content:';display:none;'"));
        assert!(hidden_style("display: none ! IMPORTANT;display:block"));
        assert!(!hidden_style("visibility:hidden!important;visibility:visible!important"));
        for amount in ["€1.234,50", "$1,234.50", "1 234,50", "١٬٢٣٤٫٥٠"] {
            assert_eq!(first_number(amount).unwrap(), serde_json::json!(1234.5));
        }
        assert_eq!(first_number("7,95 €").unwrap(), serde_json::json!(7.95));
        assert!(first_number("1,234").is_err());
        assert!(first_number("1,23,456").is_err());
    }

    #[test]
    fn signed_prices() {
        assert_eq!(first_number("-$12.99").unwrap().to_string(), "-12.99");
        assert_eq!(first_number("− € 1.000,50").unwrap().to_string(), "-1000.5");
        assert_eq!(first_number("+ £ 7,95").unwrap().to_string(), "7.95");
        assert!(first_number("-$1,000").is_err());
    }

    #[test]
    fn declarative_spec() {
        let html = "<div class=item><h2>One</h2><span class=price>$1,234.50</span><a href=a>go</a></div><div class=item><h2>Two</h2><span class=price>$7</span></div>";
        assert_eq!(spec(html, "{\"selector\":\".item\",\"all\":true,\"fields\":{\"name\":\"h2\",\"price\":{\"selector\":\".price\",\"type\":\"number\"},\"url\":{\"selector\":\"a\",\"attr\":\"href\",\"absolute\":true}}}"), "[{\"name\":\"One\",\"price\":1234.5,\"url\":\"https://example.test/dir/a\"},{\"name\":\"Two\",\"price\":7,\"url\":null}]");
        assert_eq!(spec(html, "{\"link\":\"a@href\",\"cents\":{\"selector\":\".price\",\"regex\":\"\\\\.(\\\\d+)\"},\"swap\":{\"selector\":\"h2\",\"regex\":\"(O)(ne)\",\"replace\":\"$2$1\"},\"none\":{\"selector\":\"h2\",\"regex\":\"zzz\"}}"), "{\"cents\":\"50\",\"link\":\"a\",\"none\":null,\"swap\":\"neO\"}");
        assert!(spec(html, "{\"x\":\"p >\"}").starts_with("ERR invalid selector"));
        assert!(spec(html, "{\"x\":{\"selector\":\"h2\",\"regex\":\"(\"}}").starts_with("ERR invalid regex"));
        assert!(spec(html, "nope").starts_with("ERR invalid spec JSON"));
    }

    #[test]
    fn regex_is_bounded() {
        let re = regex_compile("(a+)+$").unwrap();
        let mut s = String::new();
        for _ in 0..2000 {
            s.push('a');
        }
        s.push('b');
        let text: Vec<char> = s.chars().collect();
        assert!(regex_find(&re, &text, 0).unwrap().is_none());
    }

    #[test]
    fn snapshot_refs() {
        let d = parse_html("<title>S</title><label for=u>User</label><input id=u value=me><input type=password value=hunter2><button disabled>Go</button><a href=/n hidden>no</a>");
        let s = static_snapshot_json(&d, "https://example.test/");
        for want in ["\"ref\":\"@e1\"", "\"name\":\"User\"", "\"selector\":\"#u\"", "\"ref\":\"@e3\"", "\"disabled\":true", "input:nth-of-type(2)"] {
            assert!(s.contains(want), "{} in {}", want, s);
        }
        assert!(!s.contains("hunter2"));
        assert!(!s.contains("@e4"));
        let path = "html > body > button";
        assert!(s.contains(path));
    }
}

#[test]
fn ads_are_stripped_and_prose_about_ads_is_kept() {
    let mut doc = crate::html::parse_html("<main><h1>Story</h1><p>First.</p><div class='slot'><span>ADVERTISEMENT</span></div><div id='taboola-below'><a href='/x'>One trick</a></div><p>The <em>advertisement</em> ran for a year.</p><h2>Advertisement</h2><p>Last.</p></main>");
    strip_ads(&mut doc);
    let text = to_text(&doc, false);
    assert!(!text.contains("ADVERTISEMENT"));
    assert!(!text.contains("One trick"));
    assert!(text.contains("The advertisement ran for a year."));
    assert!(text.contains("First.") && text.contains("Last."));
}

#[test]
fn nodes_marked_by_the_page_cleaner_are_stripped() {
    let mut doc = crate::html::parse_html("<main><p>Kept</p><div data-ck-ad='sponsored'><a href='/x'>Paid story</a></div><article data-ck-shield-feed='disclosure'><p>Promoted tweet</p></article><div data-ck-shield-cell=''><p>Sponsored feed item</p></div></main>");
    strip_ads(&mut doc);
    assert_eq!(to_text(&doc, false).trim(), "Kept");
}
