pub mod conformance;
pub mod toy;

use acta_core::pack::{PackHandle, PackId};

/// Register every testkit pack's behavior. Test-side convenience; the
/// server builds its own registry rather than using this.
pub fn register_all() {
    acta_core::pack::register_pack(
        PackId("toy".into()),
        PackHandle::new(toy::ToyPack),
    );
}