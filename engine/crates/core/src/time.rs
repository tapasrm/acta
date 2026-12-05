//! RFC3339 timestamps (spec.md §6.1: `recorded_at`/`received_at`).
//!
//! Hand-rolled parser, no chrono/time dependency (YAGNI). Accepts
//! `YYYY-MM-DDTHH:MM:SS(.f+)?(Z|±HH:MM)`; `T` and `Z` may be lowercase
//! (RFC3339 §5.6 note). Leap seconds are rejected (RFC3339 permits `60`;
//! we don't).
//!
//! Events are facts (spec §4.1), so a timestamp keeps the exact text it
//! was parsed from and re-serializes byte-for-byte: `.1Z` stays `.1Z`,
//! `+00:00` is not rewritten to `Z`. Equality is textual; compare
//! instants with `unix_seconds` / `subsec_nanos`.

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParseTimestampError(pub String);

impl fmt::Display for ParseTimestampError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "invalid RFC3339 timestamp: {}", self.0)
    }
}

impl std::error::Error for ParseTimestampError {}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Timestamp {
    raw: String,
    unix_seconds: i64,
    nanos: u32,
}

impl Timestamp {
    /// Parse `YYYY-MM-DDTHH:MM:SS(.f+)?(Z|±HH:MM)`.
    pub fn parse(s: &str) -> Result<Self, ParseTimestampError> {
        let err = || ParseTimestampError(s.to_string());
        let b = s.as_bytes();
        // "YYYY-MM-DDTHH:MM:SS" + at least "Z"
        if b.len() < 20 {
            return Err(err());
        }
        if b[4] != b'-'
            || b[7] != b'-'
            || !matches!(b[10], b'T' | b't')
            || b[13] != b':'
            || b[16] != b':'
        {
            return Err(err());
        }
        let year = num(&b[0..4]).ok_or_else(err)? as i64;
        let month = num(&b[5..7]).ok_or_else(err)?;
        let day = num(&b[8..10]).ok_or_else(err)?;
        let hour = num(&b[11..13]).ok_or_else(err)?;
        let minute = num(&b[14..16]).ok_or_else(err)?;
        let second = num(&b[17..19]).ok_or_else(err)?;

        let mut i = 19;
        let mut nanos = 0u32;
        if b[i] == b'.' {
            let start = i + 1;
            let mut end = start;
            while end < b.len() && b[end].is_ascii_digit() {
                end += 1;
            }
            if end == start {
                return Err(err());
            }
            // First 9 digits are nanoseconds; extra precision stays in the
            // text but not in the numeric value.
            let mut scale = 100_000_000u32;
            for d in &b[start..end.min(start + 9)] {
                nanos += u32::from(d - b'0') * scale;
                scale /= 10;
            }
            i = end;
        }

        let offset_minutes: i64 = match b.get(i) {
            Some(b'Z' | b'z') if i + 1 == b.len() => 0,
            Some(b'+' | b'-') if b.len() == i + 6 && b[i + 3] == b':' => {
                let sign = if b[i] == b'+' { 1 } else { -1 };
                let oh = num(&b[i + 1..i + 3]).ok_or_else(err)?;
                let om = num(&b[i + 4..i + 6]).ok_or_else(err)?;
                if oh > 23 || om > 59 {
                    return Err(err());
                }
                sign * (oh as i64 * 60 + om as i64)
            }
            _ => return Err(err()),
        };

        if !(1..=12).contains(&month)
            || day < 1
            || day > days_in_month(year, month)
            || hour > 23
            || minute > 59
            || second > 59
        {
            return Err(err());
        }

        let days = days_from_civil(year, month as u64, day as u64);
        let local = days * 86_400 + hour as i64 * 3_600 + minute as i64 * 60 + second as i64;
        Ok(Timestamp {
            raw: s.to_string(),
            unix_seconds: local - offset_minutes * 60,
            nanos,
        })
    }

    /// Seconds since the Unix epoch (1970-01-01T00:00:00Z), UTC-normalized.
    pub fn unix_seconds(&self) -> i64 {
        self.unix_seconds
    }

    /// Fractional second in nanoseconds (first 9 fraction digits).
    pub fn subsec_nanos(&self) -> u32 {
        self.nanos
    }

    /// The exact text this timestamp was parsed from.
    pub fn as_str(&self) -> &str {
        &self.raw
    }
}

fn num(bytes: &[u8]) -> Option<u32> {
    if bytes.iter().all(|b| b.is_ascii_digit()) {
        std::str::from_utf8(bytes).ok()?.parse().ok()
    } else {
        None
    }
}

fn days_in_month(year: i64, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        _ => 0,
    }
}

/// Days from 1970-01-01 to `y-m-d` (Howard Hinnant's `days_from_civil`).
fn days_from_civil(y: i64, m: u64, d: u64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let mp = if m > 2 { m - 3 } else { m + 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe as i64 - 719_468
}

impl fmt::Display for Timestamp {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.raw)
    }
}

impl Serialize for Timestamp {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&self.raw)
    }
}

impl<'de> Deserialize<'de> for Timestamp {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        Timestamp::parse(&s).map_err(serde::de::Error::custom)
    }
}
