//! What could be moved off the disk: big things nobody has touched for a
//! long time. Only suggestions, read from the index; the app shows them
//! and the user decides.
//!
//! The "never touch" rules live here, shared by everything that suggests:
//! code projects, apps and other packages, and files whose contents are
//! in the cloud are never offered.

use super::format::{F_DATALESS, F_DIR, F_HIDDEN, F_PACKAGE, F_SYMLINK};
use super::volume::{DirRef, Volume};

/// A file or folder that marks the folder holding it as a code project.
/// Projects are left alone: moving part of one breaks it.
pub fn is_project_marker(name: &str) -> bool {
    matches!(
        name,
        ".git" | ".hg" | ".svn" | "node_modules" | "package.json" | "Cargo.toml" | "go.mod" | "pyproject.toml" | "requirements.txt" | "Gemfile"
            | "pom.xml" | "build.gradle" | "build.gradle.kts" | "CMakeLists.txt" | "Makefile" | "Package.swift" | "Podfile" | "pubspec.yaml"
            | "composer.json" | ".venv" | "venv"
    ) || name.ends_with(".xcodeproj")
        || name.ends_with(".xcworkspace")
        || name.ends_with(".sln")
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    pub path: String,
    pub is_dir: bool,
    /// Space on disk (folders: everything inside).
    pub disk: u64,
    pub files: u64,
    /// When anything in it last changed (Unix seconds).
    pub newest: u32,
}

struct Seen {
    /// Newest change of anything visible below.
    newest: u32,
    /// Holds something that must stay (a project, a cloud-only file).
    blocked: bool,
    found: Vec<Candidate>,
}

fn join(dir: &str, name: &str) -> String {
    if dir == "/" { format!("/{name}") } else { format!("{dir}/{name}") }
}

fn visit(vol: &Volume, dir: DirRef, path: &str, top: bool, min_disk: u64, before: u32) -> Seen {
    let kids = vol.children_with_sizes(dir);
    let mut seen = Seen { newest: 0, blocked: false, found: Vec::new() };
    if kids.iter().any(|(name, ..)| is_project_marker(name)) {
        seen.blocked = true;
        seen.newest = u32::MAX;
        return seen;
    }
    for (name, flags, totals, mtime) in &kids {
        // Hidden files (.DS_Store changes whenever a folder is looked at)
        // say nothing about whether the folder is in use.
        if flags & F_HIDDEN != 0 {
            continue;
        }
        if flags & F_DATALESS != 0 {
            seen.blocked = true;
            continue;
        }
        if flags & F_SYMLINK != 0 {
            continue;
        }
        let here = join(path, name);
        if flags & F_DIR != 0 && flags & F_PACKAGE == 0 {
            let Some(child) = vol.child_dir(dir, name) else { continue };
            let below = visit(vol, child, &here, false, min_disk, before);
            seen.newest = seen.newest.max(below.newest);
            seen.blocked |= below.blocked;
            seen.found.extend(below.found);
        } else {
            // A file, or a package (an app, a library): one item. Packages
            // are never offered on their own, only along with their folder.
            seen.newest = seen.newest.max(*mtime);
            if flags & F_PACKAGE == 0 && *mtime < before && totals.size >= min_disk {
                seen.found.push(Candidate { path: here, is_dir: false, disk: totals.size, files: 1, newest: *mtime });
            }
        }
    }
    // The whole folder is old: offer it as one thing instead of its parts.
    if !top && !seen.blocked && seen.newest > 0 && seen.newest < before {
        let t = vol.totals(dir);
        if t.disk >= min_disk {
            seen.found = vec![Candidate { path: path.to_string(), is_dir: true, disk: t.disk, files: t.files as u64, newest: seen.newest }];
        }
    }
    seen
}

/// Is `name`, beside these other names, something the project's own tools
/// make again from what stays? Only pairs that leave no doubt: a `build`
/// folder counts beside a Gradle file and nowhere else. Python's virtual
/// environments are left out: people install things in them by hand.
fn made_again(name: &str, has: &dyn Fn(&str) -> bool) -> bool {
    match name {
        "node_modules" | ".next" | ".nuxt" | ".svelte-kit" | ".parcel-cache" | ".turbo" => has("package.json"),
        "target" => has("Cargo.toml") || has("pom.xml"),
        ".build" => has("Package.swift"),
        "build" | ".gradle" => has("build.gradle") || has("build.gradle.kts") || has("settings.gradle") || has("settings.gradle.kts"),
        "Pods" => has("Podfile.lock"),
        ".dart_tool" => has("pubspec.yaml"),
        _ => false,
    }
}

/// Folders inside code projects that building makes again, where nothing
/// else in the whole project has changed since `before` (its files, or
/// anything git did). `newest` is when the project last changed. The
/// outermost project decides: one busy part keeps all of it off the list.
pub fn build_folders(vol: &Volume, roots: &[String], min_disk: u64, before: u32, limit: usize) -> Vec<Candidate> {
    let mut out = Vec::new();
    for root in roots {
        if let Some(dir) = vol.resolve_dir(root) {
            leftovers(vol, dir, root, false, min_disk, before, &mut out);
        }
    }
    out.sort_unstable_by(|a, b| b.disk.cmp(&a.disk).then_with(|| a.path.cmp(&b.path)));
    out.truncate(limit);
    out
}

/// The newest change below `dir`, build folders apart, and the build
/// folders of the project it belongs to.
fn leftovers(vol: &Volume, dir: DirRef, path: &str, inside: bool, min_disk: u64, before: u32, out: &mut Vec<Candidate>) -> (u32, Vec<Candidate>) {
    let kids = vol.children_with_sizes(dir);
    let starts = !inside && kids.iter().any(|(name, ..)| is_project_marker(name));
    let has = |want: &str| kids.iter().any(|(name, ..)| name == want);
    let (mut newest, mut found) = (0u32, Vec::new());
    for (name, flags, totals, mtime) in &kids {
        if flags & F_SYMLINK != 0 || name == ".DS_Store" {
            continue;
        }
        if flags & F_DIR == 0 || flags & F_PACKAGE != 0 {
            newest = newest.max(*mtime);
            continue;
        }
        let here = join(path, name);
        if (starts || inside) && made_again(name, &has) {
            if totals.disk >= min_disk {
                found.push(Candidate { path: here, is_dir: true, disk: totals.disk, files: totals.files as u64, newest: 0 });
            }
            continue;
        }
        let Some(child) = vol.child_dir(dir, name) else { continue };
        if name == ".git" {
            // Its own files say when git last did something; the thousands below add nothing.
            newest = vol.children_with_sizes(child).iter().filter(|k| k.1 & F_DIR == 0).fold(newest, |n, k| n.max(k.3));
            continue;
        }
        // Outside a project, hidden folders are tools' own places, not the user's work.
        if !starts && !inside && flags & F_HIDDEN != 0 {
            continue;
        }
        let (below, more) = leftovers(vol, child, &here, starts || inside, min_disk, before, out);
        newest = newest.max(below);
        found.extend(more);
    }
    if starts {
        if newest < before {
            out.extend(found.into_iter().map(|c| Candidate { newest, ..c }));
        }
        return (newest, Vec::new());
    }
    (newest, found)
}

fn collect_files(vol: &Volume, dir: DirRef, path: &str, min_size: u64, out: &mut Vec<(u64, String)>) {
    let kids = vol.children_with_sizes(dir);
    if kids.iter().any(|(name, ..)| is_project_marker(name)) {
        return;
    }
    for (name, flags, totals, _) in &kids {
        if flags & (F_HIDDEN | F_DATALESS | F_SYMLINK | F_PACKAGE) != 0 {
            continue;
        }
        let here = join(path, name);
        if flags & F_DIR != 0 {
            if let Some(child) = vol.child_dir(dir, name) {
                collect_files(vol, child, &here, min_size, out);
            }
        } else if totals.size >= min_size {
            out.push((totals.size, here));
        }
    }
}

/// Files under `roots` of at least `min_size` bytes that have the same
/// length as another: the ones worth reading to see if they are copies.
/// The same things are left out as everywhere else (projects, packages,
/// hidden and cloud-only files).
pub fn same_size(vol: &Volume, roots: &[String], min_size: u64) -> Vec<Vec<String>> {
    let mut files = Vec::new();
    for root in roots {
        if let Some(dir) = vol.resolve_dir(root) {
            collect_files(vol, dir, root, min_size, &mut files);
        }
    }
    files.sort_unstable();
    let mut groups: Vec<Vec<String>> = Vec::new();
    let mut i = 0;
    while i < files.len() {
        let mut j = i + 1;
        while j < files.len() && files[j].0 == files[i].0 {
            j += 1;
        }
        if j - i > 1 {
            groups.push(files[i..j].iter().map(|f| f.1.clone()).collect());
        }
        i = j;
    }
    groups
}

/// Files and folders under `roots` that take at least `min_disk` bytes
/// and in which nothing has changed since `before`. A folder that is old
/// as a whole is offered as one item. Biggest first, at most `limit`.
/// The roots themselves are never offered.
pub fn old_and_big(vol: &Volume, roots: &[String], min_disk: u64, before: u32, limit: usize) -> Vec<Candidate> {
    let mut out = Vec::new();
    for root in roots {
        if let Some(dir) = vol.resolve_dir(root) {
            out.extend(visit(vol, dir, root, true, min_disk, before).found);
        }
    }
    out.sort_unstable_by(|a, b| b.disk.cmp(&a.disk).then_with(|| a.path.cmp(&b.path)));
    out.truncate(limit);
    out
}
