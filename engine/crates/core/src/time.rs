//! RFC3339 timestamps (spec.md §6.1: `recorded_at`/`received_at`).
//!
//! Hand-rolled parser, no chrono/time dependency (YAGNI). Accepts
//! `YYYY-MM-DDTHH:MM:SS(.fff)?(Z|±HH:MM)`. Leap seconds are rejected
//! (RFC3339 permits `60`; we don't). Timestamps carry their calendar
//! fields so the original form re-serializes byte-for-byte.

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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Timestamp {
    year: i64,
    month: u32,
    day: u32,
    hour: u32,
    minute: u32,
    second: u32,
    millis: u32,
    offset_minutes: i32,
}

impl Timestamp {
    /// Parse `YYYY-MM-DDTHH:MM:SS(.fff)?(Z|±HH:MM)`.
    pub fn parse(s: &str) -> Result<Self, ParseTimestampError> {
        let err = || ParseTimestampError(s.to_string());
        let b = s.as_bytes();
        // 19 chars baseline: "YYYY-MM-DDTHH:MM:SS"
        if b.len() < 20 {
            return Err(err());
        }
        if b[4] != b'-' || b[7] != b'-' || b[10] != b'T' || b[13] != b':' || b[16] != b':' {
            return Err(err());
        }
        let year = num(&b[0..4]).ok_or_else(err)? as i64;
        let month = num(&b[5..7]).ok_or_else(err)?;
        let day = num(&b[8..10]).ok_or_else(err)?;
        let hour = num(&b[11..13]).ok_or_else(err)?;
        let minute = num(&b[14..16]).ok_or_else(err)?;
        let second = num(&b[17..19]).ok_or_else(err)?;

        let mut i = 19;
        let mut millis = 0u32;
        if i < b.len() && b[i] == b'.' {
            let start = i + 1;
            let mut end = start;
            while end < b.len() && b[end].is_ascii_digit() {
                end += 1;
            }
            if end == start {
                return Err(err());
            }
            let digits = std::str::from_utf8(&b[start..end]).map_err(|_| err())?;
            let mut f = (digits.to_string() + "00")
                .chars()
                .take(3)
                .collect::<String>();
            f.truncate(3);
            millis = f.parse().map_err(|_| err())?;
            i = end;
        }

        let offset_minutes: i32 = match b.get(i) {
            Some(b'Z') => {
                if i + 1 != b.len() {
                    return Err(err());
                }
                0
            }
            Some(b'+') | Some(b'-') => {
                if b.len() != i + 6 || b[i + 3] != b':' {
                    return Err(err());
                }
                let sign = if b[i] == b'+' { 1 } else { -1 };
                let oh = num(&b[i + 1..i + 3]).ok_or_else(err)?;
                let om = num(&b[i + 4..i + 6]).ok_or_else(err)?;
                if oh > 23 || om > 59 {
                    return Err(err());
                }
                sign * (oh as i32 * 60 + om as i32)
            }
            _ => return Err(err()),
        };

        if !(1..=12).contains(&month) {
            return Err(err());
        }
        if day < 1 || day > days_in_month(year, month) {
            return Err(err());
        }
        if hour > 23 || minute > 59 || second > 59 {
            return Err(err());
        }

        Ok(Timestamp {
            year,
            month,
            day,
            hour,
            minute,
            second,
            millis,
            offset_minutes,
        })
    }

    /// Seconds since the Unix epoch (1970-01-01T00:00:00Z), UTC-normalized.
    pub fn unix_seconds(&self) -> i64 {
        let days = days_from_civil(self.year, self.month as u64, self.day as u64);
        let local =
            days * 86_400 + self.hour as i64 * 3_600 + self.minute as i64 * 60 + self.second as i64;
        local - self.offset_minutes as i64 * 60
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
        write!(
            f,
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
            self.year, self.month, self.day, self.hour, self.minute, self.second
        )?;
        if self.millis != 0 {
            write!(f, ".{:03}", self.millis)?;
        }
        if self.offset_minutes == 0 {
            write!(f, "Z")
        } else {
            let sign = if self.offset_minutes < 0 { '-' } else { '+' };
            let abs = self.offset_minutes.unsigned_abs();
            write!(f, "{}{:02}:{:02}", sign, abs / 60, abs % 60)
        }
    }
}

impl Serialize for Timestamp {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for Timestamp {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        Timestamp::parse(&s).map_err(serde::de::Error::custom)
    }
}
