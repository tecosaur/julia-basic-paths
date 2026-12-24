# For FreeBSD 13 and later on 64-bit systems; run on FreeBSD 14.5 (amd64).
const AT_FDCWD = -100
const F_DUPFD_CLOEXEC = 17
const AT_SYMLINK_NOFOLLOW = 0x0200
const AT_REMOVEDIR = 0x0800
const AT_EMPTY_PATH = 0x4000
const O_APPEND, O_NOFOLLOW, O_CREAT, O_TRUNC, O_EXCL = 0x0008, 0x0100, 0x0200, 0x0400, 0x0800
const O_DIRECTORY, O_CLOEXEC = 0x00020000, 0x00100000
const O_LINK = O_NOFOLLOW # with `O_PATH`, opens a symbolic link itself
const O_PATH = 0x00400000
const O_EMPTY_PATH = 0x02000000

const StatForm = @NamedTuple{
    dev::UInt64,
    ino::UInt64,
    nlink::UInt64,
    mode::UInt16,
    _0::Int16,
    uid::UInt32,
    gid::UInt32,
    _1::Int32,
    rdev::UInt64,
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
    gen::UInt64,
    _2::NTuple{10, UInt64}
}

# `struct dirent`
const DENT_RECLEN_OFFSET = 16
const DENT_TYPE_OFFSET = 18
const DENT_NAME_OFFSET = 24
const DENT_SKIPS_UNNUMBERED = true # an entry with no inode number is an unused slot, which libc's `readdir` hides too

fstat(fd, form::Ref{StatForm}) = @ccall gc_safe = true fstat(fd::RawFD, form::Ref{StatForm})::Cint
fstatat(base::LocalFileBase, name, form::Ref{StatForm}, flags::Integer) =
    @ccall gc_safe = true fstatat(base::RawFD, name::Ptr{UInt8}, form::Ref{StatForm}, flags::Cint)::Cint

const DirStream = RawFD

dirstream(fd::RawFD) = fd
readentries(fd::RawFD, buf::Memory{UInt8}) =
    @ccall gc_safe = true getdirentries(fd::RawFD, buf::Ptr{UInt8}, length(buf)::Csize_t, C_NULL::Ptr{Int64})::Cssize_t
rewind(fd::RawFD) = @ccall gc_safe = true lseek(fd::RawFD, 0::Int64, 0::Cint)::Int64
closestream(fd::RawFD) = @ccall close(fd::RawFD)::Cint

# Asked to open a symbolic link itself, FreeBSD answers EMLINK where the others answer ELOOP
function reopenfd(fd::LocalFileHandle, flags::Integer)
    newfd = @ccall gc_safe = true openat(fd::RawFD, ""::Cstring, (flags | O_EMPTY_PATH | O_CLOEXEC)::Cint; 0::Cint)::RawFD
    reinterpret(Int32, newfd) < 0 && Libc.errno() == Libc.EMLINK && Libc.errno(Libc.ELOOP)
    newfd
end
handleaccess(fd::LocalFileHandle, mode::Integer) = accessat(fd, "", mode, AT_EMPTY_PATH)
handlelink(fd::LocalFileHandle) = readlinkat(fd, "")

# `struct kinfo_file`, whose last field is the path
const F_KINFO = 22
const KINFO_FILE_SIZE = 1392
const KINFO_PATH_OFFSET = 368

function handlepath(fd::LocalFileHandle)
    info = zeros(UInt8, KINFO_FILE_SIZE)
    GC.@preserve info begin
        unsafe_store!(Ptr{Cint}(pointer(info)), KINFO_FILE_SIZE) # `kf_structsize`, which the caller must set
        (@ccall gc_safe = true fcntl(fd::RawFD, F_KINFO::Cint; info::Ptr{UInt8})::Cint) < 0 && failed("locate", "")
        unsafe_string(pointer(info, KINFO_PATH_OFFSET + 1))
    end
end

function kernelcopy(from::RawFD, to::RawFD, size::Integer)
    copied, total = 1, 0
    while copied > 0 && (iszero(total) || total != size)
        copied = @ccall gc_safe = true copy_file_range(from::RawFD, C_NULL::Ptr{Cvoid}, to::RawFD, C_NULL::Ptr{Cvoid},
                                        typemax(Cint)::Csize_t, 0::Cuint)::Cssize_t
        total += copied
    end
    copied >= 0
end

# There is no `renameat2`: the destination is looked for and then renamed onto, between which it can appear
function renamenew(from::LocalFileBase, path::String, to::LocalFileBase, topath::String)
    iszero(@ccall gc_safe = true faccessat(to::RawFD, topath::Cstring, 0::Cint, AT_SYMLINK_NOFOLLOW::Cint)::Cint) && return (Libc.errno(Libc.EEXIST); Cint(-1))
    @ccall gc_safe = true renameat(from::RawFD, path::Cstring, to::RawFD, topath::Cstring)::Cint
end

handlechmod(fd::LocalFileHandle, mode::Integer) = @ccall gc_safe = true fchmodat(fd::RawFD, ""::Cstring, mode::Cuint, AT_EMPTY_PATH::Cint)::Cint
handlechown(fd::LocalFileHandle, owner::Cuint, group::Cuint) =
    @ccall gc_safe = true fchownat(fd::RawFD, ""::Cstring, owner::Cuint, group::Cuint, AT_EMPTY_PATH::Cint)::Cint
handleutime(fd::LocalFileHandle, times::Ref{NTuple{4, Clong}}) =
    @ccall gc_safe = true utimensat(fd::RawFD, ""::Cstring, times::Ref{NTuple{4, Clong}}, AT_EMPTY_PATH::Cint)::Cint
