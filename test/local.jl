# The local filesystem as any POSIX system should have it: this has passed on Linux (x86-64, aarch64) and FreeBSD 14

@testset "the local filesystem on $(Sys.KERNEL)" begin
    errno(f) = try f(); 0 catch err; err.errnum end
    mktempdir() do d
        write(joinpath(d, "f"), "hello"); mkdir(joinpath(d, "dir")); symlink("f", joinpath(d, "link")); chmod(joinpath(d, "f"), 0o640)
        hardlink(joinpath(d, "f"), joinpath(d, "hard"))
        root = parse(Paths.LocalFilepath, d)
        at(s) = joinpath(root, P(s))
        for name in ("f", "dir", "link", "hard")
            ours, theirs = stat(at(name)), stat(joinpath(d, name))
            for field in (:device, :inode, :mode, :nlink, :uid, :gid, :rdev, :size, :blksize, :blocks, :mtime, :ctime)
                narrowed(value) = if field in (:device, :rdev) value % UInt32 else value end # Base keeps 32 bits of a device number
                @test narrowed(getfield(ours, field)) == narrowed(getfield(theirs, field))
            end
        end
        @test islink(lstat(at("link"))) && readlink(at("link")) == P("f") && read(at("link"), String) == "hello"
        hdl = handle(at("f"))
        @test stat(hdl).size == 5 && stat(hdl).inode == stat(joinpath(d, "f")).inode && read(hdl, String) == "hello"
        @test (endswith(sprint(show, hdl), "/f\")") || endswith(sprint(show, hdl), "/hard\")")) && isreadable(hdl) && isreadable(at("f")) && !isexecutable(at("f"))
        link = handle(at("link"); follow = false)
        @test islink(stat(link)) && readlink(link) == P("f")
        @test sort([String(basename(e)) for e in Paths.children(root)]) == ["dir", "f", "hard", "link"]
        kinds = Dict(String(basename(e)) => (isdir(e), islink(e), isfile(e)) for e in Paths.children(root))
        @test kinds["dir"] == (true, false, false) && kinds["link"] == (false, true, true) && kinds["f"] == (false, false, true)
        @test mapreducepath(_ -> 0, e -> if isfile(e) filesize(e) else 0 end, +, root) == 15
        dir = handle(at("dir"))
        write(Paths.RelativePath(dir, P("inner")), "x"); mkdir(dir, P("sub")); touch(Paths.RelativePath(dir, P("sub/t")))
        @test readdir(at("dir")) == ["inner", "sub"] && isfile(at("dir/sub/t")) && read(Paths.RelativePath(dir, P("../f")), String) == "hello"
        @test errno(() -> mkdir(at("dir"))) == Libc.EEXIST && errno(() -> rm(at("dir"))) == Libc.ENOTEMPTY && !ispath(stat(at("nope")))
        Base.rename(at("dir/inner"), at("moved")); hardlink(at("moved"), at("dir/again")); symlink(P("../moved"), at("dir/up"))
        @test read(at("dir/up"), String) == "x" && stat(at("moved")).nlink == 2
        noreplace = errno(() -> Base.rename(at("moved"), at("f"); replace = false))
        @test noreplace in (Libc.EEXIST, Libc.EOPNOTSUPP)
        @test errno(() -> open(at("f"); write = true, create = true, exclusive = true)) == Libc.EEXIST
        Paths.utime(at("f"), 1000, 2000.5); chmod(at("f"), 0o600); chmod(hdl, 0o604); Paths.utime(hdl, 5, 3000.25); chown(at("f"), -1, -1)
        @test mtime(joinpath(d, "f")) == 3000.25 && filemode(joinpath(d, "f")) & 0o777 == 0o604
        truncate(at("f"), 2)
        @test read(joinpath(d, "f"), String) == "he"
        write(at("script"), "#!/bin/sh"); chmod(at("script"), 0o755); cp(at("script"), at("copy")); cp(at("dir"), at("tree")); mv(at("tree"), at("tree2"))
        @test read(at("copy"), String) == "#!/bin/sh" && isexecutable(at("copy")) && readlink(at("tree2/up")) == P("../moved") && !ispath(at("tree"))
        mkpath(at("a/b/c")); rm(at("a"); recursive = true)
        @test !ispath(at("a"))
        jail = Paths.JailedFilesystem(at("dir"))
        J(s) = Paths.FilePath(jail, P(s))
        @test read(J("/sub/../again"), String) == "x" && errno(() -> read(J("/up"))) == Libc.ENOENT && readdir(J("/")) == ["again", "sub", "up"]
        write(J("/../escaped"), "inside")
        @test isfile(at("dir/escaped")) && !ispath(at("escaped"))
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        cp(at("dir"), p"$mem/dir"); cp(p"$mem/dir", at("back"))
        @test read(at("back/again"), String) == "x"
        foreach(close, (hdl, link, dir))
    end
end

@testset "writing the whole of a file on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, d)
        file, big = joinpath(dir, P("file")), rand(UInt8, 300_000)
        for (data, bytes) in ("text" => b"text", SubString("a text", 3) => b"text", "" => b"", big => big, [1.5 2.5; 3.5 4.5] => reinterpret(UInt8, [1.5, 3.5, 2.5, 4.5]),
                              Memory{UInt16}([1, 2]) => reinterpret(UInt8, UInt16[1, 2]), view(big, 1:2:99) => big[1:2:99], 0x0102 => reinterpret(UInt8, [0x0102]))
            @test write(file, data) == length(bytes) && read(file) == bytes
        end
        entry = only(Paths.children(dir))
        @test write(entry, "by its entry") == 12 && read(file, String) == "by its entry" && write(handle(file), "by") == 2 && read(file, String) == "by"
        @test_throws Paths.MissingPath write(joinpath(dir, P("no/file")), "x")
        @test_throws SystemError write(dir, "x")
        Sys.islinux() && @test_throws SystemError write(p"/dev/full", "x")
        cp(p"/dev/null", joinpath(dir, P("empty")))
        @test filesize(joinpath(dir, P("empty"))) == 0
        # Directories are made through links, but not where a link or a file is in the way
        mkdir(joinpath(d, "real")); symlink("real", joinpath(d, "link")); symlink("nowhere", joinpath(d, "dangling"))
        @test isdir(mkpath(joinpath(dir, P("link/a/b")))) && isdir(joinpath(d, "real", "a", "b"))
        @test_throws Paths.ExistingPath mkpath(joinpath(dir, P("dangling/a")))
        @test_throws Paths.ExistingPath mkpath(joinpath(dir, P("dangling")))
        @test_throws Exception mkpath(joinpath(dir, P("file/a")))
        cd(() -> @test(isdir(mkpath(p"here/and/there")) && isdir(mkpath(p"."))), d)
    end
end

@testset "reading a file into an array on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, d)
        file, numbers = joinpath(dir, P("file")), rand(Float32, 40, 50)
        write(file, numbers)
        for source in (file, only(Paths.children(dir)), handle(file), handle(file; read = true)), into in (zeros(Float32, 40, 50), zeros(Float32, 2000), Memory{Float32}(undef, 2000), view(zeros(Float32, 40, 60), :, 3:52), view(zeros(Float32, 80, 50), 1:2:79, :))
            @test read!(source, into) === into && vec(into) == vec(numbers)
        end
        @test read!(file, zeros(UInt8, 3)) == read(file)[1:3] && isempty(read!(file, UInt8[]))
        @test_throws EOFError read!(file, zeros(Float32, 2001))
        @test_throws Paths.MissingPath read!(joinpath(dir, P("missing")), zeros(UInt8, 1))
        Sys.islinux() && @test read!(p"/proc/cpuinfo", zeros(UInt8, 9)) == b"processor"[1:9] skip = Sys.ARCH != :x86_64
    end
end

@testset "the real path of a local path on $(Sys.KERNEL)" begin
    mktempdir() do d
        top = realpath(d)
        mkpath(joinpath(top, "a", "b")); write(joinpath(top, "a", "b", "file"), "x")
        symlink("a", joinpath(top, "link")); symlink("b/file", joinpath(top, "a", "tolink")); symlink("gone", joinpath(top, "dangling")); symlink("loop", joinpath(top, "loop"))
        for name in ("", "a", "a/b/file", "link", "link/b", "link/b/file", "a/tolink", "link/tolink")
            path = joinpath(top, name)
            @test String(realpath(parse(Paths.LocalFilepath, path))) == realpath(path)
        end
        at(name) = parse(Paths.LocalFilepath, joinpath(top, name))
        @test realpath(at("a/b")) == at("a/b") && realpath(p"/") == p"/"
        @test_throws Paths.MissingPath realpath(at("missing"))
        @test_throws Paths.MissingPath realpath(at("dangling"))
        @test_throws Paths.MissingPath realpath(at("a/b/file/under"))
        @test_throws SystemError realpath(at("loop"))
        cd(() -> @test(realpath(p"link/b") == at("a/b")), top)
        hdl = handle(at("a/b/file"))
        @test isreadable(hdl) && iswritable(hdl) && !isexecutable(hdl)
        cp(at("a/b/file"), at("copy")); write(at("empty"), ""); cp(at("empty"), at("emptied"))
        @test read(at("copy"), String) == "x" && read(at("emptied"), String) == ""
        Sys.islinux() && (cp(p"/proc/cpuinfo", at("cpuinfo")); @test countlines(at("cpuinfo")) == countlines("/proc/cpuinfo"))
    end
end

@testset "a directory is not removed through a link put in its place" begin
    mktempdir() do d
        mkdir(joinpath(d, "outside")); write(joinpath(d, "outside", "kept"), "x"); symlink("outside", joinpath(d, "link"))
        # as it is where the listing told of a directory, which has since become a link
        @test_throws Paths.MissingPath Paths.removeat(Paths.LocalFilesystem(), parse(Paths.LocalFilepath, joinpath(d, "link")).path, true, Paths.S_IFDIR)
        @test readdir(joinpath(d, "outside")) == ["kept"]
        rm(parse(Paths.LocalFilepath, joinpath(d, "link")); recursive = true)
        @test readdir(d) == ["outside"] && readdir(joinpath(d, "outside")) == ["kept"]
    end
end

@testset "a handle outlives the calls made with it" begin
    @test readlines(`$(Base.julia_cmd()) --startup-file=no --threads=4 --project=$(Base.active_project()) $(joinpath(@__DIR__, "collection.jl"))`) == []
end

@testset "reading the whole of a file on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, d)
        file = joinpath(dir, P("file"))
        for size in (0, 1, 4095, 4096, 4097, 100_000)
            bytes = rand(UInt8, size)
            write(file, bytes)
            @test read(file) == bytes && codeunits(read(file, String)) == bytes
            @test read(handle(file)) == read(handle(file; read = true)) == bytes
        end
        held = handle(file; read = true)
        @test read(held) == read(held) && length(read(held)) == 100_000
        @test_throws Exception read(dir)
        dotted = [".a", "..", "...", "..b", "."]
        mkdir(joinpath(dir, P("dots")))
        foreach(name -> name in (".", "..") || touch(joinpath(dir, P("dots"), P(name))), dotted)
        @test readdir(joinpath(dir, P("dots"))) == ["...", "..b", ".a"]
        # Files of `/proc` have no size, and give less than is asked for before they end
        Sys.islinux() && @test count(==(0x0a), read(p"/proc/cpuinfo")) == countlines("/proc/cpuinfo")
        fifo = joinpath(d, "fifo")
        run(`mkfifo $fifo`)
        sender = run(pipeline(`sh -c "echo one; sleep 0.1; echo two"`; stdout = `sh -c "cat > $fifo"`); wait = false)
        @test read(parse(Paths.LocalFilepath, fifo), String) == "one\ntwo\n"
        wait(sender)
    end
end

@testset "running code from a path on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, realpath(d))
        file, mod = joinpath(dir, P("code.jl")), Module()
        write(file, "@__FILE__")
        for source in (file, only(Paths.children(dir)), joinpath(handle(dir), P("code.jl")))
            @test Base.include(mod, source) == Base.include(identity, mod, source) == evalfile(source) == String(file)
            @test Base.IncludeInto(mod)(source) == Base.IncludeInto(mod)(identity, source) == String(file)
        end
        @test Base.include(expr -> 7, mod, file) == 7 && isnothing(include_dependency(file))
        write(file, "ARGS")
        @test evalfile(file, ["a"]) == ["a"]
        # A relative path is from the working directory, and not from beside the file that includes it
        mkdir(joinpath(dir, P("sub")))
        write(joinpath(dir, P("sub/code.jl")), "\"beside\""); write(file, "\"working\"")
        write(joinpath(dir, P("sub/outer.jl")), "include(relative)")
        Core.eval(mod, :(relative = $(p"code.jl")))
        cd(() -> @test(Base.include(mod, joinpath(dir, P("sub/outer.jl"))) == "working"), dir)
    end
end

@testset "temporary files in a path on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, d)
        @test parent(tempname(dir; suffix = ".txt")) == dir && !ispath(tempname(dir))
        made = mktempdir(dir; prefix = "made")
        @test made isa Paths.LocalFilepath && isdir(made) && parent(made) == dir && startswith(String(basename(made)), "made")
        kept = mktempdir(made -> (@test(isdir(made) && parent(made) == dir); made), dir)
        @test !ispath(kept)
        file, io = mktemp(dir)
        write(io, "text"); close(io)
        @test file isa Paths.LocalFilepath && parent(file) == dir && read(file, String) == "text"
        kept = mktemp((file, io) -> (@test(isfile(file) && isopen(io)); file), dir)
        @test !ispath(kept)
    end
end

@testset "commands redirected to and from a path on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, d)
        from, to = joinpath(dir, P("from")), joinpath(dir, P("to"))
        write(from, "text")
        julia(code) = `$(Base.julia_cmd()) --startup-file=no -e $code`
        copied, failed = julia("write(stdout, read(stdin))"), julia("print(stderr, \"oh\")")
        run(pipeline(copied; stdin = from, stdout = to))
        @test read(to, String) == "text"
        run(pipeline(copied; stdin = handle(from), stdout = to, append = true))
        @test read(to, String) == "texttext"
        run(pipeline(from, copied, to))
        @test read(to, String) == "text"
        run(pipeline(failed; stderr = to))
        @test read(to, String) == "oh"
        run(pipeline(failed; stderr = to, append = true))
        @test read(to, String) == "ohoh"
    end
end

@testset "a library, and the space on a disk, by a path on $(Sys.KERNEL)" begin
    library = parse(Paths.LocalFilepath, Libc.Libdl.dlpath("libjulia"))
    @test Libc.Libdl.dlopen(library) == Libc.Libdl.dlopen(library, Libc.Libdl.RTLD_LAZY) == Libc.Libdl.dlopen(String(library))
    @test diskstat(parent(library)).total == diskstat(String(parent(library))).total
end

@testset "a path in a call to C on $(Sys.KERNEL)" begin
    mktempdir() do d
        dir = parse(Paths.LocalFilepath, realpath(d))
        file = joinpath(dir, P("a file"))
        write(file, "x")
        for path in (file, joinpath(handle(dir), P("a file")), only(Paths.children(dir)), handle(file), convert(Paths.PlatformPath, file))
            @test (@ccall strlen(path::Cstring)::Csize_t) == ncodeunits(String(file))
            @test (@ccall wcslen(path::Cwstring)::Csize_t) == length(transcode(Cwchar_t, String(file)))
        end
        @test_throws MethodError @ccall strlen(Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/f")::Cstring)::Csize_t
    end
end
