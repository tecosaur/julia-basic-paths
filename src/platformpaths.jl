# System path types

struct PosixPath <: PlainPath{Unhandleable}
    path::GenericPlainPath{PosixPath}
end

separator(::Type{PosixPath}) = '/'
genericpath(path::PosixPath) = path.path

struct WindowsPath <: PlainPath{Unhandleable}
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

Base.@assume_effects :foldable function PosixPath(path::String)
    (; data, rootsep, lastsep) = parsepath(path, ncodeunits(rootprefix(PosixPath, path)); separators = separators(PosixPath),
                                                validate = segment -> validate_path(PosixPath, segment, false))
    PosixPath(GenericPlainPath{PosixPath}(data, rootsep, lastsep))
end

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

Base.@assume_effects :foldable function WindowsPath(path::String)
    (; data, rootsep, lastsep) = parsepath(path, ncodeunits(rootprefix(WindowsPath, path)); separators = separators(WindowsPath),
                                                validate = segment -> validate_path(WindowsPath, segment, false))
    WindowsPath(GenericPlainPath{WindowsPath}(data, rootsep, lastsep))
end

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
function steps(::Type{P}, text::String) where {P <: PlainPath}
    prefix = rootprefix(P, text)
    if isempty(prefix) nothing else parse(P, prefix) end, Names{P}(text, ncodeunits(prefix) + 1)
end

"""
    parsepath(path::String, rootlen::Int; separators, validate, pseudoself = ".", pseudoparent = "..")
        -> (; data::String, rootsep::Int, lastsep::Int)

Parse `path` into the fields of a normalised `GenericPlainPath`, with its first
`rootlen` bytes taken as its root.

Any of `separators` is accepted in `path`; the result uses the first only,
contains no empty or `pseudoself` segments nor trailing separator, and has
`pseudoparent` segments collapsed against the segments before them (or the
root, which is a fixed point). Each remaining segment is passed to `validate`.
An empty result becomes `pseudoself`.

When `path` is already normalised, it is used as `data` without copying.
"""
function parsepath(path::String, rootlen::Int; separators::Tuple{Vararg{Char}}, validate::F,
                   pseudoself::String = ".", pseudoparent::String = "..") where {F}
    sepbytes = map(UInt8, separators)
    sep = first(sepbytes)
    rootsep = if iszero(rootlen) 0 else rootlen + (codeunit(path, rootlen) ∉ sepbytes) end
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
        if isempty(segment) || segment == pseudoself
            continue
        elseif segment == pseudoparent
            if n > max(rootlen, parentsend)
                n = max(something(findprev(==(sep), codeunits(out), n), 1) - 1, rootlen)
                continue
            end
            iszero(rootlen) || continue
        else
            validate(segment)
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
        segment == pseudoparent && (parentsend = n)
    end
    data = if iszero(n) pseudoself elseif n == ncodeunits(out) out else GC.@preserve out unsafe_string(pointer(out), n) end
    lastsep = something(findlast(==(sep), codeunits(data)), 0)
    (; data, rootsep, lastsep = if lastsep > rootsep lastsep else 0 end)
end
