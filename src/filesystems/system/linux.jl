const AT_FDCWD = -100
const AT_SYMLINK_NOFOLLOW = 0x100
const AT_REMOVEDIR = 0x200
const AT_EMPTY_PATH = 0x1000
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

const DirStream = RawFD

dirstream(fd::RawFD) = fd
readentries(fd::RawFD, buf::Memory{UInt8}) = @ccall getdents64(fd::RawFD, buf::Ptr{UInt8}, length(buf)::Csize_t)::Cssize_t
rewind(fd::RawFD) = @ccall lseek(fd::RawFD, 0::Int64, 0::Cint)::Int64
closestream(fd::RawFD) = @ccall close(fd::RawFD)::Cint

procpath(fd::RawFD) = string("/proc/self/fd/", reinterpret(Int32, fd))

reopenfd(fd::RawFD, flags::Integer) = @ccall open(procpath(fd)::Cstring, flags::Cint)::RawFD
handlepath(fd::RawFD) = readlink(procpath(fd))
handleaccess(fd::RawFD, mode::Integer) = accessat(fd, "", mode, AT_EMPTY_PATH)

function kernelcopy(from::RawFD, to::RawFD)
    copied = 1
    while copied > 0
        copied = @ccall copy_file_range(from::RawFD, C_NULL::Ptr{Cvoid}, to::RawFD, C_NULL::Ptr{Cvoid},
                                        typemax(Cint)::Csize_t, 0::Cuint)::Cssize_t
    end
    iszero(copied)
end
