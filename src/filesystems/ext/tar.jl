using Base.Filesystem: S_IFDIR, S_IFREG, S_IFLNK

struct TarMember
    mode::UInt16
    size::Int64
    mtime::Float64
    offset::Int64
    link::String
end

"""
    TarArchive(io::IO) <: AbstractFilesystem

The members of the tar archive read from the seekable `io`, as they are stored:
a symbolic link is a member like any other, and is not followed. Directories
that the archive only implies, by what it holds within them, exist too.

See [`TarFilesystem`](@ref) for an archive as a filesystem to resolve paths in.
"""
struct TarArchive{I <: IO} <: AbstractFilesystem{PathHandle{TarArchive{I}, PosixPath}}
    io::I
    members::Dict{String, TarMember}
    listing::Dict{String, Vector{String}}
    lock::ReentrantLock
end

"""
    TarFilesystem(io::IO)

The tar archive read from the seekable `io` as a read-only filesystem, in which
symbolic links lead to other members of the archive.

It is a union of one member, the [`TarArchive`](@ref), which provides the
resolution. As that of a `CopyOnWriteFilesystem`, an archive is a layer of an
image: `foldl(CopyOnWriteFilesystem, map(TarArchive, layers))`.
"""
const TarFilesystem{I} = MergedFilesystem{PosixPath, Tuple{TarArchive{I}}}

TarFilesystem(io::IO) = MergedFilesystem(TarArchive(io))

Base.isreadonly(::TarArchive) = true

Base.show(io::IO, archive::TarArchive) = print(io, "TarArchive(", length(archive.members), " members)")

# Reading the archive

const BLOCK = 512
const DIRECTORY = TarMember(S_IFDIR | 0o755, 0, 0.0, 0, "")

function TarArchive(io::IO)
    members, listing, overrides = Dict{String, TarMember}(), Dict("" => String[]), Dict{String, String}()
    while true
        header = read(io, BLOCK)
        (length(header) < BLOCK || all(iszero, header)) && break
        text(range) = String(header[range][1:something(findfirst(iszero, header[range]), length(range) + 1) - 1])
        number(range) = something(tryparse(Int, strip(text(range)); base = 8), 0)
        kind, size, offset = Char(header[157]), number(125:136), position(io)
        if kind in "xgLK" # what follows describes the next member, and is not one itself
            data = String(read(io, size))
            kind == 'x' && merge!(overrides, extended(data))
            kind == 'L' && (overrides["path"] = rstrip(data, '\0'))
            kind == 'K' && (overrides["linkpath"] = rstrip(data, '\0'))
        else
            prefix = if text(258:262) == "ustar" text(346:500) else "" end
            name = memberkey(get(overrides, "path", if isempty(prefix) text(1:100) else prefix * '/' * text(1:100) end))
            link, size = get(overrides, "linkpath", text(158:257)), parse(Int, get(overrides, "size", string(size)))
            permissions, mtime = number(101:108) % UInt16, Float64(number(137:148))
            record = if kind == '5'
                TarMember(S_IFDIR | permissions, 0, mtime, 0, "")
            elseif kind == '2'
                TarMember(S_IFLNK | 0o777, ncodeunits(link), mtime, 0, link)
            elseif kind == '1'
                get(members, memberkey(link), nothing)
            elseif kind in "0\0007"
                TarMember(S_IFREG | permissions, size, mtime, offset, "")
            end
            if !isnothing(record) && !isempty(name)
                members[name] = record
                enlist!(listing, name)
                isdir(record) && get!(() -> String[], listing, name)
            end
            empty!(overrides)
        end
        seek(io, offset + cld(size, BLOCK) * BLOCK)
    end
    TarArchive(io, members, listing, ReentrantLock())
end

Base.isdir(member::TarMember) = member.mode & 0o170000 == S_IFDIR

memberkey(name::AbstractString) = String(strip(chopprefix(name, "./"), '/'))

# Records of the form `<length> <key>=<value>\n`
function extended(data::String)
    records, at = Dict{String, String}(), 1
    while at <= ncodeunits(data)
        space = findnext(' ', data, at)
        isnothing(space) && throw(ArgumentError("Malformed extended tar header: no record length at byte $at of $(repr(data))."))
        len = parse(Int, data[at:space - 1])
        key, value = split(data[space + 1:at + len - 2], '='; limit = 2)
        records[key] = value
        at += len
    end
    records
end

function enlist!(listing::Dict{String, Vector{String}}, name::String)
    while !isempty(name)
        dir, base = if '/' in name map(String, rsplit(name, '/'; limit = 2)) else ("", name) end
        siblings = get!(() -> String[], listing, dir)
        base in siblings && return
        push!(siblings, base)
        name = dir
    end
end

# Operations

function member(archive::TarArchive, path::PosixPath)
    name = memberkey(String(path))
    found = get(archive.members, name, nothing)
    isnothing(found) || return found
    haskey(archive.listing, name) || throw(SystemError(String(path), Libc.ENOENT))
    DIRECTORY
end

function Base.lstat(archive::TarArchive, path::PosixPath)
    name = memberkey(String(path))
    haskey(archive.members, name) || haskey(archive.listing, name) || return absent(String(path))
    found = member(archive, path)
    Base.Filesystem.StatStruct(String(path), UInt(0), UInt(found.offset ÷ BLOCK), UInt(found.mode), 1, UInt(0), UInt(0), UInt(0),
                               found.size, Int64(BLOCK), Int64(cld(found.size, BLOCK)), found.mtime, found.mtime, Int32(0))
end

Base.stat(archive::TarArchive, path::PosixPath) = lstat(archive, path)
Base.readlink(archive::TarArchive, path::PosixPath) = PosixPath(member(archive, path).link)

function children(archive::TarArchive, path::PosixPath)
    names = get(archive.listing, memberkey(String(path)), nothing)
    isnothing(names) && return
    [FilePath(archive, joinpath(path, PosixPath(name))) for name in names]
end

function Base.open(archive::TarArchive, path::PosixPath; kwargs...)
    found = member(archive, path)
    isdir(found) && throw(SystemError(String(path), Libc.EISDIR))
    IOBuffer(@lock archive.lock (seek(archive.io, found.offset); read(archive.io, found.size)))
end

Base.close(archive::TarArchive) = close(archive.io)
