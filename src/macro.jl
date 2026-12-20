"""
    @p_str -> PlainPath

Construct a path from a cross-platform literal representation: a
[`LocalFilepath`](@ref) by default, or a pure `PosixPath`/`WindowsPath` with the
`posix`/`win` flag (`p"a/b"posix`).

The path should be written in posix style, with `/` as the separator.

Paths starting with `~` will be expanded to the user's home directory.

During construction, the part will be normalised such that:
- Parent pseudopath segments (`..`) only appear at the start
  of relative paths. A literal that goes above its root (`p"/a/../.."`)
  is an error.
- Redundant self-referential pseudopath segments (`.`) are removed.
- The path does not end with a separator.

Similarly to strings in Julia, `\$` can be used to interpolate *path components*.
A path component can be an `AbstractString` that forms a single path segment, an
`AbstractVector{<:AbstractString}` of path segments, or another path. Literal
`\$` characters can be escaped with `\\\$`.

When the literal starts with an interpolated path, the result is a path of that
kind: `p"\$dir/file"` lies within the same filesystem as `dir`, whichever that
is. A path interpolated later must be one that can be joined onto what precedes
it, and with a flag every interpolated path must be of the flagged kind.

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
macro p_str(raw_path::String, flags...)
    pathkind = if isempty(flags)
        LocalFilepath
    elseif first(flags) == "posix"
        PosixPath
    elseif first(flags) == "win"
        WindowsPath
    else
        throw(ArgumentError("Invalid path kind: $(first(flags)), should be 'posix' or 'win'"))
    end
    components = Any[]
    path = unescape_string(Base.escape_raw_string(raw_path), '$')
    withindepot = false
    lastidx = idx = 1
    if startswith(path, "~/") || path == "~"
        push!(components, :(parse(LocalFilepath, homedir())))
        lastidx = idx = 1 + ncodeunits("~/")
    elseif startswith(path, "~")
        tuser = first(eachsplit(path, '~'))
        throw(ArgumentError("~user tilde expansion not implemented. This path can expressed verbatim as \$'~'$(tuser[2:end])."))
    elseif startswith(path, "@/")
        dir = pkgdir(__module__)
        isnothing(dir) && throw(ArgumentError("Directory of the current module could not be determined."))
        deprel, withindepot = depot_remove(dir)
        push!(components, parse(LocalFilepath, deprel))
        lastidx = idx = 1 + ncodeunits("@/")
    elseif startswith(path, "@./")
        dir = Base.var"@__DIR__"(__source__, __module__)
        isnothing(dir) && throw(ArgumentError("Directory of the current file could not be determined."))
        deprel, withindepot = depot_remove(dir)
        push!(components, parse(LocalFilepath, deprel))
        lastidx = idx = 1 + ncodeunits("@./")
    elseif startswith(path, "@")
        atname = first(eachsplit(path, '@'))
        throw(ArgumentError("$atname shorthand not supported. This path component can be expressed verbatim as \$'@'$(atname[2:end])."))
    end
    escaped = false
    # The first component is the base that the rest (pure paths of its kind, `P`) are joined onto
    interpolated(val, site) = if !isempty(components)
        :(component(P, $(esc(val)), $site))
    elseif isempty(flags)
        :(leading($pathkind, $(esc(val)), $site))
    else
        :(pure($pathkind, $(esc(val)), $site))
    end
    purekind = if isempty(flags) PlatformPath else pathkind end
    literal(text::AbstractString) = if !isempty(components)
        :(literalcomponent(P, $(parse(purekind, text)), $(String(text))))
    elseif isempty(flags)
        LocalFilepath(parseliteral(purekind, text))
    else
        parseliteral(purekind, text)
    end
    while idx < ncodeunits(path)
        if escaped
            escaped = false
            idx += 1
        elseif path[idx] == '\\'
            escaped = true
            idx += 1
        elseif path[idx] == '$'
            prefix, suffix = "", ""
            if lastidx < idx
                pidx = if path[prevind(path, idx)] != '/'
                    segstart = something(findprev(==('/'), path, idx), 0)
                    prefix = path[segstart+1:prevind(path, idx)]
                    segstart
                else idx end
                if lastidx < pidx
                    push!(components, literal(path[lastidx:prevind(path, pidx)]))
                end
            end
            idx += ncodeunits('$')
            expr, idx = Meta.parseatom(path, idx; filename=string(__source__.file))
            if idx <= ncodeunits(path) && path[idx] != '/'
                sesc = false
                sidx = idx
                while sidx <= ncodeunits(path)
                    if path[sidx] == '/'
                        break
                    elseif sesc
                        sesc = false
                    elseif path[sidx] == '\\'
                        sesc = true
                    elseif path[sidx] == '$'
                        break
                    end
                    sidx = nextind(path, sidx)
                end
                suffix = path[idx:prevind(path, sidx)]
                idx = sidx
            end
            isdelimited = idx > ncodeunits(path) || path[idx] == '/'
            push!(components, interpolated(expr, (; name = string(expr), prefix, suffix, isdelimited)))
            if idx < ncodeunits(path) && path[idx] == '/'
                idx += 1
            end
            lastidx = idx
        else
            idx = nextind(path, idx)
        end
    end
    if lastidx > 1 && lastidx == lastindex(path) && path[lastidx] == '/'
    elseif lastidx <= lastindex(path)
        push!(components, literal(path[lastidx:end]))
    end
    pathexpr = if length(components) == 1
        first(components)
    else
        :(let base = $(first(components))
              P = puretype(genericpath(base))
              joinpath(base, $(components[2:end]...))
          end)
    end
    if withindepot
        :(depot_locate($pathexpr))
    else
        pathexpr
    end
end

# Literal components

"""
    parseliteral(P::Type{<:PlainPath}, text::AbstractString) -> P

Parse `text`, written in a path literal, as the pure path type `P`.

Unlike `parse`, for which a root is its own parent, going above the root is an
`ArgumentError`: in a literal it can only be a mistake.
"""
function parseliteral(::Type{P}, text::AbstractString) where {P}
    prefix = rootprefix(P, text)
    isempty(prefix) && return parse(P, text)
    rest = parse(P, lstrip(==('/'), chopprefix(text, prefix)))
    first(rest) == pseudoparent(P) &&
        throw(ArgumentError("The path literal p\"$text\" goes above its root with `$(pseudoparent(P))`. Remove the surplus `$(pseudoparent(P))` segments; a root has no parent."))
    joinpath(parse(P, prefix), rest)
end

puretype(::GenericPlainPath{P}) where {P} = P

literalcomponent(::Type{P}, parsed::P, ::String) where {P} = parsed
literalcomponent(::Type{P}, _, text::String) where {P} = parse(P, text)

# Interpolated components

"""
    component(P::Type{<:PlainPath}, value, site) -> PlainPath

Interpret `value`, interpolated into a path literal at `site`, as a path that
can be joined onto a path whose pure type is `P`.

`site` describes where the interpolation sits: the `name` of the interpolated
expression, the literal `prefix` and `suffix` text sharing its segment, and
whether it `isdelimited` from the next component by a separator.
"""
component(::Type{P}, segment::Union{AbstractString, AbstractChar}, (; prefix, suffix)) where {P} =
    P(validate_path(P, string(prefix, segment, suffix), false))

function component(::Type{P}, segments::AbstractVector{<:AbstractString}, site) where {P}
    checkstandalone(segments, site)
    P([validate_path(P, segment, false) for segment in segments])
end

function component(::Type{P}, path::PlainPath, site) where {P}
    puretype(genericpath(path)) === P ||
        throw(ArgumentError("Cannot interpolate `\$$(site.name)`, a $(typeof(path)), into a path of $(P)s. Convert it to a $P, or interpolate its segments as strings."))
    checkstandalone(path, site)
    path
end

component(::Type, value, site) =
    throw(ArgumentError("Cannot interpolate `\$$(site.name)` into a path: $(repr(value)) is a $(typeof(value)). Interpolate a string (as one segment), a vector of strings (as segments), or a path."))

"""
    leading(K::Type{<:PlainPath}, value, site) -> PlainPath

Interpret `value`, interpolated at the start of a path literal, as the path the
rest of the literal is joined onto: `value` itself when it is a path, of
whichever kind, and otherwise a `K`.
"""
leading(::Type, path::PlainPath, site) = (checkstandalone(path, site); path)
leading(::Type{K}, value, site) where {K} = component(K, value, site)

"""
    pure(K::Type{<:PlainPath}, value, site) -> K

Interpret `value`, interpolated at the start of a path literal with a flag, as
the pure path of the kind `K` that the flag says the literal is.
"""
pure(::Type{K}, path::FilePath, site) where {K} =
    throw(ArgumentError("Cannot begin a path literal that its flag makes a pure $K with `\$$(site.name)`, a path within a filesystem. Interpolate its pure path (`convert($K, $(site.name))`), or leave off the flag."))
pure(::Type{K}, value, site) where {K} = component(K, value, site)

function checkstandalone(value, (; name, prefix, suffix, isdelimited))
    isdelimited ||
        throw(ArgumentError("`\$$name` is a $(typeof(value)), and must be separated from the component that follows it with a `/`."))
    isempty(prefix) && isempty(suffix) ||
        throw(ArgumentError("`\$$name` is a $(typeof(value)), and cannot share a segment with the text $(repr(prefix * suffix)). Only a string can be combined with text; separate them with a `/`."))
end

function depot_remove(path::String)
    for depot in DEPOT_PATH
        if startswith(path, depot)
            nodep = chopprefix(chopprefix(path, depot), string(separator(LocalFilepath)))
            return String(nodep), true
        end
    end
    path, false
end

function depot_locate(subpath::LocalFilepath)
    for depot in DEPOT_PATH
        dpath = joinpath(parse(LocalFilepath, depot), subpath)
        ispath(dpath) && return dpath
    end
    throw(error("Failed to relocate [depot]/$(String(subpath)) to any of DEPOT_PATH."))
end
