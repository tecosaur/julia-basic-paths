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

# `name` as it is written in a path literal, with an escape sequence for each character that cannot be seen
function literalname(name::AbstractString)
    out = ""
    for char in name
        out *= if isprint(char) && char != '$'
            char
        else # a `\` before a `$` is written as two, and an `f` after a character has its number written in full
            escape = if char == '$' "\\\$" else replace(chop(escape_string(string(char, 'f'))), '\\' => "\$\\") end
            something(match(r"\\*$", out)).match * escape
        end
    end
    out
end

# As a literal that gives `path`
function Base.show(io::IO, path::LocalFilepath)
    rooted = isone(genericpath(path).rootsep) # at a separator alone, which is written `/` as all are
    text = '/'^rooted * join(Iterators.map(literalname, Iterators.drop(path, rooted)), '/')
    escape = if startswith(text, ('~', '@')) '\\' elseif startswith(text, r"\\[~@]") "./" else "" end
    print(io, "p\"", Base.escape_raw_string(string(escape, text)), '"')
end

const LocalRelpath = RelativePath{LocalFileHandle, PlatformPath}

# Helpers shared by the platform backends

checkopen(hdl::LocalFileHandle) =
    isopen(hdl) || throw(ArgumentError("The file handle has been closed. Take a new one with `handle`."))

const LocalFileBase = Union{LocalFilesystem, LocalFileHandle}

# A call is given the handle itself, which so cannot be collected, and its descriptor closed, before the call returns
Base.cconvert(::Type{Base.OS_HANDLE}, hdl::LocalFileHandle) = (checkopen(hdl); hdl)
Base.unsafe_convert(::Type{Base.OS_HANDLE}, hdl::LocalFileHandle) = hdl.fd

# How the system can resolve `path` with `root` as its root, to a handle, a `stat` or an open file, if it can
openinroot(::LocalFileHandle, ::AbstractString, ::Bool) = nothing
statinroot(::LocalFileHandle, ::AbstractString, ::Bool) = nothing
openioinroot(::LocalFileHandle, ::AbstractString; kwargs...) = nothing

# Whether the system tells that `path` leads through no symbolic link, and so is where it leads
linkless(::PlainPath) = false

"""
    cwd() -> LocalFilepath

Return the working directory of the process, as an absolute path.

This is the path at the time of the call. `p"."` is the relative path that
follows the working directory as it changes.
"""
function cwd end

# Platform-specific implementations of the AbstractFilesystem interface
@static if Sys.iswindows()
    include("windows.jl")
else
    include("posix.jl")
end
include("io.jl")

# Where a handle, a path from one, and a directory entry are, for a command or a message

# The system goes on giving a path for what has been removed: that will do for a message, but leads nowhere or elsewhere
function Base.pathof(hdl::LocalFileHandle)
    at = lastpath(hdl)
    if samefile(lstat(at), stat(hdl)) at end
end

lastpath(path::LocalFilepath) = path
lastpath(path::LocalRelpath) = joinpath(lastpath(path.parent), path.path)
lastpath(entry::Entry{LocalFileHandle}) = lastpath(joinpath(entry))

Base.convert(::Type{LocalFilepath}, hdl::LocalFileHandle) = @something pathof(hdl) failed("locate", lastpath(hdl), Libc.ENOENT)
Base.convert(::Type{LocalFilepath}, path::LocalRelpath) = joinpath(convert(LocalFilepath, path.parent), path.path)
Base.convert(::Type{LocalFilepath}, entry::Entry{LocalFileHandle}) = convert(LocalFilepath, joinpath(entry))
Base.String(resource::Union{LocalFileHandle, LocalRelpath, Entry{LocalFileHandle}}) = String(convert(LocalFilepath, resource))

# The working directory

"""
    abspath(path::LocalFilepath) -> LocalFilepath

Return `path` if it is absolute, and otherwise `path` joined onto the working
directory. Symbolic links are not followed; use `realpath` for that.
"""
Base.abspath(path::LocalFilepath) = if isabsolute(path) path else joinpath(cwd(), path.path) end
Base.abspath(path::Union{LocalFileHandle, LocalRelpath, Entry{LocalFileHandle}}) = convert(LocalFilepath, path)

# The system tells where a handle is, which is where a path leads once every link has been followed
Base.realpath(hdl::LocalFileHandle) = convert(LocalFilepath, hdl)
Base.realpath(path::Union{LocalRelpath, Entry{LocalFileHandle}}) = handle(lastpath, path)
Base.realpath(path::LocalFilepath) = if linkless(path.path) path else handle(lastpath, path) end

Base.cd(dir::Path{LocalFileHandle}) = handle(cd, dir)

function Base.cd(f::Function, dir::Path{LocalFileHandle})
    handle(LocalFilepath(pseudoself(PlatformPath))) do before
        cd(dir)
        try
            f()
        finally
            cd(before)
        end
    end
end

# A relative path is made absolute, so that what is listed can still be found once the working directory has changed
directory(fs::LocalFilesystem, path::PlatformPath) = abspath(FilePath(fs, path))
Base.print(io::IO, resource::Union{LocalFileHandle, LocalRelpath, Entry{LocalFileHandle}}) = print(io, lastpath(resource))
Base.arg_gen(resource::Path{LocalFileHandle}) = [String(resource)]
Base.cconvert(::Type{T}, resource::Path{LocalFileHandle}) where {T <: Union{Cstring, Cwstring}} = Base.cconvert(T, String(resource))

for f in (:redir_out, :redir_err, :redir_out_append, :redir_err_append)
    @eval Base.$f(command::Base.AbstractCmd, file::Path{LocalFileHandle}) = Base.$f(command, String(file))
end
Base.redir_out(file::Path{LocalFileHandle}, command::Base.AbstractCmd) = Base.redir_out(String(file), command)
Base.pipeline(command::Base.AbstractCmd, file::Path{LocalFileHandle}) = pipeline(command, String(file))
Base.pipeline(file::Path{LocalFileHandle}, command::Base.AbstractCmd) = pipeline(String(file), command)

# Code and libraries, by their full path: Base looks for a relative name beside the file being run, or in a list of directories
full(file::Path{LocalFileHandle}) = String(abspath(file))

(into::Base.IncludeInto)(file::Path{LocalFileHandle}) = into(full(file))
(into::Base.IncludeInto)(mapexpr::Function, file::Path{LocalFileHandle}) = into(mapexpr, full(file))
Base.include(mod::Module, file::Path{LocalFileHandle}) = Base.include(mod, full(file))
Base.include(mapexpr::Function, mod::Module, file::Path{LocalFileHandle}) = Base.include(mapexpr, mod, full(file))
Base.include_dependency(file::Path{LocalFileHandle}; options...) = include_dependency(full(file); options...)
Base.evalfile(file::Path{LocalFileHandle}, args::Vector = String[]) = evalfile(full(file), args)
Libc.Libdl.dlopen(file::Path{LocalFileHandle}, flags::Integer...; options...) = Libc.Libdl.dlopen(full(file), flags...; options...)

Base.diskstat(path::Path{LocalFileHandle}) = diskstat(String(path))

# Temporary files

Base.tempname(parent::Path{LocalFileHandle}; options...) = LocalFilepath(tempname(String(parent); options...))
Base.mktempdir(parent::Path{LocalFileHandle}; options...) = LocalFilepath(mktempdir(String(parent); options...))
Base.mktempdir(f::Function, parent::Path{LocalFileHandle}; options...) = mktempdir(f ∘ LocalFilepath, String(parent); options...)
Base.mktemp(f::Function, parent::Path{LocalFileHandle}) = mktemp((file, io) -> f(LocalFilepath(file), io), String(parent))
function Base.mktemp(parent::Path{LocalFileHandle}; options...)
    file, io = mktemp(String(parent); options...)
    LocalFilepath(file), io
end
