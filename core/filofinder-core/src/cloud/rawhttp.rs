//! One plain HTTP/1.1 exchange, for the WebDAV methods (PROPFIND, MKCOL,
//! MOVE) that the HTTP library refuses to send. No body streaming, no
//! connection reuse: these are small requests with small answers.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;

use super::{CloudError, CloudResult};

pub struct Answer {
    pub status: u16,
    pub body: String,
}

fn fail(what: &str, e: impl std::fmt::Display) -> CloudError {
    CloudError::Other(format!("{what}: {e}"))
}

/// Sends `method url` with `headers` and `body`, and reads the whole answer.
pub fn exchange(method: &str, url: &str, headers: &[(&str, &str)], body: &str) -> CloudResult<Answer> {
    let (scheme, rest) = url.split_once("://").ok_or_else(|| CloudError::Other("The address needs http:// or https://.".into()))?;
    let (authority, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    let tls = scheme.eq_ignore_ascii_case("https");
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, p)) if p.chars().all(|c| c.is_ascii_digit()) && !p.is_empty() => (h, p.parse::<u16>().unwrap_or(if tls { 443 } else { 80 })),
        _ => (authority, if tls { 443 } else { 80 }),
    };
    let mut request = format!("{method} {path} HTTP/1.1\r\nHost: {authority}\r\nConnection: close\r\nUser-Agent: FiloFinder\r\nContent-Length: {}\r\n", body.len());
    for (k, v) in headers {
        request.push_str(&format!("{k}: {v}\r\n"));
    }
    request.push_str("\r\n");
    request.push_str(body);

    let stream = TcpStream::connect((host, port)).map_err(|e| fail("Could not connect to the server", e))?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(60)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(60)));
    let mut raw = Vec::new();
    if tls {
        let connector = native_tls::TlsConnector::new().map_err(|e| fail("Secure connections are not available", e))?;
        let mut secure = connector.connect(host, stream).map_err(|e| fail("The secure connection failed", e))?;
        secure.write_all(request.as_bytes()).map_err(|e| fail("The request could not be sent", e))?;
        // A server may close without the TLS goodbye: what arrived still counts.
        let _ = secure.read_to_end(&mut raw);
    } else {
        let mut plain = stream;
        plain.write_all(request.as_bytes()).map_err(|e| fail("The request could not be sent", e))?;
        let _ = plain.read_to_end(&mut raw);
    }
    parse(&raw)
}

fn parse(raw: &[u8]) -> CloudResult<Answer> {
    let split = raw.windows(4).position(|w| w == b"\r\n\r\n").ok_or_else(|| CloudError::Other("The server's answer was cut short.".into()))?;
    let head = String::from_utf8_lossy(&raw[..split]);
    let mut body = &raw[split + 4..];
    let status = head.split_whitespace().nth(1).and_then(|s| s.parse::<u16>().ok()).ok_or_else(|| CloudError::Other("The server's answer was not understood.".into()))?;
    let header = |name: &str| {
        head.lines().skip(1).find_map(|l| l.split_once(':').filter(|(k, _)| k.trim().eq_ignore_ascii_case(name)).map(|(_, v)| v.trim().to_string()))
    };
    let mut joined = Vec::new();
    if header("Transfer-Encoding").is_some_and(|v| v.to_ascii_lowercase().contains("chunked")) {
        // <hex size>\r\n<bytes>\r\n … 0\r\n\r\n
        loop {
            let Some(line_end) = body.windows(2).position(|w| w == b"\r\n") else { break };
            let size_text = String::from_utf8_lossy(&body[..line_end]);
            let size = usize::from_str_radix(size_text.split(';').next().unwrap_or("").trim(), 16).unwrap_or(0);
            body = &body[line_end + 2..];
            if size == 0 || body.len() < size {
                break;
            }
            joined.extend_from_slice(&body[..size]);
            body = &body[(size + 2).min(body.len())..];
        }
    } else {
        let len = header("Content-Length").and_then(|v| v.parse::<usize>().ok()).unwrap_or(body.len()).min(body.len());
        joined.extend_from_slice(&body[..len]);
    }
    Ok(Answer { status, body: String::from_utf8_lossy(&joined).into_owned() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_plain_and_chunked_answers() {
        let a = parse(b"HTTP/1.1 207 Multi-Status\r\nContent-Length: 5\r\n\r\nhelloEXTRA").unwrap();
        assert_eq!((a.status, a.body.as_str()), (207, "hello"));
        let c = parse(b"HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n5\r\nhello\r\n6; x=y\r\n world\r\n0\r\n\r\n").unwrap();
        assert_eq!((c.status, c.body.as_str()), (200, "hello world"));
        assert!(parse(b"garbage").is_err());
    }
}
