# System path types

"""
    PosixPath(path::AbstractString)
    PosixPath(segments::AbstractVector{<:AbstractString})

A pure path as POSIX systems write them, with `/` between its segments, whatever
the system that Julia is running on. The literal is `p"..."posix`.
"""
struct PosixPath <: PlainPath{Unbound}
    path::GenericPlainPath{PosixPath}
end

separator(::Type{PosixPath}) = '/'
genericpath(path::PosixPath) = path.path

"""
    WindowsPath(path::AbstractString)
    WindowsPath(segments::AbstractVector{<:AbstractString})

A pure path as Windows writes them, whatever the system that Julia is running
on. Its segments have `\\` between them, and may be written with `/`. The root
of an absolute path is a drive (`C:`) or a share (`\\\\server\\share`). The
literal is `p"..."win`.
"""
struct WindowsPath <: PlainPath{Unbound}
    path::GenericPlainPath{WindowsPath}
end

separator(::Type{WindowsPath}) = '\\'
genericpath(path::WindowsPath) = path.path

pseudoself(::Type{<:Union{PosixPath, WindowsPath}}) = "."
pseudoparent(::Type{<:Union{PosixPath, WindowsPath}}) = ".."

"""
    splitdrive(path::WindowsPath) -> (drive::String, rest::WindowsPath)

Split `path` into its drive (empty when it has none) and the path relative to it.
"""
function Base.splitdrive(path::WindowsPath)
    drive = windowsdrive(String(path))
    isempty(drive) && return "", path
    String(drive), WindowsPath(String(lstrip(chopprefix(String(path), drive), '\\')))
end

# Validation

"""
    validate_path(::Type{InvalidSegment{E<:PlainPath}}, ::Type{P<:PlainPath}, segment::AbstractString, multipart::Bool = true)

Validate a path or path segment (depending on `multipart`) for the system path type `P`.

Returns `nothing` when `segment` is valid, or an `InvalidSegment{E}` describing the issue.
"""
function validate_path end

"""
    validate_path(::Type{P<:PlainPath}, segment::AbstractString, multipart::Bool = true)

Validate a path or path segment (depending on `multipart`) for the system path type `P`.

Returns `segment` when it is valid, or throws an `InvalidSegment{P}` describing the issue.
"""
function validate_path(::Type{T}, segment::AbstractString, multipart::Bool = true) where {T <: PlainPath}
    err = validate_path(InvalidSegment{T}, T, segment, multipart)
    isnothing(err) || throw(err)
    segment
end

# Posix

Base.@assume_effects :foldable function validate_path(::Type{InvalidSegment{T}}, ::Type{PosixPath}, segment::AbstractString,
                                                      multipart::Bool = true) where {T <: PlainPath}
    if isempty(segment)
        InvalidSegment{T}(segment, :empty)
    elseif !multipart && (segment == "." || segment == "..")
        InvalidSegment{T}(segment, :reserved)
    elseif 0x00 in codeunits(segment)
        InvalidSegment{T}(segment, :char, '\0')
    elseif !multipart && UInt8('/') in codeunits(segment)
        InvalidSegment{T}(segment, :separator, '/')
    end
end

PosixPath(path::AbstractString) = PosixPath(String(path))

function PosixPath(components::AbstractVector{<:AbstractString})
    isempty(components) && throw(EmptyPath{PosixPath}())
    rooted = first(components) == "/"
    foreach(Iterators.dropwhile(c -> c == ".." && !rooted, Iterators.drop(components, rooted))) do component
        validate_path(PosixPath, component, false)
    end
    PosixPath(join(components, '/'))
end

Base.@assume_effects :foldable PosixPath(path::String) = PosixPath(parsepath(PosixPath, path, ncodeunits(rootprefix(PosixPath, path))))

Base.parse(::Type{PosixPath}, path::AbstractString) = PosixPath(path)

# Windows

const WINDOWS_RESERVED = ("CON", "PRN", "AUX", "NUL",
                          "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
                          "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9")
const WINDOWS_FORBIDDEN = ('<', '>', ':', '"', '|', '?', '*')

Base.@assume_effects :foldable function validate_path(::Type{InvalidSegment{T}}, ::Type{WindowsPath}, segment::AbstractString,
                                                      multipart::Bool = true) where {T <: PlainPath}
    err = validate_path(InvalidSegment{T}, PosixPath, segment, multipart) # the rules of Windows include those of POSIX
    isnothing(err) || return err
    forbidden = findfirst(in(WINDOWS_FORBIDDEN), segment)
    if segment in WINDOWS_RESERVED
        InvalidSegment{T}(segment, :reserved)
    elseif endswith(segment, '.') || endswith(segment, ' ')
        InvalidSegment{T}(segment, :suffix, last(segment))
    elseif !isnothing(forbidden)
        InvalidSegment{T}(segment, :char, segment[forbidden])
    elseif !multipart && '\\' in segment
        InvalidSegment{T}(segment, :separator, '\\')
    end
end

# Grabbed from `base/path.jl`
const WINDOWS_DRIVE_RE = r"^([\\/][\\/]\?[\\/]UNC[\\/][^\\/]+[\\/][^\\/]+|[\\/][\\/]\?[\\/][^\\/]+:|[\\/][\\/][^\\/]+[\\/][^\\/]+|[^\\/]+:|)(.*)$"sa

WindowsPath(path::AbstractString) = WindowsPath(String(path))

function WindowsPath(components::AbstractVector{<:AbstractString})
    isempty(components) && throw(EmptyPath{WindowsPath}())
    rooted = ncodeunits(windowsdrive(first(components))) == ncodeunits(first(components))
    foreach(Iterators.dropwhile(c -> c == ".." && !rooted, Iterators.drop(components, rooted))) do component
        validate_path(WindowsPath, component, false)
    end
    WindowsPath(join(components, '\\'))
end

Base.@assume_effects :foldable WindowsPath(path::String) = WindowsPath(parsepath(WindowsPath, path, ncodeunits(rootprefix(WindowsPath, path))))

windowsdrive(path::AbstractString) = something(match(WINDOWS_DRIVE_RE, path).captures[1])

"""
    rootprefix(::Type{P<:PlainPath}, path::AbstractString) -> AbstractString

The leading text of `path` that names its root as a `P`, empty when `path` is relative.
"""
rootprefix(::Type{PosixPath}, path::AbstractString) = SubString(path, 1, Int(startswith(path, '/')))
# Without a drive, a leading separator is still a root: that of whichever drive is current
function rootprefix(::Type{WindowsPath}, path::AbstractString)
    drive = windowsdrive(path)
    after = ncodeunits(drive) + 1
    endswith(drive, ':') && after <= ncodeunits(path) && codeunit(path, after) ∉ (UInt8('\\'), UInt8('/')) &&
        throw(ArgumentError("Cannot make a path of $(repr(path)), which is relative to the working directory of drive $drive. Put a separator after the drive if it is to be from its root."))
    isempty(drive) || return drive
    SubString(path, 1, Int(startswith(path, ('\\', '/'))))
end

Base.parse(::Type{WindowsPath}, path::AbstractString) = WindowsPath(path)

separators(::Type{P}) where {P <: PlainPath} = (separator(P),)
separators(::Type{WindowsPath}) = ('\\', '/')

# The names in `text` from its byte `from` on, as a `P` separates them, but for the empty and the `.`
struct Names{P <: PlainPath}
    text::String
    from::Int
end

Base.IteratorSize(::Type{<:Names}) = Base.SizeUnknown()
Base.eltype(::Type{<:Names}) = SubString{String}
Base.isempty(names::Names) = isnothing(iterate(names))

function Base.iterate(names::Names{P}, start::Int = names.from) where {P}
    (; text), seps = names, map(UInt8, separators(P))
    while start <= ncodeunits(text)
        stop = something(findnext(in(seps), codeunits(text), start), ncodeunits(text) + 1)
        name = Base.raw_substring(text, start, stop - start)
        start = stop + 1
        isempty(name) || name == pseudoself(P) || return name, start
    end
end

# The last of `names`, if there is one, and the text that comes before it
function final(names::Names)
    found = nothing
    for name in names
        found = name
    end
    isnothing(found) && return nothing, names.text
    found, names.text[1:first(only(parentindices(found))) - 1]
end

"""
    steps(::Type{P<:PlainPath}, text::String) -> (Union{P, Nothing}, Names{P})

The root that `text` starts from, if it has one, and the names after it in the
order that a filesystem walks them. Unlike the segments of a path, each `..`
is where it was written.
"""
@inline function steps(::Type{P}, text::String) where {P <: PlainPath}
    prefix = rootprefix(P, text)
    top = if isempty(prefix) nothing elseif P == PosixPath PosixPath("/") else parse(P, prefix) end # a literal is parsed once, when compiled
    top, Names{P}(text, ncodeunits(prefix) + 1)
end

# Whether `path` is seen at a glance to be as `parsepath` would leave it, as most are, and valid. It may be so where this is `false`
istidy(::Type{<:PlainPath}, ::String) = false
function istidy(::Type{PosixPath}, path::String)
    bytes, n, slash, dot = codeunits(path), ncodeunits(path), UInt8('/'), UInt8('.')
    n > 2 || return false
    @inbounds begin
        untidy = iszero(bytes[1]) | iszero(bytes[2]) | (bytes[1] == dot) | (bytes[1] == slash) & (bytes[2] == slash) | (bytes[n] == slash) | (bytes[n] == dot)
        for i in 3:n # with no early exit, and nothing kept from one to the next, many are compared at once
            untidy |= iszero(bytes[i]) | (bytes[i - 1] == slash) & (bytes[i] == slash) |
                      (bytes[i - 2] == slash) & (bytes[i - 1] == dot) & ((bytes[i] == slash) | (bytes[i] == dot))
        end
    end
    !untidy
end

"""
    parsepath(::Type{P<:PlainPath}, path::String, rootlen::Int) -> GenericPlainPath{P}

Parse `path` as a `P`, with its first `rootlen` bytes taken as its root.

Any of `separators(P)` is accepted in `path`. The result uses the first only,
has no empty or `pseudoself` segments nor trailing separator, and has each
`pseudoparent` collapsed against the segment before it (or the root, which is a
fixed point). Each remaining segment is checked with `validate_path`. A `path`
that comes to nothing is `pseudoself`.

When `path` is already normalised, it is used without copying.
"""
function parsepath(::Type{P}, path::String, rootlen::Int) where {P <: PlainPath}
    here, up, sepbytes = pseudoself(P), pseudoparent(P), map(UInt8, separators(P))
    sep = first(sepbytes)
    rootsep = if iszero(rootlen) 0 else rootlen + (codeunit(path, rootlen) ∉ sepbytes) end
    istidy(P, path) && return GenericPlainPath{P}(path, rootsep)
    function materialise(n::Int)
        buf = Base._string_n(ncodeunits(path))
        GC.@preserve buf for i in 1:n
            byte = codeunit(path, i)
            unsafe_store!(pointer(buf, i), if byte in sepbytes sep else byte end)
        end
        buf
    end
    inplace = !any(b -> b in sepbytes && b != sep, codeunits(SubString(path, 1, rootlen)))
    out = if inplace path else materialise(rootlen) end
    n, parentsend, i = rootlen, 0, rootlen + 1
    while i <= ncodeunits(path)
        j = something(findnext(in(sepbytes), codeunits(path), i), ncodeunits(path) + 1)
        segment, segstart = Base.raw_substring(path, i, j - i), i
        i = j + 1
        if isempty(segment) || segment == here
            continue
        elseif segment == up
            if n > max(rootlen, parentsend)
                n = max(something(findprev(==(sep), codeunits(out), n), 1) - 1, rootlen)
                continue
            end
            iszero(rootlen) || continue
        else
            validate_path(P, segment, false)
        end
        needsep = n > 0 && codeunit(out, n) != sep
        start = n + needsep + 1
        if inplace && segstart == start && (!needsep || codeunit(path, n + 1) == sep)
            n = start + ncodeunits(segment) - 1
        else
            if inplace
                out, inplace = materialise(n), false
            end
            needsep && GC.@preserve out unsafe_store!(pointer(out, n + 1), sep)
            n = start + Base.__unsafe_string!(out, segment, start) - 1
        end
        segment == up && (parentsend = n)
    end
    GenericPlainPath{P}(if iszero(n) something(here, "") elseif n == ncodeunits(out) out else GC.@preserve out unsafe_string(pointer(out), n) end, rootsep)
end
