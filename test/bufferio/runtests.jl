# The extension for BufferIO, which the other tests go without: `julia --project=test/bufferio test/bufferio/runtests.jl`

using Test, Paths, BufferIO
using Paths: reader, writer

function exercise(root)
    text = "one\r\ntwo\n\nfour" * "x"^200_000 * "\nlast"
    file = joinpath(root, PosixPath("file"))
    @test writer(io -> (write(io, text[1:100]); write(io, text[101:end])), file) == length(text) - 100 && read(file, String) == text
    for source in (file, handle(file), handle(file; read = true))
        @test reader(io -> read(io, String), source) == reader(read ∘ IOReader, source) |> String == text
        @test reader(io -> collect(eachline(io)), source) == reader(readlines ∘ IOReader, source) == readlines(file)
        @test reader(io -> [String(line) for line in line_views(io)], source) == readlines(file)
        @test reader(io -> (seek(io, 5); (read(io, 3), position(io), filesize(io))), source) == (b"two", 8, length(text))
        @test reader(io -> read(seek(io, length(text) - 4), String), source) == "last" && isempty(reader(io -> read(seek(io, length(text))), source))
    end
    # Within one reader or writer of a handle, others go their own way
    handle(file; read = true) do held
        reader(held) do a
            @test read(a, 3) == b"one"
            @test reader(b -> read(b, 3), held) == b"one" && read(held, String) == text
            Sys.iswindows() || @test read(a, 2) == b"\r\n"
        end
        @test_throws Exception read(reader(identity, held)) # it is closed once `reader` returns, and the handle is not
        @test isopen(held)
    end
    handle(file; write = true) do held
        writer(io -> write(io, "ONE"), held)
        @test read(file, String) == "ONE" * text[4:end]
        writer(io -> (seek(io, 5); write(io, "TWO")), held)
        @test read(file, String) == "ONE\r\nTWO" * text[9:end]
    end
    @test_throws Paths.MissingPath reader(read, joinpath(root, PosixPath("missing")))
end

@testset "files by BufferIO" begin
    @testset "in memory" exercise(Paths.root(Paths.MemoryFilesystem()))
    mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, tmp)
        Sys.iswindows() || @testset "local" exercise(dir)
        Sys.iswindows() || @testset "at once" begin
            numbers = collect(1:200_000)
            write(p"$dir/numbers", numbers)
            handle(p"$dir/numbers"; read = true) do held
                parts = map(0:19) do part
                    Threads.@spawn reader(held) do io
                        seek(io, 80_000part)
                        reinterpret(Int, read(io, 80_000))
                    end
                end
                @test reduce(vcat, fetch.(parts)) == numbers
            end
        end
        Sys.iswindows() || @testset "where reads and seeks lead" begin
            bytes = rand(UInt8, 300_000)
            write(p"$dir/bytes", bytes)
            reader(p"$dir/bytes") do io
                for _ in 1:2000
                    at, count = rand(0:length(bytes)), rand((0, 1, 8, 5000, 70_000))
                    rand(Bool) && (at = clamp(position(io) + rand(-100:100), 0, length(bytes)))
                    seek(io, at)
                    expected = bytes[(at + 1):min(at + count, end)]
                    (position(io), read(io, count), position(io)) == (at, expected, at + length(expected)) || error("Wrong bytes from $at, of $count.")
                end
                @test read(seek(io, 10)) == bytes[11:end] && eof(io) && read(seek(io, 299_999)) == bytes[end:end]
                @test_throws BufferIO.IOError seek(io, length(bytes) + 1)
                @test_throws BufferIO.IOError seek(io, -1)
                open(more -> write(more, "more"), joinpath(tmp, "bytes"), "a")
                @test read(seek(io, length(bytes)), String) == "more"
            end
            write(p"$dir/bytes", bytes)
            for into in (zeros(UInt8, 300_010), Memory{UInt8}(undef, 300_010)), at in (0, 7), count in (0, 9, 200_000, 300_005)
                part = view(into, 3:300_007) # the 300,005 bytes that there is room for, and all but 5 of which there are
                got = reader(io -> (seek(io, at); readbytes!(io, part, count)), p"$dir/bytes")
                @test got == min(count, 300_000 - at) && part[1:got] == bytes[(at + 1):(at + got)]
            end
            whole = Memory{UInt8}(undef, 300_000)
            @test reader(io -> readbytes!(io, whole), p"$dir/bytes") == 300_000 && whole == bytes
            sparse = view(zeros(UInt8, 100), 1:2:99)
            @test reader(io -> readbytes!(io, sparse), p"$dir/bytes") == 50 && sparse == bytes[1:50]
            text = join(["x"^n for n in (0, 1, 70_000, 5, 200_000, 3)], "\r\n")
            write(p"$dir/lines", text)
            @test reader(collect ∘ eachline, p"$dir/lines") == split(text, "\r\n")
        end
        # Were a read to hold up the collection of garbage, these would never return, as what is awaited is written after it
        Sys.iswindows() || @testset "collection during a read" for awaiting in (path -> read(path, String), path -> reader(readline, path), path -> reader(io -> read(io, String), path))
            fifo = joinpath(tmp, "fifo")
            ispath(fifo) || run(`mkfifo $fifo`)
            received = Threads.@spawn awaiting(parse(Paths.LocalFilepath, fifo))
            to = open(fifo, "w")
            sleep(0.1)
            GC.gc()
            write(to, "hello")
            close(to)
            @test fetch(received) == "hello"
        end
        Sys.iswindows() || @testset "collection during a write" for sending in (write, (path, text) -> writer(io -> write(io, text), path))
            fifo, text = joinpath(tmp, "fifo"), "x"^1_000_000 # more than a pipe holds
            sent = Threads.@spawn sending(parse(Paths.LocalFilepath, fifo), text)
            from = open(fifo)
            sleep(0.1)
            GC.gc()
            @test join(eachline(from)) == text && fetch(sent) == length(text)
            close(from)
        end
        Sys.iswindows() || @testset "a pipe" begin
            fifo, sent = joinpath(tmp, "fifo"), "line\n"^50_000
            received = Threads.@spawn reader(io -> length(collect(eachline(io))), parse(Paths.LocalFilepath, fifo))
            Paths.writer(io -> write(io, sent), parse(Paths.LocalFilepath, fifo))
            @test fetch(received) == 50_000
        end
        Sys.islinux() && @test startswith(reader(io -> read(io, String), p"/proc/self/status"), "Name:")
    end
end
