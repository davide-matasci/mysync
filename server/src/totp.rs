//! Codes from an authenticator app (TOTP, RFC 6238): six digits that change
//! every 30 seconds, from a secret the app and the server share.

use hmac::{Hmac, Mac};
use sha1::Sha1;
use subtle::ConstantTimeEq;

pub const SECRET_LEN: usize = 20;
const PERIOD: u64 = 30;

/// The 30-second step a moment falls in.
pub fn step_at(unix_seconds: u64) -> u64 {
    unix_seconds / PERIOD
}

/// The code for one step.
pub fn code(secret: &[u8], step: u64) -> String {
    let mut mac = Hmac::<Sha1>::new_from_slice(secret).expect("any key length works");
    mac.update(&step.to_be_bytes());
    let digest = mac.finalize().into_bytes();
    let offset = (digest[19] & 0x0f) as usize;
    let number =
        u32::from_be_bytes([digest[offset] & 0x7f, digest[offset + 1], digest[offset + 2], digest[offset + 3]]);
    format!("{:06}", number % 1_000_000)
}

/// Checks a code as typed. The step before and the one after `now_step` also
/// count, for clocks that are a little off. A step at or before `last_step`
/// does not: each code works once. Returns the step the code belongs to.
pub fn verify(secret: &[u8], typed: &str, now_step: u64, last_step: u64) -> Option<u64> {
    let typed: String = typed.chars().filter(|c| !c.is_whitespace()).collect();
    if typed.len() != 6 || !typed.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let mut found = None;
    for step in [now_step.saturating_sub(1), now_step, now_step + 1] {
        let matches = bool::from(code(secret, step).as_bytes().ct_eq(typed.as_bytes()));
        if matches && step > last_step && found.is_none() {
            found = Some(step);
        }
    }
    found
}

/// The secret the way authenticator apps take it (base32, no padding).
pub fn base32(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let mut out = String::new();
    let (mut buffer, mut bits) = (0u32, 0);
    for &byte in bytes {
        buffer = (buffer << 8) | byte as u32;
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            out.push(ALPHABET[((buffer >> bits) & 31) as usize] as char);
        }
    }
    if bits > 0 {
        out.push(ALPHABET[((buffer << (5 - bits)) & 31) as usize] as char);
    }
    out
}

/// What the QR code for the authenticator app says.
pub fn uri(username: &str, secret: &[u8]) -> String {
    let name: String = username
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"._-".contains(&b) {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect();
    format!("otpauth://totp/mysync:{name}?secret={}&issuer=mysync&algorithm=SHA1&digits=6&period=30", base32(secret))
}

#[cfg(test)]
mod tests {
    use super::*;

    // The test values of RFC 6238, appendix B, cut to six digits.
    #[test]
    fn matches_the_standard() {
        let secret = b"12345678901234567890";
        assert_eq!(code(secret, step_at(59)), "287082");
        assert_eq!(code(secret, step_at(1111111109)), "081804");
        assert_eq!(code(secret, step_at(20000000000)), "353130");
        assert_eq!(base32(secret), "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ");
        assert_eq!(base32(b"f"), "MY");
    }

    #[test]
    fn a_code_works_once_and_only_around_its_time() {
        let secret = b"12345678901234567890";
        let now = 1000;
        assert_eq!(verify(secret, &code(secret, now), now, 0), Some(now));
        assert_eq!(verify(secret, &format!(" {} ", code(secret, now - 1)), now, 0), Some(now - 1));
        assert_eq!(verify(secret, &code(secret, now + 1), now, 0), Some(now + 1));
        assert_eq!(verify(secret, &code(secret, now + 2), now, 0), None);
        assert_eq!(verify(secret, &code(secret, now), now, now), None, "used before");
        assert_eq!(verify(secret, "12345", now, 0), None);
        assert_eq!(verify(secret, "abcdef", now, 0), None);
    }
}
