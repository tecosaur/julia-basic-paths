# For macOS on Apple Silicon; run on macOS 26.
# A handle is opened for reading, as there is no `O_PATH`: one cannot be taken of an unreadable file.
Sys.ARCH === :x86_64 &&
    error("Paths has no local filesystem backend for Intel macOS, where libc exports these calls under `\$INODE64` names")

const AT_FDCWD = -2
const AT_SYMLINK_NOFOLLOW = 0x0020
const AT_REMOVEDIR = 0x0080
const F_DUPFD_CLOEXEC = 67
const O_APPEND, O_NOFOLLOW, O_CREAT, O_TRUNC, O_EXCL = 0x0008, 0x0100, 0x0200, 0x0400, 0x0800
const O_DIRECTORY, O_CLOEXEC = 0x00100000, 0x01000000
const O_PATH = O_RDONLY
const O_LINK = 0x00200000 # `O_SYMLINK`: `O_NOFOLLOW` would refuse a symbolic link, where this opens it

const StatForm = @NamedTuple{
    dev::UInt32,
    mode::UInt16,
    nlink::UInt16,
    ino::UInt64,
    uid::UInt32,
    gid::UInt32,
    rdev::UInt32,
    asecs::Int64,
    ansecs::Int64,
    msecs::Int64,
    mnsecs::Int64,
    csecs::Int64,
    cnsecs::Int64,
    bsecs::Int64,
    bnsecs::Int64,
    size::Int64,
    blocks::Int64,
    blksize::Int32,
    flags::UInt32,
    gen::UInt32,
    _0::Int32,
    _1::NTuple{2, Int64}
}

# `struct dirent`
const DENT_RECLEN_OFFSET = 16
const DENT_TYPE_OFFSET = 20
const DENT_NAME_OFFSET = 21
const DENT_SKIPS_UNNUMBERED = false

# There is no call to read raw entries, so each is copied from libc's `DIR` as it is read
fstat(fd, form::Ref{StatForm}) = @ccall gc_safe = true fstat(fd::RawFD, form::Ref{StatForm})::Cint
fstatat(base::LocalFileBase, name, form::Ref{StatForm}, flags::Integer) =
    @ccall gc_safe = true fstatat(base::RawFD, name::Ptr{UInt8}, form::Ref{StatForm}, flags::Cint)::Cint

const DirStream = Ptr{Cvoid}

function dirstream(fd::RawFD)
    dir = @ccall gc_safe = true fdopendir(fd::RawFD)::Ptr{Cvoid}
    dir == C_NULL && failed("list", "")
    dir
end

function readentries(dir::Ptr{Cvoid}, buf::Memory{UInt8})
    Libc.errno(0)
    entry = @ccall gc_safe = true readdir(dir::Ptr{Cvoid})::Ptr{UInt8}
    entry == C_NULL && return if iszero(Libc.errno()) 0 else -1 end
    reclen = unsafe_load(Ptr{UInt16}(entry + DENT_RECLEN_OFFSET))
    unsafe_copyto!(pointer(buf), entry, reclen)
    Int(reclen)
end

rewind(dir::Ptr{Cvoid}) = (@ccall gc_safe = true rewinddir(dir::Ptr{Cvoid})::Cvoid; 0)
closestream(dir::Ptr{Cvoid}) = @ccall closedir(dir::Ptr{Cvoid})::Cint

const F_GETPATH = 50
const MAXPATHLEN = 1024

function handlepath(fd::LocalFileHandle)
    path = Vector{UInt8}(undef, MAXPATHLEN)
    if (@ccall gc_safe = true fcntl(fd::RawFD, F_GETPATH::Cint; path::Ptr{UInt8})::Cint) < 0
        Libc.errno() == Libc.ENOENT || failed("locate", "")
        return ""
    end
    GC.@preserve path unsafe_string(pointer(path))
end

# There is no way to open again what a descriptor refers to but by its path, where something else may now be.
# What is opened is so checked to be the same file, and failing that the descriptor itself is read, whose position
# is shared between all who read it.
function reopenfd(fd::LocalFileHandle, flags::Integer)
    held = fdstat(fd)
    islink(held) && return (Libc.errno(Libc.ELOOP); RawFD(-1))
    newfd = @ccall gc_safe = true open(handlepath(fd)::Cstring, (flags | O_NOFOLLOW | O_CLOEXEC)::Cint)::RawFD
    if reinterpret(Int32, newfd) >= 0
        samefile(held, fdstat(newfd)) && return newfd
        @ccall close(newfd::RawFD)::Cint
    end
    flags == O_RDONLY || return (Libc.errno(ESTALE); RawFD(-1))
    dupfd(fd)
end

function handlelink(fd::LocalFileHandle)
    target = Vector{UInt8}(undef, MAXPATHLEN)
    n = @ccall gc_safe = true freadlink(fd::RawFD, target::Ptr{UInt8}, length(target)::Csize_t)::Cssize_t
    n < 0 && failed("readlink", "")
    String(resize!(target, n))
end
handleaccess(fd::LocalFileHandle, mode::Integer) = accessat(LocalFilesystem(), handlepath(fd), mode, 0)

const COPYFILE_DATA = 0x00000008

kernelcopy(from::RawFD, to::RawFD, ::Integer) =
    iszero(@ccall gc_safe = true fcopyfile(from::RawFD, to::RawFD, C_NULL::Ptr{Cvoid}, COPYFILE_DATA::UInt32)::Cint)

const RENAME_EXCL = 0x00000004

renamenew(from::LocalFileBase, path::String, to::LocalFileBase, topath::String) =
    @ccall gc_safe = true renameatx_np(from::RawFD, path::Cstring, to::RawFD, topath::Cstring, RENAME_EXCL::Cuint)::Cint

handlechmod(fd::LocalFileHandle, mode::Integer) = @ccall gc_safe = true fchmod(fd::RawFD, mode::Cuint)::Cint
handlechown(fd::LocalFileHandle, owner::Cuint, group::Cuint) = @ccall gc_safe = true fchown(fd::RawFD, owner::Cuint, group::Cuint)::Cint
handleutime(fd::LocalFileHandle, times::Ref{NTuple{4, Clong}}) = @ccall gc_safe = true futimens(fd::RawFD, times::Ref{NTuple{4, Clong}})::Cint
