use std::hint::black_box;
use std::io::{Read, Write};
use std::time::{Duration, Instant};

use vfs::{AltrootFS, MemoryFS, OverlayFS, PhysicalFS, VfsFileType, VfsPath};

// The least time one call of `f` takes, in nanoseconds, over batches timed for about a third of a second
fn measure(mut f: impl FnMut()) -> f64 {
    f();
    let mut batch = 1u64;
    loop {
        let start = Instant::now();
        for _ in 0..batch {
            f();
        }
        if start.elapsed() > Duration::from_micros(200) {
            break;
        }
        batch *= 2;
    }
    let mut best = f64::INFINITY;
    let deadline = Instant::now() + Duration::from_millis(300);
    while Instant::now() < deadline {
        let start = Instant::now();
        for _ in 0..batch {
            f();
        }
        best = best.min(start.elapsed().as_nanos() as f64 / batch as f64);
    }
    best
}

fn write(path: &VfsPath, data: &[u8]) {
    path.create_file().unwrap().write_all(data).unwrap();
}

fn populate(root: &VfsPath) {
    let data = [0u8; 1024];
    root.join("a/b/c").unwrap().create_dir_all().unwrap();
    write(&root.join("a/b/c/file").unwrap(), &data);
    root.join("wide").unwrap().create_dir_all().unwrap();
    for i in 0..200 {
        write(&root.join(format!("wide/file{i}")).unwrap(), &data[..16]);
    }
    for d in 0..10 {
        root.join(format!("tree/dir{d}")).unwrap().create_dir_all().unwrap();
        for i in 0..100 {
            write(&root.join(format!("tree/dir{d}/file{i}")).unwrap(), &data[..64]);
        }
    }
}

fn suite(label: &str, root: &VfsPath) {
    let data = [0u8; 1024];
    let file = root.join("a/b/c/file").unwrap();
    let missing = root.join("a/b/c/missing").unwrap();
    let wide = root.join("wide").unwrap();
    let tree = root.join("tree").unwrap();
    let out = root.join("a/b/c/out").unwrap();
    let new = root.join("a/b/c/new").unwrap();
    let report = |name: &str, time: f64| println!("{label}\t{name}\t{time:.1}");
    report("stat a file", measure(|| {
        black_box(file.metadata().unwrap().len);
    }));
    report("stat a missing file", measure(|| {
        assert!(missing.metadata().is_err());
    }));
    report("read a 1 KiB file", measure(|| {
        let mut read = Vec::new();
        file.open_file().unwrap().read_to_end(&mut read).unwrap();
        black_box(read.len());
    }));
    report("list 200 names, sorted", measure(|| {
        let mut names: Vec<String> = wide.read_dir().unwrap().map(|entry| entry.filename()).collect();
        names.sort();
        black_box(names.len());
    }));
    report("walk 1000 files, sum sizes", measure(|| {
        let mut total = 0;
        for entry in tree.walk_dir().unwrap() {
            let metadata = entry.unwrap().metadata().unwrap();
            if metadata.file_type == VfsFileType::File {
                total += metadata.len;
            }
        }
        black_box(total);
    }));
    report("write a 1 KiB file", measure(|| write(&out, &data)));
    report("make and remove a directory", measure(|| {
        new.create_dir().unwrap();
        new.remove_dir().unwrap();
    }));
}

fn main() {
    let memory: VfsPath = MemoryFS::new().into();
    populate(&memory);
    suite("memory", &memory);

    let dir = std::env::temp_dir().join(format!("rustvfs{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let local: VfsPath = PhysicalFS::new(&dir).into();
    populate(&local);
    suite("local", &local);

    let nested = dir.join("nested");
    std::fs::create_dir(&nested).unwrap();
    let outer: VfsPath = PhysicalFS::new(&dir).into();
    let jail: VfsPath = AltrootFS::new(outer.join("nested").unwrap()).into();
    populate(&jail);
    suite("jail over local", &jail);
    std::fs::remove_dir_all(&dir).unwrap();

    let base: VfsPath = MemoryFS::new().into();
    populate(&base);
    let layer: VfsPath = MemoryFS::new().into();
    let overlay: VfsPath = OverlayFS::new(&[layer, base]).into();
    suite("copy-on-write over memory", &overlay);
}
