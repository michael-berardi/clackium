//! Arena DOM: every node lives in `Document.nodes` and is addressed by index.

#[derive(Clone, Debug)]
pub struct Attr {
    pub name: String,
    pub value: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum NodeKind {
    Document,
    Doctype,
    Element,
    Text,
    Comment,
}

#[derive(Clone, Debug)]
pub struct Node {
    pub id: usize,
    pub kind: NodeKind,
    pub tag: String,
    pub text: String,
    pub attrs: Vec<Attr>,
    pub parent: Option<usize>,
    pub children: Vec<usize>,
}

#[derive(Clone, Debug)]
pub struct Document {
    pub nodes: Vec<Node>,
    pub root: usize,
}

pub fn is_void_tag(tag: &str) -> bool {
    matches!(tag, "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input" | "keygen" | "link" | "meta" | "param" | "source" | "track" | "wbr")
}

/// Elements whose text is serialized without escaping.
pub fn is_raw_text_tag(tag: &str) -> bool {
    matches!(tag, "script" | "style" | "xmp" | "iframe" | "noembed" | "noframes")
}

pub fn escape_text(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(c),
        }
    }
    out
}

pub fn escape_attr(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '"' => out.push_str("&quot;"),
            '<' => out.push_str("&lt;"),
            _ => out.push(c),
        }
    }
    out
}

impl Document {
    pub fn new() -> Document {
        let root = Node {
            id: 0,
            kind: NodeKind::Document,
            tag: String::new(),
            text: String::new(),
            attrs: Vec::new(),
            parent: None,
            children: Vec::new(),
        };
        Document { nodes: vec![root], root: 0 }
    }

    /// Append a new node under `parent` and return its id.
    pub fn append(&mut self, parent: usize, kind: NodeKind, tag: &str, text: &str, attrs: Vec<Attr>) -> usize {
        let id = self.nodes.len();
        self.nodes.push(Node {
            id: id,
            kind: kind,
            tag: tag.to_string(),
            text: text.to_string(),
            attrs: attrs,
            parent: Some(parent),
            children: Vec::new(),
        });
        self.nodes[parent].children.push(id);
        id
    }

    pub fn is_element(&self, id: usize) -> bool {
        id < self.nodes.len() && self.nodes[id].kind == NodeKind::Element
    }

    /// Like `get_attr`, borrowing the value.
    pub fn get_attr_str<'a>(&'a self, id: usize, name: &str) -> Option<&'a str> {
        if id >= self.nodes.len() {
            return None;
        }
        let mut i: usize = 0;
        while i < self.nodes[id].attrs.len() {
            if self.nodes[id].attrs[i].name.eq_ignore_ascii_case(name) {
                return Some(self.nodes[id].attrs[i].value.as_str());
            }
            i += 1;
        }
        None
    }

    pub fn get_attr(&self, id: usize, name: &str) -> Option<String> {
        self.get_attr_str(id, name).map(|v| v.to_string())
    }

    pub fn has_attr(&self, id: usize, name: &str) -> bool {
        self.get_attr_str(id, name).is_some()
    }

    pub fn has_class(&self, id: usize, cls: &str) -> bool {
        match self.get_attr_str(id, "class") {
            Some(v) => v.split_whitespace().any(|c| c == cls),
            None => false,
        }
    }

    pub fn id_attr(&self, id: usize) -> Option<String> {
        self.get_attr(id, "id")
    }

    /// Descendants of `id` in document order, `id` itself excluded.
    pub fn descendants(&self, id: usize) -> Vec<usize> {
        let mut out: Vec<usize> = Vec::new();
        if id >= self.nodes.len() {
            return out;
        }
        let mut stack: Vec<usize> = Vec::new();
        for c in self.nodes[id].children.iter().rev() {
            stack.push(*c);
        }
        while let Some(n) = stack.pop() {
            out.push(n);
            for c in self.nodes[n].children.iter().rev() {
                stack.push(*c);
            }
        }
        out
    }

    /// The first element below `id`, in document order, with this tag; stops there.
    pub fn find_tag(&self, id: usize, tag: &str) -> Option<usize> {
        if id >= self.nodes.len() {
            return None;
        }
        let mut stack: Vec<usize> = Vec::new();
        for c in self.nodes[id].children.iter().rev() {
            stack.push(*c);
        }
        while let Some(n) = stack.pop() {
            if self.nodes[n].kind == NodeKind::Element && self.nodes[n].tag == tag {
                return Some(n);
            }
            for c in self.nodes[n].children.iter().rev() {
                stack.push(*c);
            }
        }
        None
    }

    pub fn text_content(&self, id: usize) -> String {
        let mut out = String::new();
        if id >= self.nodes.len() {
            return out;
        }
        if self.nodes[id].kind == NodeKind::Text || self.nodes[id].kind == NodeKind::Comment {
            return self.nodes[id].text.clone();
        }
        for n in self.descendants(id) {
            if self.nodes[n].kind == NodeKind::Text {
                out.push_str(&self.nodes[n].text);
            }
        }
        out
    }

    pub fn inner_html(&self, id: usize) -> String {
        let mut out = String::new();
        if id >= self.nodes.len() {
            return out;
        }
        for c in self.nodes[id].children.iter() {
            self.write_html(*c, &mut out);
        }
        out
    }

    pub fn outer_html(&self, id: usize) -> String {
        if id >= self.nodes.len() {
            return String::new();
        }
        if self.nodes[id].kind == NodeKind::Document {
            return self.inner_html(id);
        }
        let mut out = String::new();
        self.write_html(id, &mut out);
        out
    }

    fn write_html(&self, id: usize, out: &mut String) {
        let n = &self.nodes[id];
        match n.kind {
            NodeKind::Text => {
                let raw = match n.parent {
                    Some(p) => is_raw_text_tag(&self.nodes[p].tag),
                    None => false,
                };
                if raw {
                    out.push_str(&n.text);
                } else {
                    out.push_str(&escape_text(&n.text));
                }
            }
            NodeKind::Comment => {
                out.push_str("<!--");
                out.push_str(&n.text);
                out.push_str("-->");
            }
            NodeKind::Doctype => {
                out.push_str("<!DOCTYPE ");
                out.push_str(&n.text);
                out.push('>');
            }
            NodeKind::Element => {
                out.push('<');
                out.push_str(&n.tag);
                for a in n.attrs.iter() {
                    out.push(' ');
                    out.push_str(&a.name);
                    out.push_str("=\"");
                    out.push_str(&escape_attr(&a.value));
                    out.push('"');
                }
                out.push('>');
                if !is_void_tag(&n.tag) {
                    for c in n.children.iter() {
                        self.write_html(*c, out);
                    }
                    out.push_str("</");
                    out.push_str(&n.tag);
                    out.push('>');
                }
            }
            NodeKind::Document => {
                for c in n.children.iter() {
                    self.write_html(*c, out);
                }
            }
        }
    }

    pub fn first_by_tag(&self, tag: &str) -> Option<usize> {
        self.find_tag(self.root, tag)
    }

    /// Text of the first `<title>` outside inline SVG, whitespace collapsed.
    pub fn title(&self) -> String {
        for n in self.descendants(self.root) {
            if self.nodes[n].kind == NodeKind::Element && self.nodes[n].tag == "title" {
                let in_svg = match self.nodes[n].parent {
                    Some(p) => self.nodes[p].tag == "svg",
                    None => false,
                };
                if !in_svg {
                    let t = self.text_content(n);
                    return t.split_whitespace().collect::<Vec<_>>().join(" ");
                }
            }
        }
        String::new()
    }

    pub fn body_or_root(&self) -> usize {
        match self.first_by_tag("body") {
            Some(b) => b,
            None => self.root,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn arena_serializes_and_reads() {
        let mut d = Document::new();
        let p = d.append(0, NodeKind::Element, "p", "", vec![Attr { name: "class".to_string(), value: "a b".to_string() }, Attr { name: "id".to_string(), value: "x\"y".to_string() }]);
        d.append(p, NodeKind::Text, "", "1 < 2", Vec::new());
        d.append(p, NodeKind::Element, "br", "", Vec::new());
        assert!(d.has_class(p, "b"));
        assert!(!d.has_class(p, "c"));
        assert_eq!(d.id_attr(p), Some("x\"y".to_string()));
        assert_eq!(d.text_content(p), "1 < 2");
        assert_eq!(d.outer_html(p), "<p class=\"a b\" id=\"x&quot;y\">1 &lt; 2<br></p>");
        assert_eq!(d.inner_html(p), "1 &lt; 2<br>");
        assert_eq!(d.body_or_root(), 0);
        assert_eq!(d.title(), "");
    }
}
