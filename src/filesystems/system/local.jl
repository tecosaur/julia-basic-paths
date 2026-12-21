typegroup
    """
        LocalFilesystem <: AbstractFilesystem{LocalFileHandle}

    The filesystem of the operating system that Julia is running on. Path
    literals without a flag, `p"..."`, are paths in it.
    """
    struct LocalFilesystem <: AbstractFilesystem{LocalFileHandle} end

    """
        LocalFileHandle <: AbstractFileHandle{LocalFilesystem}

    A handle to a file or directory of the local filesystem: an open file
    descriptor, or a `HANDLE` on Windows. It is closed by `close`, or when it is
    garbage collected.
    """
    mutable struct LocalFileHandle <: AbstractFileHandle{LocalFilesystem, LocalFileHandle}
        const fd::Base.OS_HANDLE
        const flags::UInt32
        open::Bool
    end
end

Base.isopen(h::LocalFileHandle) = h.open

filesystem(::LocalFileHandle) = LocalFilesystem()

const PlatformPath = @static if Sys.iswindows()
    WindowsPath
else
    PosixPath
end

pathtype(::Type{LocalFilesystem}) = PlatformPath

"""
    LocalFilepath (alias for FilePath{LocalFilesystem, $PlatformPath, LocalFileHandle})

A path in the local filesystem, which is what a path literal without a flag
gives: `p"/usr/lib"`.
"""
const LocalFilepath = FilePath{LocalFilesystem, PlatformPath, LocalFileHandle}

LocalFilepath(path::PlatformPath) = FilePath(LocalFilesystem(), path)
LocalFilepath(path::AbstractString) = LocalFilepath(PlatformPath(path))
LocalFilepath(components::AbstractVector{<:AbstractString}) = LocalFilepath(PlatformPath(components))

Base.parse(::Type{LocalFilepath}, text::AbstractString) = LocalFilepath(parse(PlatformPath, text))

function Base.show(io::IO, path::LocalFilepath)
    print(io, "p\"")
    for (i, segment) in enumerate(path)
        i > (1 + isone(genericpath(path).rootsep)) && print(io, '/')
        print(io, segment)
    end
    print(io, '"')
end

const LocalRelpath = RelativePath{LocalFileHandle, PlatformPath}

# Helpers shared by the platform backends

checkopen(hdl::LocalFileHandle) =
    isopen(hdl) || throw(ArgumentError("The file handle has been closed. Take a new one with `handle`."))

function joinname(dir::LocalFilepath, name::AbstractString)
    gdir = genericpath(dir)
    gdir.data == pseudoself(PlatformPath) &&
        return LocalFilepath(PlatformPath(GenericPlainPath{PlatformPath}(String(name), 0, 0)))
    dlen, nlen = ncodeunits(gdir.data), ncodeunits(name)
    sep = dlen + (codeunit(gdir.data, dlen) != separatorbyte(PlatformPath))
    out = Base._string_n(sep + nlen)
    GC.@preserve out gdir name begin
        unsafe_copyto!(pointer(out), pointer(gdir.data), dlen)
        unsafe_store!(pointer(out, sep), separatorbyte(PlatformPath))
        unsafe_copyto!(pointer(out, sep + 1), pointer(name), nlen)
    end
    LocalFilepath(PlatformPath(GenericPlainPath{PlatformPath}(out, gdir.rootsep, if sep > gdir.rootsep sep else 0 end)))
end

joinname(dir::LocalRelpath, name::AbstractString) = RelativePath(dir.parent, joinname(LocalFilepath(dir.path), name).path)

# How the system can resolve `path` with `root` as its root, to a handle or to a `stat`, if it can
openinroot(::LocalFileHandle, ::AbstractString, ::Bool) = nothing
statinroot(::LocalFileHandle, ::AbstractString, ::Bool) = nothing

# Platform-specific implementations of the AbstractFilesystem interface
@static if Sys.iswindows()
    include("windows.jl")
else
    include("posix.jl")
end

# Where a handle, a path from one, and a directory entry are, for a command or a message

const LocalResource = Union{LocalFileHandle, LocalRelpath, DirEntry}

Base.convert(::Type{LocalFilepath}, path::LocalRelpath) = joinpath(convert(LocalFilepath, path.parent), path.path)
Base.String(resource::LocalResource) = String(convert(LocalFilepath, resource))
Base.print(io::IO, resource::LocalResource) = print(io, String(resource))
Base.arg_gen(resource::LocalResource) = [String(resource)]
