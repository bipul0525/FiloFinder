//! Research: how long does it take to walk the whole disk and search every name?
//!
//!   cargo run --release --example index_bench -- / 8 roadmap invoice zzqx
//!
//! Walks with the same `getattrlistbulk` listing the app uses, on N threads,
//! keeps every entry as (parent index, name) in one flat table, then times a
//! case-insensitive substring search over all names.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Instant;

use filofinder_core::{Backend, Kind, list_dir};

/// Skipped: other volumes (mounted elsewhere), and the data volume's second
/// mount point (its contents are reached through / already).
const SKIP: &[&str] = &["/Volumes", "/System/Volumes", "/dev", "/private/var/vm", "/cores"];

struct Entry {
    parent: u32,
    name_start: u32,
    name_len: u16,
    is_dir: bool,
}

#[derive(Default)]
struct Table {
    entries: Vec<Entry>,
    names: String,
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let root = args.get(1).map(String::as_str).unwrap_or("/");
    let threads: usize = args.get(2).and_then(|t| t.parse().ok()).unwrap_or(8);
    let queries: Vec<String> = args.iter().skip(3).cloned().collect();

    let t = Instant::now();
    let table = Arc::new(Mutex::new(Table::default()));
    table.lock().unwrap().entries.push(Entry { parent: u32::MAX, name_start: 0, name_len: 0, is_dir: true });
    // Work queue of (index in table, path).
    let queue = Arc::new((Mutex::new(vec![(0u32, root.to_string())]), Condvar::new()));
    let busy = Arc::new(AtomicUsize::new(0));
    let unreadable = Arc::new(AtomicUsize::new(0));
    let workers: Vec<_> = (0..threads)
        .map(|_| {
            let (table, queue, busy, unreadable) = (table.clone(), queue.clone(), busy.clone(), unreadable.clone());
            std::thread::spawn(move || loop {
                let job = {
                    let (lock, cv) = &*queue;
                    let mut q = lock.lock().unwrap();
                    loop {
                        if let Some(j) = q.pop() {
                            busy.fetch_add(1, Ordering::SeqCst);
                            break Some(j);
                        }
                        if busy.load(Ordering::SeqCst) == 0 {
                            cv.notify_all();
                            break None;
                        }
                        q = cv.wait(q).unwrap();
                    }
                };
                let Some((parent, path)) = job else { return };
                let mut subdirs = Vec::new();
                match list_dir(&path, true, Backend::Bulk) {
                    Ok(listing) => {
                        let mut t = table.lock().unwrap();
                        for i in 0..listing.total() {
                            let Some(row) = listing.row(i) else { continue };
                            let index = t.entries.len() as u32;
                            let start = t.names.len() as u32;
                            t.names.push_str(row.name);
                            let is_dir = matches!(row.kind, Kind::Dir | Kind::Package);
                            t.entries.push(Entry { parent, name_start: start, name_len: row.name.len() as u16, is_dir });
                            if is_dir {
                                let child = if path == "/" { format!("/{}", row.name) } else { format!("{path}/{}", row.name) };
                                if !SKIP.contains(&child.as_str()) {
                                    subdirs.push((index, child));
                                }
                            }
                        }
                    }
                    Err(_) => {
                        unreadable.fetch_add(1, Ordering::Relaxed);
                    }
                }
                let (lock, cv) = &*queue;
                let mut q = lock.lock().unwrap();
                q.extend(subdirs);
                busy.fetch_sub(1, Ordering::SeqCst);
                cv.notify_all();
            })
        })
        .collect();
    for w in workers {
        w.join().unwrap();
    }
    let walk = t.elapsed();
    let table = Arc::try_unwrap(table).ok().unwrap().into_inner().unwrap();
    let dirs = table.entries.iter().filter(|e| e.is_dir).count();
    let bytes = table.names.len() + table.entries.len() * std::mem::size_of::<Entry>();
    println!(
        "walk {root} on {threads} threads: {} entries ({} folders) in {:.1} s · {} folders unreadable · table {:.0} MB",
        table.entries.len(),
        dirs,
        walk.as_secs_f64(),
        unreadable.load(Ordering::Relaxed),
        bytes as f64 / 1e6
    );

    // FILOFINDER_DUMP=<file>: write every full path, one per line (for matcher benchmarks).
    if let Ok(out) = std::env::var("FILOFINDER_DUMP") {
        use std::io::Write;
        let mut f = std::io::BufWriter::new(std::fs::File::create(out).unwrap());
        let mut paths: Vec<String> = vec![String::new(); table.entries.len()];
        for (i, e) in table.entries.iter().enumerate().skip(1) {
            let name = &table.names[e.name_start as usize..(e.name_start + e.name_len as u32) as usize];
            let parent = &paths[e.parent as usize];
            paths[i] = format!("{parent}/{name}");
            writeln!(f, "{}\t{}", if e.is_dir { "d" } else { "f" }, paths[i]).unwrap();
        }
    }

    // Lower-cased copy of all names for case-insensitive search.
    let lower = table.names.to_lowercase();
    let full_path = |mut i: u32| {
        let mut parts = Vec::new();
        while i != 0 && i != u32::MAX {
            let e = &table.entries[i as usize];
            parts.push(&table.names[e.name_start as usize..(e.name_start + e.name_len as u32) as usize]);
            i = e.parent;
        }
        parts.reverse();
        format!("/{}", parts.join("/"))
    };
    for q in queries {
        let q = q.to_lowercase();
        let t = Instant::now();
        let mut hits = Vec::new();
        for (i, e) in table.entries.iter().enumerate().skip(1) {
            let name = &lower[e.name_start as usize..(e.name_start + e.name_len as u32) as usize];
            if name.contains(&q) {
                hits.push(i as u32);
            }
        }
        let search = t.elapsed();
        let paths: Vec<String> = hits.iter().take(2).map(|&i| full_path(i)).collect();
        println!("  \"{q}\": {} matches in {:.1} ms  e.g. {:?}", hits.len(), search.as_secs_f64() * 1000.0, paths);
    }
}
