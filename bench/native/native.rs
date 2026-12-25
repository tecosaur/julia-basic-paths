// The operations as they are plainly written with Rust's standard library.
// Every function has the one signature, and uses what it needs of it.

use std::{
    ffi::{c_char, CStr, OsStr}, fs::{self, File}, hash::{DefaultHasher, Hash, Hasher}, hint::black_box,
    io::{BufRead, BufReader, BufWriter, Read, Write}, mem::ManuallyDrop,
    os::{fd::FromRawFd, unix::{ffi::OsStrExt, fs::{symlink, FileExt, PermissionsExt}}},
    path::{Component, Path, PathBuf}, sync::OnceLock,
};

macro_rules! operations {
    ($($name:ident($p:tt, $q:tt, $data:tt, $n:tt) $body:block)*) => { $(
        #[no_mangle]
        pub extern "C" fn $name(p: *const c_char, q: *const c_char, data: *mut u8, n: i64) -> i64 {
            #[allow(unused)] let ($p, $q, $data, $n) = (path(p), path(q), data, n);
            ($body) as i64
        }
    )* };
}

fn path<'a>(text: *const c_char) -> &'a Path { Path::new(OsStr::from_bytes(unsafe { CStr::from_ptr(text) }.to_bytes())) }
fn length(path: impl AsRef<Path>) -> usize { black_box(path.as_ref()).as_os_str().len() }
fn borrowed(fd: i64) -> ManuallyDrop<File> { ManuallyDrop::new(unsafe { File::from_raw_fd(fd as i32) }) }
fn slice<'a, T>(data: *mut u8, n: i64) -> &'a mut [T] { unsafe { std::slice::from_raw_parts_mut(data as *mut T, n as usize) } }

// A piece of text in Julia's memory
#[repr(C)]
struct Piece { text: *const u8, length: usize }
impl Piece { fn bytes(&self) -> &[u8] { unsafe { std::slice::from_raw_parts(self.text, self.length) } } }

// Paths as text. `data` lists the `n` to do, in the order to do them.

static NAMES: OnceLock<(Vec<String>, Vec<PathBuf>, Vec<PathBuf>)> = OnceLock::new();
fn over(data: *mut u8, n: i64, f: impl Fn(&Path) -> usize) -> usize {
    let names = &NAMES.get().unwrap().1;
    slice::<i64>(data, n).iter().map(|&i| f(&names[i as usize])).sum()
}

operations! {
    names_given(_, _, data, n) {
        // A `PathBuf` owns its text, so these are copies, made in the same order
        let texts: Vec<String> = slice::<Piece>(data, n).iter().map(|piece| String::from_utf8(piece.bytes().to_vec()).unwrap()).collect();
        let paths: Vec<PathBuf> = texts.iter().map(PathBuf::from).collect();
        let copies = paths.clone();
        NAMES.set((texts, paths, copies)).unwrap();
        n
    }
    parse(_, _, data, n) { 
        let texts = &NAMES.get().unwrap().0;
        slice::<i64>(data, n).iter().map(|&i| length(PathBuf::from(&texts[i as usize]))).sum::<usize>()
    }
    join(_, _, data, n) { over(data, n, |x| length(x.join("sub").join("file.txt"))) }
    parent(_, _, data, n) { over(data, n, |x| length(x.parent().unwrap().to_path_buf())) }
    last_name(_, _, data, n) { over(data, n, |x| black_box(x.file_name().unwrap()).len()) }
    replace_extension(_, _, data, n) { over(data, n, |x| length(x.with_extension("md"))) }
    segments(_, _, data, n) { over(data, n, |x| x.components().map(|c| if let Component::Normal(name) = c { name.len() } else { 0 }).sum()) }
    equality(_, _, data, n) { 
        let (_, names, copies) = NAMES.get().unwrap();
        slice::<i64>(data, n).iter().filter(|&&i| names[i as usize] == copies[i as usize]).count()
    }
    hashing(_, _, data, n) { over(data, n, |x| { let mut hasher = DefaultHasher::new(); x.hash(&mut hasher); black_box(hasher.finish()); 1 }) }
    starts_with(_, q, data, n) { over(data, n, |x| x.starts_with(q) as usize) }
    relative_below(_, q, data, n) { over(data, n, |x| length(x.strip_prefix(q).unwrap().to_path_buf())) }
}

// Files and directories

fn walk(dir: &Path, sizes: bool) -> u64 {
    fs::read_dir(dir).unwrap().map(|entry| {
        let entry = entry.unwrap();
        if entry.file_type().unwrap().is_dir() { walk(&entry.path(), sizes) } else if sizes { entry.metadata().unwrap().len() } else { 1 }
    }).sum()
}

operations! {
    open_close(p, _, _, _) { drop(File::open(p).unwrap()); 0 }
    stat_file(p, _, _, _) { fs::metadata(p).unwrap().len() }
    stat_missing(p, _, _, _) { p.exists() }
    stat_handle(_, _, _, n) { borrowed(n).metadata().unwrap().len() }
    read_missing(p, _, _, _) { fs::read(p).map(|bytes| bytes.len() as i64).unwrap_or(-1) }
    read_file(p, _, _, _) { black_box(fs::read(p).unwrap()).len() }
    read_text(p, _, _, _) { black_box(fs::read_to_string(p).unwrap()).len() }
    read_into(p, _, data, n) { File::open(p).unwrap().read_exact(slice(data, n)).unwrap(); n }
    write_file(p, _, data, n) { fs::write(p, slice::<u8>(data, n)).unwrap(); n }
    change_mode(p, _, _, _) { fs::set_permissions(p, fs::Permissions::from_mode(0o644)).unwrap(); 0 }
    mkdir_remove(_, q, _, _) { fs::create_dir(q).unwrap(); fs::remove_dir(q).unwrap(); 0 }
    rename_twice(p, q, _, _) { fs::rename(p, q).unwrap(); fs::rename(q, p).unwrap(); 0 }
    link_read_remove(p, q, _, _) { symlink(p, q).unwrap(); let n = length(fs::read_link(q).unwrap()); fs::remove_file(q).unwrap(); n }
    copy_remove(p, q, _, _) { let n = fs::copy(p, q).unwrap(); fs::remove_file(q).unwrap(); n }
    real_path(p, _, _, _) { length(fs::canonicalize(p).unwrap()) }
    children(p, _, _, _) { fs::read_dir(p).unwrap().map(|entry| black_box(entry.unwrap())).count() }
    list(p, _, _, _) {
        let mut names: Vec<_> = fs::read_dir(p).unwrap().map(|entry| entry.unwrap().file_name()).collect();
        names.sort_unstable();
        black_box(names).len()
    }
    walk_tree(p, _, _, _) { walk(p, false) }
    tree_size(p, _, _, _) { walk(p, true) }
    remove_tree(p, _, _, _) { fs::remove_dir_all(p).unwrap(); 0 }
    create_tree(p, _, _, _) {
        fs::create_dir(p).unwrap();
        for i in 0..20 {
            let dir = p.join(format!("d{i}"));
            fs::create_dir(&dir).unwrap();
            for j in 0..50 { File::create(dir.join(format!("f{j}"))).unwrap(); }
        }
        0
    }
    make_path(p, _, _, _) { fs::create_dir_all(p).unwrap(); 0 }
    path_present(p, _, _, _) { fs::create_dir_all(p).unwrap(); 0 }
}

// Streams, each with a buffer of 64 kB

fn reading(path: &Path) -> BufReader<File> { BufReader::with_capacity(65536, File::open(path).unwrap()) }
fn writing(path: &Path) -> BufWriter<File> { BufWriter::with_capacity(65536, File::create(path).unwrap()) }

fn lines(path: &Path, mut f: impl FnMut(&[u8]) -> i64) -> i64 {
    let (mut file, mut line, mut total) = (reading(path), Vec::new(), 0);
    while file.read_until(b'\n', &mut line).unwrap() > 0 { total += f(&line); line.clear(); }
    total
}

operations! {
    line_strings(p, _, _, _) { reading(p).lines().map(|line| black_box(line.unwrap()).len()).sum::<usize>() }
    line_lengths(p, _, _, _) { lines(p, |line| line.len() as i64 - 1) }
    count_words(p, _, _, _) {
        let (mut file, mut total, mut within) = (reading(p), 0, false);
        loop {
            let block = file.fill_buf().unwrap();
            if block.is_empty() { break total }
            for &c in block { let space = c == b' ' || c == b'\n'; total += (!space && !within) as i64; within = !space; }
            let n = block.len();
            file.consume(n);
        }
    }
    sum_column(p, _, _, _) { lines(p, |line| std::str::from_utf8(line).unwrap().trim_end().rsplit(',').next().unwrap().parse::<i64>().unwrap()) }
    sum_bytes(p, _, _, _) { reading(p).bytes().map(|byte| byte.unwrap() as i64).sum::<i64>() }
    filter_lines(p, q, _, _) {
        let mut to = writing(q);
        lines(p, |line| if std::str::from_utf8(line).unwrap().contains("ERROR") { to.write_all(line).unwrap(); 1 } else { 0 })
    }
    write_pieces(p, _, data, n) {
        let (mut file, mut total) = (writing(p), 0);
        for piece in slice::<Piece>(data, n) {
            file.write_all(piece.bytes()).unwrap();
            total += piece.length;
        }
        total
    }
    read_places(p, _, data, n) {
        let (file, mut bytes) = (File::open(p).unwrap(), [0u8; 8]);
        slice::<i64>(data, n).iter().map(|&at| { file.read_exact_at(&mut bytes, at as u64).unwrap(); bytes[0] as i64 }).sum::<i64>()
    }
}
