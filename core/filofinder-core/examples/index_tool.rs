//! Builds and searches a disk index from the command line.
//!
//!   cargo run --release --example index_tool -- build <root> <out.ffidx>
//!   cargo run --release --example index_tool -- search <file.ffidx> <words…>
//!   cargo run --release --example index_tool -- size <file.ffidx> <folder…>
//!   cargo run --release --example index_tool -- compact <file.ffidx>

use std::path::Path;
use std::sync::atomic::AtomicBool;
use std::time::Instant;

use filofinder_core::index::*;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("build") => {
            let root = &args[2];
            let mut opts = BuildOptions { root: root.clone(), exclude: vec![], also_devices_of: vec![], event_id: 0, fs_uuid: [0; 16] };
            if root == "/" {
                opts.exclude = ["/Volumes", "/System/Volumes", "/dev", "/private/var/vm", "/private/var/folders", "/.vol", "/cores"].map(String::from).to_vec();
                opts.also_devices_of = vec!["/System/Volumes/Data".into()];
            }
            let stats = build_volume(&opts, Path::new(&args[3]), &AtomicBool::new(false), &|n| eprintln!("  {n} items…")).unwrap();
            println!("{stats:?}");
            let vol = Volume::open("v", Path::new(&args[3])).unwrap();
            let t = vol.totals(DirRef::Base(0));
            println!("files {} · size {:.1} GB · on disk {:.1} GB", t.files, t.size as f64 / 1e9, t.disk as f64 / 1e9);
        }
        Some("size") => {
            // size <file.ffidx> <folder…>: what the index says each folder holds.
            let vol = Volume::open("v", Path::new(&args[2])).unwrap();
            for path in &args[3..] {
                match vol.resolve_dir(path) {
                    Some(d) => {
                        let t = vol.totals(d);
                        println!("{path}\tfiles {}\tsize {}\tdisk {}", t.files, t.size, t.disk);
                    }
                    None => println!("{path}\tnot in the index"),
                }
            }
        }
        Some("search") => {
            let t = Instant::now();
            let vols = vec![Volume::open("v", Path::new(&args[2])).unwrap()];
            println!("open: {:.1} ms", t.elapsed().as_secs_f64() * 1e3);
            let home = std::env::var("HOME").unwrap_or_default();
            for round in 0..3 {
                let q = Query { text: args[3..].join(" "), limit: 8, home: home.clone(), ..Default::default() };
                let r = search(&vols, &q);
                println!("round {round}: {} matches in {:.1} ms{}", r.total, r.micros as f64 / 1e3, if r.fuzzy { " (near matches)" } else { "" });
                if round == 2 {
                    for row in &r.rows {
                        println!("  {:<40} {}", row.name, row.parent);
                    }
                }
            }
        }
        Some("compact") => {
            let mut vol = Volume::open("v", Path::new(&args[2])).unwrap();
            let t = Instant::now();
            vol.compact(vol.event_id()).unwrap();
            println!("rewrote {} entries in {:.0} ms", vol.base.entries().len(), t.elapsed().as_secs_f64() * 1e3);
        }
        _ => eprintln!("usage: index_tool build <root> <out> | search <file> <words…> | compact <file>"),
    }
}
