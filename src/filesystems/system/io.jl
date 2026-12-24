# Reading and writing local files, on any system. Other threads can collect garbage meanwhile, as they cannot while an
# `IOStream` does either.
#
# Each system gives:
#
#     openfd(base, path, how), closefd(fd), iofd(io::IOStream), fdsize(fd) # zero where that is not known
#     readsome(fd, dest, count, position), writesome(fd, from, count, position)
#     reopen(hdl, how), isreading(hdl), iswriting(hdl)
#
# with `READING` and `REPLACING` for `how`. One read or write by `readsome` or `writesome` gives how many bytes that was and
# the position after them. It may be less than `count` with more still to come, as from a pipe or a file of `/proc`. The
# position is `nothing` for what is found to have none, and what is given that is read or written as it comes.

const MAX_TRANSFER = 0x7ffff000 # as much as Linux reads or writes at once, where macOS refuses more
const BUFFER_BYTES = 65536
const UNSIZED_BYTES = 4096 # to begin with for what does not tell its size

# Read until there are `count` bytes at `dest` or no more to read, and write all `count` bytes at `from`. Both give how
# many that was and the position after them, which would be boxed were they not inlined
@inline function readup(fd, dest::Ptr{UInt8}, count::Integer, position::Union{Int, Nothing})
    filled = 0
    while filled < count
        n, position = readsome(fd, dest + filled, count - filled, position)
        iszero(n) && break
        filled += n
    end
    filled, position
end

@inline function writeall(fd, from::Ptr{UInt8}, count::Integer, position::Union{Int, Nothing})
    put = 0
    while put < count
        n, position = writesome(fd, from + put, count - put, position)
        put += n
    end
    put, position
end

# What was `held` already and then all from `position` on: to the size of the file if it has one, and else to its end
function readrest(fd, position::Union{Int, Nothing}, held::AbstractVector{UInt8} = UInt8[])
    filled, left = length(held), fdsize(fd) - something(position, 0)
    bytes = Base.StringVector(filled + if left > 0 left else UNSIZED_BYTES end)
    copyto!(bytes, held)
    while true
        n, position = GC.@preserve bytes readup(fd, pointer(bytes) + filled, length(bytes) - filled, position)
        filled += n
        left <= 0 && filled == length(bytes) || return resize!(bytes, filled)
        resize!(bytes, 2 * filled)
    end
end

# `f(fd)`, with `fd` closed after. A system may tell only then that what was written has not been kept
closing(f::F, fd::Base.OS_HANDLE) where {F} = try f(fd) finally closefd(fd) end

# `f` of what is at `path` as opened to do `how`, or of a handle itself where that will do
opened(f::F, path::Path{LocalFileHandle}, how) where {F} = withbase((base, at) -> closing(f, openfd(base, at, how)), path)
opened(f::F, hdl::LocalFileHandle, how) where {F} =
    if how == READING && isreading(hdl) f(hdl) else closing(f, reopen(hdl, how).fd) end

contents(io::IOStream) = readrest(iofd(io), 0)
Base.read(path::Path{LocalFileHandle}) = opened(fd -> readrest(fd, 0), path, READING)

function Base.read!(path::Path{LocalFileHandle}, array::Union{Array{T}, Memory{T}}) where {T <: Union{Base.BitInteger, Base.IEEEFloat}}
    filled = opened(fd -> GC.@preserve(array, first(readup(fd, Ptr{UInt8}(pointer(array)), sizeof(array), 0))), path, READING)
    if filled == sizeof(array) array else throw(EOFError()) end
end

Base.write(path::Path{LocalFileHandle}, data::Union{String, SubString{String}, Union{Array{T}, Memory{T}} where {T <: Union{Base.BitInteger, Base.IEEEFloat}}}) =
    opened(fd -> GC.@preserve(data, first(writeall(fd, Ptr{UInt8}(pointer(data)), sizeof(data), 0))), path, REPLACING)
