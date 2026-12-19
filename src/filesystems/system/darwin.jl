# FIXME: Written from the macOS headers, and never run.
# A handle is opened for reading, as there is no `O_PATH`: one cannot be taken of an unreadable file.
Sys.ARCH === :x86_64 &&
    error("Paths has no local filesystem backend for Intel macOS, where libc exports these calls under `\$INODE64` names")

const AT_FDCWD = -2
const AT_SYMLINK_NOFOLLOW = 0x0020
const AT_REMOVEDIR = 0x0080
const O_PATH = JL_O_RDONLY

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

# There is no call to read raw entries, so each is copied from libc's `DIR` as it is read
const DirStream = Ptr{Cvoid}

function dirstream(fd::RawFD)
    dir = @ccall fdopendir(fd::RawFD)::Ptr{Cvoid}
    dir == C_NULL && throw(SystemError("fdopendir"))
    dir
end

function readentries(dir::Ptr{Cvoid}, buf::Memory{UInt8})
    Libc.errno(0)
    entry = @ccall readdir(dir::Ptr{Cvoid})::Ptr{UInt8}
    entry == C_NULL && return if iszero(Libc.errno()) 0 else -1 end
    reclen = unsafe_load(Ptr{UInt16}(entry + DENT_RECLEN_OFFSET))
    unsafe_copyto!(pointer(buf), entry, reclen)
    Int(reclen)
end

rewind(dir::Ptr{Cvoid}) = (@ccall rewinddir(dir::Ptr{Cvoid})::Cvoid; 0)
closestream(dir::Ptr{Cvoid}) = @ccall closedir(dir::Ptr{Cvoid})::Cint

const F_GETPATH = 50
const MAXPATHLEN = 1024

function handlepath(fd::RawFD)
    path = Vector{UInt8}(undef, MAXPATHLEN)
    (@ccall fcntl(fd::RawFD, F_GETPATH::Cint; path::Ptr{UInt8})::Cint) < 0 && throw(SystemError("fcntl"))
    GC.@preserve path unsafe_string(pointer(path))
end

reopenfd(fd::RawFD, flags::Integer) = @ccall open(handlepath(fd)::Cstring, flags::Cint)::RawFD
handleaccess(fd::RawFD, mode::Integer) = accessat(RawFD(AT_FDCWD), handlepath(fd), mode, 0)

const COPYFILE_DATA = 0x00000008

kernelcopy(from::RawFD, to::RawFD) =
    iszero(@ccall fcopyfile(from::RawFD, to::RawFD, C_NULL::Ptr{Cvoid}, COPYFILE_DATA::UInt32)::Cint)

const RENAME_EXCL = 0x00000004

renamenew(from::RawFD, path::String, to::RawFD, topath::String) =
    @ccall renameatx_np(from::RawFD, path::Cstring, to::RawFD, topath::Cstring, RENAME_EXCL::Cuint)::Cint

handlechmod(fd::RawFD, mode::Integer) = @ccall fchmod(fd::RawFD, mode::Cuint)::Cint
handlechown(fd::RawFD, owner::Cuint, group::Cuint) = @ccall fchown(fd::RawFD, owner::Cuint, group::Cuint)::Cint
handleutime(fd::RawFD, times::Ref{NTuple{4, Clong}}) = @ccall futimens(fd::RawFD, times::Ref{NTuple{4, Clong}})::Cint
