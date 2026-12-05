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

#[test]
fn reserializes_byte_for_byte() {
    for s in [
        "2026-01-01T00:00:00.123456789Z",
        "2026-01-01T00:00:00.1Z",
        "2026-01-01T00:00:00.000Z",
        "2026-01-01T00:00:00+00:00",
        "2026-01-01T00:00:00-00:00",
        "2026-01-01t00:00:00z",
    ] {
        let t = Timestamp::parse(s).unwrap();
        assert_eq!(t.to_string(), s);
        assert_eq!(t.as_str(), s);
        let json = serde_json::to_string(&t).unwrap();
        assert_eq!(json, format!("\"{s}\""));
    }
}

#[test]
fn fractional_and_offset_forms_keep_the_same_instant() {
    let a = Timestamp::parse("2026-01-01T05:30:00.250+05:30").unwrap();
    let b = Timestamp::parse("2026-01-01T00:00:00.25Z").unwrap();
    assert_eq!(a.unix_seconds(), b.unix_seconds());
    assert_eq!(a.subsec_nanos(), 250_000_000);
    assert_eq!(b.subsec_nanos(), 250_000_000);
}

#[test]
fn rejects_empty_fraction_and_trailing_junk() {
    assert!(Timestamp::parse("2026-01-01T00:00:00.Z").is_err());
    assert!(Timestamp::parse("2026-01-01T00:00:00Zjunk").is_err());
    assert!(Timestamp::parse("2026-01-01T00:00:60Z").is_err()); // leap second
}
