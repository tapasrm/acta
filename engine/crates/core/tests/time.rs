use acta_core::time::Timestamp;

#[test]
fn parses_rfc3339_with_offset() {
    let t = Timestamp::parse("2026-12-05T10:00:00+05:30").unwrap();
    assert_eq!(t.to_string(), "2026-12-05T10:00:00+05:30");
    assert_eq!(t.unix_seconds(), 1_796_445_000);
}

#[test]
fn parses_rfc3339_zulu() {
    let t = Timestamp::parse("2026-01-01T00:00:00Z").unwrap();
    assert_eq!(t.unix_seconds(), 1_767_225_600);
    assert_eq!(t.to_string(), "2026-01-01T00:00:00Z");
}

#[test]
fn parses_fractional_seconds() {
    let t = Timestamp::parse("2026-06-01T12:00:00.500Z").unwrap();
    assert_eq!(t.unix_seconds(), 1_780_315_200);
}

#[test]
fn rejects_garbage() {
    assert!(Timestamp::parse("yesterday").is_err());
    assert!(Timestamp::parse("2026-12-05").is_err()); // date only
    assert!(Timestamp::parse("2026-12-05T25:00:00Z").is_err()); // hour
    assert!(Timestamp::parse("2026-13-01T00:00:00Z").is_err()); // month
    assert!(Timestamp::parse("2026-02-30T00:00:00Z").is_err()); // day
    assert!(Timestamp::parse("2026-12-05T10:00:00+24:00").is_err()); // offset
}
