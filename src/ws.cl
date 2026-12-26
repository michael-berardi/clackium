// RFC 6455 WebSocket framing with client and server helpers.

use std::io::{Read, Write};
use std::net::TcpStream;

pub const OP_CONTINUATION: u8 = 0;
pub const OP_TEXT: u8 = 1;
pub const OP_BINARY: u8 = 2;
pub const OP_CLOSE: u8 = 8;
pub const OP_PING: u8 = 9;
pub const OP_PONG: u8 = 10;

const GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const MAX_PAYLOAD: u64 = 67108864;

pub struct WsFrame {
    pub fin: bool,
    pub opcode: u8,
    pub payload: Vec<u8>,
}

fn rotl(x: u32, n: u32) -> u32 {
    (x << n) | (x >> (32 - n))
}

// crypto-guard: allow sha1 RFC 6455 WebSocket Sec-WebSocket-Accept handshake
fn sha1(data: &[u8]) -> Vec<u8> {
    let mut msg: Vec<u8> = Vec::new();
    for b in data {
        msg.push(*b);
    }
    let bits: u64 = (data.len() as u64) * 8;
    msg.push(0x80u8);
    while msg.len() % 64 != 56 {
        msg.push(0u8);
    }
    for i in 0..8u32 {
        msg.push(((bits >> (56 - 8 * i)) & 0xff) as u8);
    }
    let mut h: [u32; 5] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0];
    let mut off: usize = 0;
    while off < msg.len() {
        let mut w: Vec<u32> = Vec::new();
        for i in 0..80usize {
            if i < 16 {
                let j = off + 4 * i;
                w.push(((msg[j] as u32) << 24) | ((msg[j + 1] as u32) << 16) | ((msg[j + 2] as u32) << 8) | (msg[j + 3] as u32));
            } else {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
                w.push(rotl(x, 1));
            }
        }
        let mut a = h[0];
        let mut b = h[1];
        let mut c = h[2];
        let mut d = h[3];
        let mut e = h[4];
        for i in 0..80usize {
            let (f, k): (u32, u32) = if i < 20 {
                ((b & c) | ((b ^ 0xffffffffu32) & d), 0x5A827999)
            } else if i < 40 {
                (b ^ c ^ d, 0x6ED9EBA1)
            } else if i < 60 {
                ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
            } else {
                (b ^ c ^ d, 0xCA62C1D6)
            };
            let t = rotl(a, 5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(w[i]);
            e = d;
            d = c;
            c = rotl(b, 30);
            b = a;
            a = t;
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        off += 64;
    }
    let mut out: Vec<u8> = Vec::new();
    for i in 0..5usize {
        for s in 0..4u32 {
            out.push(((h[i] >> (24 - 8 * s)) & 0xff) as u8);
        }
    }
    out
}

fn base64(data: &[u8]) -> String {
    let table: Vec<char> = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".chars().collect();
    let mut out = String::new();
    let mut i: usize = 0;
    while i < data.len() {
        let rest = data.len() - i;
        let a = data[i] as u32;
        let b = if rest > 1 { data[i + 1] as u32 } else { 0 };
        let c = if rest > 2 { data[i + 2] as u32 } else { 0 };
        let n = (a << 16) | (b << 8) | c;
        out.push(table[((n >> 18) & 63) as usize]);
        out.push(table[((n >> 12) & 63) as usize]);
        out.push(if rest > 1 { table[((n >> 6) & 63) as usize] } else { '=' });
        out.push(if rest > 2 { table[(n & 63) as usize] } else { '=' });
        i += 3;
    }
    out
}

pub fn compute_accept_key(client_key: &str) -> String {
    let joined = format!("{}{}", client_key.trim(), GUID);
    // crypto-guard: allow sha1 RFC 6455 WebSocket Sec-WebSocket-Accept handshake
    base64(&sha1(joined.as_bytes()))
}

fn random_bytes(n: usize) -> Result<Vec<u8>, String> {
    let mut f = std::fs::File::open("/dev/urandom").map_err(|e| format!("no system random source: {}", e))?;
    let mut buf = vec![0u8; n];
    f.read_exact(&mut buf).map_err(|e| format!("cannot read random bytes: {}", e))?;
    Ok(buf)
}

fn frame_with_mask(opcode: u8, payload: &[u8], mask: &[u8]) -> Vec<u8> {
    let mut out: Vec<u8> = Vec::new();
    out.push(0x80u8 | (opcode & 0x0f));
    let mask_bit: u8 = if mask.len() == 4 { 0x80 } else { 0 };
    let n = payload.len();
    if n < 126 {
        out.push(mask_bit | (n as u8));
    } else if n <= 65535 {
        out.push(mask_bit | 126u8);
        out.push((n >> 8) as u8);
        out.push((n & 0xff) as u8);
    } else {
        out.push(mask_bit | 127u8);
        for i in 0..8u32 {
            out.push((((n as u64) >> (56 - 8 * i)) & 0xff) as u8);
        }
    }
    if mask.len() == 4 {
        for b in mask {
            out.push(*b);
        }
        for i in 0..n {
            out.push(payload[i] ^ mask[i % 4]);
        }
    } else {
        for b in payload {
            out.push(*b);
        }
    }
    out
}

/// A single final frame. Panics only if a masked frame is asked for and the
/// system has no random source.
pub fn encode_frame(opcode: u8, payload: &[u8], masked: bool) -> Vec<u8> {
    let mask: Vec<u8> = if masked { random_bytes(4).expect("masking key") } else { Vec::new() };
    frame_with_mask(opcode, payload, &mask)
}

fn read_exact(stream: &mut TcpStream, n: usize) -> Result<Vec<u8>, String> {
    let mut buf = vec![0u8; n];
    if n > 0 {
        stream.read_exact(&mut buf).map_err(|e| format!("websocket read failed: {}", e))?;
    }
    Ok(buf)
}

/// Read one frame and unmask it. Fragments are returned as they arrive.
pub fn read_frame(stream: &mut TcpStream) -> Result<WsFrame, String> {
    let head = read_exact(stream, 2)?;
    let fin = (head[0] & 0x80) != 0;
    let opcode = head[0] & 0x0f;
    if (head[0] & 0x70) != 0 {
        return Err("websocket reserved bits set".to_string());
    }
    let masked = (head[1] & 0x80) != 0;
    let mut len: u64 = (head[1] & 0x7f) as u64;
    if len == 126 || len == 127 {
        let ext = read_exact(stream, if len == 126 { 2 } else { 8 })?;
        len = 0;
        for b in &ext {
            if len > MAX_PAYLOAD {
                break;
            }
            len = (len << 8) | (*b as u64);
        }
    }
    if opcode >= 8 && (!fin || len > 125) {
        return Err("websocket control frame is fragmented or too long".to_string());
    }
    if len > MAX_PAYLOAD {
        return Err("websocket frame too large".to_string());
    }
    let mask: Vec<u8> = if masked { read_exact(stream, 4)? } else { Vec::new() };
    let mut payload = read_exact(stream, len as usize)?;
    if masked {
        for i in 0..payload.len() {
            payload[i] = payload[i] ^ mask[i % 4];
        }
    }
    Ok(WsFrame { fin, opcode, payload })
}

fn send(stream: &mut TcpStream, opcode: u8, payload: &[u8], masked: bool) -> Result<(), String> {
    let mask: Vec<u8> = if masked { random_bytes(4)? } else { Vec::new() };
    let frame = frame_with_mask(opcode, payload, &mask);
    stream.write_all(&frame).map_err(|e| format!("websocket write failed: {}", e))
}

pub fn write_text(stream: &mut TcpStream, text: &str, masked: bool) -> Result<(), String> {
    send(stream, OP_TEXT, text.as_bytes(), masked)
}

pub fn write_pong(stream: &mut TcpStream, payload: &[u8], masked: bool) -> Result<(), String> {
    send(stream, OP_PONG, payload, masked)
}

/// Close with status 1000.
pub fn write_close(stream: &mut TcpStream, masked: bool) -> Result<(), String> {
    let code: Vec<u8> = vec![3u8, 232u8];
    send(stream, OP_CLOSE, &code, masked)
}

fn header_value(head: &str, name: &str) -> String {
    for line in head.split('\n') {
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().eq_ignore_ascii_case(name) {
                return v.trim().to_string();
            }
        }
    }
    String::new()
}

/// The 101 reply to a client's upgrade request.
pub fn server_handshake_response(request: &str) -> Result<String, String> {
    if !header_value(request, "Upgrade").eq_ignore_ascii_case("websocket") {
        return Err("not a websocket upgrade request".to_string());
    }
    let key = header_value(request, "Sec-WebSocket-Key");
    if key.is_empty() {
        return Err("missing Sec-WebSocket-Key".to_string());
    }
    Ok(format!(
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {}\r\n\r\n",
        compute_accept_key(&key)
    ))
}

/// Read an HTTP head byte by byte, so that no frame bytes are consumed.
pub fn read_http_head(stream: &mut TcpStream) -> Result<String, String> {
    let mut head: Vec<u8> = Vec::new();
    loop {
        let b = read_exact(stream, 1)?;
        head.push(b[0]);
        let n = head.len();
        if n >= 4 && head[n - 4] == 13u8 && head[n - 3] == 10u8 && head[n - 2] == 13u8 && head[n - 1] == 10u8 {
            return Ok(String::from_utf8_lossy(&head).to_string());
        }
        if n > 16384 {
            return Err("websocket handshake too large".to_string());
        }
    }
}

/// Open a `ws://` connection. TLS (`wss://`) cannot be carried by a plain
/// TcpStream and is refused rather than downgraded.
pub fn client_connect(ws_url: &str) -> Result<TcpStream, String> {
    let u = match crate::cookies::parse_url(ws_url) {
        Some(u) => u,
        None => return Err(format!("invalid websocket URL: {}", ws_url)),
    };
    if u.scheme != "ws" {
        return Err(format!("unsupported websocket scheme '{}': only ws:// is supported", u.scheme));
    }
    if ws_url.contains("\r") || ws_url.contains("\n") || ws_url.contains(" ") {
        return Err("invalid characters in websocket URL".to_string());
    }
    let host = u.host.trim_start_matches('[').trim_end_matches(']').to_string();
    let address = if host.contains(":") { format!("[{}]:{}", host, u.port) } else { format!("{}:{}", host, u.port) };
    let mut stream = TcpStream::connect(address.as_str()).map_err(|e| format!("cannot connect to {}: {}", address, e))?;
    let limit = std::time::Duration::from_secs(15);
    stream.set_read_timeout(Some(limit)).map_err(|e| format!("cannot set timeout: {}", e))?;
    let key = base64(&random_bytes(16)?);
    let target = if u.query.is_empty() { u.path.clone() } else { format!("{}?{}", u.path, u.query) };
    let request = format!(
        "GET {} HTTP/1.1\r\nHost: {}:{}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {}\r\nSec-WebSocket-Version: 13\r\n\r\n",
        target, u.host, u.port, key
    );
    stream.write_all(request.as_bytes()).map_err(|e| format!("websocket handshake write failed: {}", e))?;
    let head = read_http_head(&mut stream)?;
    let status = match head.split('\r').next() {
        Some(s) => s.to_string(),
        None => String::new(),
    };
    if status.split_whitespace().nth(1) != Some("101") {
        return Err(format!("websocket upgrade refused: {}", status));
    }
    if header_value(&head, "Sec-WebSocket-Accept") != compute_accept_key(&key) {
        return Err("websocket accept key mismatch".to_string());
    }
    stream.set_read_timeout(None).map_err(|e| format!("cannot clear timeout: {}", e))?;
    Ok(stream)
}

#[test]
fn rfc_accept_key() {
    assert_eq!(compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    assert_eq!(base64(b"ab"), "YWI=");
}

#[test]
fn rfc_masked_hello() {
    let mask: Vec<u8> = vec![0x37u8, 0xfau8, 0x21u8, 0x3du8];
    let f = frame_with_mask(OP_TEXT, b"Hello", &mask);
    let want: Vec<u8> = vec![0x81u8, 0x85u8, 0x37u8, 0xfau8, 0x21u8, 0x3du8, 0x7fu8, 0x9fu8, 0x4du8, 0x51u8, 0x58u8];
    assert_eq!(f, want);
    let long = vec![7u8; 70000];
    assert_eq!(encode_frame(OP_BINARY, &long, false).len(), 70010);
    assert_eq!(encode_frame(OP_BINARY, &long[..200], true).len(), 208);
}

fn echo_once(listener: std::net::TcpListener) {
    let (mut s, _) = listener.accept().unwrap();
    let head = read_http_head(&mut s).unwrap();
    s.write_all(server_handshake_response(&head).unwrap().as_bytes()).unwrap();
    let f = read_frame(&mut s).unwrap();
    write_text(&mut s, &String::from_utf8_lossy(&f.payload), false).unwrap();
    let c = read_frame(&mut s).unwrap();
    assert_eq!(c.opcode, OP_CLOSE);
}

#[test]
fn client_server_round_trip() {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let server = std::thread::spawn(move || echo_once(listener));
    let mut c = client_connect(&format!("ws://127.0.0.1:{}/x?y=1", port)).unwrap();
    let message = "héllo ".repeat(40);
    write_text(&mut c, &message, true).unwrap();
    let f = read_frame(&mut c).unwrap();
    assert!(f.fin);
    assert_eq!(f.payload, message.as_bytes().to_vec());
    write_close(&mut c, true).unwrap();
    server.join().unwrap();
    assert!(client_connect("wss://example.com/").is_err());
}
