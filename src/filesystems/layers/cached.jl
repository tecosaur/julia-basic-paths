const RECENT = 2 # seconds, which is as coarse as the clock of a filesystem gets (FAT)

"""
    CachedFilesystem(fs::AbstractFilesystem, cache::Path) <: PassthroughFilesystem

The filesystem `fs`, with a copy kept in the directory `cache` of each file that
is read, and read from then on.

A copy is used for as long as the file's size and modification time are what
they were when it was made, which asks one `stat` of `fs` for each read. Files
are told apart by inode: those of a filesystem that has none are not cached,
nor is one modified in the last $RECENT seconds, as it could be modified again
and still show the same time.
"""
struct CachedFilesystem{F <: AbstractFilesystem, H <: AbstractFileHandle, C <: ActualPath} <: PassthroughFilesystem{F, LayerHandle{CachedFilesystem{F, H, C}, H}}
    fs::F
    cache::C
    copied::Dict{Tuple{UInt, UInt}, Tuple{Float64, Int64}}
    lock::ReentrantLock
    CachedFilesystem(fs::F, cache::C) where {H <: AbstractFileHandle, F <: AbstractFilesystem{H}, C <: ActualPath} =
        new{F, H, C}(fs, cache, Dict{Tuple{UInt, UInt}, Tuple{Float64, Int64}}(), ReentrantLock())
end

inner(layer::CachedFilesystem) = layer.fs

# Open the copy of the file that `st` is of, making one first from `source` if there is none that is current
function cached(source::Fn, layer::CachedFilesystem, st::AbstractStatus; kwargs...) where {Fn}
    file = @something fileid(st) return source()
    time() - mtime(st) > RECENT || return source()
    copy, version = joinpath(layer.cache, typeof(layer.cache.path)(string(first(file), '-', last(file)))), (mtime(st), Int64(filesize(st)))
    @lock layer.lock if get(layer.copied, file, nothing) != version
        from = source()
        try
            open(to -> write(to, from), copy; write = true, create = true, truncate = true)
        finally
            close(from)
        end
        layer.copied[file] = version
    end
    open(copy; kwargs...)
end

function Base.open(base::LayerBase{<:CachedFilesystem}, path::AbstractPath; kwargs...)
    modifies(openoptions(; kwargs...)) && return open(inner(base), path; kwargs...)
    cached(() -> open(inner(base), path), filesystem(base), stat(inner(base), path); kwargs...)
end

function Base.open(hdl::LayerHandle{<:CachedFilesystem}; kwargs...)
    modifies(openoptions(; kwargs...)) && return open(hdl.handle; kwargs...)
    cached(() -> open(hdl.handle), hdl.layer, stat(hdl.handle); kwargs...)
end
