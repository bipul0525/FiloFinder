//! Looks into, or unpacks, archives and says how long it took:
//!   cargo run --release --example archive_tool -- list a.zip b.7z
//!   cargo run --release --example archive_tool -- unpack a.zip /an/empty/folder
//!   cargo run --release --example archive_tool -- pack a-folder /an/empty/folder
use filofinder_core::{archive, transfer::Control};
use std::path::Path;
use std::time::Instant;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("list") => {
            for a in &args[1..] {
                let t = Instant::now();
                match archive::catalog(Path::new(a)) {
                    Ok(c) => {
                        let first = t.elapsed();
                        let t = Instant::now();
                        let n = filofinder_core::list_dir(a, false, filofinder_core::Backend::Bulk).map_or(0, |l| l.len());
                        println!("{a}: {} entries in {first:?}, its top ({n}) again in {:?}", c.len(), t.elapsed());
                    }
                    Err(e) => println!("{a}: {e}"),
                }
            }
        }
        Some("unpack") => {
            let t = Instant::now();
            match archive::extract_all(Path::new(&args[1]), Path::new(&args[2]), args.get(3).map(String::as_str), &Control::new(), &|_| {}) {
                Ok(r) => println!("{}: {} files, {} failed, {:?}{}", args[1], r.files, r.failed.len(), t.elapsed(), r.failed.first().map_or(String::new(), |f| format!(" e.g. {f}"))),
                Err(e) => println!("{}: {e}", args[1]),
            }
        }
        Some("pack") => {
            let t = Instant::now();
            match filofinder_core::zipwrite::create_zip(&[args[1].clone().into()], Path::new(&args[2])) {
                Ok(r) => println!("{}: {} files, {:?}, {} bytes", args[1], r.files, t.elapsed(), std::fs::metadata(&r.output).map_or(0, |m| m.len())),
                Err(e) => println!("{}: {e}", args[1]),
            }
        }
        _ => eprintln!("list <archives…> | unpack <archive> <folder> [password] | pack <item> <folder>"),
    }
}
