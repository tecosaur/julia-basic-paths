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

const PureLocalFilepath = @static if Sys.iswindows()
    WindowsPath
else
    PosixPath
end

"""
    LocalFilepath (alias for FilePath{LocalFilesystem, $PureLocalFilepath, LocalFileHandle})

Filesystem path referring to a location on the local filesystem.

This type supports pure path manipulation independently of filesystem state.
"""
const LocalFilepath = FilePath{LocalFilesystem, PureLocalFilepath, LocalFileHandle}

LocalFilepath(path::PureLocalFilepath) = FilePath(LocalFilesystem(), path)
LocalFilepath(path::AbstractString) = LocalFilepath(PureLocalFilepath(path))
LocalFilepath(components::AbstractVector{<:AbstractString}) = LocalFilepath(PureLocalFilepath(components))

function Base.parse(::Type{LocalFilepath}, str::AbstractString)
    LocalFilepath(parse(PureLocalFilepath, str))
end

function Base.show(io::IO, path::LocalFilepath)
    print(io, "p\"")
    for (i, segment) in enumerate(path)
        i > (1 + isone(path.path.path.rootsep)) && print(io, '/')
        print(io, segment)
    end
    print(io, '"')
end

const LocalRelpath = RelativePath{LocalFileHandle, PureLocalFilepath}

# Helpers shared by the platform backends

function checkopen(hdl::LocalFileHandle)
    if !isopen(hdl)
        throw(ArgumentError("File handle is not open"))
    end
end

function joinname(dir::LocalFilepath, name::AbstractString)
    gdir = genericpath(dir)
    gdir.data == pseudoself(PureLocalFilepath) &&
        return LocalFilepath(PureLocalFilepath(GenericPlainPath{PureLocalFilepath}(String(name), 0, 0)))
    dlen, nlen = ncodeunits(gdir.data), ncodeunits(name)
    sep = dlen + (codeunit(gdir.data, dlen) != separatorbyte(PureLocalFilepath))
    out = Base._string_n(sep + nlen)
    GC.@preserve out gdir name begin
        unsafe_copyto!(pointer(out), pointer(gdir.data), dlen)
        unsafe_store!(pointer(out, sep), separatorbyte(PureLocalFilepath))
        unsafe_copyto!(pointer(out, sep + 1), pointer(name), nlen)
    end
    LocalFilepath(PureLocalFilepath(GenericPlainPath{PureLocalFilepath}(out, gdir.rootsep, if sep > gdir.rootsep sep else 0 end)))
end

# Platform-specific implementations of the AbstractFilesystem interface
@static if Sys.iswindows()
    include("windows.jl")
else
    include("posix.jl")
end

# Generic methods of the AbstractFilesystem interface
