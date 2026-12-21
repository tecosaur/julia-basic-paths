"""
    CachedFilesystem(fs::AbstractFilesystem, cache::Path) <: LayerFilesystem

The filesystem `fs`, with a copy kept in the directory `cache` of each file that
is read, and read from then on.

A copy is used for as long as the file's size and modification time are what
they were when it was made, which asks one `stat` of `fs` for each read. Files
are told apart by inode: those of a filesystem that has none are not cached.
"""
struct CachedFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle, C <: ActualPath} <: LayerFilesystem{F, LayerHandle{CachedFilesystem{F, H, C}, H}}
    fs::F
    cache::C
    copied::Dict{Tuple{UInt, UInt}, Tuple{Float64, Int64}}
    lock::ReentrantLock
    CachedFilesystem(fs::F, cache::C) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}, C <: ActualPath} =
        new{F, H, C}(fs, cache, Dict{Tuple{UInt, UInt}, Tuple{Float64, Int64}}(), ReentrantLock())
end

# Open the copy of the file that `st` is of, making one first from `source` if there is none that is current
function cached(source::Fn, layer::CachedFilesystem, st::Base.Filesystem.StatStruct; kwargs...) where {Fn}
    iszero(st.inode) && return source()
    file, copy = (UInt(st.device), UInt(st.inode)), joinpath(layer.cache, typeof(layer.cache.path)(string(st.device, '-', st.inode)))
    @lock layer.lock if get(layer.copied, file, nothing) != (st.mtime, st.size)
        from = source()
        try
            open(to -> write(to, from), copy; write = true, create = true, truncate = true)
        finally
            close(from)
        end
        layer.copied[file] = (st.mtime, st.size)
    end
    open(copy; kwargs...)
end

function Base.open(base::LayerBase{<:CachedFilesystem}, path::AbstractPath; kwargs...)
    modifies(openoptions(; kwargs...)) && return open(inner(base), path; kwargs...)
    cached(() -> open(inner(base), path), filesystem(base), stat(inner(base), path); kwargs...)
end

function Base.open(resource::Union{LayerHandle{<:CachedFilesystem}, LayerEntry{<:CachedFilesystem}}; kwargs...)
    modifies(openoptions(; kwargs...)) && return open(inner(resource); kwargs...)
    cached(() -> open(inner(resource)), filesystem(resource), stat(inner(resource)); kwargs...)
end
