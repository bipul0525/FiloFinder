//! Prints the index attributes of a folder's entries: cargo run --example attrs -- <dir>
fn main() {
    for line in filofinder_core::listing::debug_index_attrs(&std::env::args().nth(1).unwrap()) {
        println!("{line}");
    }
}
