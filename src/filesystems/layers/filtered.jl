struct IgnoreRule
    pattern::Regex
    negated::Bool
    directory::Bool
    anchored::Bool
end

# The rules of one ignore file, and the way from the directory it is in to the one being looked at
struct IgnoreScope
    way::Vector{String}
    rules::Vector{IgnoreRule}
end

"""
    FilteredFilesystem(fs::AbstractFilesystem; ignorefile = ".gitignore") <: LayerFilesystem

The filesystem `fs`, with what its ignore files name left out of the listing of
each directory. What is left out can still be reached by its path.

The rules in effect in a directory are those of its own ignore file and of each
directory above it, as far up as the path it was reached by leads. A handle to a
directory carries them, so that listing it reads no file but its own.

Of the patterns of `gitignore`, these are understood: a name or path, with `*`,
`?`, `**` and `[...]`; a trailing `/` for directories only; a leading `/`, or
any other within, to match from the directory of the ignore file alone; and a
leading `!` to include again what an earlier rule left out.
"""
struct FilteredFilesystem{P <: PlainPath{Unhandleable}, F <: AbstractFilesystem, H <: AbstractFileHandle} <:
       LayerFilesystem{F, LayerHandle{FilteredFilesystem{P, F, H}, H}}
    fs::F
    ignorefile::P
    scopes::Vector{IgnoreScope}
    FilteredFilesystem{P}(fs::F, ignorefile::P, scopes::Vector{IgnoreScope} = IgnoreScope[]) where {P, H <: AbstractFileHandle, F <: AbstractFilesystem{H}} =
        new{P, F, H}(fs, ignorefile, scopes)
end

FilteredFilesystem(fs::AbstractFilesystem; ignorefile::AbstractString = ".gitignore") = FilteredFilesystem{PosixPath}(fs, PosixPath(ignorefile))

const FilteredBase = LayerBase{<:FilteredFilesystem}

# Rules

function IgnoreRule(line::AbstractString)
    negated, directory = startswith(line, '!'), endswith(line, '/')
    glob = chopsuffix(chopprefix(line, "!"), "/")
    IgnoreRule(globregex(chopprefix(glob, "/")), negated, directory, '/' in glob)
end

function globregex(glob::AbstractString)
    regex, chars, at = IOBuffer(), collect(glob), 1
    while at <= length(chars)
        if chars[at] == '*' && get(chars, at + 1, ' ') == '*'
            deep = get(chars, at + 2, ' ') == '/'
            print(regex, if deep "(?:.*/)?" else ".*" end)
            at += 2 + deep
        elseif chars[at] == '['
            stop = something(findnext(==(']'), chars, at + 2), length(chars))
            print(regex, String(chars[at:stop]))
            at = stop + 1
        else
            print(regex, if chars[at] == '*' "[^/]*" elseif chars[at] == '?' "[^/]" else "\\Q$(chars[at])\\E" end)
            at += 1
        end
    end
    Regex("^" * String(take!(regex)) * "\$")
end

function ignored(scopes::Vector{IgnoreScope}, name::String, directory::Bool)
    verdict = false
    for scope in scopes, rule in scope.rules
        rule.directory && !directory && continue
        subject = if rule.anchored join([scope.way; name], '/') else name end
        isnothing(match(rule.pattern, subject)) || (verdict = !rule.negated)
    end
    verdict
end

# Scopes

# The layer as it is one directory further in, at `name`, whose own ignore file is at `ignorefile` from `within`
function entered(layer::FilteredFilesystem{P}, name::String, within, ignorefile::P) where {P}
    scopes = [IgnoreScope([scope.way; name], scope.rules) for scope in layer.scopes]
    if isfile(stat(within, ignorefile))
        rules = open(within, ignorefile) do io
            lines = Iterators.map(rstrip, eachsplit(read(io, String), '\n'))
            [IgnoreRule(line) for line in lines if !isempty(line) && !startswith(line, '#')]
        end
        push!(scopes, IgnoreScope(String[], rules))
    end
    FilteredFilesystem{P}(layer.fs, layer.ignorefile, scopes)
end

left(layer::FilteredFilesystem{P}) where {P} =
    FilteredFilesystem{P}(layer.fs, layer.ignorefile, [IgnoreScope(scope.way[1:end - 1], scope.rules) for scope in layer.scopes if !isempty(scope.way)])

# The layer as it is in the directory that `path` leads to from `base`
function scoped(base::FilteredBase, path::P) where {P <: PlainPath}
    layer, here = filesystem(base), root(path)
    if !isnothing(here)
        layer = entered(FilteredFilesystem{P}(layer.fs, layer.ignorefile), "", inner(base), joinpath(here, layer.ignorefile))
    end
    for name in components(path)
        if name == pseudoparent(P)
            layer = left(layer)
            here = if isnothing(here) P(name) elseif isnothing(parent(here)) here else joinpath(here, P(name)) end
        else
            here = if isnothing(here) P(name) else joinpath(here, P(name)) end
            layer = entered(layer, String(name), inner(base), joinpath(here, layer.ignorefile))
        end
    end
    layer
end

# Operations

handle(base::FilteredBase, path::AbstractPath; kwargs...) = LayerHandle(scoped(base, path), handle(inner(base), path; kwargs...))

function handle(entry::LayerEntry{<:FilteredFilesystem}; kwargs...)
    hdl = handle(entry.entry; kwargs...)
    LayerHandle(entered(entry.layer, String(basename(entry)), hdl, entry.layer.ignorefile), hdl)
end

function listed(layer::FilteredFilesystem, entries)
    isnothing(entries) && return
    kept(entry) = !ignored(layer.scopes, String(basename(entry)), !islink(entry) && isdir(entry))
    Iterators.map(entry -> LayerEntry(layer, entry), Iterators.filter(kept, entries))
end

children(base::FilteredBase, path::AbstractPath) = listed(scoped(base, path), children(inner(base), path))
children(hdl::LayerHandle{<:FilteredFilesystem}) = listed(hdl.layer, children(hdl.handle))
children(entry::LayerEntry{<:FilteredFilesystem}) = children(handle(entry))

# Every handle is of its own view of the one filesystem
for f in (:rename, :hardlink)
    @eval Base.$f(base::FilteredBase, path::AbstractPath, tobase::FilteredBase, topath::AbstractPath; kwargs...) =
        Base.$f(inner(base), path, inner(tobase), topath; kwargs...)
end
