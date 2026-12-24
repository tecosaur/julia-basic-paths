# Readers and writers of BufferIO for files, which for a file of the local filesystem read and write by position
module BufferIOExt

using BufferIO: BufferIO, BufReader, BufWriter, IOError, IOErrorKinds
using BufferIO.MemoryViews: ImmutableMemoryView, MutableMemoryView
using Paths: Paths, AbstractFileHandle, LocalFileHandle, Path

const BUFFER_BYTES = 65536

Paths.reader(f, file::Path) = open(io -> BufReader(f, unbuffered(io), BUFFER_BYTES), file; read = true)

Paths.writer(f, file::Path; access...) = open(io -> BufWriter(f, unbuffered(io), BUFFER_BYTES), file; write = true, access...)
Paths.writer(f, hdl::AbstractFileHandle) = @invoke Paths.writer(f, hdl::Path; create = false, truncate = false)

unbuffered(io::IO) = io

@static if !Sys.iswindows()

    const FIRST_BYTES, SOUGHT_BYTES = 16384, 4096

    """
        PositionedFile(source::Union{IOStream, LocalFileHandle}) <: IO

    What `source` has open, read and written at a position that this keeps, and
    not at the one that the system does, which others may share. The position is
    `nothing` once the file is found to have none, as a pipe has not.

    It has no buffer, and closing it does not close `source`. It reads
    `ahead` bytes at most into the buffer of a reader: few after a seek, and
    then twice as many each time.
    """
    mutable struct PositionedFile{S <: Union{IOStream, LocalFileHandle}} <: IO
        const source::S
        position::Union{Int, Nothing}
        size::Int # when last asked for
        ahead::Int
    end

    PositionedFile(source) = PositionedFile(source, 0, 0, FIRST_BYTES)

    unbuffered(io::IOStream) = PositionedFile(io)

    Paths.reader(f, path::Path{LocalFileHandle}) = Paths.handle(hdl -> Paths.reader(f, hdl), path; read = true)

    # A handle taken without the access has to be opened again for it
    Paths.reader(f, hdl::LocalFileHandle) =
        if Paths.isreading(hdl) BufReader(f, PositionedFile(hdl), BUFFER_BYTES) else @invoke Paths.reader(f, hdl::Path) end
    Paths.writer(f, hdl::LocalFileHandle) =
        if Paths.iswriting(hdl) BufWriter(f, PositionedFile(hdl), BUFFER_BYTES) else @invoke Paths.writer(f, hdl::AbstractFileHandle) end

    descriptor(io::PositionedFile{IOStream}) = fd(io.source)
    descriptor(io::PositionedFile{LocalFileHandle}) = io.source

    Base.isopen(io::PositionedFile) = isopen(io.source)
    Base.close(::PositionedFile) = nothing
    Base.flush(::PositionedFile) = nothing
    Base.position(io::PositionedFile) = @something io.position Paths.failed("seek", "", Libc.ESPIPE)
    Base.filesize(io::PositionedFile) = io.size = Paths.fdstat(descriptor(io)).size
    Base.seek(io::PositionedFile, to::Integer) = (io.position = to; io.ahead = SOUGHT_BYTES; io)

    function Base.unsafe_write(io::PositionedFile, from::Ptr{UInt8}, count::UInt)
        put, io.position = Paths.writeall(descriptor(io), from, count, io.position)
        put
    end

    # What follows replaces methods of BufferIO that read through `eof`, which cannot be known without a read,
    # ask for the size at each seek, and make a string by way of a vector

    const FileReader = BufReader{<:PositionedFile}

    function readinto(io::PositionedFile, bytes::MutableMemoryView{UInt8}, count::Int)
        got, io.position = GC.@preserve bytes Paths.readsome(descriptor(io), pointer(bytes), count, io.position)
        got
    end

    function BufferIO.read_some!(io::PositionedFile, bytes::MutableMemoryView{UInt8})
        count = min(length(bytes), io.ahead)
        io.ahead = min(2 * io.ahead, BUFFER_BYTES)
        readinto(io, bytes, count)
    end

    BufferIO.read_nonzero!(io::PositionedFile, bytes::MutableMemoryView{UInt8}) = BufferIO.read_some!(io, bytes)
    Base.eof(::PositionedFile) = false

    source(x::FileReader) = if x.is_closed throw(IOError(IOErrorKinds.ClosedIO)) else x.io end
    unbuffer!(x::FileReader) = (x.start = 1; x.stop = 0)

    # What would take all that is read ahead has no need of the buffer
    @noinline function BufferIO.read_into_slowpath!(x::FileReader, bytes::MutableMemoryView{UInt8})
        io = source(x)
        length(bytes) < io.ahead && return @invoke BufferIO.read_into_slowpath!(x::BufReader, bytes::MutableMemoryView{UInt8})
        unbuffer!(x)
        readinto(io, bytes, length(bytes))
    end

    # FIXME: This belongs in BufferIO. Its `readbytes!` reads directly into a `Vector`, but for any other array fills the
    # buffer and copies from it, over and over. These are plain memory too, which its `read!` knows: were its method for
    # `Vector` to take any `MutableByteArray`, and only a `Vector` be grown, every reader would gain and this could go.
    Base.readbytes!(x::FileReader, bytes::Union{Memory{UInt8}, BufferIO.ContiguousByteSubArray{1, <:Union{Array{UInt8}, Memory{UInt8}}}},
                    count::Integer = length(bytes)) =
        if count <= length(bytes)
            BufferIO.read_all!(x, BufferIO.MemoryViews.MemoryView(bytes)[1:count])
        else
            @invoke readbytes!(x::BufferIO.AbstractBufReader, bytes::AbstractVector{UInt8}, count::Integer)
        end

    function Base.read(x::FileReader)
        io, held = source(x), BufferIO.get_buffer(x)
        bytes = Paths.readrest(descriptor(io), io.position, held)
        isnothing(io.position) || (io.position += length(bytes) - length(held))
        unbuffer!(x)
        bytes
    end

    function Base.seek(x::FileReader, to::Int)
        io = source(x)
        stop = position(io)
        start = stop - x.stop
        if start <= to <= stop
            x.start = to - start + 1
        else
            0 <= to && (to <= io.size || to <= filesize(io)) || throw(IOError(IOErrorKinds.BadSeek))
            unbuffer!(x)
            seek(io, to)
        end
        x
    end

    function BufferIO.take_line!(x::FileReader, buffer::ImmutableMemoryView{UInt8}, count::Int, keep::Bool)
        line = BufferIO.MemoryViews.truncate(buffer, count)
        keep || (line = BufferIO._chomp(line))
        text = GC.@preserve line unsafe_string(pointer(line), length(line))
        BufferIO.consume(x, count)
        text
    end
end

end
