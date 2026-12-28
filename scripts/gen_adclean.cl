// Writes desktop/native/clackium_adclean.h from clackium_adclean.js.
// Usage: clack run scripts/gen_adclean.cl            (writes)
//        clack run scripts/gen_adclean.cl -- --check (fails when the header is out of date)
fn main() {
    let src = std::fs::read_to_string("desktop/native/clackium_adclean.js").expect("read clackium_adclean.js");
    let mut out = String::from("/* Generated from clackium_adclean.js by scripts/gen_adclean.cl. Do not edit. */\n#ifndef CLACKIUM_ADCLEAN_H\n#define CLACKIUM_ADCLEAN_H\nstatic const char CK_ADCLEAN_JS[] =\n");
    for line in src.lines() {
        let t = line.trim();
        if t.is_empty() || t.starts_with("//") { continue; }
        // Non-ASCII goes out as \uXXXX so the header compiles the same everywhere.
        let mut s = String::new();
        for c in t.chars() {
            if c == '\\' { s.push_str("\\\\"); }
            else if c == '"' { s.push_str("\\\""); }
            else if (c as u32) > 126 { s.push_str(&format!("\\\\u{:04x}", c as u32)); }
            else { s.push(c); }
        }
        out.push_str(&format!("    \"{}\\n\"\n", s));
    }
    out.push_str("    ;\n#endif\n");
    let path = "desktop/native/clackium_adclean.h";
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--check") {
        let old = std::fs::read_to_string(path).unwrap_or_default();
        if old != out { eprintln!("{} is out of date: run clack run scripts/gen_adclean.cl", path); std::process::exit(1); }
        println!("{} is current", path);
        return;
    }
    std::fs::write(path, &out).expect("write header");
    println!("wrote {} ({} bytes)", path, out.len());
}
