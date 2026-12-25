"""
    @p_str -> PlainPath

Construct a path from a cross-platform literal representation: a
[`LocalFilepath`](@ref) by default, or a pure `PosixPath`/`WindowsPath` with the
`posix`/`win` flag (`p"a/b"posix`).

The path should be written in posix style, with `/` as the separator.

A literal that starts with `~` is from the user's home directory, with `@` from
that of the package it is written in, and with `@.` from that of the file.
For a name that starts with either character, escape it: `p"\\@name"`.

During construction, the part will be normalised such that:
- Parent pseudopath segments (`..`) only appear at the start
  of relative paths. A literal that goes above its root (`p"/a/../.."`)
  is an error.
- Redundant self-referential pseudopath segments (`.`) are removed.
- The path does not end with a separator.

Similarly to strings in Julia, `\$` can be used to interpolate *path components*.
A path component can be an `AbstractString` that forms a single path segment
(alone, or together with the text and strings beside it), an
`AbstractVector{<:AbstractString}` of path segments, or another path. Literal
`\$` characters can be escaped with `\\\$`, and a `\\` that comes before a `\$` with
`\\\\`. Any other `\\` stands for itself, as it is a separator on Windows, and so an
escape sequence is written after a `\$`: `p"caf\$\\u00e9"`.

When the literal starts with an interpolated path, the result is a path of that
kind: `p"\$dir/file"` lies within the same filesystem as `dir`, whichever that
is. It may also start with a filesystem, and is then a path from its root, or
with a handle to a directory, and is then a [`RelativePath`](@ref) resolved
from that directory. A path interpolated later must be one that can be joined
onto what precedes it, and with a flag every interpolated path must be of the
flagged kind.

# Examples

```julia
$(if Sys.iswindows()
"julia> docs = p\"~/Documents\"
p\"C:/Users/Me/Documents\"

julia> p\"\$docs/../../Jane/Public\"
p\"C:/Users/Jane/Public\"

julia> p\"tiny//in/my/head/../../../dancer\"
p\"tiny/dancer\"
"
else
"julia> docs = p\"~/Documents\"
p\"/home/me/Documents\"

julia> p\"\$docs/../../jane/Public\"
p\"/home/jane/Public\"

julia> p\"tiny//in/my/head/../../../dancer\"
p\"tiny/dancer\"
"
end)
```
"""
macro p_str(text::String, flag::String = "")
    Q = if isempty(flag)
        PlatformPath
    elseif flag == "posix"
        PosixPath
    elseif flag == "win"
        WindowsPath
    else
        throw(ArgumentError("Invalid path kind: $flag, should be 'posix' or 'win'"))
    end
    isempty(text) && throw(ArgumentError("A path literal cannot be empty. The current directory is p\".\"."))
    place, rest = shorthand(text, __module__, __source__)
    isnothing(place) || isempty(flag) ||
        throw(ArgumentError(string("The path literal p\"$text\"$flag begins with a place in the local filesystem, ",
                                   "but its flag makes it a pure path. Remove one or the other.")))
    parts = pieces(Q, String(rest))
    base = if !isnothing(place)
        place
    elseif first(parts) isa String
        local path = parseliteral(Q, popfirst!(parts))
        if isempty(flag) LocalFilepath(path) else path end
    elseif isempty(flag)
        :(leading($(interpolation(popfirst!(parts))...)))
    else
        :(pure($Q, $(interpolation(popfirst!(parts))...)))
    end
    after = [piece(Q, part) for part in parts if part isa Vector || any(!=('/'), part)]
    isempty(after) && return base
    :(let start = $base
          P = pathtype(start)
          joinpath(start, $(after...))
      end)
end

# Reading the literal

# The place that a literal begins with a shorthand for, as an expression, and the text after it
function shorthand(text::String, mod::Module, source::LineNumberNode)
    startswith(text, r"\\[~@]") && return nothing, text[2:end]
    name = first(eachsplit(text, '/'))
    startswith(name, ('~', '@')) || return nothing, text
    rest = chopprefix(text, name)
    name == "~" && return :(parse(LocalFilepath, homedir())), rest
    dir = if name == "@"
        pkgdir(mod)
    elseif name == "@."
        Base.var"@__DIR__"(source, mod)
    else
        throw(ArgumentError(string("The path literal p\"$text\" begins with `$name`, which is not one of the shorthands `~`, `@` and `@.`. ",
                                   "For a segment of that name, escape it: p\"\\$name/...\".")))
    end
    isnothing(dir) &&
        throw(ArgumentError(string("The path literal p\"$text\" begins with the directory of ",
                                   if name == "@" "the package of $mod" else "the current file" end, ", which could not be determined.")))
    path = PlatformPath(dir)
    for depot in map(PlatformPath, DEPOT_PATH)
        startswith(path, depot) && path != depot && return :(depot_locate($(PlatformPath(collect(path)[length(depot)+1:end])))), rest
    end
    LocalFilepath(path), rest
end

# A `$` in a literal, after pairs of `\` that are each one: itself after one more, else beginning an escape sequence or
# an interpolation
const DOLLAR = r"((?:\\\\)*)(?:\\(\$)|\$(\\(?:x[[:xdigit:]]{1,2}|u[[:xdigit:]]{1,4}|U[[:xdigit:]]{1,8}|[0-7]{1,3}|[abefnrtv]))?)"

# What `text` has written out, as strings, and between each two of them what is interpolated, as an expression
function tokens(text::String)
    found, at = Any[""], 1
    while true
        dollar = match(DOLLAR, text, at)
        isnothing(dollar) && break
        pairs, itself, escape = dollar
        char = if isnothing(escape) something(itself, "") else unescape_string(escape) end
        found[end] *= string(SubString(text, at, prevind(text, dollar.offset)), pairs[1:end÷2], char)
        at = dollar.offset + ncodeunits(dollar.match)
        isempty(char) || continue
        startswith(SubString(text, at), r"[\w(]") ||
            throw(ArgumentError("The path literal p\"$text\" has a `\$` with neither a value to interpolate nor an escape sequence after it. Write `\\\$` for the character itself."))
        value, at = Meta.parseatom(text, at)
        Meta.isexpr(value, (:incomplete, :error)) && throw(last(value.args))
        push!(found, if value isa String Expr(:string, value) else value end, "")
    end
    found[end] *= SubString(text, at)
    found
end

"""
    pieces(P::Type{<:PlainPath}, text::String) -> Vector{Union{String, Vector{Any}}}

The literal `text`, written as a `P`, as what is written out between
interpolations (separators and all) and, for each segment with an interpolation
in it, the text and expressions that make it up.
"""
function pieces(::Type{P}, text::String) where {P}
    segments = [Any[]]
    for token in tokens(text)
        first, rest... = if token isa String map(String, split(token, in(separators(P)))) else [token] end
        push!(last(segments), first)
        append!(segments, map(part -> Any[part], rest))
    end
    found = Union{String, Vector{Any}}[]
    for segment in segments
        after = !isempty(found) && last(found) isa String
        after && (found[end] *= '/')
        if !all(part -> part isa String, segment)
            push!(found, filter(!=(""), segment))
        elseif after
            found[end] *= only(segment)
        else
            push!(found, only(segment))
        end
    end
    found
end

# The value of an interpolated segment, as an expression, and what it was written as
function interpolation(atoms::Vector{Any})
    length(atoms) == 1 && return esc(only(atoms)), string(only(atoms))
    written = join(map(atom -> if atom isa String atom else string('$', atom) end, atoms))
    :(segmenttext($written, $(map(atom -> if atom isa String atom else esc(atom) end, atoms)...))), written
end

# A piece after the first, as an expression for the path it joins as onto one whose pure type is `P` where it is made
piece(::Type{Q}, text::String) where {Q} = :(literalcomponent(P, $(parse(Q, strip(text, '/'))), $(String(strip(text, '/')))))
piece(::Type, atoms::Vector{Any}) = :(component(P, $(interpolation(atoms)...)))

"""
    parseliteral(P::Type{<:PlainPath}, text::AbstractString) -> P

Parse `text`, written in a path literal, as the pure path type `P`.

Unlike `parse`, for which a root is its own parent, going above the root is an
`ArgumentError`: in a literal it can only be a mistake.
"""
function parseliteral(::Type{P}, text::AbstractString) where {P}
    prefix = rootprefix(P, text)
    isempty(prefix) && return parse(P, text)
    rest = parse(P, lstrip(in(('/', separator(P))), chopprefix(text, prefix)))
    first(rest) == pseudoparent(P) &&
        throw(ArgumentError(string("The path literal p\"$text\" goes above its root with `$(pseudoparent(P))`. ",
                                   "Remove the surplus `$(pseudoparent(P))` segments; a root has no parent.")))
    joinpath(parse(P, prefix), rest)
end

# Making the path

# Text is read as the kind of path it most likely joins, and read again where it joins another
literalcomponent(::Type{P}, parsed::P, ::String) where {P} = parsed
literalcomponent(::Type{P}, _, text::String) where {P} = parse(P, text)

"""
    component(P::Type{<:PlainPath}, value, name::String) -> PlainPath

Interpret `value`, interpolated into a path literal as `\$name`, as a path that
can be joined onto a path whose pure type is `P`.
"""
component(::Type{P}, text::Union{AbstractString, AbstractChar}, ::String) where {P} =
    rewrap(GenericPlainPath{P}(validate_path(P, string(text), false), 0, 0))
component(::Type{P}, texts::AbstractVector{<:AbstractString}, ::String) where {P} = P(map(text -> validate_path(P, text, false), texts))

function component(::Type{P}, path::PlainPath, name::String) where {P}
    pathtype(path) === P ||
        throw(ArgumentError(string("Cannot interpolate `\$$name`, a $(typeof(path)), into a path of $(P)s. ",
                                   "Convert it to a $P, or interpolate its segments as strings.")))
    path
end

component(::Type, value::Union{AbstractFilesystem, AbstractFileHandle, RelativePath}, name::String) =
    throw(ArgumentError(string("Cannot interpolate `\$$name`, a $(typeof(value)), here. ",
                               "It can only begin a path literal that has no flag, the rest of which is resolved from it: p\"\$$name/...\".")))
component(::Type, value, name::String) =
    throw(ArgumentError(string("Cannot interpolate `\$$name` into a path: $(repr(value)) is a $(typeof(value)). ",
                               "Interpolate a string (as one segment), a vector of strings (as segments), or a path.")))

"""
    leading(value, name::String)

Interpret `value`, interpolated at the start of a path literal as `\$name`, as
what the rest of the literal is joined onto: `value` itself when it is a path of
whichever kind, a handle or a path relative to one, the root of `value` when it
is a filesystem, and otherwise a `LocalFilepath`.
"""
leading(base::Union{PlainPath, AbstractFileHandle, RelativePath}, ::String) = base
leading(fs::AbstractFilesystem, ::String) = root(fs)
leading(value, name::String) = LocalFilepath(component(PlatformPath, value, name))

"""
    pure(K::Type{<:PlainPath}, value, name::String) -> K

Interpret `value`, interpolated at the start of a path literal with a flag, as
the pure path of the kind `K` that the flag says the literal is.
"""
pure(::Type{K}, path::FilePath, name::String) where {K} =
    throw(ArgumentError(string("Cannot begin a path literal that its flag makes a pure $K with `\$$name`, a path within a filesystem. ",
                               "Interpolate its pure path (`convert($K, $name)`), or leave off the flag.")))
pure(::Type{K}, value, name::String) where {K} = component(K, value, name)

# The text of the one segment that `parts` make between them, `written` so in a path literal
function segmenttext(written::String, parts::Vararg{Any, N}) where {N}
    all(part -> part isa Union{AbstractString, AbstractChar}, parts) ||
        throw(ArgumentError(string("The segment `$written` of a path literal is made of $(join(map(typeof, parts), ", ", " and ")). ",
                                   "Only strings can share a segment: separate a path or a vector of segments from what is beside it with a `/`.")))
    string(parts...)
end

# The directory that lies `within` whichever depot has it
function depot_locate(within::PlatformPath)
    for depot in DEPOT_PATH
        path = joinpath(parse(LocalFilepath, depot), within)
        ispath(path) && return path
    end
    throw(ArgumentError("The directory $within, which a path literal was written within, is in none of the depots of `DEPOT_PATH`."))
end

# What literals most often come to is compiled with the package: a base with up to four pieces joined onto it
for base in (LocalFilepath, PlatformPath), count in 1:4
    precompile(joinpath, (base, ntuple(Returns(PlatformPath), count)...))
end
precompile(component, (Type{PlatformPath}, String, String))
precompile(leading, (LocalFilepath, String))

# As is what a script is likely to do with a local path
precompile(parse, (Type{LocalFilepath}, String))
for f in (read, open, stat, lstat, isfile, isdir, islink, ispath, filesize, readdir, readlines, readlink, realpath, touch, mkpath, rm,
          handle, parent, repr, string)
    precompile(f, (LocalFilepath,))
end
for f in (cp, mv, relpath, startswith)
    precompile(f, (LocalFilepath, LocalFilepath))
end
precompile(withext, (LocalFilepath, String))
precompile(read, (LocalFilepath, Type{String}))
precompile(write, (LocalFilepath, String))
