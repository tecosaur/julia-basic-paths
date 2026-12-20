//! An in-memory filesystem served by `fuser`, to set beside the one served by Paths:
//! `fuser-memfs <mountpoint>`.
//!
//! It answers one request at a time and has the kernel cache nothing, as the Paths mount does, and holds
//! what files contain as the filesystem that Paths mounts does: in blocks, of which those that a file gives
//! up are kept for ones that grow.

use std::collections::{BTreeMap, HashMap};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, SystemTime};

use fuser::{
    Config, Errno, FileAttr, FileHandle, FileType, Filesystem, FopenFlags, Generation, INodeNo,
    KernelConfig, LockOwner, MountOption, OpenFlags, RenameFlags, ReplyAttr, ReplyCreate,
    ReplyData, ReplyDirectory, ReplyEmpty, ReplyEntry, ReplyOpen, ReplyWrite, Request, TimeOrNow,
    WriteFlags,
};

const UNCACHED: Duration = Duration::ZERO;
const MAX_WRITE: u32 = 128 * 1024;
const BLOCK: usize = 256 * 1024;
const SPARE: usize = 256;

/// The bytes of a file, held `BLOCK` at a time but for the last of them, so that a file grows without what it
/// already holds being moved.
#[derive(Default)]
struct Blocks(Vec<Vec<u8>>);

impl Blocks {
    fn len(&self) -> usize {
        self.0.last().map_or(0, |last| (self.0.len() - 1) * BLOCK + last.len())
    }

    /// Hold `size` bytes, of which any beyond what was held are yet to be given a value. A block after the first
    /// has room for all that a block may hold: such go to `spare` when given up, and are taken from it.
    fn reblock(&mut self, size: usize, spare: &mut Vec<Vec<u8>>) {
        let count = size.div_ceil(BLOCK);
        while self.0.len() > count {
            let block = self.0.pop().unwrap();
            if !self.0.is_empty() && spare.len() < SPARE {
                spare.push(block);
            }
        }
        for index in self.0.len().max(1)..=count {
            let wanted = BLOCK.min(size - (index - 1) * BLOCK);
            if index > self.0.len() {
                let block = if index == 1 { Vec::new() } else { spare.pop().unwrap_or_else(|| Vec::with_capacity(BLOCK)) };
                self.0.push(block);
            }
            let block = &mut self.0[index - 1];
            block.reserve(wanted.saturating_sub(block.len()));
            // What a block grows by is written over or zeroed before it is read
            unsafe { block.set_len(wanted) };
        }
    }

    /// Hold `size` bytes, with zeros for any beyond what was held.
    fn resize(&mut self, size: usize, spare: &mut Vec<Vec<u8>>) {
        let held = self.len();
        self.reblock(size, spare);
        self.each_run(held, size.saturating_sub(held), |run, _| run.fill(0));
    }

    /// Call `f` with each run of the `n` bytes from `start` that a block holds, and how many come before it.
    fn each_run(&mut self, start: usize, n: usize, mut f: impl FnMut(&mut [u8], usize)) {
        let mut done = 0;
        while done < n {
            let (index, within) = ((start + done) / BLOCK, (start + done) % BLOCK);
            let count = (n - done).min(BLOCK - within);
            f(&mut self.0[index][within..within + count], done);
            done += count;
        }
    }
}

enum Content {
    File(Blocks),
    Directory(BTreeMap<OsString, u64>),
    Link(Vec<u8>),
}

struct Node {
    attr: FileAttr,
    content: Content,
}

struct Tree {
    nodes: HashMap<u64, Node>,
    spare: Vec<Vec<u8>>,
    next: u64,
}

impl Tree {
    fn add(&mut self, kind: FileType, perm: u16, content: Content) -> FileAttr {
        let ino = self.next;
        self.next += 1;
        let now = SystemTime::now();
        let size = match &content {
            Content::File(blocks) => blocks.len() as u64,
            Content::Link(target) => target.len() as u64,
            Content::Directory(_) => 0,
        };
        let attr = FileAttr {
            ino: INodeNo(ino),
            size,
            blocks: size.div_ceil(512),
            atime: now,
            mtime: now,
            ctime: now,
            crtime: now,
            kind,
            perm,
            nlink: 1,
            uid: unsafe { libc::getuid() },
            gid: unsafe { libc::getgid() },
            rdev: 0,
            blksize: 4096,
            flags: 0,
        };
        self.nodes.insert(ino, Node { attr, content });
        attr
    }

    fn children(&mut self, dir: INodeNo) -> Result<&mut BTreeMap<OsString, u64>, Errno> {
        match self.nodes.get_mut(&dir.0).map(|node| &mut node.content) {
            Some(Content::Directory(children)) => Ok(children),
            Some(_) => Err(Errno::ENOTDIR),
            None => Err(Errno::ENOENT),
        }
    }

    fn child(&mut self, dir: INodeNo, name: &OsStr) -> Result<u64, Errno> {
        self.children(dir)?.get(name).copied().ok_or(Errno::ENOENT)
    }

    fn enter(&mut self, dir: INodeNo, name: &OsStr, kind: FileType, perm: u16, content: Content) -> Result<FileAttr, Errno> {
        if self.children(dir)?.contains_key(name) {
            return Err(Errno::EEXIST);
        }
        let attr = self.add(kind, perm, content);
        self.children(dir)?.insert(name.to_owned(), attr.ino.0);
        Ok(attr)
    }

    fn remove(&mut self, dir: INodeNo, name: &OsStr, directory: bool) -> Result<(), Errno> {
        let ino = self.child(dir, name)?;
        match &self.nodes[&ino].content {
            Content::Directory(_) if !directory => return Err(Errno::EISDIR),
            Content::Directory(children) if !children.is_empty() => return Err(Errno::ENOTEMPTY),
            Content::Directory(_) => {}
            _ if directory => return Err(Errno::ENOTDIR),
            _ => {}
        }
        self.children(dir)?.remove(name);
        self.forget(ino);
        Ok(())
    }

    fn forget(&mut self, ino: u64) {
        if let Some(Node { content: Content::File(mut blocks), .. }) = self.nodes.remove(&ino) {
            blocks.reblock(0, &mut self.spare);
        }
    }
}

struct MemFs {
    tree: Mutex<Tree>,
}

impl MemFs {
    fn new() -> Self {
        let mut tree = Tree { nodes: HashMap::new(), spare: Vec::new(), next: INodeNo::ROOT.0 };
        tree.add(FileType::Directory, 0o755, Content::Directory(BTreeMap::new()));
        MemFs { tree: Mutex::new(tree) }
    }
}

fn entered(result: Result<FileAttr, Errno>, reply: ReplyEntry) {
    match result {
        Ok(attr) => reply.entry(&UNCACHED, &attr, Generation(0)),
        Err(errno) => reply.error(errno),
    }
}

fn finished(result: Result<(), Errno>, reply: ReplyEmpty) {
    match result {
        Ok(()) => reply.ok(),
        Err(errno) => reply.error(errno),
    }
}

impl Filesystem for MemFs {
    fn init(&mut self, _req: &Request, config: &mut KernelConfig) -> std::io::Result<()> {
        let _ = config.set_max_write(MAX_WRITE);
        Ok(())
    }

    fn lookup(&self, _req: &Request, parent: INodeNo, name: &OsStr, reply: ReplyEntry) {
        let mut tree = self.tree.lock().unwrap();
        let found = tree.child(parent, name).map(|ino| tree.nodes[&ino].attr);
        entered(found, reply);
    }

    fn getattr(&self, _req: &Request, ino: INodeNo, _fh: Option<FileHandle>, reply: ReplyAttr) {
        match self.tree.lock().unwrap().nodes.get(&ino.0) {
            Some(node) => reply.attr(&UNCACHED, &node.attr),
            None => reply.error(Errno::ENOENT),
        }
    }

    fn setattr(
        &self,
        _req: &Request,
        ino: INodeNo,
        mode: Option<u32>,
        _uid: Option<u32>,
        _gid: Option<u32>,
        size: Option<u64>,
        _atime: Option<TimeOrNow>,
        mtime: Option<TimeOrNow>,
        _ctime: Option<SystemTime>,
        _fh: Option<FileHandle>,
        _crtime: Option<SystemTime>,
        _chgtime: Option<SystemTime>,
        _bkuptime: Option<SystemTime>,
        _flags: Option<fuser::BsdFileFlags>,
        _kill_suid_gid: bool,
        reply: ReplyAttr,
    ) {
        let mut tree = self.tree.lock().unwrap();
        let Tree { nodes, spare, .. } = &mut *tree;
        let Some(node) = nodes.get_mut(&ino.0) else {
            return reply.error(Errno::ENOENT);
        };
        if let Some(mode) = mode {
            node.attr.perm = (mode & 0o7777) as u16;
        }
        if let (Some(size), Content::File(blocks)) = (size, &mut node.content) {
            blocks.resize(size as usize, spare);
            node.attr.size = size;
            node.attr.mtime = SystemTime::now();
        }
        match mtime {
            Some(TimeOrNow::SpecificTime(time)) => node.attr.mtime = time,
            Some(TimeOrNow::Now) => node.attr.mtime = SystemTime::now(),
            None => {}
        }
        reply.attr(&UNCACHED, &node.attr);
    }

    fn readlink(&self, _req: &Request, ino: INodeNo, reply: ReplyData) {
        match self.tree.lock().unwrap().nodes.get(&ino.0).map(|node| &node.content) {
            Some(Content::Link(target)) => reply.data(target),
            Some(_) => reply.error(Errno::EINVAL),
            None => reply.error(Errno::ENOENT),
        }
    }

    fn mknod(
        &self,
        _req: &Request,
        parent: INodeNo,
        name: &OsStr,
        mode: u32,
        umask: u32,
        _rdev: u32,
        _owner: fuser::Owner,
        _security_contexts: &[fuser::SecurityContext<'_>],
        reply: ReplyEntry,
    ) {
        let perm = (mode & !umask & 0o7777) as u16;
        entered(self.tree.lock().unwrap().enter(parent, name, FileType::RegularFile, perm, Content::File(Blocks::default())), reply);
    }

    fn mkdir(
        &self,
        _req: &Request,
        parent: INodeNo,
        name: &OsStr,
        mode: u32,
        umask: u32,
        _owner: fuser::Owner,
        _security_contexts: &[fuser::SecurityContext<'_>],
        reply: ReplyEntry,
    ) {
        let perm = (mode & !umask & 0o7777) as u16;
        entered(self.tree.lock().unwrap().enter(parent, name, FileType::Directory, perm, Content::Directory(BTreeMap::new())), reply);
    }

    fn unlink(&self, _req: &Request, parent: INodeNo, name: &OsStr, reply: ReplyEmpty) {
        finished(self.tree.lock().unwrap().remove(parent, name, false), reply);
    }

    fn rmdir(&self, _req: &Request, parent: INodeNo, name: &OsStr, reply: ReplyEmpty) {
        finished(self.tree.lock().unwrap().remove(parent, name, true), reply);
    }

    fn symlink(
        &self,
        _req: &Request,
        parent: INodeNo,
        link_name: &OsStr,
        target: &Path,
        _owner: fuser::Owner,
        _security_contexts: &[fuser::SecurityContext<'_>],
        reply: ReplyEntry,
    ) {
        let content = Content::Link(target.as_os_str().as_bytes().to_vec());
        entered(self.tree.lock().unwrap().enter(parent, link_name, FileType::Symlink, 0o777, content), reply);
    }

    fn rename(
        &self,
        _req: &Request,
        parent: INodeNo,
        name: &OsStr,
        newparent: INodeNo,
        newname: &OsStr,
        flags: RenameFlags,
        _owner: Option<fuser::Owner>,
        reply: ReplyEmpty,
    ) {
        let mut tree = self.tree.lock().unwrap();
        let moved = (|| {
            let ino = tree.child(parent, name)?;
            if let Some(replaced) = tree.children(newparent)?.get(newname).copied() {
                if flags.contains(RenameFlags::RENAME_NOREPLACE) {
                    return Err(Errno::EEXIST);
                }
                tree.forget(replaced);
            }
            tree.children(parent)?.remove(name);
            tree.children(newparent)?.insert(newname.to_owned(), ino);
            Ok(())
        })();
        finished(moved, reply);
    }

    fn open(&self, _req: &Request, _ino: INodeNo, _flags: OpenFlags, _kill_suid_gid: bool, reply: ReplyOpen) {
        reply.opened(FileHandle(0), FopenFlags::empty());
    }

    fn read(
        &self,
        _req: &Request,
        ino: INodeNo,
        _fh: FileHandle,
        offset: u64,
        size: u32,
        _flags: OpenFlags,
        _lock_owner: Option<LockOwner>,
        reply: ReplyData,
    ) {
        match self.tree.lock().unwrap().nodes.get(&ino.0).map(|node| &node.content) {
            Some(Content::File(blocks)) => {
                let start = (offset as usize).min(blocks.len());
                let end = (start + size as usize).min(blocks.len());
                // What lies within one block is replied with from where it is, and what spans blocks is gathered first
                if start == end || end <= (start / BLOCK + 1) * BLOCK {
                    let within = start % BLOCK;
                    reply.data(blocks.0.get(start / BLOCK).map_or(&[][..], |block| &block[within..within + end - start]));
                } else {
                    let mut gathered = Vec::with_capacity(end - start);
                    let mut at = start;
                    while at < end {
                        let (index, within) = (at / BLOCK, at % BLOCK);
                        let count = (end - at).min(BLOCK - within);
                        gathered.extend_from_slice(&blocks.0[index][within..within + count]);
                        at += count;
                    }
                    reply.data(&gathered);
                }
            }
            Some(_) => reply.error(Errno::EISDIR),
            None => reply.error(Errno::ENOENT),
        }
    }

    fn write(
        &self,
        _req: &Request,
        ino: INodeNo,
        _fh: FileHandle,
        offset: u64,
        data: &[u8],
        _write_flags: WriteFlags,
        _flags: OpenFlags,
        _lock_owner: Option<LockOwner>,
        reply: ReplyWrite,
    ) {
        let mut tree = self.tree.lock().unwrap();
        let Tree { nodes, spare, .. } = &mut *tree;
        let Some(node) = nodes.get_mut(&ino.0) else {
            return reply.error(Errno::ENOENT);
        };
        let Content::File(blocks) = &mut node.content else {
            return reply.error(Errno::EISDIR);
        };
        let (start, held) = (offset as usize, blocks.len());
        if held < start + data.len() {
            blocks.reblock(start + data.len(), spare);
            blocks.each_run(held, start.saturating_sub(held), |run, _| run.fill(0));
        }
        blocks.each_run(start, data.len(), |run, before| run.copy_from_slice(&data[before..before + run.len()]));
        node.attr.size = blocks.len() as u64;
        node.attr.mtime = SystemTime::now();
        reply.written(data.len() as u32);
    }

    fn flush(&self, _req: &Request, _ino: INodeNo, _fh: FileHandle, _lock_owner: LockOwner, reply: ReplyEmpty) {
        reply.ok();
    }

    fn readdir(&self, _req: &Request, ino: INodeNo, _fh: FileHandle, offset: u64, mut reply: ReplyDirectory) {
        let mut tree = self.tree.lock().unwrap();
        let listed: Vec<(OsString, u64)> = match tree.children(ino) {
            Ok(children) => children.iter().skip(offset as usize).map(|(name, ino)| (name.clone(), *ino)).collect(),
            Err(errno) => return reply.error(errno),
        };
        for (index, (name, child)) in listed.iter().enumerate() {
            if reply.add(INodeNo(*child), offset + index as u64 + 1, tree.nodes[child].attr.kind, name) {
                break;
            }
        }
        reply.ok();
    }

    fn create(
        &self,
        _req: &Request,
        parent: INodeNo,
        name: &OsStr,
        mode: u32,
        umask: u32,
        flags: i32,
        _kill_suid_gid: bool,
        _owner: fuser::Owner,
        _security_contexts: &[fuser::SecurityContext<'_>],
        reply: ReplyCreate,
    ) {
        let mut tree = self.tree.lock().unwrap();
        let perm = (mode & !umask & 0o7777) as u16;
        let created = match tree.enter(parent, name, FileType::RegularFile, perm, Content::File(Blocks::default())) {
            Err(Errno::EEXIST) if flags & libc::O_EXCL == 0 => tree.child(parent, name).map(|ino| tree.nodes[&ino].attr),
            other => other,
        };
        match created {
            Ok(attr) => reply.created(&UNCACHED, &attr, Generation(0), FileHandle(0), FopenFlags::empty()),
            Err(errno) => reply.error(errno),
        }
    }
}

fn main() {
    let mountpoint = std::env::args_os().nth(1).expect("usage: fuser-memfs <mountpoint>");
    let mut config = Config::default();
    config.mount_options = vec![MountOption::FSName("fuser-memfs".to_owned())];
    fuser::mount(MemFs::new(), mountpoint, &config).expect("the filesystem could not be mounted");
}
