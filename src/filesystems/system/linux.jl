const AT_FDCWD = -100
const F_DUPFD_CLOEXEC = 1030
const AT_SYMLINK_NOFOLLOW = 0x100
const AT_SYMLINK_FOLLOW = 0x400
const AT_REMOVEDIR = 0x200
const AT_EMPTY_PATH = 0x1000
const O_CREAT, O_EXCL, O_TRUNC, O_APPEND, O_CLOEXEC = 0o100, 0o200, 0o1000, 0o2000, 0o2000000
# These two have other values on ARM and PowerPC than everywhere else
@static if Sys.ARCH in (:aarch64, :arm, :armv7l, :armv6l, :powerpc64le, :ppc64le)
    const O_DIRECTORY, O_NOFOLLOW = 0o40000, 0o100000
else
    const O_DIRECTORY, O_NOFOLLOW = 0o200000, 0o400000
end
const O_LINK = O_NOFOLLOW # with `O_PATH`, opens a symbolic link itself
const O_PATH = 0x00200000

@static if Sys.ARCH === :x86_64
    const StatForm = @NamedTuple{
        dev::UInt64,
        ino::UInt64,
        nlink::UInt64,
        mode::UInt32,
        uid::UInt32,
        gid::UInt32,
        _0::UInt32,
        rdev::UInt64,
        size::Int64,
        blksize::Int64,
        blocks::Int64,
        asecs::Int64,
        ansecs::Int64,
        msecs::Int64,
        mnsecs::Int64,
        csecs::Int64,
        cnsecs::Int64,
        _1::NTuple{3, Int64}
    }
elseif Sys.ARCH in (:aarch64, :riscv64) # the kernel's generic layout
    const StatForm = @NamedTuple{
        dev::UInt64,
        ino::UInt64,
        mode::UInt32,
        nlink::UInt32,
        uid::UInt32,
        gid::UInt32,
        rdev::UInt64,
        _0::UInt64,
        size::Int64,
        blksize::Int32,
        _1::Int32,
        blocks::Int64,
        asecs::Int64,
        ansecs::Int64,
        msecs::Int64,
        mnsecs::Int64,
        csecs::Int64,
        cnsecs::Int64,
        _2::NTuple{2, UInt32}
    }
else
    error("Paths does not know the layout of `struct stat` on Linux for $(Sys.ARCH)")
end

# `struct linux_dirent64`
const DENT_RECLEN_OFFSET = 16
const DENT_TYPE_OFFSET = 18
const DENT_NAME_OFFSET = 19
const DENT_SKIPS_UNNUMBERED = false

const DirStream = RawFD

dirstream(fd::RawFD) = fd
readentries(fd::RawFD, buf::Memory{UInt8}) = @ccall gc_safe = true getdents64(fd::RawFD, buf::Ptr{UInt8}, length(buf)::Csize_t)::Cssize_t
rewind(fd::RawFD) = @ccall gc_safe = true lseek(fd::RawFD, 0::Int64, 0::Cint)::Int64
closestream(fd::RawFD) = @ccall close(fd::RawFD)::Cint

# The path by which the kernel gives what `fd` has open, for as long as that is kept from being collected
procpath(fd::Descriptor) = string("/proc/self/fd/", reinterpret(Int32, Base.unsafe_convert(RawFD, Base.cconvert(RawFD, fd))))

reopenfd(fd::LocalFileHandle, flags::Integer) = GC.@preserve fd @ccall gc_safe = true open(procpath(fd)::Cstring, (flags | O_CLOEXEC)::Cint)::RawFD
handlepath(fd::Descriptor) = GC.@preserve fd readlink(procpath(fd))
handleaccess(fd::LocalFileHandle, mode::Integer) = accessat(fd, "", mode, AT_EMPTY_PATH)
handlelink(fd::LocalFileHandle) = readlinkat(fd, "")

function kernelcopy(from::RawFD, to::RawFD, size::Integer)
    copied, total = 1, 0
    while copied > 0 && (iszero(total) || total != size)
        copied = @ccall gc_safe = true copy_file_range(from::RawFD, C_NULL::Ptr{Cvoid}, to::RawFD, C_NULL::Ptr{Cvoid},
                                        typemax(Cint)::Csize_t, 0::Cuint)::Cssize_t
        total += copied
    end
    copied >= 0
end

const SYS_OPENAT2 = 437
const RESOLVE_IN_ROOT = 0x10
const OPENAT2_AVAILABLE = Ref(true)

struct OpenHow
    flags::UInt64
    mode::UInt64
    resolve::UInt64
end

# A descriptor for what `path` leads to with `root` as its root, opened with `flags`
function rootedfd(root::LocalFileHandle, path::String, flags::Integer, mode::Integer = 0)
    how = Ref(OpenHow(flags | O_CLOEXEC, mode, RESOLVE_IN_ROOT))
    @ccall gc_safe = true syscall(SYS_OPENAT2::Clong; root::RawFD, path::Cstring, how::Ref{OpenHow}, sizeof(OpenHow)::Csize_t)::Clong
end

# The flags of a handle to what a path leads to, through a last symbolic link if `follow`
pathflags(follow::Bool) = O_PATH | if follow 0 else O_LINK end

# Whether `err` is of a kernel that will not resolve within a root, as before Linux 5.6 or in a sandbox: it is not asked again
function unrooted(err::Integer)
    err in (Libc.ENOSYS, Libc.EPERM) || return false
    OPENAT2_AVAILABLE[] = false
    true
end

function openinroot(root::LocalFileHandle, path::String, follow::Bool)
    OPENAT2_AVAILABLE[] || return
    fd = rootedfd(root, path, pathflags(follow))
    fd >= 0 && return finalizer(close, LocalFileHandle(RawFD(fd), pathflags(follow), true))
    err = Libc.errno()
    unrooted(err) || failed("open", path, err)
    nothing
end

function statinroot(root::LocalFileHandle, path::String, follow::Bool)
    OPENAT2_AVAILABLE[] || return
    fd = rootedfd(root, path, pathflags(follow))
    if fd < 0
        err = Libc.errno()
        err in (Libc.ENOENT, Libc.ENOTDIR) && return absent()
        unrooted(err) || failed("stat", path, err)
        return
    end
    statbuf = Ref{StatForm}()
    err = @ccall gc_safe = true fstat(fd::Cint, statbuf::Ref{StatForm})::Int32
    errno = Libc.errno()
    @ccall close(fd::Cint)::Cint
    err < 0 && failed("stat", path, errno)
    statinterpret(statbuf[])
end

function openioinroot(root::LocalFileHandle, path::String; lock::Bool = true, mode::Integer = 0o666, kwargs...)
    OPENAT2_AVAILABLE[] || return
    flags = openflags(; kwargs...)
    fd = rootedfd(root, path, flags, if iszero(flags & O_CREAT) 0 else mode end) # the kernel refuses a mode where nothing is made
    if fd < 0
        err = Libc.errno()
        unrooted(err) || failed("open", path, err)
        return
    end
    io = fdio(path, fd % Int32, true)
    io._dolock = lock
    io
end

const RENAME_NOREPLACE = 1

renamenew(from::LocalBase, path::String, to::LocalBase, topath::String) =
    @ccall gc_safe = true renameat2(from::RawFD, path::Cstring, to::RawFD, topath::Cstring, RENAME_NOREPLACE::Cuint)::Cint

# An `O_PATH` descriptor cannot itself be changed, but the file it leads to can be, by the path the kernel gives for it
handlechmod(fd::LocalFileHandle, mode::Integer) = GC.@preserve fd @ccall gc_safe = true chmod(procpath(fd)::Cstring, mode::Cuint)::Cint
handlechown(fd::LocalFileHandle, owner::Cuint, group::Cuint) = GC.@preserve fd @ccall gc_safe = true chown(procpath(fd)::Cstring, owner::Cuint, group::Cuint)::Cint
handleutime(fd::LocalFileHandle, times::Ref{NTuple{4, Clong}}) =
    GC.@preserve fd @ccall gc_safe = true utimensat(AT_FDCWD::Cint, procpath(fd)::Cstring, times::Ref{NTuple{4, Clong}}, 0::Cint)::Cint
