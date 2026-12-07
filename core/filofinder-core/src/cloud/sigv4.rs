//! AWS Signature Version 4, as a signed address ("presigned URL"): the
//! signature travels in the query string, so the request itself needs no
//! special headers and the body is not hashed. Every S3-compatible
//! service accepts it.

use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

use super::{civil, encode};

pub struct Keys<'a> {
    pub access_key: &'a str,
    pub secret_key: &'a str,
    pub region: &'a str,
}

fn hmac(key: &[u8], data: &str) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC takes a key of any length");
    mac.update(data.as_bytes());
    mac.finalize().into_bytes().to_vec()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// (YYYYMMDD, YYYYMMDDTHHMMSSZ) for a Unix time.
pub fn stamps(unix: i64) -> (String, String) {
    let (y, m, d) = civil(unix.div_euclid(86_400));
    let s = unix.rem_euclid(86_400);
    let date = format!("{y:04}{m:02}{d:02}");
    let time = format!("{date}T{:02}{:02}{:02}Z", s / 3600, s % 3600 / 60, s % 60);
    (date, time)
}

/// The query string (signature included) that makes `method host path`
/// valid for `expires` seconds from `now`.
///
/// `path` is the plain path ("/bucket/a b.txt"); `query` holds the
/// request's own parameters, plain; `headers` are extra headers that must
/// be sent exactly as given (lower-case names).
pub fn presign(method: &str, host: &str, path: &str, query: &[(&str, &str)], headers: &[(&str, &str)], keys: &Keys, now: i64, expires: u32) -> String {
    let (date, time) = stamps(now);
    let scope = format!("{date}/{}/s3/aws4_request", keys.region);
    let mut signed: Vec<(String, String)> = headers.iter().map(|(k, v)| (k.to_lowercase(), v.trim().to_string())).collect();
    signed.push(("host".into(), host.to_string()));
    signed.sort();
    let signed_names = signed.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>().join(";");

    let mut params: Vec<(String, String)> = query.iter().map(|(k, v)| (encode(k, false), encode(v, false))).collect();
    params.push(("X-Amz-Algorithm".into(), "AWS4-HMAC-SHA256".into()));
    params.push(("X-Amz-Credential".into(), encode(&format!("{}/{scope}", keys.access_key), false)));
    params.push(("X-Amz-Date".into(), time.clone()));
    params.push(("X-Amz-Expires".into(), expires.to_string()));
    params.push(("X-Amz-SignedHeaders".into(), encode(&signed_names, false)));
    params.sort();
    let canonical_query = params.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join("&");

    let canonical_headers: String = signed.iter().map(|(k, v)| format!("{k}:{v}\n")).collect();
    let canonical = format!("{method}\n{}\n{canonical_query}\n{canonical_headers}\n{signed_names}\nUNSIGNED-PAYLOAD", encode(path, true));
    let to_sign = format!("AWS4-HMAC-SHA256\n{time}\n{scope}\n{}", hex(&Sha256::digest(canonical.as_bytes())));

    let mut key = hmac(format!("AWS4{}", keys.secret_key).as_bytes(), &date);
    for part in [keys.region, "s3", "aws4_request"] {
        key = hmac(&key, part);
    }
    format!("{canonical_query}&X-Amz-Signature={}", hex(&hmac(&key, &to_sign)))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The worked example in Amazon's documentation ("Authenticating
    /// Requests: Using Query Parameters").
    #[test]
    fn matches_the_documented_example() {
        let keys = Keys { access_key: "AKIAIOSFODNN7EXAMPLE", secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1" };
        let q = presign("GET", "examplebucket.s3.amazonaws.com", "/test.txt", &[], &[], &keys, 1_369_353_600, 86_400);
        assert_eq!(
            q,
            "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request\
             &X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host\
             &X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
        );
        assert_eq!(stamps(1_369_353_600), ("20130524".to_string(), "20130524T000000Z".to_string()));
    }
}
