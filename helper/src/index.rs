//! An index: the files below a folder, held in memory, kept current by a watch, and matched against
//! what somebody types (protocol 4).
//!
//! `open` starts one thread per index. It watches first and lists second, so a change during the
//! listing is not missed; afterwards it reads only the folders again whose listing changed. A match
//! runs on several threads and is given up as soon as a newer one is asked for.
//!
//! The paths are relative to the root and `/`-separated: that is what a picker shows, so it is what is
//! matched. The matcher is `nucleo-matcher`: every word fuzzy, all of them needed, smart case per word,
//! no accents folded.

use std::cmp::{Ordering as Order, Reverse};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Instant;

use ignore::WalkState;
use nucleo_matcher::pattern::{AtomKind, CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Config, Matcher, Utf32Str, Utf32String};

use crate::{paths, walk, watch};

/// How many rows go into one message.
const BATCH: usize = 100;
/// More changed folders than this in one report: the whole tree is read again, which is cheaper.
const MANY: usize = 64;
/// So many paths are matched between two looks at whether a newer match was asked for.
const LOOK: usize = 512;
/// Fewer paths than this per thread do not pay for the thread.
const PART: usize = 2048;
/// More threads than this were not measured to help, and the editor needs some of the machine too.
const THREADS: usize = 8;
/// `latest` when no match is wanted.
const NONE: u64 = u64::MAX;

/// What an index says; every answer goes with the generation of its request.
#[derive(Debug, PartialEq)]
pub enum Answer {
    /// The files are read and can be matched.
    Opened(State, f64),
    /// The files changed, or the watch ended: rows shown until now may be old.
    Changed(State),
    /// Rows of a match, best first; more may follow.
    Rows(Vec<Row>),
    /// The match is complete.
    Matched { hits: usize, files: usize, ms: f64 },
}

#[derive(Clone, Debug, PartialEq)]
pub struct State {
    pub files: usize,
    /// Why the index is not kept current (no watch); `None` while it is.
    pub stale: Option<String>,
}

#[derive(Debug, PartialEq)]
pub struct Row {
    pub path: String,
    pub score: u32,
    /// The bytes of `path` (from 0) at which the matched characters start; only when asked for.
    pub positions: Option<Vec<usize>>,
}

/// One `match`.
pub struct Ask {
    pub query: String,
    pub limit: usize,
    pub positions: bool,
}

enum Message {
    Match(u64, Ask),
    Watch(watch::Report),
    Close,
}

/// An open index; dropping it closes it.
pub struct Index {
    messages: Sender<Message>,
    /// The generation of the match that is wanted; every other one is given up.
    latest: Arc<AtomicU64>,
    closed: Arc<AtomicBool>,
}

impl Index {
    /// Match `ask`; the one asked for before sends nothing more. False when the index is not there
    /// (its root was not a folder).
    pub fn ask(&self, generation: u64, ask: Ask) -> bool {
        self.latest.store(generation, Ordering::Relaxed);
        self.messages.send(Message::Match(generation, ask)).is_ok()
    }

    /// The match of that generation is not wanted any more.
    pub fn cancel(&self, generation: u64) {
        let _ =
            self.latest
                .compare_exchange(generation, NONE, Ordering::Relaxed, Ordering::Relaxed);
    }
}

impl Drop for Index {
    fn drop(&mut self) {
        self.closed.store(true, Ordering::Relaxed);
        self.latest.store(NONE, Ordering::Relaxed);
        let _ = self.messages.send(Message::Close);
    }
}

/// Open an index of the files a listing of `root` with `options` has; `say` is called from a thread of
/// its own. `options.follow` is refused: the watch does not look behind a link.
pub fn open(
    root: &str,
    options: walk::Options,
    generation: u64,
    say: impl Fn(u64, Answer) + Send + 'static,
) -> Result<Index, String> {
    if options.follow {
        return Err("index option follow: an index does not follow links".into());
    }
    if !Path::new(root).is_dir() {
        return Err(format!("not a folder: {root}"));
    }
    walk::builder(root, &options)?;
    let (messages, queue) = mpsc::channel();
    let latest = Arc::new(AtomicU64::new(NONE));
    let closed = Arc::new(AtomicBool::new(false));
    let index = Index {
        messages: messages.clone(),
        latest: Arc::clone(&latest),
        closed: Arc::clone(&closed),
    };
    let root = root.to_owned();
    thread::spawn(move || {
        let watch = watch::start_with(&root, options.clone(), move |report| {
            let _ = messages.send(Message::Watch(report));
        });
        Worker {
            listing: Listing::new(&root, options, closed),
            finder: Finder::new(),
            latest,
            stale: None,
            generation,
            say: &say,
        }
        .run(&queue);
        drop(watch);
    });
    Ok(index)
}

struct Worker<'a> {
    listing: Listing,
    finder: Finder,
    latest: Arc<AtomicU64>,
    stale: Option<String>,
    generation: u64,
    say: &'a dyn Fn(u64, Answer),
}

impl Worker<'_> {
    fn run(mut self, queue: &Receiver<Message>) {
        let started = Instant::now();
        // the watch stands before the listing starts; what is asked meanwhile waits for both
        let mut early = Vec::new();
        loop {
            match queue.recv() {
                Ok(Message::Watch(watch::Report::Watching)) => break,
                Ok(Message::Watch(watch::Report::Failed(why))) => {
                    self.stale = Some(why);
                    break;
                }
                Ok(Message::Close) | Err(_) => return,
                Ok(message) => early.push(message),
            }
        }
        self.listing.read_all();
        if self.listing.closed() {
            return;
        }
        let ms = started.elapsed().as_secs_f64() * 1000.0;
        (self.say)(self.generation, Answer::Opened(self.state(), ms));
        for message in early {
            if !self.take(message) {
                return;
            }
        }
        while let Ok(message) = queue.recv() {
            if !self.take(message) {
                return;
            }
        }
    }

    fn state(&self) -> State {
        State {
            files: self.listing.files.len(),
            stale: self.stale.clone(),
        }
    }

    /// False: the index is closed.
    fn take(&mut self, message: Message) -> bool {
        let changed = match message {
            Message::Close => return false,
            Message::Match(generation, ask) => {
                self.answer(generation, &ask);
                false
            }
            Message::Watch(watch::Report::Watching) => false,
            Message::Watch(watch::Report::Changed(dirs)) => self.listing.refresh(&dirs, false),
            Message::Watch(watch::Report::Again(dirs)) => self.listing.refresh(&dirs, true),
            Message::Watch(watch::Report::Failed(why)) => {
                let new = self.stale.is_none();
                self.stale = Some(why);
                new
            }
        };
        if self.listing.closed() {
            return false;
        }
        if changed {
            self.finder.forget();
            (self.say)(self.generation, Answer::Changed(self.state()));
        }
        true
    }

    fn answer(&mut self, generation: u64, ask: &Ask) {
        let started = Instant::now();
        let latest = Arc::clone(&self.latest);
        let over = move || latest.load(Ordering::Relaxed) != generation;
        let Some((best, hits)) = self.finder.find(&self.listing.files, ask, &over) else {
            return;
        };
        for part in best.chunks(BATCH) {
            let rows = part
                .iter()
                .map(|hit| self.finder.row(&self.listing.files, *hit, ask))
                .collect();
            if over() {
                return;
            }
            (self.say)(generation, Answer::Rows(rows));
        }
        let ms = started.elapsed().as_secs_f64() * 1000.0;
        let files = self.listing.files.len();
        (self.say)(generation, Answer::Matched { hits, files, ms });
    }
}

struct Entry {
    path: Utf32String,
    /// The folder it lies in, by its number in `Listing::dirs`.
    dir: u32,
}

/// The files below the root, and the folders they were found in.
struct Listing {
    root: PathBuf,
    /// The spellings of the root an event may use, normalized and without a trailing `/`: the one we
    /// were given, and the one without links (macOS reports `/private/var` for `/var`).
    bases: Vec<String>,
    options: walk::Options,
    closed: Arc<AtomicBool>,
    files: Vec<Entry>,
    /// Every folder that was walked into, relative to the root (which is `""`). A folder that is not
    /// here is left out by the rules, and what changes in it is nothing to us.
    dirs: BTreeMap<String, u32>,
    next: u32,
}

/// The files (by the folder they lie in) of every folder a walk went into.
type Found = HashMap<String, HashSet<String>>;

fn folder_of(path: &str) -> &str {
    path.rfind('/').map_or("", |cut| &path[..cut])
}

/// How many folders below the root a relative folder lies.
fn depth(dir: &str) -> usize {
    if dir.is_empty() {
        0
    } else {
        dir.split('/').count()
    }
}

impl Listing {
    fn new(root: &str, options: walk::Options, closed: Arc<AtomicBool>) -> Self {
        let root: PathBuf = Path::new(root).components().collect();
        let mut bases = vec![paths::norm(&root)];
        if let Ok(real) = root.canonicalize() {
            let real = paths::norm(&real);
            // `\\?\C:\x` is how Windows spells it
            bases.push(paths::norm(Path::new(
                real.strip_prefix("//?/").unwrap_or(&real),
            )));
        }
        for base in &mut bases {
            base.truncate(base.trim_end_matches('/').len());
        }
        Self {
            root,
            bases,
            options,
            closed,
            files: Vec::new(),
            dirs: BTreeMap::from([(String::new(), 0)]),
            next: 1,
        }
    }

    fn closed(&self) -> bool {
        self.closed.load(Ordering::Relaxed)
    }

    /// A normalized path, relative to the root; `None` when it does not lie there.
    fn relative<'p>(&self, path: &'p str) -> Option<&'p str> {
        self.bases.iter().find_map(|base| {
            let rest = path.strip_prefix(base.as_str())?;
            if rest.is_empty() {
                Some(rest)
            } else {
                rest.strip_prefix('/')
            }
        })
    }

    fn read_all(&mut self) {
        let mut now = HashMap::new();
        let mut gone = HashSet::new();
        self.read_below("", &mut now, &mut gone);
        self.put(now, &gone);
    }

    /// Read `dirs` again (normalized paths), with everything below them when `deep`. True when the
    /// files are others now.
    fn refresh(&mut self, dirs: &[String], deep: bool) -> bool {
        let known: BTreeSet<String> = dirs
            .iter()
            .filter_map(|dir| self.relative(dir))
            .filter(|dir| self.dirs.contains_key(*dir))
            .map(str::to_owned)
            .collect();
        // a build in an ignored folder: `put` would look at every file for nothing
        if known.is_empty() {
            return false;
        }
        let mut now = HashMap::new();
        let mut gone = HashSet::new();
        if known.len() > MANY || known.contains("") && deep {
            self.read_below("", &mut now, &mut gone);
            return self.put(now, &gone);
        }
        for dir in known {
            // the folder above it was read before (it sorts first) and does not have it any more
            if !self.dirs.contains_key(&dir) {
                continue;
            }
            if deep {
                self.read_below(&dir, &mut now, &mut gone);
            } else {
                self.read_one(&dir, &mut now, &mut gone);
            }
        }
        self.put(now, &gone)
    }

    /// Walk `start` and everything below it. `now` gets the files of every folder found, `gone` the
    /// folders that are not there any more.
    fn read_below(
        &mut self,
        start: &str,
        now: &mut HashMap<u32, HashSet<String>>,
        gone: &mut HashSet<u32>,
    ) {
        let found = self.walk(start);
        if self.closed() {
            return;
        }
        let old: Vec<String> = self
            .below(start)
            .filter(|dir| !found.contains_key(*dir))
            .cloned()
            .collect();
        for dir in old {
            self.lose(&dir, now, gone);
        }
        self.add(found, now);
    }

    /// Read the folder `dir` alone; a folder in it that is new is walked, one that is gone is lost with
    /// everything below it.
    fn read_one(
        &mut self,
        dir: &str,
        now: &mut HashMap<u32, HashSet<String>>,
        gone: &mut HashSet<u32>,
    ) {
        let Some((files, folders)) = self.list(dir) else {
            // the folder itself is gone
            let old: Vec<String> = self.below(dir).cloned().collect();
            for dir in old {
                self.lose(&dir, now, gone);
            }
            return;
        };
        let level = depth(dir) + 1;
        let old: Vec<String> = self
            .below(dir)
            .filter(|below| depth(below) == level && !folders.contains(*below))
            .cloned()
            .collect();
        for folder in old {
            let old: Vec<String> = self.below(&folder).cloned().collect();
            for dir in old {
                self.lose(&dir, now, gone);
            }
        }
        self.add(Found::from([(dir.to_owned(), files)]), now);
        for folder in folders {
            if !self.dirs.contains_key(&folder) {
                let found = self.walk(&folder);
                self.add(found, now);
            }
        }
    }

    /// `dir` and the folders below it.
    fn below(&self, dir: &str) -> impl Iterator<Item = &String> {
        let inside = if dir.is_empty() {
            String::new()
        } else {
            format!("{dir}/")
        };
        // not the neighbours that sort between them: `a`, `a-b`, `a/c`
        let first = self.dirs.get_key_value(dir).map(|(dir, _)| dir);
        first.into_iter().chain(
            self.dirs
                .range(inside.clone()..)
                .map(|(dir, _)| dir)
                .take_while(move |dir| dir.starts_with(&inside))
                .filter(|dir| !dir.is_empty()),
        )
    }

    fn lose(
        &mut self,
        dir: &str,
        now: &mut HashMap<u32, HashSet<String>>,
        gone: &mut HashSet<u32>,
    ) {
        if dir.is_empty() {
            // the root stays known, so that it is read again when it comes back
            now.insert(0, HashSet::new());
        } else if let Some(id) = self.dirs.remove(dir) {
            now.remove(&id);
            gone.insert(id);
        }
    }

    fn add(&mut self, found: Found, now: &mut HashMap<u32, HashSet<String>>) {
        for (dir, files) in found {
            let id = *self.dirs.entry(dir).or_insert_with(|| {
                self.next += 1;
                self.next - 1
            });
            now.insert(id, files);
        }
    }

    /// Take over what was read: `now` holds all files of the folders in it.
    fn put(&mut self, mut now: HashMap<u32, HashSet<String>>, gone: &HashSet<u32>) -> bool {
        let before = self.files.len();
        self.files.retain(|entry| {
            !gone.contains(&entry.dir)
                && now
                    .get_mut(&entry.dir)
                    .is_none_or(|files| files.remove(&entry.path.to_string()))
        });
        let kept = self.files.len();
        // what is left in `now` was not there before
        for (dir, files) in now {
            self.files.extend(files.into_iter().map(|path| Entry {
                path: Utf32String::from(path),
                dir,
            }));
        }
        kept != before || self.files.len() != kept
    }

    fn absolute(&self, dir: &str) -> PathBuf {
        if dir.is_empty() {
            self.root.clone()
        } else {
            self.root.join(dir)
        }
    }

    /// Is a folder that many levels down walked into?
    fn entered(&self, dir: &str) -> bool {
        self.options
            .max_depth
            .is_none_or(|deepest| depth(dir) < deepest)
    }

    /// The files and the folders of `start` and everything below it, on several threads. Empty when
    /// `start` is not there.
    fn walk(&self, start: &str) -> Found {
        struct Mine<'a> {
            files: Vec<String>,
            dirs: Vec<String>,
            all: &'a Mutex<(Vec<String>, Vec<String>)>,
        }
        impl Drop for Mine<'_> {
            fn drop(&mut self) {
                let mut all = self
                    .all
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                all.0.append(&mut self.files);
                all.1.append(&mut self.dirs);
            }
        }
        let start = self.absolute(start);
        let Ok(builder) = walk::builder_below(&self.root, &start, &self.options) else {
            return Found::new();
        };
        let all = Mutex::new((Vec::new(), Vec::new()));
        builder.build_parallel().run(|| {
            let mut mine = Mine {
                files: Vec::new(),
                dirs: Vec::new(),
                all: &all,
            };
            Box::new(move |entry| {
                if self.closed() {
                    return WalkState::Quit;
                }
                let Ok(entry) = entry else {
                    return WalkState::Continue;
                };
                let path = paths::norm(entry.path());
                let Some(path) = self.relative(&path) else {
                    return WalkState::Continue;
                };
                // a root that is a link to a folder is a folder here
                let folder = path.is_empty() && entry.path().is_dir();
                match walk::listed(&entry) {
                    _ if folder => mine.dirs.push(path.to_owned()),
                    Some(walk::Listed::File) => mine.files.push(path.to_owned()),
                    Some(walk::Listed::Folder) if self.entered(path) => {
                        mine.dirs.push(path.to_owned());
                    }
                    _ => {}
                }
                WalkState::Continue
            })
        });
        let (files, dirs) = all
            .into_inner()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut found: Found = dirs.into_iter().map(|dir| (dir, HashSet::new())).collect();
        for file in files {
            // `start` may be a file by now: then its folder is not one of ours
            if let Some(files) = found.get_mut(folder_of(&file)) {
                files.insert(file);
            }
        }
        found
    }

    /// The files of the folder `dir`, and the folders in it that are walked into; `None` when it is not
    /// a folder (any more).
    fn list(&self, dir: &str) -> Option<(HashSet<String>, HashSet<String>)> {
        let start = self.absolute(dir);
        if !start.is_dir() {
            return None;
        }
        let mut builder = walk::builder_below(&self.root, &start, &self.options).ok()?;
        builder.max_depth(Some(1));
        let mut files = HashSet::new();
        let mut folders = HashSet::new();
        for entry in builder.build().flatten() {
            let path = paths::norm(entry.path());
            let Some(path) = self.relative(&path) else {
                continue;
            };
            if entry.depth() == 0 {
                continue;
            }
            match walk::listed(&entry) {
                Some(walk::Listed::File) => {
                    files.insert(path.to_owned());
                }
                Some(walk::Listed::Folder) if self.entered(path) => {
                    folders.insert(path.to_owned());
                }
                _ => {}
            }
        }
        Some((files, folders))
    }
}

#[derive(Clone, Copy)]
struct Hit {
    score: u32,
    length: u32,
    index: u32,
}

/// Best first: score, then the shorter path, then the alphabet (the files have no order of their own).
fn better(files: &[Entry], a: &Hit, b: &Hit) -> Order {
    (Reverse(a.score), a.length)
        .cmp(&(Reverse(b.score), b.length))
        .then_with(|| by_name(files, a, b))
}

fn by_name(files: &[Entry], a: &Hit, b: &Hit) -> Order {
    let (a, b) = (&files[a.index as usize].path, &files[b.index as usize].path);
    match (a.slice(..), b.slice(..)) {
        (Utf32Str::Ascii(a), Utf32Str::Ascii(b)) => a.cmp(b),
        // (its own order puts every ASCII text before every other one)
        (a, b) => a.chars().cmp(b.chars()),
    }
}

/// Does `new` only narrow `old`, so that its hits are among the ones of `old`? A longer query does,
/// but for a backslash: it makes the space after it part of a word.
fn narrows(old: &str, new: &str) -> bool {
    !old.trim().is_empty() && new.starts_with(old) && !new.contains('\\')
}

struct Finder {
    pattern: Pattern,
    matchers: Vec<Matcher>,
    /// The last complete query and all its hits, by index into the files.
    last: Option<(String, Vec<u32>)>,
}

impl Finder {
    fn new() -> Self {
        let threads = thread::available_parallelism().map_or(1, usize::from);
        Self {
            pattern: Pattern::default(),
            matchers: (0..threads.clamp(1, THREADS))
                .map(|_| Matcher::new(Config::DEFAULT.match_paths()))
                .collect(),
            last: None,
        }
    }

    /// The files changed: the numbers of the last hits mean others now.
    fn forget(&mut self) {
        self.last = None;
    }

    /// The best `ask.limit` hits, best first, and how many there are; `None` when `over` said that
    /// nobody wants them any more.
    fn find(
        &mut self,
        files: &[Entry],
        ask: &Ask,
        over: &(dyn Fn() -> bool + Sync),
    ) -> Option<(Vec<Hit>, usize)> {
        if over() {
            return None;
        }
        self.pattern = Pattern::new(
            &ask.query,
            CaseMatching::Smart,
            Normalization::Never,
            AtomKind::Fuzzy,
        );
        let last = self
            .last
            .take_if(|(old, _)| narrows(old, &ask.query))
            .map(|(_, hits)| hits);
        let count = last.as_ref().map_or(files.len(), Vec::len);
        let part = count.div_ceil(self.matchers.len()).max(PART);
        let pattern = &self.pattern;
        let last = last.as_deref();
        let gave_up = AtomicBool::new(false);
        let search = |from: usize, matcher: &mut Matcher| {
            let mut hits = Vec::new();
            for at in from..(from + part).min(count) {
                if at % LOOK == 0 && over() {
                    gave_up.store(true, Ordering::Relaxed);
                    break;
                }
                let index = last.map_or(at, |last| last[at] as usize);
                let path = &files[index].path;
                if let Some(score) = pattern.score(path.slice(..), matcher) {
                    hits.push(Hit {
                        score,
                        length: path.len() as u32,
                        index: index as u32,
                    });
                }
            }
            hits
        };
        let mut hits: Vec<Hit> = if count <= part {
            search(0, &mut self.matchers[0])
        } else {
            let search = &search;
            thread::scope(|scope| {
                let running: Vec<_> = (0..count)
                    .step_by(part)
                    .zip(&mut self.matchers)
                    .map(|(from, matcher)| scope.spawn(move || search(from, matcher)))
                    .collect();
                running
                    .into_iter()
                    .flat_map(|thread| thread.join().unwrap_or_default())
                    .collect()
            })
        };
        if gave_up.load(Ordering::Relaxed) {
            return None;
        }
        let all = hits.len();
        self.last = Some((
            ask.query.clone(),
            hits.iter().map(|hit| hit.index).collect(),
        ));
        // without a query every file is a hit: then by name
        let order: &dyn Fn(&Hit, &Hit) -> Order = if self.pattern.atoms.is_empty() {
            &|a, b| by_name(files, a, b)
        } else {
            &|a, b| better(files, a, b)
        };
        if hits.len() > ask.limit {
            hits.select_nth_unstable_by(ask.limit, order);
            hits.truncate(ask.limit);
        }
        hits.sort_unstable_by(order);
        Some((hits, all))
    }

    /// The row of a hit of the last `find`.
    fn row(&mut self, files: &[Entry], hit: Hit, ask: &Ask) -> Row {
        let text = &files[hit.index as usize].path;
        let path = text.to_string();
        let positions = ask.positions.then(|| {
            let mut found = Vec::new();
            self.pattern
                .indices(text.slice(..), &mut self.matchers[0], &mut found);
            found.sort_unstable();
            found.dedup();
            if path.is_ascii() {
                return found.into_iter().map(|at| at as usize).collect();
            }
            let starts: Vec<usize> = path.char_indices().map(|(byte, _)| byte).collect();
            found
                .into_iter()
                .filter_map(|at| starts.get(at as usize).copied())
                .collect()
        });
        Row {
            path,
            score: hit.score,
            positions,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::mpsc::RecvTimeoutError;
    use std::time::Duration;

    const LONG: Duration = Duration::from_secs(20);

    fn fixture(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("ft_helper_index_{name}_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join(".git")).unwrap();
        fs::create_dir_all(dir.join("lua/view")).unwrap();
        fs::create_dir_all(dir.join("ignored/deep")).unwrap();
        fs::write(dir.join(".gitignore"), "ignored/\n").unwrap();
        for file in [
            "README.md",
            "lua/init.lua",
            "lua/view/init.lua",
            "ignored/deep/init.lua",
            ".git/HEAD",
        ] {
            fs::write(dir.join(file), "x").unwrap();
        }
        dir
    }

    struct Open {
        dir: PathBuf,
        index: Option<Index>,
        answers: Receiver<(u64, Answer)>,
        generation: u64,
    }

    impl Drop for Open {
        fn drop(&mut self) {
            self.index = None;
            let _ = fs::remove_dir_all(&self.dir);
        }
    }

    impl Open {
        fn new(dir: PathBuf, options: walk::Options) -> Self {
            let (send, answers) = mpsc::channel();
            let index = open(dir.to_str().unwrap(), options, 1, move |gen, answer| {
                let _ = send.send((gen, answer));
            })
            .unwrap();
            let open = Self {
                dir,
                index: Some(index),
                answers,
                generation: 1,
            };
            let (generation, answer) = open.answers.recv_timeout(LONG).unwrap();
            assert_eq!(generation, 1);
            assert!(
                matches!(&answer, Answer::Opened(state, _) if state.stale.is_none()),
                "{answer:?}"
            );
            open
        }

        fn ask(&mut self, query: &str, limit: usize) -> (Vec<Row>, usize) {
            self.generation += 1;
            let wanted = self.generation;
            let ask = Ask {
                query: query.into(),
                limit,
                positions: true,
            };
            assert!(self.index.as_ref().unwrap().ask(wanted, ask));
            let mut all = Vec::new();
            loop {
                match self.answers.recv_timeout(LONG).unwrap() {
                    (generation, Answer::Rows(rows)) if generation == wanted => all.extend(rows),
                    (generation, Answer::Matched { hits, .. }) if generation == wanted => {
                        return (all, hits)
                    }
                    (1, Answer::Changed(_)) => {}
                    other => panic!("{other:?}"),
                }
            }
        }

        fn names(&mut self, query: &str) -> Vec<String> {
            let mut names: Vec<String> = self
                .ask(query, 1000)
                .0
                .into_iter()
                .map(|row| row.path)
                .collect();
            names.sort();
            names
        }

        /// Ask for everything until it is `want`.
        fn becomes(&mut self, want: &[&str]) {
            let until = Instant::now() + LONG;
            loop {
                let names = self.names("");
                if names == want {
                    return;
                }
                assert!(Instant::now() < until, "still {names:?}, want {want:?}");
                thread::sleep(Duration::from_millis(50));
            }
        }
    }

    const ALL: [&str; 4] = [
        ".gitignore",
        "README.md",
        "lua/init.lua",
        "lua/view/init.lua",
    ];

    #[test]
    fn an_index_has_what_the_listing_has() {
        let mut open = Open::new(fixture("list"), walk::Options::default());
        open.becomes(&ALL);
    }

    #[test]
    fn a_match_gives_the_best_rows_first_with_their_places() {
        let mut open = Open::new(fixture("match"), walk::Options::default());
        let (rows, hits) = open.ask("init", 1);
        assert_eq!(hits, 2, "hits are counted past the limit");
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].path, "lua/init.lua");
        assert_eq!(rows[0].positions, Some(vec![4, 5, 6, 7]));
        // all words, in any order; smart case
        assert_eq!(open.names("init view"), ["lua/view/init.lua"]);
        assert_eq!(open.names("readme"), ["README.md"]);
        assert_eq!(open.names("Readme"), Vec::<String>::new());
        // typed on, and taken back: the hits of the longer query are not the ones of the shorter
        assert_eq!(open.names("lua/v").len(), 1);
        assert_eq!(open.names("lua/vi").len(), 1);
        assert_eq!(open.names("lua").len(), 2);
    }

    #[test]
    fn without_a_query_the_rows_come_by_name() {
        let mut open = Open::new(fixture("empty"), walk::Options::default());
        let (rows, hits) = open.ask("", 3);
        let names: Vec<&str> = rows.iter().map(|row| row.path.as_str()).collect();
        assert_eq!((names, hits), (ALL[..3].to_vec(), 4));
    }

    #[test]
    fn a_position_is_a_byte_and_the_path_comes_back_as_it_was() {
        let dir = fixture("utf8");
        // an `a` with a combining dot below: two characters, three bytes
        let name = "\u{fc}ber_a\u{323}x.txt";
        fs::write(dir.join(name), "x").unwrap();
        let mut open = Open::new(dir, walk::Options::default());
        let (rows, _) = open.ask("berx", 5);
        assert_eq!(rows[0].path, name);
        let at = rows[0].positions.clone().unwrap();
        let matched: String = at
            .iter()
            .map(|&at| name[at..].chars().next().unwrap())
            .collect();
        assert_eq!(matched, "berx");
    }

    #[test]
    fn it_follows_what_comes_goes_and_moves() {
        let mut open = Open::new(fixture("watch"), walk::Options::default());
        let dir = open.dir.clone();
        fs::write(dir.join("lua/new.lua"), "x").unwrap();
        fs::remove_file(dir.join("README.md")).unwrap();
        open.becomes(&[
            ".gitignore",
            "lua/init.lua",
            "lua/new.lua",
            "lua/view/init.lua",
        ]);
        // a folder with something in it, two levels at once
        fs::create_dir_all(dir.join("a/b")).unwrap();
        fs::write(dir.join("a/b/c.txt"), "x").unwrap();
        open.becomes(&[
            ".gitignore",
            "a/b/c.txt",
            "lua/init.lua",
            "lua/new.lua",
            "lua/view/init.lua",
        ]);
        // a whole folder moves: below its new name everything, below the old one nothing
        fs::rename(dir.join("lua"), dir.join("src")).unwrap();
        open.becomes(&[
            ".gitignore",
            "a/b/c.txt",
            "src/init.lua",
            "src/new.lua",
            "src/view/init.lua",
        ]);
        fs::remove_dir_all(dir.join("src")).unwrap();
        open.becomes(&[".gitignore", "a/b/c.txt"]);
    }

    #[test]
    fn a_folder_that_takes_the_name_of_another_brings_its_files() {
        let dir = fixture("swap");
        for file in ["one/sub/a.txt", "two/sub/b.txt"] {
            fs::create_dir_all(dir.join(file).parent().unwrap()).unwrap();
            fs::write(dir.join(file), "x").unwrap();
        }
        let mut open = Open::new(dir.clone(), walk::Options::default());
        assert_eq!(open.names("sub").len(), 2);
        // within one report: the folder above has the same names before and after
        fs::rename(dir.join("one"), dir.join("three")).unwrap();
        fs::rename(dir.join("two"), dir.join("one")).unwrap();
        fs::rename(dir.join("three"), dir.join("two")).unwrap();
        let mut want = ALL.to_vec();
        want.extend(["one/sub/b.txt", "two/sub/a.txt"]);
        want.sort();
        open.becomes(&want);
    }

    #[test]
    fn a_changed_ignore_file_counts() {
        let mut open = Open::new(fixture("rules"), walk::Options::default());
        fs::write(open.dir.join(".gitignore"), "view/\n").unwrap();
        open.becomes(&[
            ".gitignore",
            "README.md",
            "ignored/deep/init.lua",
            "lua/init.lua",
        ]);
        // and the folder that is no longer ignored is followed
        fs::write(open.dir.join("ignored/deep/two.lua"), "x").unwrap();
        open.becomes(&[
            ".gitignore",
            "README.md",
            "ignored/deep/init.lua",
            "ignored/deep/two.lua",
            "lua/init.lua",
        ]);
    }

    #[test]
    fn nothing_is_said_about_an_ignored_folder() {
        let open = Open::new(fixture("quiet"), walk::Options::default());
        fs::write(open.dir.join("ignored/deep/more.lua"), "x").unwrap();
        assert_eq!(
            open.answers.recv_timeout(Duration::from_millis(1500)),
            Err(RecvTimeoutError::Timeout)
        );
        // while a file in a folder of the index is said once
        fs::write(open.dir.join("lua/more.lua"), "x").unwrap();
        let (generation, answer) = open.answers.recv_timeout(LONG).unwrap();
        assert_eq!(generation, 1);
        assert_eq!(
            answer,
            Answer::Changed(State {
                files: 5,
                stale: None
            })
        );
    }

    #[test]
    fn the_options_of_the_listing_count_in_the_watch_too() {
        let options = walk::Options {
            ignore: walk::Ignore::Nothing,
            exclude: vec!["/lua/view".into(), "*.md".into()],
            max_depth: Some(2),
            ..walk::Options::default()
        };
        let mut open = Open::new(fixture("options"), options);
        let dir = open.dir.clone();
        open.becomes(&[".gitignore", "lua/init.lua"]);
        // an ignored folder is one of the index here; below the deepest level nothing is
        fs::write(dir.join("ignored/x.txt"), "x").unwrap();
        fs::write(dir.join("ignored/deep/y.txt"), "x").unwrap();
        fs::write(dir.join("lua/view/z.txt"), "x").unwrap();
        fs::write(dir.join("ignored/n.md"), "x").unwrap();
        open.becomes(&[".gitignore", "ignored/x.txt", "lua/init.lua"]);
        // the globs count from the root, not from the folder that is read again
        fs::create_dir_all(dir.join("ignored/lua")).unwrap();
        fs::write(dir.join("ignored/w.txt"), "x").unwrap();
        open.becomes(&[
            ".gitignore",
            "ignored/w.txt",
            "ignored/x.txt",
            "lua/init.lua",
        ]);
    }

    #[test]
    fn a_folder_beside_one_with_a_longer_name_goes_alone() {
        let dir = fixture("names");
        for file in ["a/x", "a/b/x", "a-b/x", "a.b/x"] {
            fs::create_dir_all(dir.join(file).parent().unwrap()).unwrap();
            fs::write(dir.join(file), "x").unwrap();
        }
        let closed = Arc::new(AtomicBool::new(false));
        let mut listing = Listing::new(dir.to_str().unwrap(), walk::Options::default(), closed);
        listing.read_all();
        assert_eq!(listing.below("a").collect::<Vec<_>>(), ["a", "a/b"]);
        fs::remove_dir_all(dir.join("a")).unwrap();
        let base = paths::norm(&dir);
        assert!(listing.refresh(std::slice::from_ref(&base), false));
        assert!(!listing.refresh(&[base], false), "read again: the same");
        let mut left: Vec<String> = listing.files.iter().map(|f| f.path.to_string()).collect();
        left.sort();
        assert_eq!(left[1..3], ["README.md", "a-b/x"]);
        assert_eq!(left.len(), 6);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn many_changed_folders_are_read_at_once_and_right() {
        let dir = fixture("many");
        let closed = Arc::new(AtomicBool::new(false));
        let mut listing = Listing::new(dir.to_str().unwrap(), walk::Options::default(), closed);
        for i in 0..=MANY {
            fs::create_dir_all(dir.join(format!("d{i}"))).unwrap();
        }
        listing.read_all();
        let base = paths::norm(&dir);
        let dirs: Vec<String> = (0..=MANY).map(|i| format!("{base}/d{i}")).collect();
        for d in &dirs {
            fs::write(format!("{d}/f"), "x").unwrap();
        }
        assert!(listing.refresh(&dirs, false));
        assert_eq!(listing.files.len(), 4 + MANY + 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_match_somebody_took_back_sends_nothing() {
        let files: Vec<Entry> = (0..20_000)
            .map(|i| Entry {
                path: Utf32String::from(format!("dir/file{i}.txt")),
                dir: 0,
            })
            .collect();
        let ask = Ask {
            query: "file".into(),
            limit: 10,
            positions: false,
        };
        let mut finder = Finder::new();
        // asked for once at the start, then taken back
        let looks = AtomicU64::new(0);
        let over = || looks.fetch_add(1, Ordering::Relaxed) > 3;
        assert!(finder.find(&files, &ask, &over).is_none());
        // what was half done is not what the next one narrows
        let ask = Ask {
            query: "file1".into(),
            ..ask
        };
        let (best, hits) = finder.find(&files, &ask, &|| false).unwrap();
        assert_eq!((best.len(), hits), (10, 13_439));
    }

    #[test]
    fn a_backslash_does_not_narrow() {
        assert!(narrows("ab", "abc") && narrows("ab", "ab c"));
        assert!(!narrows("", "a") && !narrows("  ", "  a"));
        assert!(!narrows("a\\", "a\\ b") && !narrows("abc", "ab"));
    }

    #[test]
    fn what_cannot_be_opened_says_so() {
        let quiet = |_, _| {};
        let gone = open("/no/such/folder", walk::Options::default(), 1, quiet);
        assert!(gone.is_err_and(|why| why.contains("/no/such/folder")));
        let dir = std::env::temp_dir();
        let dir = dir.to_str().unwrap();
        let follow = walk::Options {
            follow: true,
            ..walk::Options::default()
        };
        assert!(open(dir, follow, 1, quiet).is_err());
        let glob = walk::Options {
            exclude: vec!["a[".into()],
            ..walk::Options::default()
        };
        assert!(open(dir, glob, 1, quiet).is_err());
    }
}
