typegroup
    """
        LocalFilesystem <: AbstractFilesystem{LocalFileHandle}

    Filesystem representing the host operating system's local filesystem.

    `LocalFilesystem` provides access to files and directories managed by the
    underlying OS, using native path resolution and handle semantics.

    Handles produced by this filesystem typically wrap operating system file
    descriptors or equivalent native resources.
    """
    struct LocalFilesystem <: AbstractFilesystem{LocalFileHandle} end

    """
        LocalFileHandle <: AbstractFileHandle{LocalFilesystem}

    Handle to a resource on the local filesystem.

    A `LocalFileHandle` represents an authoritative reference to a local filesystem
    object, typically backed by an operating system file descriptor. Operations on
    this handle interact directly with the underlying OS resource.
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

Filesystem path referring to a location on the local filesystem.

This type supports pure path manipulation independently of filesystem state.
"""
const LocalFilepath = FilePath{LocalFilesystem, PlatformPath, LocalFileHandle}

LocalFilepath(path::PlatformPath) = FilePath(LocalFilesystem(), path)
LocalFilepath(path::AbstractString) = LocalFilepath(PlatformPath(path))
LocalFilepath(components::AbstractVector{<:AbstractString}) = LocalFilepath(PlatformPath(components))

function Base.parse(::Type{LocalFilepath}, str::AbstractString)
    LocalFilepath(parse(PlatformPath, str))
end

function Base.show(io::IO, path::LocalFilepath)
    print(io, "p\"")
    for (i, segment) in enumerate(path)
        i > (1 + isone(path.path.path.rootsep)) && print(io, '/')
        print(io, segment)
    end
    print(io, '"')
end

const LocalRelpath = RelativePath{LocalFileHandle, PlatformPath}

# Helpers shared by the platform backends

function checkopen(hdl::LocalFileHandle)
    if !isopen(hdl)
        throw(ArgumentError("File handle is not open"))
    end
end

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

# How the system can resolve `path` with `root` as its root, if it can
openinroot(::LocalFileHandle, ::AbstractString) = nothing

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

# Generic methods of the AbstractFilesystem interface
