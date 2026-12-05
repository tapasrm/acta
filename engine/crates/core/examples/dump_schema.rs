//! Print the envelope JSON Schema to stdout (published artifact for M0 exit).
//!
//! Run: `cargo run --example dump_schema` from `engine/crates/core`.

fn main() {
    println!("{}", acta_core::schema::envelope_schema());
}
