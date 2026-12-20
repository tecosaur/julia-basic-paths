using Test
using Paths

const P = PosixPath

# The local filesystem is tested wherever it is POSIX; only Linux has a way to count the descriptors left open
const POSIX = !Sys.iswindows()
native(path::String) = replace(path, '/' => Paths.separator(Paths.PlatformPath)) # as the platform spells it
# How many descriptors are open, once those of handles that nothing holds have been closed
function openfds()
    Sys.islinux() || return 0
    GC.gc()
    length(readdir("/proc/self/fd"))
end

@testset "joinpath with pseudoparent segments" begin
    @test String(joinpath(P("/a/b/c"), P("../d"))) == "/a/b/d"
    @test String(joinpath(P("/a/b/c"), P("../../d"))) == "/a/d"
    @test String(joinpath(P("/a/b/c"), P("../../../d"))) == "/d"
    @test String(joinpath(P("/a/b/c"), P(".."))) == "/a/b"
    @test String(joinpath(P("/a"), P(".."))) == "/"
    @test String(joinpath(P("a/b"), P("../../../c"))) == "../c"
    @test String(joinpath(P("a/b"), P("../c/dd"))) == "a/c/dd"
    @test String(joinpath(P("a"), P(".."))) == "."
    @test_throws Paths.InsufficientParents joinpath(P("/"), P(".."))
    @test sprint(showerror, Paths.InsufficientParents(P("/"), 1)) == "Cannot go up 1 parent from /, which has no parents."
    @test sprint(showerror, Paths.InsufficientParents(P("/a"), 11)) == "Cannot go up 11 parents from /a, which has 1 parent."
    @test String(joinpath(P("/"), P("a"))) == "/a"
    @test String(joinpath(P("/"), P("a/b"))) == "/a/b"
    @test joinpath(WindowsPath("C:"), WindowsPath("a")) === WindowsPath("C:/a")
    @test joinpath(WindowsPath("C:"), WindowsPath("a/b")) === WindowsPath("C:/a/b")
    @test joinpath(WindowsPath("C:/a"), WindowsPath("b")) === WindowsPath("C:/a/b")
    # Parent/basename must agree with the joined string, i.e. `lastsep` is consistent
    for (a, b) in [("/a/b/c", "../d"), ("/a/b/c", "../../d"), ("/a/b/c", "../../../d"),
                   ("a/b", "../c/dd"), ("a/b/c", "../../d/e/f"), ("/", "a"), ("/", "a/b"), ("/a", "b"), ("a", "b/c")]
        joined = joinpath(P(a), P(b))
        @test joined == P(String(joined))
        @test parent(joined) == parent(P(String(joined)))
        @test basename(joined) == basename(P(String(joined)))
    end
    # A leading `..` in the first path cannot be cancelled by a `..` in the second
    for (a, b, joined) in [("..", "..", "../.."), ("..", "../c", "../../c"), ("../a", "../..", "../.."), ("../..", "../b/c", "../../../b/c"),
                           ("../a", "../b", "../b"), ("../a/b", "../../../c", "../../c")]
        @test joinpath(P(a), P(b)) == P(joined) && Paths.genericpath(joinpath(P(a), P(b))).lastsep == Paths.genericpath(P(joined)).lastsep
    end
    @test joinpath(WindowsPath("C:\\a"), WindowsPath("..")) == WindowsPath("C:\\") == parent(WindowsPath("C:\\a"))
    relative() = P(join(rand(("a", "bc", ".."), rand(1:5)), '/'))
    for _ in 1:500
        a, b = relative(), relative()
        @test joinpath(a, b) == P(String(a) * "/" * String(b))
    end
end

@testset "segment-wise prefix and suffix" begin
    @test_throws MethodError P("/a") < P("/a/b") # there is no one order of paths
    @test startswith(P("/a/b"), P("/"))
    @test startswith(P("/a/b"), P("/a"))
    @test startswith(P("/"), P("/"))
    @test !startswith(P("foobar"), P("foo"))
    @test !startswith(P("a/b"), P("/a"))
    @test endswith(P("/a/b"), P("b"))
    @test endswith(P("/a/b"), P("a/b"))
    @test !endswith(P("foobar"), P("bar"))
    @test endswith(P("/a/b"), P("/a/b")) && !endswith(P("b"), P("a/b")) && !startswith(P("/a"), P("/a/b")) && startswith(P("a/b/c"), P("a/b"))
    @test startswith(WindowsPath("C:\\Users\\ada"), WindowsPath("C:\\Users")) && !startswith(WindowsPath("C:\\Users2"), WindowsPath("C:\\Users"))
    @test startswith(WindowsPath("C:\\Users"), WindowsPath("C:\\")) && endswith(WindowsPath("C:\\Users\\ada"), WindowsPath("Users\\ada"))
    @test startswith(p"/a/b", p"/a") && !startswith(p"/ab", p"/a")
end

@testset "a path has as many segments as it iterates" begin
    for path in (P("/"), P("/a/b"), P("a/b"), P("."), P("../a"), WindowsPath("C:\\Users\\ada"), WindowsPath("C:\\"), WindowsPath("a\\b"))
        @test length(path) == length(collect(path)) == count(Returns(true), path)
    end
    @test collect(P("/")) == ["/"] && collect(P("/a/b")) == ["/", "a", "b"] && collect(P("a/b")) == ["a", "b"]
    @test collect(WindowsPath("C:\\Users\\ada")) == ["C:\\", "Users", "ada"] && collect(WindowsPath("C:\\")) == [String(WindowsPath("C:\\"))]
end

@testset "a Windows path rooted on no drive" begin
    path = WindowsPath("/srv/data")
    @test String(path) == "\\srv\\data" && isabsolute(path) && root(path) == WindowsPath("\\") && String(root(path)) == "\\"
    @test collect(path) == ["\\", "srv", "data"] && parent(path) == WindowsPath("\\srv") && basename(path) == "data" && length(path) == 3
    @test WindowsPath("\\") == WindowsPath("/") && String(WindowsPath("/")) == "\\" && isnothing(parent(WindowsPath("/")))
    @test String(joinpath(WindowsPath("/srv"), WindowsPath("x/y"))) == "\\srv\\x\\y" && WindowsPath("/srv/../x") == WindowsPath("/x")
    @test WindowsPath("/..") == WindowsPath("/") && !isabsolute(WindowsPath("srv/data")) && splitdrive(path) == ("", path)
    @test_throws Paths.AbsolutePathError joinpath(WindowsPath("C:/a"), WindowsPath("/b"))
    @test String(p"/srv/data"win) == "\\srv\\data" && startswith(path, WindowsPath("/srv")) && !startswith(path, WindowsPath("srv"))
    @test String(WindowsPath("C:/x")) == "C:\\x" && String(WindowsPath("//server/share/x")) == "\\\\server\\share\\x"
end

@testset "an invalid segment is returned, not thrown" begin
    invalid(P, segment, multipart...) = Paths.validate_path(Paths.InvalidSegment{PosixPath}, P, segment, multipart...)
    for P in (PosixPath, WindowsPath)
        @test isnothing(invalid(P, "name", false))
        @test invalid(P, "", false) isa Paths.InvalidSegment{PosixPath}
        @test invalid(P, "..", false) isa Paths.InvalidSegment{PosixPath}
        @test isnothing(invalid(P, "a/b"))
    end
    for segment in ("CON", "name.", "a<b", "a\\b")
        @test invalid(WindowsPath, segment, false) isa Paths.InvalidSegment{PosixPath}
        @test_throws Paths.InvalidSegment{WindowsPath} Paths.validate_path(WindowsPath, segment, false)
    end
    @test isnothing(invalid(WindowsPath, "a\\b"))
end

@testset "broadcasting treats a path as a scalar" begin
    p = P("/a/b")
    @test (identity.(p)) === p
    @test length.([p, p]) == [3, 3]
end

@testset "Cmd and C interop" begin
    p = P("/tmp/x")
    @test `ls $p`.exec == ["ls", "/tmp/x"]
    @test `ls $([p, p])`.exec == ["ls", "/tmp/x", "/tmp/x"]
    @test unsafe_string(Base.unsafe_convert(Cstring, Base.cconvert(Cstring, p))) == "/tmp/x"
    here = parse(Paths.LocalFilepath, pwd())
    @test `ls $here`.exec == ["ls", String(here.path)]
    @test `ls $([here, here])`.exec == ["ls", String(here.path), String(here.path)]
end

@testset "where a handle, a path from one, and an entry are" begin
    mktempdir() do tmp
        dir = realpath(tmp)
        mkdir(joinpath(dir, "sub"))
        write(joinpath(dir, "sub", "a b.txt"), "x")
        hdl = handle(parse(Paths.LocalFilepath, dir))
        within = p"$hdl/sub/a b.txt"
        file = joinpath(dir, "sub", "a b.txt")
        @test convert(Paths.LocalFilepath, within) == parse(Paths.LocalFilepath, file)
        @test String(hdl) == dir
        @test String(within) == file
        @test `ls $hdl $within`.exec == ["ls", dir, file]
        @test "$hdl, $within" == "$dir, $file"
        for entry in Paths.children(p"$hdl/sub")
            @test convert(Paths.LocalFilepath, entry) == parse(Paths.LocalFilepath, file)
            @test String(entry) == "$entry" == file
            @test `ls $entry`.exec == ["ls", file]
            @test read(convert(Paths.LocalFilepath, entry), String) == "x"
        end
        kept = only(collect(Paths.children(p"$hdl/sub")))
        @test basename(kept) == "a b.txt" && isfile(kept)
        @test sprint(show, kept) == "Entry(\"a b.txt\")" && kept isa Paths.Entry
        if POSIX # an entry outlives its reader, by the path or handle that the listing began from
            @test String(kept) == file && filesize(kept) == 1
            @test open(io -> read(io, String), kept) == "x" && read(handle(kept; read = true), String) == "x"
            @test joinpath(kept) == within && parent(kept) == p"$hdl/sub"
            listed = only(collect(Paths.children(parse(Paths.LocalFilepath, joinpath(dir, "sub")))))
            @test joinpath(listed) == parse(Paths.LocalFilepath, file) && filesize(listed) == 1
            @test only(map(basename, Paths.children(only(e for e in collect(Paths.children(hdl)) if isdir(e))))) == "a b.txt"
            cd(dir) do
                near = only(collect(Paths.children(p"sub")))
                @test isabsolute(joinpath(near)) && String(near) == file
            end
            close(hdl)
            @test_throws "has been closed" stat(kept)
            @test filesize(listed) == 1
        end
        close(hdl)
        @test_throws ArgumentError String(hdl)
    end
end

POSIX && @testset "a handle is not passed on to a command" begin
    mktempdir() do dir
        write(joinpath(dir, "file"), "x")
        kept(hdl) = !iszero(ccall(:fcntl, Cint, (RawFD, Cint), hdl.fd, 1) & 1) # F_GETFD, FD_CLOEXEC
        here = handle(parse(Paths.LocalFilepath, dir))
        file = handle(p"$here/file"; read = true)
        @test kept(here) && kept(file)
        @test kept(Paths.reopen(file, Base.Filesystem.JL_O_WRONLY))
        @test read(file, String) == "x"
    end
end

@testset "a handle for as long as it is needed" begin
    memory = Paths.root(Paths.MemoryFilesystem())
    write(p"$memory/file", "abc")
    kept = handle(memory) do dir
        @test isopen(dir) && read(p"$dir/file", String) == "abc"
        dir
    end
    @test !isopen(kept) && handle(isdir, memory) && handle(hdl -> read(hdl, String), p"$memory/file"; read = true) == "abc"
    @test_throws Paths.MissingPath handle(isdir, p"$memory/nope")
    held = handle(memory)
    @test handle(hdl -> hdl === held, held) && isopen(held)
    thrown = try handle(hdl -> (global leaked = hdl; error("within")), memory) catch err; err end
    @test thrown isa ErrorException && !isopen(leaked)
    POSIX && mktempdir() do tmp
        before = openfds()
        @test handle(dir -> filesize(p"$dir/file"), (write(joinpath(tmp, "file"), "abcd"); parse(Paths.LocalFilepath, tmp))) == 4
        @test openfds() == before
    end
end

struct Shelf <: Paths.AbstractFilesystem{Paths.PathHandle{Shelf, PosixPath}}
    books::Dict{String, String}
end

function Base.stat(shelf::Shelf, path::PosixPath)
    String(path) == "/" && return Paths.FileStatus(:directory)
    book = get(shelf.books, String(basename(path)), nothing)
    if isnothing(book) || parent(path) != P("/") Paths.FileStatus(:absent) else Paths.FileStatus(:file; size = ncodeunits(book), mtime = 7.5) end
end
Base.open(shelf::Shelf, path::PosixPath; kwargs...) = IOBuffer(shelf.books[String(basename(path))])
function Paths.children(shelf::Shelf, path::PosixPath)
    String(path) == "/" || return
    handle(shelf, path) => sort!(collect(keys(shelf.books)))
end

@testset "what a path is, as a filesystem tells it" begin
    file, dir, link, absent = Paths.FileStatus(:file; size = 3, mtime = 2.5), Paths.FileStatus(:directory), Paths.FileStatus(:link), Paths.FileStatus(:absent)
    @test isfile(file) && !isdir(file) && !islink(file) && ispath(file) && filesize(file) == 3 && mtime(file) == ctime(file) == 2.5
    @test isdir(dir) && !isfile(dir) && islink(link) && !ispath(absent) && !isfile(absent) && !isdir(absent)
    @test uperm(file) == 0x06 && gperm(file) == operm(file) == 0x04 && uperm(dir) == 0x07 && filemode(link) & 0o777 == 0o777
    @test uperm(Paths.FileStatus(:file; permissions = 0o400)) == 0x04 && !issetuid(file) && !issticky(dir)
    @test isnothing(Paths.fileid(file)) && file isa Paths.AbstractStatus
    @test_throws ArgumentError Paths.FileStatus(:socket)
    memory = Paths.root(Paths.MemoryFilesystem())
    write(p"$memory/a", "x"); hardlink(p"$memory/a", p"$memory/b"); write(p"$memory/c", "x")
    @test Paths.fileid(stat(p"$memory/a")) == Paths.fileid(stat(p"$memory/b")) != Paths.fileid(stat(p"$memory/c"))
    @test Paths.fileid(stat(p"$memory/a")) isa Tuple{UInt, UInt} && isnothing(Paths.fileid(stat(p"$memory/nope")))
    shelf = Shelf(Dict("moby" => "call me", "emma" => "handsome"))
    books = Paths.root(shelf)
    @test stat(p"$books/moby") isa Paths.FileStatus && isfile(p"$books/moby") && isdir(books) && !ispath(p"$books/nope") && !ispath(p"$books/moby/x")
    @test filesize(p"$books/moby") == 7 && mtime(p"$books/emma") == 7.5 && read(p"$books/emma", String) == "handsome" && readdir(books) == ["emma", "moby"]
    @test_throws Paths.MissingPath filesize(p"$books/nope")
    @test filesize(handle(p"$books/moby")) == 7 && samefile(handle(p"$books/moby"), handle(p"$books/moby"))
    @test mapreducepath(_ -> 0, filesize, +, books) == 15 && !ismount(books)
    cp(books, p"$memory/shelf")
    @test read(p"$memory/shelf/moby", String) == "call me" && readdir(p"$memory/shelf") == ["emma", "moby"]
    merged = Paths.root(Paths.MergedFilesystem(Paths.filesystem(memory), shelf))
    @test readdir(merged) == ["a", "b", "c", "emma", "moby", "shelf"] && filesize(p"$merged/emma") == 8 && read(p"$merged/moby", String) == "call me"
    @test stat(p"$merged/emma") isa Paths.PosixStat && isfile(p"$merged/emma") && mtime(p"$merged/emma") == 7.5
    @test read(p"$(Paths.root(Paths.ReadOnlyFilesystem(shelf)))/emma", String) == "handsome"
end

@testset "how an operation fails" begin
    memory = Paths.MemoryFilesystem()
    filesystems = Any[Paths.root(memory), Paths.root(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem()))]
    POSIX && push!(filesystems, parse(Paths.LocalFilepath, mktempdir()), Paths.root(Paths.JailedFilesystem(parse(Paths.LocalFilepath, mktempdir()))))
    thrown(f) = try f(); nothing catch err; err end
    for dir in filesystems
        mkdir(p"$dir/sub"); write(p"$dir/sub/file", "x")
        for f in (() -> read(p"$dir/nope"), () -> readdir(p"$dir/nope/x"), () -> rm(p"$dir/nope"), () -> mkdir(p"$dir/nope/x"),
                  () -> filesize(p"$dir/nope"), () -> Base.rename(p"$dir/nope", p"$dir/y"), () -> read(p"$dir/sub/file/x"))
            err = thrown(f)
            @test err isa Paths.MissingPath && err isa Paths.FilesystemError && err.errnum in (Libc.ENOENT, Libc.ENOTDIR)
            @test occursin("nope", err.path) || endswith(err.path, "x")
        end
        for f in (() -> mkdir(p"$dir/sub"), () -> open(p"$dir/sub/file"; write = true, create = true, exclusive = true),
                  () -> Base.rename(p"$dir/sub/file", p"$dir/sub"; replace = false))
            err = thrown(f)
            @test err isa Paths.ExistingPath && err.errnum == Libc.EEXIST
        end
        notempty = thrown(() -> rm(p"$dir/sub"))
        @test notempty isa SystemError && notempty.errnum == Libc.ENOTEMPTY && occursin("sub", sprint(showerror, notempty))
        @test !ispath(p"$dir/nope") && !ispath(stat(p"$dir/sub/file/x"))
    end
    for (from, to) in Iterators.product(filesystems, filesystems)
        Paths.filesystem(from) === Paths.filesystem(to) && continue
        across = thrown(() -> Base.rename(p"$from/sub/file", p"$to/moved"))
        @test across isa SystemError && across.errnum == Libc.EXDEV
        @test thrown(() -> hardlink(p"$from/sub/file", p"$to/linked")).errnum == Libc.EXDEV
    end
    readonly = Paths.root(Paths.ReadOnlyFilesystem(memory))
    refused = thrown(() -> write(p"$readonly/new", "x"))
    @test refused isa Paths.UnsupportedOperation && refused.errnum == Libc.EROFS && refused.operation == "open" && refused.path == "/new"
    @test thrown(() -> symlink(P("x"), p"$(Paths.root(Paths.MergedFilesystem(memory)))/link")) isa Paths.UnsupportedOperation
    chmod(p"$(Paths.root(memory))/sub/file", 0o000)
    denied = thrown(() -> read(p"$(Paths.root(memory))/sub/file"))
    @test denied isa Paths.PermissionDenied && denied.errnum == Libc.EACCES
    @test sprint(showerror, Paths.MissingPath("open", P("/a/b"))) == "MissingPath: open \"/a/b\": $(Libc.strerror(Libc.ENOENT))"
    @test sprint(showerror, Paths.ExistingPath("mkdir", "")) == "ExistingPath: mkdir: $(Libc.strerror(Libc.EEXIST))"
    @test Paths.MissingPath("open", "/a").errnum == Libc.ENOENT && Paths.UnsupportedOperation("rm", "/a").errnum == Libc.EOPNOTSUPP
    @test Paths.failure("rm", "/a", Libc.ENOTDIR) == Paths.MissingPath("rm", "/a", Libc.ENOTDIR)
    @test Paths.failure("rm", "/a", Libc.EXDEV) isa SystemError && Paths.failure("rm", P("/a"), Libc.EPERM) isa Paths.PermissionDenied
end

@testset "where a filesystem is mounted" begin
    mem = Paths.root(Paths.MemoryFilesystem())
    mkdir(p"$mem/dir")
    @test ismount(mem) && !ismount(p"$mem/dir") && !ismount(p"$mem/missing")
    mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, tmp)
        symlink(p"/", p"$dir/link")
        @test ismount(root(dir)) && !ismount(dir) && !ismount(p"$dir/missing") && !ismount(p"$dir/link")
    end
    Sys.islinux() && @test ismount(p"/proc")
    Sys.islinux() && @test (top = handle(p"/"); found = ismount(p"$top/proc"); close(top); found)
end

@testset "what a link is made to point to" begin
    fs, elsewhere = Paths.MemoryFilesystem(), Paths.MemoryFilesystem()
    mem = Paths.root(fs)
    write(p"$mem/file", "here")
    @test symlink(P("file"), p"$mem/beside") == p"$mem/beside" && readlink(p"$mem/beside") == P("file")
    @test readlink(symlink(p"$mem/file", p"$mem/absolute")) == P("/file") && read(p"$mem/absolute", String) == "here"
    dir = handle(mem)
    @test read(symlink(P("file"), p"$dir/within"), String) == "here"
    close(dir)
    mkdir(p"$mem/sub")
    sub = handle(p"$mem/sub")
    @test readlink(symlink(p"$mem/file", p"$sub/out")) == P("/file") && !ismount(p"$sub/out") && !ismount(p"$sub/missing")
    @test_throws ArgumentError symlink(p"$(Paths.root(elsewhere))/file", p"$sub/other")
    close(sub)
    @test_throws ArgumentError symlink(p"$(Paths.root(elsewhere))/file", p"$mem/other")
    @test_throws ArgumentError symlink(WindowsPath("file"), p"$mem/other")
    @test_throws MethodError symlink("file", p"$mem/other")
    @test !ispath(lstat(p"$mem/other"))
    mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, tmp)
        write(p"$dir/file", "here")
        made = try symlink(p"file", p"$dir/beside"); symlink(p"$dir/file", p"$dir/absolute"); true catch; Sys.iswindows() || rethrow(); false end # on Windows, needs developer mode or privilege
        made && @test read(p"$dir/beside", String) == read(p"$dir/absolute", String) == "here"
        @test_throws ArgumentError symlink(p"$mem/file", p"$dir/other")
    end
end

@testset "parent preserves segment structure" begin
    @test String(parent(parent(P("/a/b/c")))) == "/a"
    @test String(parent(parent(parent(P("/a/b/c"))))) == "/"
    @test String(parent(parent(P("a/b/c")))) == "a"
    @test String(parent(parent(parent(P("a/b/c"))))) == "."
    @test basename(parent(P("/a/bb/c"))) == "bb"
    @test basename(P("/a.txt")) == "a.txt"
    @test basename(P("/")) == "/"
    @test basename(P("a")) == "a"
end

@testset "construction normalises" begin
    @test String(P("a//b/./c/../d/")) == "a/b/d"
    @test String(P("/..")) == "/"
    @test String(P("/a/../..")) == "/"
    @test String(P("../../a")) == "../../a"
    @test String(P("a/../..")) == ".."
    @test String(P("a/../../b")) == "../b"
    @test String(P("./")) == "."
    @test String(P("")) == "."
    @test String(P("/")) == "/"
    @test String(P("a/b/")) == "a/b"
    @test String(parse(P, SubString("/x/y/../z"))) == "/x/z"
    @test P(SubString("/a//b/../c")) === P("/a/c")
    @test isabsolute(P(SubString("/a")))
    @test_throws Paths.InvalidSegment P("a/b\0c")
    for s in ["/a/b/c", "a/b/c", "/", ".", "..", "../a", "a"]
        p = P(s)
        @test p == P(String(p))
        @test parent(p) == parent(P(String(p)))
        @test isnothing(parent(p)) || String(parent(p)) == String(parent(P(String(p))))
        @test basename(p) == basename(P(String(p)))
        @test length(p) == length(P(String(p)))
    end
    W = WindowsPath
    @test String(W("C:/a/../b")) == "C:\\b"
    @test String(W("C:\\a\\..")) == "C:"
    @test String(W("a/b\\..\\c")) == "a\\c"
    @test String(W("//server/share/x/../y")) == "\\\\server\\share\\y"
    @test_throws Paths.InvalidSegment W("C:/a/CON")
    for text in ("C:foo", "C:foo\\bar", "C:..", "\\\\?\\C:foo") # from the working directory of the drive
        @test_throws "working directory of drive" W(text)
        @test_throws "working directory of drive" Paths.steps(W, text)
    end
    @test W(SubString("C:/a/../b")) === W("C:\\b")
    @test splitdrive(W("C:/a/b")) == ("C:", W("a/b"))
    @test splitdrive(W("a/b")) == ("", W("a/b"))
    @test splitdrive(W("C:")) == ("C:", W("."))
    @test splitdrive(W("//server/share/x")) == ("\\\\server\\share", W("x"))
end

@testset "joinpath surplus parents" begin
    @test String(joinpath(P("a"), P("../.."))) == ".."
    @test String(joinpath(P("a/b"), P("../../.."))) == ".."
    @test String(joinpath(P("a"), P("../../b/c"))) == "../b/c"
    @test basename(joinpath(P("a"), P("../../b/c"))) == "c"
    @test String(parent(joinpath(P("a"), P("../../b/c")))) == "../b"
end

@testset "construction from components" begin
    @test String(P(["/", "a", "b"])) == "/a/b"
    @test String(P(["a", "b"])) == "a/b"
    @test String(P(["..", "a"])) == "../a"
    @test String(P([SubString("a"), "b"])) == "a/b"
    @test basename(P(["a", "bb", "c"])) == "c"
    @test String(parent(P(["a", "bb", "c"]))) == "a/bb"
    @test_throws Paths.EmptyPath P(String[])
    @test_throws Paths.InvalidSegment P(["a", "b\0"])
    @test_throws Paths.InvalidSegment P(["a", ".."])
    @test_throws Paths.InvalidSegment P(["a", "."])
    @test String(WindowsPath(["C:", "a", "b"])) == "C:\\a\\b"
end

@testset "already-normalised input is returned as-is" begin
    s = "/home/user/file.jl"
    @test String(P(s)) === s
    @test String(P("../a/b")) !== nothing
    @test_throws Paths.InvalidSegment P("/home/u\0ser")
end

@testset "literals cannot go above their root" begin
    expand(literal, flags...) = macroexpand(@__MODULE__, Expr(:macrocall, Symbol("@p_str"), LineNumberNode(0), literal, flags...))
    for literal in ["/..", "/a/../..", "/a/b/../../../c", "//.."]
        @test_throws ArgumentError expand(literal)
        @test_throws ArgumentError expand(literal, "posix")
    end
    @test_throws ArgumentError expand("C:/..", "win")
    @test_throws ArgumentError expand("C:/a/../..", "win")
    @test p"/a/.." === p"/"
    @test p"/a/../b" === p"/b"
    @test p"//a" === p"/a"
    @test String(p"../..") == native("../..")
    @test p"C:/a/.."win === WindowsPath("C:")
    @test p"C:/a/b"win === WindowsPath("C:/a/b")
    root, up = p"/", ".."
    @test_throws Paths.InsufficientParents p"$root/.."
    @test_throws Paths.InvalidSegment p"$root/$up"
    @test String(P("/..")) == String(parse(P, "/a/../..")) == "/"
end

@testset "joining several paths at once" begin
    @test joinpath(P("/a"), P("b"), P("c/d")) === P("/a/b/c/d")
    @test joinpath(P("/"), P("a"), P("b")) === P("/a/b") && joinpath(P("a"), P("b"), P("c"), P("d")) === P("a/b/c/d")
    @test parent(joinpath(P("/a"), P("b"), P("c"))) === P("/a/b") && basename(joinpath(P("/a"), P("b"), P("c/d"))) == "d"
    @test joinpath(P("/a/b"), P(".."), P("c")) === P("/a/c") && joinpath(P("/a"), P("b"), P("../c")) === P("/a/c")
    @test joinpath(P("."), P("a"), P("b")) === P("a/b") && joinpath(P("a"), P("."), P("b")) === P("a/b")
    @test_throws Paths.AbsolutePathError joinpath(P("/a"), P("b"), P("/c"))
    @test joinpath(WindowsPath("C:/a"), WindowsPath("b"), WindowsPath("c")) === WindowsPath("C:/a/b/c")
    @test joinpath(WindowsPath("C:/"), WindowsPath("a"), WindowsPath("b")) === WindowsPath("C:/a/b")
    @test joinpath(P("/a")) === P("/a")
    @test_throws ArgumentError joinpath(P("a"), WindowsPath("b"))
    @test_throws ArgumentError joinpath(Paths.FilePath(Paths.MemoryFilesystem(), P("/a")), WindowsPath("b"), WindowsPath("c"))
    several(dir, a, b, c) = joinpath(dir, a, b, c)
    for (dir, K) in ((p"/srv", Paths.pathtype(p"/srv")), (WindowsPath("C:/srv"), WindowsPath), (P("/srv"), P))
        a, b, c = K("a"), K("b"), K("c") # made beforehand: making a `WindowsPath` allocates, and is not what is counted
        @test String(several(dir, a, b, c)) == String(joinpath(joinpath(joinpath(dir, a), b), c))
        @test (@allocations several(dir, a, b, c)) == 1
    end
end

@testset "a path from another" begin
    same(path, text) = (parsed = parse(typeof(path), text); path == parsed && Paths.genericpath(path).lastsep == Paths.genericpath(parsed).lastsep)
    @test same(relpath(P("/a/b/c"), P("/a")), "b/c") && same(relpath(P("/a"), P("/a/b/c")), "../..") && same(relpath(P("/a/b"), P("/a/b")), ".")
    @test same(relpath(P("/a/b"), P("/a/c/d")), "../../b") && same(relpath(P("/ab"), P("/a")), "../ab") && same(relpath(P("/a"), P("/ab/c")), "../../a")
    @test same(relpath(P("/a"), P("/")), "a") && same(relpath(P("/"), P("/a")), "..") && same(relpath(P("/"), P("/")), ".")
    @test same(relpath(P("a/b"), P("a")), "b") && same(relpath(P("a"), P(".")), "a") && same(relpath(P("."), P("a/b")), "../..")
    @test same(relpath(P("../x"), P("y")), "../../x") && same(relpath(P("../x"), P("../y")), "../x") && same(relpath(P("../x/y"), P("..")), "x/y")
    @test_throws Paths.UnrelatedPaths relpath(P("/a"), P("a"))
    @test_throws "one is absolute and the other is relative" relpath(P("a"), P("/a"))
    @test_throws "../b starts with more `..` segments than a" relpath(P("a"), P("../b"))
    W = WindowsPath
    @test same(relpath(W("C:\\a\\b"), W("C:\\a")), "b") && same(relpath(W("C:\\a"), W("C:\\b\\c")), "..\\..\\a") && same(relpath(W("C:\\"), W("C:\\a")), "..")
    @test_throws "they have different roots" relpath(W("C:\\a"), W("D:\\a"))
    names = ("a", "b", "ab", "c.d")
    function pick(rooted)
        segments = rand(names, rand(0:4))
        if rooted P("/" * join(segments, '/')) elseif isempty(segments) P(".") else P(join(segments, '/')) end
    end
    for rooted in (true, false), _ in 1:200
        path, start = pick(rooted), pick(rooted)
        rooted || rand(Bool) || (path = joinpath(P(".."), path))
        @test joinpath(start, relpath(path, start)) == path
    end
    fs = Paths.MemoryFilesystem()
    @test relpath(Paths.FilePath(fs, P("/a/b")), Paths.FilePath(fs, P("/a"))) == P("b")
    @test_throws ArgumentError relpath(Paths.FilePath(fs, P("/a/b")), Paths.FilePath(Paths.MemoryFilesystem(), P("/a")))
end

@testset "another extension for a name" begin
    same(path, text) = (parsed = parse(typeof(path), text); path == parsed && Paths.genericpath(path).lastsep == Paths.genericpath(parsed).lastsep)
    @test same(withext(P("a/b.txt"), "md"), "a/b.md") && same(withext(P("a/b.txt"), ".md"), "a/b.md") && same(withext(P("a/b.txt"), ""), "a/b")
    @test same(withext(P("a/b"), "md"), "a/b.md") && same(withext(P("a.tar.gz"), "zip"), "a.tar.zip") && same(withext(P("/x.y/z"), "w"), "/x.y/z.w")
    @test same(withext(P("a/.bashrc"), "bak"), "a/.bashrc.bak") && same(withext(P(".bashrc"), ""), ".bashrc") && same(withext(P("../b.c"), "d"), "../b.d")
    @test same(withext(WindowsPath("C:\\a\\b.txt"), "md"), "C:\\a\\b.md")
    for nameless in (P(".."), P("."), P("/"), P("../.."))
        @test_throws ArgumentError withext(nameless, "md")
    end
    @test_throws Paths.InvalidSegment withext(P("a/b.txt"), "m/d")
    @test_throws Paths.InvalidSegment withext(WindowsPath("C:\\a\\b.txt"), "md.")
    fs = Paths.MemoryFilesystem()
    @test withext(Paths.FilePath(fs, P("/a/b.txt")), "md") == Paths.FilePath(fs, P("/a/b.md"))
end

@testset "what a literal is read as" begin
    expanded(text, flag = "") = macroexpand(@__MODULE__, Expr(:macrocall, Symbol("@p_str"), LineNumberNode(1, :none), text, flag))
    a, b, dir = "re", "port", p"/srv"
    @test p"$a$b"posix === P("report") && p"$a-$b.txt"posix === P("re-port.txt") && p"$dir/$a$b" == p"/srv/report"
    @test p"a/\$b"posix === P("a/\$b") && String(p"a\tb"posix) == "a\\tb" && String(p"cost\$"posix) == "cost\$"
    @test p"/$a"posix === P("/re") && p"$a/"posix === P("re") && p"$a//$b"posix === P("re/port") && p"/"posix === P("/")
    @test String(p"~") == homedir() && p"~/$a" == Paths.LocalFilepath(joinpath(homedir(), "re"))
    @test p"C:\Users\name"win === WindowsPath("C:\\Users\\name") === p"C:/Users/name"win && p"C:\\"win === WindowsPath("C:\\")
    @test p"\\server\share\file"win === WindowsPath("\\\\server\\share\\file") && p"\Users"win === WindowsPath("\\Users")
    @test_throws ArgumentError expanded("C:\\..\\up", "win")
    for (text, flag) in (("", ""), ("~/a", "posix"), ("@/a", "win"), ("~user/a", ""), ("@pkg/a", ""), ("a", "nt"), ("/a/../..", ""))
        @test_throws ArgumentError expanded(text, flag)
    end
    @test_throws Paths.InvalidSegment expanded("a/CON/b", "win")
    @test_throws Paths.InvalidSegment expanded("a/\0b", "win")
    @test expanded("/usr/lib") === p"/usr/lib" && expanded("a/b", "posix") === P("a/b")
    onto(dir, a, b, c) = p"$dir/$a/$b/$c"
    onto(dir, "x", "y", "z")
    @test (@inferred onto(dir, "x", "y", "z")) == p"/srv/x/y/z" && (@allocations onto(dir, "x", "y", "z")) == 1
    named(dir, name) = p"$dir/sub/$name.csv"
    named(dir, "x")
    @test (@inferred named(dir, "x")) == p"/srv/sub/x.csv" && (@allocations named(dir, "x")) == 2
    @test (@inferred ((a, b) -> p"$a/x/$b"posix)("u", "v")) === P("u/x/v")
    within(dir) = first(Paths.shorthand("@./x", Module(), LineNumberNode(1, Symbol(joinpath(dir, "file.jl")))))
    @test within(joinpath(first(DEPOT_PATH), "packages", "X")) == Expr(:call, :depot_locate, Paths.PlatformPath(["packages", "X"]))
    @test within(first(DEPOT_PATH) * "2/packages/X") == Paths.LocalFilepath(first(DEPOT_PATH) * "2/packages/X")
end

@testset "literals that begin with a filesystem" begin
    fs, name = Paths.MemoryFilesystem(), "notes"
    @test root(fs) === Paths.FilePath(fs, P("/")) && p"$fs" === p"$fs/" === root(fs) && root(root(fs)) === root(fs)
    @test (@inferred root(fs)) isa Paths.MemoryFilepath && root(Paths.LocalFilesystem()) === p"/"
    @test p"$fs/a/$name.txt" === Paths.FilePath(fs, P("/a/notes.txt"))
    @test (@inferred ((fs, name) -> p"$fs/a/$name")(fs, name)) isa Paths.MemoryFilepath
    mkdir(p"$fs/a"); write(p"$fs/a/$name.txt", "kept")
    @test read(p"$fs/a/notes.txt", String) == "kept" && readdir(p"$fs") == ["a"]
    @test p"$(Paths.LocalFilesystem())/usr" === p"/usr"
    @test_throws ArgumentError p"$fs/a"posix
    @test_throws ArgumentError p"a/$fs"
    @test_throws Paths.InsufficientParents p"$fs/.."
end

@testset "literals that begin with a handle" begin
    mem = Paths.FilePath(Paths.MemoryFilesystem(), P("/"))
    mkpath(p"$mem/logs/old"); write(p"$mem/logs/today.log", "started"); write(p"$mem/logs/old/first.log", "long ago")
    logs, name, segs, bad, etc = handle(p"$mem/logs"), "today", ["old", "first.log"], "a/b", P("/etc")
    @test p"$logs" === logs
    @test p"$logs/today.log" isa Paths.RelativePath{typeof(logs), P}
    @test read(p"$logs/today.log", String) == read(p"$logs/$name.log", String) == "started"
    @test read(p"$logs/$segs", String) == read(p"$logs/old/first.log", String) == "long ago"
    @test read(p"$logs/old/../today.log", String) == "started"
    old = p"$logs/old"
    @test read(p"$old/first.log", String) == read(joinpath(old, P("first.log")), String) == "long ago"
    @test read(joinpath(logs, P("old"), P("first.log")), String) == "long ago"
    @test isdir(p"$logs/old") && !ispath(p"$logs/missing")
    write(p"$logs/new.log", "added")
    @test read(p"$mem/logs/new.log", String) == "added"
    @test_throws Paths.InvalidSegment p"$logs/$bad"
    @test_throws ArgumentError p"$logs/$etc"
    @test_throws ArgumentError p"$logs/x"posix
    @test_throws ArgumentError p"pre$logs/x"
    @test_throws ArgumentError p"$mem/$logs"
    mktempdir() do dir
        write(joinpath(dir, "note"), "local")
        here = handle(Paths.LocalFilepath(dir))
        @test p"$here/note" isa Paths.RelativePath{Paths.LocalFileHandle, Paths.PlatformPath}
        @test read(p"$here/note", String) == "local" && filesize(p"$here/note") == 5
        close(here)
    end
end

@testset "literal interpolation" begin
    dir, name, segs, bad, num = p"/srv/data", "report", ["a", "b"], "a/b", 1
    @test String(p"$dir/$name") == native("/srv/data/report")
    @test String(p"$dir/sub/$(name).csv") == native("/srv/data/sub/report.csv")
    @test String(p"$dir/../$name") == native("/srv/report")
    @test String(p"$dir/$segs/$name") == native("/srv/data/a/b/report")
    @test String(p"$name") == "report"
    @test_throws Paths.InvalidSegment p"$dir/$bad"
    @test_throws ArgumentError p"$dir/$num"
    win = p"C:/x"win
    @test p"$win/y" === WindowsPath("C:/x/y")
    @test_throws Union{ArgumentError, Paths.AbsolutePathError} p"$dir/$win"
    @test_throws ArgumentError p"$win/y"posix
    pure, rel = P("/a"), p"x/y"
    @test p"$pure/b/$name" === P("/a/b/report")
    @test p"$pure/b"posix === P("/a/b")
    @test p"$dir/$rel" == p"/srv/data/x/y"
    @test_throws ArgumentError p"$pure/$rel"
    @test_throws ArgumentError joinpath(pure, rel)
    @test_throws ArgumentError p"pre$dir"
    @test_throws ArgumentError p"$dir$name"
    @test_throws ArgumentError p"$dir/pre$segs"
    fs = Paths.MemoryFilesystem()
    mroot = Paths.MemoryFilepath(fs, "/")
    @test p"$mroot/output/$name.txt" == Paths.MemoryFilepath(fs, "/output/report.txt")
    @test p"$mroot/$segs" isa Paths.MemoryFilepath
    @test_throws ArgumentError p"$mroot/$dir"
    @test_throws ArgumentError p"$mroot/x"posix
    @test_throws ArgumentError p"$dir/x"posix
    @test p"$(convert(Paths.PlatformPath, dir))/x" isa Paths.PlatformPath && p"$name/x"posix === P("report/x")
    @test_throws ArgumentError p"$mroot/$rel"
    @test_throws Paths.InvalidSegment p"$mroot/$bad"
    located(base, leaf) = p"$base/sub/$leaf"
    @test (@inferred located(dir, name)) == p"/srv/data/sub/report"
    @test (@inferred located(mroot, name)) isa Paths.MemoryFilepath
end

@testset "one path type for every filesystem" begin
    handleof(::Paths.AbstractResolvable{H}) where {H} = H
    fs, other = Paths.MemoryFilesystem(), Paths.MemoryFilesystem()
    M(s) = Paths.MemoryFilepath(fs, s)
    @test supertype(Paths.LocalFilesystem) == Paths.AbstractFilesystem{Paths.LocalFileHandle}
    @test supertype(Paths.MemoryFilesystem) == Paths.AbstractFilesystem{Paths.MemoryFileHandle}
    @test Paths.LocalFilepath <: Paths.FilePath{Paths.LocalFilesystem}
    @test isconcretetype(Paths.LocalFilepath)
    @test p"/a" isa Paths.LocalFilepath
    @test M("/a") isa Paths.FilePath{Paths.MemoryFilesystem, PosixPath}
    @test typeof(M("/a")) == Paths.FilePath{Paths.MemoryFilesystem, PosixPath, Paths.MemoryFileHandle} == Paths.MemoryFilepath
    @test (@inferred Paths.FilePath(fs, P("/a"))) isa Paths.MemoryFilepath
    @test handleof(p"/a") == Paths.LocalFileHandle
    @test handleof(M("/a")) == handleof(handle(M("/"))) == Paths.MemoryFileHandle
    @test handleof(Paths.RelativePath(handle(M("/")), P("a"))) == Paths.MemoryFileHandle
    @test_throws MethodError Paths.FilePath{Paths.LocalFilesystem, PosixPath, Paths.MemoryFileHandle}(Paths.LocalFilesystem(), P("/a"))
    @test Paths.filesystem(parent(M("/a/b"))) === Paths.filesystem(root(M("/a/b"))) === fs
    @test Paths.filesystem(joinpath(M("/a"), P("b"))) === Paths.filesystem(joinpath(M("/a"), M("b"))) === fs
    @test String(joinpath(M("/a"), P("b/c"))) == "/a/b/c"
    @test isnothing(parent(M("/")))
    @test isnothing(root(M("a")))
    @test M("/a") == M("/a")
    @test hash(M("/a")) == hash(M("/a"))
    @test M("/a") != Paths.MemoryFilepath(other, "/a")
    @test_throws ArgumentError joinpath(M("/a"), Paths.MemoryFilepath(other, "b"))
    @test_throws ArgumentError joinpath(M("/a"), p"b")
    @test convert(PosixPath, M("/a/b")) === P("/a/b")
    @test String(joinpath(M("/a"), convert(PosixPath, Paths.MemoryFilepath(other, "b")))) == "/a/b"
    @test supertype(PosixPath) == supertype(WindowsPath) == Paths.PlainPath{Paths.Unbound}
    @test_throws "no filesystem" handle(P("/a"))
    @test_throws "no filesystem" handle(identity, P("/a"))
    @test_throws Paths.InvalidSegment M("/a\0")
end

if POSIX
    @testset "directory traversal" begin
        mktempdir() do d
            write(joinpath(d, "a.txt"), "x")
            mkdir(joinpath(d, "sub")); write(joinpath(d, "sub", "b.txt"), "yy")
            mkdir(joinpath(d, "empty"))
            symlink(joinpath(d, "sub"), joinpath(d, "linkdir")); symlink(joinpath(d, "a.txt"), joinpath(d, "linkfile"))
            root = parse(Paths.LocalFilepath, d)
            bname(e) = String(basename(e))
            leaves(x; kw...) = sort(mapreducepath(_ -> String[], e -> [bname(e)], vcat, x; kw...))
            fds = openfds()
            @test leaves(root) == ["a.txt", "b.txt", "linkdir", "linkfile"]
            @test mapreducepath(_ -> 1, +, root) == 7
            @test mapreducepath(_ -> 1, +, root; followlinks = true) == 8
            @test leaves(root; followlinks = true) == ["a.txt", "b.txt", "b.txt", "linkfile"]
            @test mapreducepath(_ -> 0, e -> if isfile(e) filesize(e) else 0 end, +, root) == 4
            @test mapreducepath(_ -> 1, +, root; ignore = e -> bname(e) == "sub") == 5
            @test leaves(root; ignore = e -> endswith(bname(e), ".txt")) == ["linkdir", "linkfile"]
            symlink(d, joinpath(d, "sub", "back")) # a link to a directory that it is within
            @test mapreducepath(_ -> 1, +, root) == 8
            @test mapreducepath(_ -> 1, +, root; followlinks = true) == 10
            @test leaves(root; followlinks = true) == ["a.txt", "b.txt", "b.txt", "back", "back", "linkfile"]
            rm(joinpath(d, "sub", "back"))
            @test mapreducepath(_ -> 1, +, parse(Paths.LocalFilepath, joinpath(d, "a.txt"))) == 1
            @test mapreducepath(_ -> 1, _ -> 0, +, root) == 3
            @test sort(mapreducepath(_ -> String[], e -> [bname(e)], vcat, collect ∘ Iterators.flatten, root)) == ["a.txt", "b.txt", "linkdir", "linkfile"]
            @test mapreducepath(_ -> nothing, _ -> 1, (_, dmax) -> dmax + 1, depths -> maximum(depths, init = 0), root) == 3
            @test openfds() == fds
            h = handle(root)
            @test mapreducepath(_ -> 1, +, h) == 7
            @test isreadable(h) && iswritable(h) && isexecutable(h)
            afile = handle(parse(Paths.LocalFilepath, joinpath(d, "a.txt")))
            @test isreadable(afile) && !isexecutable(afile)
            close(afile)
            @test_throws ArgumentError isreadable(afile)
            @test isreadable(root) && isexecutable(root)
            @test isreadable(h, P("a.txt")) && !isexecutable(Paths.RelativePath(h, P("a.txt")))
            @test !isreadable(parse(Paths.LocalFilepath, joinpath(d, "nope")))
            access = Dict(bname(e) => (isreadable(e), isexecutable(e)) for e in Paths.children(h))
            @test access["a.txt"] == (true, false)
            @test access["sub"] == (true, true)
            @test islink(lstat(parse(Paths.LocalFilepath, joinpath(d, "linkfile"))))
            target = handle(parse(Paths.LocalFilepath, joinpath(d, "linkfile")))
            @test !islink(stat(target))
            close(target)
            @test !islink(lstat(parse(Paths.LocalFilepath, joinpath(d, "a.txt"))))
            owned = Paths.children(parse(Paths.LocalFilepath, joinpath(d, "sub")))
            @test length(collect(owned)) == 1
            @test_throws ArgumentError first(owned)
            @test isopen(h)
            reader = Paths.children(h)
            @test length(collect(reader)) == 5
            @test !isopen(reader)
            @test_throws ArgumentError collect(reader)
            reader = Paths.children(h)
            @test first(reader) isa Paths.Entry
            @test isopen(reader)
            @test first(reader) isa Paths.Entry
            @test length(collect(reader)) == 5
            Sys.islinux() && @test openfds() == fds + 1
            @test sort(map(bname, Paths.children(h))) == ["a.txt", "empty", "linkdir", "linkfile", "sub"]
            @test sort(map(e -> String(joinpath(e)), Paths.children(root))) == sort(readdir(d; join = true))
            @test all(e -> parent(e) == root, Paths.children(root))
            @test sort(map(e -> String(joinpath(e).path), Paths.children(h))) == sort(readdir(d))
            @test only(joinpath(e) for x in Paths.children(h) if bname(x) == "sub" for e in Paths.children(x)) == p"$h/sub/b.txt"
            @test only(parent(e) for x in Paths.children(h) if bname(x) == "sub" for e in Paths.children(x)) == p"$h/sub"
            @test only(sprint(show, x) for x in Paths.children(h) if bname(x) == "sub") == "Entry(\"sub\")"
            found = Paths.LocalFilepath[]
            mapreducepath(Returns(nothing), e -> (isfile(e) && endswith(bname(e), ".txt") && push!(found, joinpath(e)); nothing), (_, _) -> nothing, root)
            @test sort(String.(found)) == [joinpath(d, "a.txt"), joinpath(d, "sub", "b.txt")]
            @test bname(first(collect(Paths.children(h)))) in readdir(d)
            kinds = Dict(bname(e) => (isdir(e), islink(e), isfile(e)) for e in Paths.children(h))
            @test kinds["sub"] == (true, false, false)
            @test kinds["linkdir"] == (true, true, false)
            @test kinds["linkfile"] == (false, true, true)
            @test kinds["a.txt"] == (false, false, true)
            @test only(filesize(e) for e in Paths.children(h) if bname(e) == "a.txt") == 1
            @test only(open(io -> read(io, String), e) for e in Paths.children(h) if bname(e) == "a.txt") == "x"
            @test open(io -> read(io, String), parse(Paths.LocalFilepath, joinpath(d, "sub", "b.txt"))) == "yy"
            open(io -> write(io, "hello"), parse(Paths.LocalFilepath, joinpath(d, "new.txt")); write = true, create = true)
            @test read(joinpath(d, "new.txt"), String) == "hello"
            @test mapreducepath(_ -> 0, e -> if isfile(e) open(io -> length(read(io)), e) else 0 end, +, root) == 9
            sub = only(handle(e) for e in Paths.children(h) if bname(e) == "sub")
            @test isdir(sub)
            lfs = Paths.LocalFilesystem()
            pure(parts...) = P(joinpath(d, parts...))
            located(parts...) = parse(Paths.LocalFilepath, joinpath(d, parts...))
            before = openfds()
            @test stat(located("sub", "b.txt")).size == stat(lfs, pure("sub", "b.txt")).size == 2
            @test stat(h, P("sub/b.txt")).size == stat(Paths.RelativePath(h, P("sub/b.txt"))).size == stat(sub, P("b.txt")).size == 2
            @test islink(lstat(located("linkfile"))) && islink(lstat(h, P("linkfile"))) && !islink(stat(located("linkfile")))
            @test read(located("sub", "b.txt"), String) == read(Paths.RelativePath(sub, P("b.txt")), String) == "yy"
            @test open(io -> read(io, String), lfs, pure("a.txt")) == open(io -> read(io, String), h, P("a.txt")) == "x"
            @test map(bname, Paths.children(Paths.FilePath(lfs, pure("sub")))) == map(bname, Paths.children(Paths.RelativePath(h, P("sub")))) == ["b.txt"]
            @test only(joinpath(e) for e in Paths.children(Paths.RelativePath(h, P("sub")))) == p"$h/sub/b.txt"
            @test !ispath(stat(located("nope")))
            @test_throws ArgumentError Paths.RelativePath(h, pure("a.txt"))
            @test Paths.RelativePath(h, P("a.txt")) isa Paths.LocalRelpath
            @test openfds() == before
            write(located("written.txt"), "data")
            @test read(joinpath(d, "written.txt"), String) == "data"
            rm(joinpath(d, "written.txt"))
            @test open(io -> sprint(show, io), located("a.txt")) == "IOStream($(joinpath(d, "a.txt")))"
            readable = handle(located("a.txt"); read = true)
            @test read(readable, String) == "x"
            @test read(handle(h, P("a.txt"); read = true), String) == "x"
            @test_throws Paths.MissingPath handle(located("nope"))
            close(readable)
            GC.gc()
            @test openfds() == before
            close(sub)
            close(h)
            @test openfds() == fds
        end
    end
end

@testset "in-memory filesystem" begin
    fs = Paths.MemoryFilesystem()
    M(s) = Paths.MemoryFilepath(fs, s)
    errno(f) = try f(); 0 catch e; e.errnum end
    write(M("/a.txt"), "x")
    mkdir(M("/sub")); write(M("/sub/b.txt"), "yy")
    mkdir(M("/empty"))
    symlink(P("/sub"), M("/linkdir")); symlink(P("a.txt"), M("/linkfile"))
    root = M("/")
    bname(e) = String(basename(e))
    leaves(x; kw...) = sort(mapreducepath(_ -> String[], e -> [bname(e)], vcat, x; kw...))
    @test sprint(show, fs) == "MemoryFilesystem(3 dirs, 2 files, 2 symlinks)"
    @test leaves(root) == ["a.txt", "b.txt", "linkdir", "linkfile"]
    @test mapreducepath(_ -> 1, +, root) == 7
    @test mapreducepath(_ -> 1, +, root; followlinks = true) == 8
    @test leaves(root; followlinks = true) == ["a.txt", "b.txt", "b.txt", "linkfile"]
    @test mapreducepath(_ -> 0, e -> if isfile(e) filesize(e) else 0 end, +, root) == 4
    @test mapreducepath(_ -> 1, +, root; ignore = e -> bname(e) == "sub") == 5
    @test leaves(root; ignore = e -> endswith(bname(e), ".txt")) == ["linkdir", "linkfile"]
    symlink(P("/"), M("/sub/back")) # a link to a directory that it is within
    @test mapreducepath(_ -> 1, +, root) == 8
    @test mapreducepath(_ -> 1, +, root; followlinks = true) == 10
    @test leaves(root; followlinks = true) == ["a.txt", "b.txt", "b.txt", "back", "back", "linkfile"]
    rm(M("/sub/back"))
    @test mapreducepath(_ -> 1, +, M("/a.txt")) == 1
    @test mapreducepath(_ -> 1, _ -> 0, +, root) == 3
    @test mapreducepath(_ -> nothing, _ -> 1, (_, dmax) -> dmax + 1, depths -> maximum(depths, init = 0), root) == 3
    h = handle(root)
    @test mapreducepath(_ -> 1, +, h) == 7
    @test sprint(show, h) == "Paths.handle(Paths.MemoryFilepath(\"/\"))"
    @test sort(map(bname, Paths.children(h))) == ["a.txt", "empty", "linkdir", "linkfile", "sub"]
    @test sort(map(e -> String(joinpath(e)), Paths.children(root))) == ["/a.txt", "/empty", "/linkdir", "/linkfile", "/sub"]
    @test all(e -> parent(e) == root, Paths.children(root))
    @test only(joinpath(e) for e in Paths.children(M("/sub"))) == M("/sub/b.txt")
    @test read(only(joinpath(e) for x in Paths.children(root) if bname(x) == "sub" for e in Paths.children(x)), String) == "yy"
    @test only(joinpath(e) for x in Paths.children(h) if bname(x) == "sub" for e in Paths.children(x)) == Paths.RelativePath(h, P("sub/b.txt"))
    @test only(parent(e) for x in Paths.children(h) if bname(x) == "sub" for e in Paths.children(x)) == Paths.RelativePath(h, P("sub"))
    @test only(joinpath(e, P("more")) for e in Paths.children(M("/sub"))) == M("/sub/b.txt/more")
    @test only(sprint(show, e) for x in Paths.children(h) if bname(x) == "sub" for e in Paths.children(x)) == "Entry(\"b.txt\")"
    @test isnothing(Paths.children(handle(M("/a.txt"))))
    @test isnothing(Paths.children(M("/linkfile")))
    @test sprint(show, handle(M("/linkdir"))) == "Paths.handle(Paths.MemoryFilepath(\"/sub\"))"
    kinds = Dict(bname(e) => (isdir(e), islink(e), isfile(e)) for e in Paths.children(h))
    @test kinds["sub"] == (true, false, false)
    @test kinds["linkdir"] == (true, true, false)
    @test kinds["linkfile"] == (false, true, true)
    @test kinds["a.txt"] == (false, false, true)
    @test only(open(io -> read(io, String), e) for e in Paths.children(h) if bname(e) == "a.txt") == "x"
    @test read(M("/sub/b.txt"), String) == "yy"
    @test read(M("/linkdir/b.txt"), String) == "yy"
    @test read(M("/linkdir/../a.txt"), String) == "x"
    @test read(M("/linkfile"), String) == "x"
    open(io -> write(io, "hello"), M("/new.txt"); write = true, create = true)
    @test read(M("/new.txt"), String) == "hello"
    open(io -> write(io, " world"), M("/new.txt"); append = true)
    @test read(M("/new.txt"), String) == "hello world"
    @test filesize(handle(M("/new.txt"))) == 11
    write(M("/new.txt"), "short")
    @test read(M("/new.txt")) == codeunits("short")
    open(io -> (seek(io, 2); write(io, "ORT")), handle(M("/new.txt")); read = true, write = true)
    @test read(M("/new.txt"), String) == "shORT"
    sub = handle(M("/sub"))
    @test open(io -> read(io, String), Paths.RelativePath(sub, P("b.txt"))) == "yy"
    @test open(io -> read(io, String), handle(Paths.RelativePath(sub, P("../a.txt")))) == "x"
    @test map(bname, Paths.children(Paths.RelativePath(h, P("sub")))) == ["b.txt"]
    @test parent(only(Paths.children(Paths.RelativePath(h, P("sub"))))) == Paths.RelativePath(h, P("sub"))
    @test joinpath(only(Paths.children(Paths.RelativePath(h, P("sub"))))) == Paths.RelativePath(h, P("sub/b.txt"))
    @test_throws ArgumentError Paths.RelativePath(sub, P("/a.txt"))
    @test Paths.RelativePath(sub, P("b.txt")) isa Paths.RelativePath{Paths.MemoryFileHandle, PosixPath}
    @test filesize(handle(fs, P("/sub/b.txt"))) == filesize(handle(sub, P("b.txt"))) == 2
    @test stat(fs, P("/sub/b.txt")).size == stat(sub, P("b.txt")).size == stat(M("/sub/b.txt")).size == 2
    @test stat(Paths.RelativePath(sub, P("b.txt"))).size == 2
    @test islink(lstat(fs, P("/linkfile"))) && islink(lstat(h, P("linkfile"))) && islink(lstat(M("/linkfile")))
    @test !islink(stat(M("/linkfile"))) && !islink(lstat(M("/a.txt")))
    @test open(io -> read(io, String), fs, P("/sub/b.txt")) == open(io -> read(io, String), sub, P("b.txt")) == "yy"
    @test read(Paths.RelativePath(sub, P("b.txt")), String) == read(handle(M("/sub/b.txt")), String) == "yy"
    @test map(bname, Paths.children(Paths.FilePath(fs, P("/sub")))) == map(bname, Paths.children(Paths.RelativePath(h, P("sub")))) == ["b.txt"]
    write(Paths.RelativePath(sub, P("c.txt")), "new")
    @test read(M("/sub/c.txt"), String) == "new"
    rm(M("/sub/c.txt"))
    @test_throws ArgumentError stat(fs, P("sub/b.txt"))
    @test !ispath(stat(M("/nope"))) && !ispath(stat(h, P("nope")))
    close(sub)
    @test_throws ArgumentError Paths.children(sub)
    @test_throws ArgumentError stat(sub, P("b.txt"))
    @test_throws ArgumentError stat(sub)
    @test_throws ArgumentError handle(M("relative"))
    hardlink(M("/a.txt"), M("/a2.txt"))
    @test stat(M("/a.txt")).nlink == 2
    @test stat(M("/a.txt")).inode == stat(M("/a2.txt")).inode
    write(M("/a2.txt"), "zz")
    @test read(M("/a.txt"), String) == "zz"
    rm(M("/a.txt"))
    @test read(M("/a2.txt"), String) == "zz"
    @test stat(M("/a2.txt")).nlink == 1
    @test errno(() -> handle(M("/a.txt"))) == Libc.ENOENT
    @test errno(() -> handle(M("/linkfile"))) == Libc.ENOENT
    @test only(islink(e) for e in Paths.children(h) if bname(e) == "linkfile")
    @test errno(() -> handle(M("/a2.txt/x"))) == Libc.ENOTDIR
    @test errno(() -> mkdir(M("/sub"))) == Libc.EEXIST
    @test errno(() -> mkdir(M("/"))) == Libc.EEXIST
    @test errno(() -> mkdir(M("/nodir/x"))) == Libc.ENOENT
    @test errno(() -> rm(M("/sub"))) == Libc.ENOTEMPTY
    @test errno(() -> rm(M("/"))) == Libc.EBUSY
    @test errno(() -> open(M("/sub"))) == Libc.EISDIR
    @test errno(() -> open(M("/nope"))) == Libc.ENOENT
    @test errno(() -> hardlink(M("/sub"), M("/sub2"))) == Libc.EPERM
    symlink(P("/loop2"), M("/loop1")); symlink(P("loop1"), M("/loop2"))
    @test errno(() -> handle(M("/loop1"))) == Libc.ELOOP
    @test errno(() -> handle(M("/loop1/x"))) == Libc.ELOOP
    @test mapreducepath(_ -> 1, +, root) == 10
    touch(M("/touched"))
    @test isfile(handle(M("/touched")))
    @test filesize(handle(M("/touched"))) == 0
    rm(M("/sub"); recursive = true)
    @test errno(() -> handle(M("/sub/b.txt"))) == Libc.ENOENT
    @test errno(() -> handle(M("/linkdir"))) == Libc.ENOENT
    @test sort(map(bname, Paths.children(h))) == ["a2.txt", "empty", "linkdir", "linkfile", "loop1", "loop2", "new.txt", "touched"]
    @test sprint(show, fs) == "MemoryFilesystem(2 dirs, 3 files, 4 symlinks)"
end

@testset "in-memory files are shared, live state" begin
    fs = Paths.MemoryFilesystem()
    M(s) = Paths.MemoryFilepath(fs, s)
    errno(f) = try f(); 0 catch e; e.errnum end
    mkdir(M("/d")); write(M("/d/f"), "1"); hardlink(M("/d/f"), M("/d/g"))
    a, b = open(M("/d/f"); append = true), open(M("/d/g"); append = true)
    write(a, "X"); write(b, "Y")
    @test read(M("/d/f"), String) == "1XY"
    reader = open(M("/d/f"))
    @test read(reader, String) == "1XY" && eof(reader)
    write(a, 'Z')
    @test !eof(reader) && bytesavailable(reader) == 1 && read(reader, UInt8) == UInt8('Z')
    @test_throws EOFError read(reader, UInt8)
    @test_throws ArgumentError write(reader, "x")
    @test_throws ArgumentError read(a, UInt8)
    foreach(close, (a, b, reader))
    @test !isopen(a) && !iswritable(a) && !isreadable(reader)
    @test_throws ArgumentError write(a, "x")
    io = open(M("/d/f"); read = true, write = true)
    @test position(seekend(io)) == 4 && position(seek(io, 99)) == 4
    seek(io, 1); write(io, "__"); skip(io, -3)
    @test position(io) == 0 && read(io, String) == "1__Z"
    rm(M("/d/f")); rm(M("/d/g"))
    write(io, "!"); seek(io, 0)
    @test read(io, String) == "1__Z!"
    close(io)
    write(M("/d/t"), "a"); hardlink(M("/d/t"), M("/d/u"))
    filetime, dirtime = mtime(M("/d/t")), mtime(M("/d"))
    sleep(0.01)
    write(M("/d/u"), "b")
    @test mtime(M("/d/t")) == mtime(M("/d/u")) > filetime
    @test mtime(M("/d")) == dirtime
    rm(M("/d/u"))
    @test mtime(M("/d")) > dirtime
    hdl, entry = handle(M("/d/t")), only(Paths.children(M("/d")))
    rm(M("/d/t"))
    @test errno(() -> stat(hdl)) == errno(() -> read(hdl)) == Paths.ESTALE && !ispath(stat(entry)) && !isfile(lstat(entry))
    dir = handle(M("/d"))
    rm(M("/d"))
    @test errno(() -> Paths.children(dir)) == Paths.ESTALE
    mkdir(M("/d"))
    symlink(P("target"), M("/d/link")); symlink(P("link"), M("/d/chain")); symlink(P("/d/touched"), M("/d/toucher"))
    write(M("/d/chain"), "via")
    touch(M("/d/toucher"))
    @test read(M("/d/target"), String) == "via" && islink(M("/d/chain")) && isfile(M("/d/touched"))
    @test isreadable(M("/d/target")) && iswritable(M("/d/target")) && !isexecutable(M("/d/target"))
    @test isexecutable(M("/d")) && isreadable(M("/d/link")) && !isreadable(M("/nope")) && !isreadable(M("/d/target/beneath"))
    @test isreadable(handle(M("/d/target"))) && !isexecutable(handle(M("/d/target")))
    @test all(isreadable, Paths.children(M("/d"))) && !any(isexecutable, Paths.children(M("/d")))
end

@testset "the stat of a path that leads nowhere" begin
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    errno(f) = try f(); 0 catch e; e.errnum end
    mktempdir() do tmp
        for root in (mem, parse(Paths.LocalFilepath, tmp), Paths.root(Paths.ReadOnlyFilesystem(mem.fs)), Paths.root(Paths.JailedFilesystem(parse(Paths.LocalFilepath, tmp))),
                     Paths.root(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem())))
            isfile(p"$root/file") || write(p"$root/file", "here")
            for path in (p"$root/missing", p"$root/missing/deeper", p"$root/file/beneath")
                @test !ispath(stat(path)) && !ispath(lstat(path)) && iszero(filesize(stat(path)))
                @test !ispath(path) && !isfile(path) && !isdir(path) && !islink(path) && !isreadable(path)
                @test errno(() -> filesize(path)) in (Libc.ENOENT, Libc.ENOTDIR) && errno(() -> read(path)) in (Libc.ENOENT, Libc.ENOTDIR)
            end
            @test ispath(stat(p"$root/file")) && filesize(p"$root/file") == 4
            @test errno(() -> stat(handle(p"$root/missing"))) == Libc.ENOENT
        end
    end
end

@testset "in-memory files larger than a block" begin
    fs, block = Paths.MemoryFilesystem(), Paths.MEMORY_BLOCK
    M(s) = Paths.MemoryFilepath(fs, s)
    data = rand(UInt8, 2block + 100)
    open(M("/big"); write = true, create = true) do io
        foreach(part -> write(io, part), Iterators.partition(data, 3000))
    end
    @test filesize(M("/big")) == length(data) && read(M("/big")) == data
    open(M("/big"); read = true, write = true) do io
        seek(io, block - 2); write(io, "spans")
        seek(io, block - 3); @test read(io, 7) == [data[block - 2]; codeunits("spans"); data[block + 4]]
        truncate(io, UInt64(block + 5)); @test filesize(io) == block + 5
        truncate(io, 2block + 7)
        seek(io, block); @test read(io) == [codeunits("ans"); data[block + 4:block + 5]; zeros(UInt8, block + 2)]
        truncate(io, 0); @test eof(io) && isempty(read(M("/big")))
    end
    write(M("/exact"), view(data, 1:block)); @test read(M("/exact")) == view(data, 1:block)
    # The blocks that a file gives up are taken by ones that grow, which are to see nothing of what they held
    write(M("/gone"), fill(0xff, 4block)); held = open(M("/gone"))
    rm(M("/gone")); @test isempty(fs.spare) && read(held) == fill(0xff, 4block)
    close(held); @test length(fs.spare) == 3
    open(io -> truncate(io, 3block + 9), M("/grown"); write = true, create = true)
    @test isempty(fs.spare) && read(M("/grown")) == zeros(UInt8, 3block + 9)
    open(io -> (truncate(io, block); seekend(io); write(io, "ab"); truncate(io, 2block)), M("/grown"); write = true)
    @test length(fs.spare) == 2 && read(M("/grown")) == [zeros(UInt8, block); codeunits("ab"); zeros(UInt8, block - 2)]
    rm(M("/grown")); @test length(fs.spare) == 3
end


typegroup
    struct StubFilesystem <: Paths.AbstractFilesystem{StubHandle}
        readonly::Bool
    end
    struct StubHandle <: Paths.AbstractFileHandle{StubFilesystem, StubHandle}
        fs::StubFilesystem
    end
end

Paths.filesystem(hdl::StubHandle) = hdl.fs
Base.isreadonly(fs::StubFilesystem) = fs.readonly
Base.stat(::StubFilesystem, path::PosixPath) = stat(String(path))

@testset "a filesystem that only implements stat" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    for (readonly, expected) in ((false, Libc.EOPNOTSUPP), (true, Libc.EROFS))
        fs = StubFilesystem(readonly)
        path, other, beneath = Paths.FilePath(fs, P("/a")), Paths.FilePath(fs, P("/b")), Paths.RelativePath(StubHandle(fs), P("a"))
        @test errno(() -> mkdir(path)) == errno(() -> touch(path)) == errno(() -> rm(path)) == expected
        @test errno(() -> Base.rename(path, other)) == errno(() -> mkdir(beneath)) == expected
        @test errno(() -> symlink(P("a"), other)) == errno(() -> hardlink(path, beneath)) == expected
    end
    fs = StubFilesystem(false)
    @test lstat(Paths.FilePath(fs, P("/"))).inode == lstat(fs, P("/")).inode == stat("/").inode
    @test isopen(StubHandle(fs)) && isnothing(close(StubHandle(fs)))
    @test !isreadonly(Paths.MemoryFilesystem()) && Paths.filesystem(fs) === fs
    @test_throws Paths.UnsupportedOperation handle(Paths.FilePath(fs, P("/a")))
end

struct KeyValueFilesystem <: Paths.AbstractFilesystem{Paths.PathHandle{KeyValueFilesystem, PosixPath}}
    objects::Dict{String, String}
end

objectkey(path::PosixPath) = chopprefix(String(path), "/")
isprefix(fs::KeyValueFilesystem, key) = isempty(key) || any(startswith(key * "/"), keys(fs.objects))

function Base.stat(fs::KeyValueFilesystem, path::PosixPath)
    key = objectkey(path)
    mode, size = if haskey(fs.objects, key)
        Base.Filesystem.S_IFREG | 0o644, ncodeunits(fs.objects[key])
    elseif isprefix(fs, key)
        Base.Filesystem.S_IFDIR | 0o755, 0
    else
        return Paths.absent()
    end
    Paths.PosixStat(0, 0, mode, 1, 0, 0, 0, size, 0, 0, 0.0, 0.0)
end

function Base.open(fs::KeyValueFilesystem, path::PosixPath; kwargs...)
    haskey(fs.objects, objectkey(path)) || throw(Paths.MissingPath("open", path))
    IOBuffer(fs.objects[objectkey(path)])
end

function Paths.children(fs::KeyValueFilesystem, path::PosixPath)
    key = objectkey(path)
    isprefix(fs, key) && !haskey(fs.objects, key) || return
    prefix = if isempty(key) "" else key * "/" end
    names = unique(first(eachsplit(chopprefix(object, prefix), '/')) for object in keys(fs.objects) if startswith(object, prefix))
    handle(fs, path) => sort!(names)
end

@testset "a filesystem in three methods" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    fs = KeyValueFilesystem(Dict("readme.md" => "hello", "src/a.jl" => "1 + 1", "src/deep/b.jl" => "2"))
    root = Paths.FilePath(fs, P("/"))
    @test root isa Path
    src = @inferred handle(p"$root/src")
    @test src isa Paths.PathHandle{KeyValueFilesystem, PosixPath}
    @test Paths.filesystem(src) === fs && isopen(src) && isnothing(close(src))
    @test handle(p"$root/missing") isa Paths.PathHandle
    @test errno(() -> stat(handle(p"$root/missing"))) == Libc.ENOENT
    @test isdir(src) && !isfile(src) && filesize(handle(p"$root/readme.md")) == 5
    @test read(p"$root/readme.md", String) == read(handle(p"$root/readme.md"), String) == "hello"
    @test read(Paths.RelativePath(src, P("deep/b.jl")), String) == "2"
    @test read(handle(src, P("a.jl")), String) == "1 + 1"
    @test stat(src, P("a.jl")).size == stat(p"$root/src/a.jl").size == 5
    @test lstat(src, P("a.jl")).size == 5
    @test [String(basename(child)) for child in Paths.children(src)] == ["a.jl", "deep"]
    @test [String(basename(child)) for child in Paths.children(Paths.RelativePath(src, P("deep")))] == ["b.jl"]
    @test isnothing(Paths.children(p"$root/readme.md"))
    @test mapreducepath(_ -> 1, +, root) == 6
    @test mapreducepath(_ -> 0, filesize, +, root) == 11
    @test mapreducepath(_ -> 1, +, src) == 4
    @test errno(() -> mkdir(p"$root/new")) == errno(() -> mkdir(src, P("new"))) == Libc.EOPNOTSUPP
    @test errno(() -> Base.rename(Paths.RelativePath(src, P("a.jl")), p"$root/b.jl")) == Libc.EOPNOTSUPP
    @test errno(() -> hardlink(p"$root/readme.md", Paths.RelativePath(src, P("link")))) == Libc.EOPNOTSUPP
    @test errno(() -> symlink(P("a.jl"), Paths.RelativePath(src, P("link")))) == Libc.EOPNOTSUPP
    @test errno(() -> readlink(p"$root/readme.md")) == errno(() -> Paths.linktext(src, P("a.jl"))) == Libc.EOPNOTSUPP
end

@testset "predicates on paths" begin
    fs = Paths.MemoryFilesystem()
    M(s) = Paths.MemoryFilepath(fs, s)
    mkdir(M("/d")); write(M("/d/f"), "abc"); symlink(P("d/f"), M("/l")); symlink(P("nowhere"), M("/dangling"))
    @test isdir(M("/d")) && !isfile(M("/d")) && ispath(M("/d")) && !islink(M("/d"))
    @test isfile(M("/d/f")) && !isdir(M("/d/f")) && filesize(M("/d/f")) == 3
    @test islink(M("/l")) && isfile(M("/l")) && !islink(M("/d/f"))
    @test islink(M("/dangling")) && !ispath(M("/dangling")) && !isfile(M("/dangling"))
    @test !ispath(M("/nope")) && !isdir(M("/nope")) && !isfile(M("/nope")) && !islink(M("/nope"))
    @test !isdir(M("/d/f/beneath-a-file"))
    @test_throws Paths.MissingPath filesize(M("/nope"))
    dir = handle(M("/d"))
    @test isfile(Paths.RelativePath(dir, P("f"))) && !ispath(Paths.RelativePath(dir, P("g")))
    close(dir)
    @test_throws ArgumentError isfile(Paths.RelativePath(dir, P("f")))
    POSIX && mktempdir() do d
        root = parse(Paths.LocalFilepath, d)
        write(joinpath(d, "f"), "abc"); symlink("f", joinpath(d, "l"))
        @test isdir(root) && ispath(root) && isfile(p"$root/f") && filesize(p"$root/f") == 3
        @test islink(p"$root/l") && isfile(p"$root/l") && !islink(p"$root/f")
        @test !ispath(p"$root/nope") && !isdir(p"$root/nope") && !isdir(p"$root/f/beneath")
        @test mtime(p"$root/f") > 0
    end
end

@testset "mutation" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    function exercise(root, handleof_root)
        at(parts...) = joinpath(root, P(join(parts, '/')))
        @test mkdir(at("d")) == at("d")
        @test isdir(stat(at("d")))
        @test errno(() -> mkdir(at("d"))) == Libc.EEXIST
        @test errno(() -> mkdir(at("missing", "d"))) == Libc.ENOENT
        dir = handle(at("d"))
        beneath(name) = Paths.RelativePath(dir, P(name))
        write(beneath("f.txt"), "one")
        @test read(at("d", "f.txt"), String) == "one"
        @test touch(beneath("t")) == beneath("t")
        @test isfile(stat(at("d", "t"))) && iszero(stat(at("d", "t")).size)
        touch(at("d", "f.txt"))
        @test read(at("d", "f.txt"), String) == "one"
        symlink(P("f.txt"), beneath("link"))
        @test islink(lstat(at("d", "link"))) && read(at("d", "link"), String) == "one"
        @test readlink(at("d", "link")) == readlink(beneath("link")) == P("f.txt")
        @test errno(() -> readlink(at("d", "f.txt"))) == Libc.EINVAL
        @test errno(() -> readlink(at("missing"))) == Libc.ENOENT
        link, followed = handle(at("d", "link"); follow = false), handle(at("d", "link"))
        @test islink(stat(link)) && readlink(link) == P("f.txt") && isfile(stat(followed)) && read(followed, String) == "one"
        @test errno(() -> open(link)) == Libc.ELOOP && isnothing(Paths.children(link))
        @test isfile(stat(handle(dir, P("f.txt"); follow = false)))
        foreach(close, (link, followed))
        hardlink(at("d", "f.txt"), beneath("hard"))
        @test stat(at("d", "hard")).inode == stat(at("d", "f.txt")).inode
        @test stat(at("d", "hard")).nlink == 2
        @test Base.rename(beneath("t"), at("moved")) == at("moved")
        @test !ispath(stat(at("d", "t")))
        @test isfile(stat(at("moved")))
        write(at("moved"), "two")
        Base.rename(at("moved"), at("d", "f.txt"))
        @test read(at("d", "f.txt"), String) == "two" && read(at("d", "hard"), String) == "one"
        mkdir(at("d", "inner")); write(at("d", "inner", "deep.txt"), "x")
        @test errno(() -> Base.rename(at("d"), at("d", "inner", "d"))) == Libc.EINVAL
        @test errno(() -> Base.rename(at("d", "f.txt"), at("d", "inner"))) == Libc.EISDIR
        @test errno(() -> Base.rename(at("missing"), at("x"))) == Libc.ENOENT
        @test errno(() -> rm(at("d"))) == Libc.ENOTEMPTY
        @test errno(() -> rm(at("missing"))) == Libc.ENOENT
        rm(beneath("link"))
        @test !ispath(lstat(at("d", "link"))) && read(at("d", "f.txt"), String) == "two"
        @test sort(map(e -> String(basename(e)), Paths.children(at("d")))) == ["f.txt", "hard", "inner"]
        mkdir(dir, P("empty"))
        rm(dir, P("empty"))
        @test !ispath(stat(dir, P("empty")))
        close(dir)
        @test_throws ArgumentError mkdir(beneath("closed"))
        symlink(P("d"), at("dlink"))
        rm(at("dlink"))
        @test isdir(stat(at("d")))
        @test rm(at("d"); recursive = true) == at("d")
        @test !ispath(stat(at("d")))
        @test isempty(collect(Paths.children(handleof_root)))
    end
    memroot = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    exercise(memroot, handle(memroot))
    POSIX && mktempdir() do d
        root = parse(Paths.LocalFilepath, d)
        before = openfds()
        hdl = handle(root)
        exercise(root, hdl)
        close(hdl)
        GC.gc()
        @test openfds() == before
    end
end

@testset "copying and moving" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    function exercise(root, elsewhere)
        at(parts...) = joinpath(root, P(join(parts, '/')))
        away(parts...) = joinpath(elsewhere, P(join(parts, '/')))
        mkdir(at("d")); write(at("d", "f.txt"), "one")
        mkdir(at("d", "inner")); write(at("d", "inner", "deep.txt"), "x")
        symlink(P("f.txt"), at("d", "link")); symlink(P("nowhere"), at("d", "dangling"))
        @test cp(at("d"), at("copy")) == at("copy")
        @test read(at("copy", "f.txt"), String) == "one" && read(at("copy", "inner", "deep.txt"), String) == "x"
        @test readlink(at("copy", "link")) == P("f.txt") && readlink(at("copy", "dangling")) == P("nowhere")
        write(at("copy", "f.txt"), "changed")
        @test read(at("d", "f.txt"), String) == "one"
        @test_throws ArgumentError cp(at("d"), at("copy"))
        @test_throws ArgumentError cp(at("d", "f.txt"), at("d", "link"))
        @test_throws ArgumentError cp(at("d"), at("d"); force = true)
        @test_throws ArgumentError cp(at("d", "f.txt"), at("d", "link"); force = true, follow_symlinks = true)
        @test read(at("d", "f.txt"), String) == "one"
        @test errno(() -> cp(at("missing"), at("x"))) == Libc.ENOENT
        @test errno(() -> cp(at("d", "dangling"), at("x"); follow_symlinks = true)) == Libc.ENOENT
        cp(at("d", "f.txt"), at("copy"); force = true)
        @test isfile(at("copy")) && read(at("copy"), String) == "one"
        cp(at("d", "link"), at("copy"); force = true)
        @test islink(at("copy"))
        rm(at("d", "dangling"))
        cp(at("d"), at("followed"); follow_symlinks = true)
        @test !islink(at("followed", "link")) && read(at("followed", "link"), String) == "one"
        dir = handle(at("d"))
        cp(Paths.RelativePath(dir, P("inner")), Paths.RelativePath(dir, P("inner2")))
        close(dir)
        @test read(at("d", "inner2", "deep.txt"), String) == "x"
        @test mv(at("followed"), at("moved")) == at("moved")
        @test !ispath(at("followed")) && read(at("moved", "inner", "deep.txt"), String) == "x"
        @test_throws ArgumentError mv(at("moved"), at("copy"))
        mv(at("moved"), at("copy"); force = true)
        @test !ispath(at("moved")) && read(at("copy", "f.txt"), String) == "one"
        @test errno(() -> mv(at("missing"), at("x"))) == Libc.ENOENT
        @test cp(at("d"), away("across")) == away("across")
        @test read(away("across", "inner", "deep.txt"), String) == "x" && readlink(away("across", "link")) == P("f.txt")
        @test mv(at("copy"), away("taken")) == away("taken")
        @test !ispath(at("copy")) && read(away("taken", "link"), String) == "one"
        @test_throws ArgumentError mv(at("d"), away("taken"))
        mv(at("d"), away("taken"); force = true)
        @test !ispath(at("d")) && read(away("taken", "inner2", "deep.txt"), String) == "x"
    end
    function overlap(root)
        at(parts...) = joinpath(root, P(join(parts, '/')))
        mkdir(at("pkg")); mkdir(at("pkg", "v1")); write(at("pkg", "v1", "src.jl"), "code"); write(at("pkg", "other"), "o")
        @test_throws ArgumentError cp(at("pkg"), at("pkg", "v1", "inner"))
        @test !ispath(at("pkg", "v1", "inner"))
        mkdir(at("elsewhere")); symlink(at("pkg"), at("elsewhere", "back"))
        @test_throws ArgumentError cp(at("pkg"), at("elsewhere", "back", "loop"))
        rm(at("pkg", "loop"); recursive = true); rm(at("elsewhere"); recursive = true)
        @test errno(() -> mv(at("pkg"), at("pkg", "v1", "in"))) == errno(() -> mv(at("pkg"), at("pkg", "v1", "in"); force = true)) == Libc.EINVAL
        mkdir(at("kept")); write(at("kept", "k"), "k")
        @test errno(() -> cp(at("missing"), at("kept"); force = true)) == errno(() -> mv(at("missing"), at("kept"); force = true)) == Libc.ENOENT
        @test read(at("kept", "k"), String) == "k" && sort(readdir(root)) == ["kept", "pkg"]
        mkdir(at("twice")); mkdir(at("twice", "v1")); write(at("twice", "v1", "src.jl"), "code"); write(at("twice", "other"), "o")
        @test cp(at("twice", "v1"), at("twice"); force = true) == at("twice") && readdir(at("twice")) == ["src.jl"]
        @test mv(at("pkg", "v1"), at("pkg"); force = true) == at("pkg")
        @test read(at("pkg", "src.jl"), String) == "code" && readdir(at("pkg")) == ["src.jl"] && sort(readdir(root)) == ["kept", "pkg", "twice"]
        write(at("file"), "f"); mv(at("file"), at("kept"); force = true)
        @test read(at("kept"), String) == "f" && !ispath(at("file"))
        mv(at("twice"), at("kept"); force = true)
        @test readdir(at("kept")) == ["src.jl"] && sort(readdir(root)) == ["kept", "pkg"]
        mv(at("kept"), at("kept"); force = true)
        @test readdir(at("kept")) == ["src.jl"]
    end
    memroot() = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    exercise(memroot(), memroot())
    overlap(memroot())
    POSIX && mktempdir(d -> overlap(parse(Paths.LocalFilepath, d)))
    POSIX && mktempdir() do d
        root = parse(Paths.LocalFilepath, d)
        mkdir(p"$root/here"); mkdir(p"$root/there"); mkdir(p"$root/from"); mkdir(p"$root/to")
        exercise(p"$root/here", p"$root/there")
        exercise(p"$root/from", memroot())
        exercise(memroot(), p"$root/to")
        write(p"$root/script", "#!/bin/sh"); chmod(joinpath(d, "script"), 0o755)
        cp(p"$root/script", p"$root/script2")
        @test isexecutable(p"$root/script2") && read(p"$root/script2", String) == "#!/bin/sh"
        big = rand(UInt8, 3_000_000)
        write(p"$root/big", big); cp(p"$root/big", p"$root/big2")
        @test read(p"$root/big2") == big
    end
    fs = KeyValueFilesystem(Dict("readme.md" => "hello", "src/a.jl" => "1 + 1", "src/deep/b.jl" => "2"))
    mem = memroot()
    cp(Paths.FilePath(fs, P("/src")), p"$mem/src")
    @test read(p"$mem/src/a.jl", String) == "1 + 1" && read(p"$mem/src/deep/b.jl", String) == "2"
    @test errno(() -> mv(Paths.FilePath(fs, P("/readme.md")), p"$mem/readme.md")) == Libc.EOPNOTSUPP
    @test read(p"$mem/readme.md", String) == "hello"
end

@testset "a read-only layer" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    function exercise(source)
        write(p"$source/f.txt", "one"); mkdir(p"$source/d"); write(p"$source/d/deep.txt", "x"); symlink(P("f.txt"), p"$source/link")
        fs = Paths.ReadOnlyFilesystem(Paths.filesystem(source))
        root = Paths.FilePath(fs, convert(P, source))
        @test isreadonly(fs) && root isa Path && Paths.filesystem(root) === fs
        @test read(p"$root/f.txt", String) == read(p"$root/link", String) == "one"
        @test isdir(p"$root/d") && islink(p"$root/link") && readlink(p"$root/link") == P("f.txt") && filesize(p"$root/f.txt") == 3
        @test sort(map(e -> String(basename(e)), Paths.children(root))) == ["d", "f.txt", "link"]
        @test mapreducepath(_ -> 1, +, root) == 5
        dir = handle(p"$root/d")
        @test dir isa Paths.LayerHandle && Paths.filesystem(dir) === fs && isdir(dir)
        @test read(Paths.RelativePath(dir, P("deep.txt")), String) == read(handle(dir, P("deep.txt")), String) == "x"
        for entry in Paths.children(dir) # a local entry is only valid while its directory is being read
            @test entry isa Paths.Entry && handle(entry) isa Paths.LayerHandle && read(handle(entry), String) == "x"
            @test Paths.filesystem(entry) === fs && isfile(entry) && open(io -> read(io, String), entry) == "x"
            @test errno(() -> open(entry; write = true)) == errno(() -> handle(entry; write = true)) == Libc.EROFS
        end
        @test errno(() -> mkdir(p"$root/new")) == errno(() -> mkdir(dir, P("new"))) == Libc.EROFS
        @test errno(() -> touch(p"$root/f.txt")) == errno(() -> rm(p"$root/f.txt")) == Libc.EROFS
        @test errno(() -> Base.rename(p"$root/f.txt", p"$root/g.txt")) == errno(() -> hardlink(p"$root/f.txt", p"$root/g.txt")) == Libc.EROFS
        @test errno(() -> symlink(P("f.txt"), p"$root/l2")) == errno(() -> write(p"$root/f.txt", "two")) == Libc.EROFS
        @test errno(() -> open(p"$root/f.txt"; append = true)) == Libc.EROFS
        @test errno(() -> open(handle(p"$root/f.txt"); write = true)) == errno(() -> handle(p"$root/f.txt"; write = true)) == Libc.EROFS
        @test errno(() -> cp(p"$source/f.txt", p"$root/copy")) == Libc.EROFS
        @test errno(() -> mv(p"$root/f.txt", p"$source/moved")) == Libc.EROFS
        close(dir)
        @test !isopen(dir) && read(p"$source/f.txt", String) == "one" && !ispath(p"$source/new")
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        cp(p"$root/d", p"$mem/d"); cp(root, p"$mem/all")
        @test read(p"$mem/d/deep.txt", String) == "x" && readlink(p"$mem/all/link") == P("f.txt")
    end
    exercise(Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/"))
    POSIX && mktempdir() do d
        exercise(parse(Paths.LocalFilepath, d))
    end
end

@testset "a jail" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    function exercise(outside)
        mkdir(p"$outside/jail"); write(p"$outside/secret.txt", "secret")
        mkdir(p"$outside/jail/sub"); write(p"$outside/jail/file.txt", "inside"); write(p"$outside/jail/sub/inner.txt", "inner")
        mkdir(p"$outside/jail/etc"); write(p"$outside/jail/etc/passwd", "jailed")
        symlink(P("../.."), p"$outside/jail/sub/up"); symlink(P("/etc"), p"$outside/jail/abs"); symlink(P("../secret.txt"), p"$outside/jail/escape")
        symlink(P("escape"), p"$outside/jail/chain"); symlink(P("sub/inner.txt"), p"$outside/jail/fine"); symlink(P("loop"), p"$outside/jail/loop")
        symlink(P("/sub/new.txt"), p"$outside/jail/tonew")
        fs = Paths.JailedFilesystem(p"$outside/jail")
        J(s) = Paths.FilePath(fs, P(s))
        @test J("/") isa Path && isdir(J("/")) && isdir(handle(J("/")))
        @test read(J("/file.txt"), String) == read(J("/sub/../file.txt"), String) == "inside"
        @test read(J("/fine"), String) == "inner" && islink(J("/fine")) && readlink(J("/fine")) == P("sub/inner.txt")
        @test read(J("/abs/passwd"), String) == "jailed" && isdir(J("/abs"))
        @test errno(() -> read(J("/escape"))) == errno(() -> read(J("/chain"))) == Libc.ENOENT
        @test islink(J("/escape")) && !ispath(J("/escape")) && !isfile(J("/secret.txt"))
        @test errno(() -> stat(J("/loop"))) == Libc.ELOOP
        @test isdir(J("/sub/up")) && read(J("/sub/up/file.txt"), String) == "inside"
        @test !ispath(stat(J("/sub/up/secret.txt")))
        names(path) = sort([String(basename(entry)) for entry in Paths.children(path)])
        @test names(J("/")) == names(J("/sub/up")) == ["abs", "chain", "escape", "etc", "file.txt", "fine", "loop", "sub", "tonew"]
        sub = handle(J("/sub"))
        beneath(s) = Paths.RelativePath(sub, P(s))
        @test read(beneath("inner.txt"), String) == "inner" && read(beneath("../file.txt"), String) == "inside"
        @test read(beneath("../../../../file.txt"), String) == "inside"
        @test errno(() -> read(beneath("../../secret.txt"))) == errno(() -> read(beneath("up/secret.txt"))) == Libc.ENOENT
        @test names(sub) == names(beneath("../sub")) == ["inner.txt", "up"]
        kinds = Dict(String(basename(entry)) => (islink(entry), isdir(entry), isfile(entry)) for entry in Paths.children(J("/")) if basename(entry) != "loop")
        @test kinds["abs"] == (true, true, false) && kinds["escape"] == (true, false, false) && kinds["file.txt"] == (false, false, true)
        @test only(read(entry, String) for entry in Paths.children(J("/")) if basename(entry) == "fine") == "inner"
        @test only(names(entry) for entry in Paths.children(J("/")) if basename(entry) == "abs") == ["passwd"]
        @test errno(() -> only(read(entry) for entry in Paths.children(J("/")) if basename(entry) == "escape")) == Libc.ENOENT
        listed = Dict(String(basename(entry)) => entry for entry in Paths.children(J("/")))
        @test filesize(listed["fine"]) == 5 && islink(lstat(listed["fine"])) && isfile(stat(listed["fine"])) && filesize(listed["file.txt"]) == 6
        @test islink(lstat(listed["escape"])) && !ispath(stat(listed["escape"])) && !isfile(listed["escape"]) && !isdir(listed["escape"])
        @test islink(lstat(listed["abs"])) && isdir(stat(listed["abs"])) && errno(() -> stat(listed["loop"])) == Libc.ELOOP
        @test read(joinpath(listed["sub"], P("inner.txt")), String) == "inner" && isdir(parent(listed["sub"]))
        @test read(handle(listed["fine"]; read = true), String) == "inner" && isreadable(listed["file.txt"])
        @test errno(() -> handle(listed["escape"])) == Libc.ENOENT
        @test islink(lstat(J("/escape"))) && islink(stat(handle(J("/fine"); follow = false))) && !ispath(lstat(J("/sub/up/secret.txt")))
        @test errno(() -> lstat(J("/loop/x"))) == Libc.ELOOP && !ispath(stat(J("/file.txt/x"))) && !ispath(stat(J("/nowhere/x")))
        @test errno(() -> open(J("/nowhere/x"); write = true, create = true)) == Libc.ENOENT && errno(() -> open(J("/loop"))) == Libc.ELOOP
        @test errno(() -> open(J("/file.txt"); write = true, create = true, exclusive = true)) == Libc.EEXIST
        @test errno(() -> open(J("/fine"); write = true, create = true, exclusive = true)) == Libc.EEXIST
        open(io -> write(io, "+"), J("/fine"); append = true)
        @test read(J("/sub/inner.txt"), String) == "inner+" && open(io -> read(io, String), J("/sub/up/sub/inner.txt")) == "inner+"
        write(J("/sub/inner.txt"), "inner"); open(io -> write(io, "x"), J("/made.txt"); write = true, create = true, exclusive = true)
        @test read(p"$outside/jail/made.txt", String) == "x" && filemode(J("/made.txt")) & 0o111 == 0
        rm(J("/made.txt"))
        @test mapreducepath(_ -> 1, +, J("/")) == 13
        write(J("/sub/up/written.txt"), "w"); mkdir(J("/sub/up/made")); touch(J("/abs/touched")); write(J("/tonew"), "via link")
        @test read(p"$outside/jail/written.txt", String) == "w" && isdir(p"$outside/jail/made") && isfile(p"$outside/jail/etc/touched")
        @test read(p"$outside/jail/sub/new.txt", String) == "via link" && islink(J("/tonew"))
        write(J("/escape"), "not the secret")
        @test read(p"$outside/jail/secret.txt", String) == "not the secret" && read(p"$outside/secret.txt", String) == "secret"
        symlink(P("../file.txt"), J("/made/link")); hardlink(J("/file.txt"), J("/made/hard")); Base.rename(J("/written.txt"), J("/made/moved.txt"))
        @test read(J("/made/link"), String) == read(J("/made/hard"), String) == "inside" && read(J("/made/moved.txt"), String) == "w"
        rm(J("/escape")); rm(J("/made"); recursive = true)
        @test !islink(J("/escape")) && !ispath(J("/made")) && read(p"$outside/secret.txt", String) == "secret"
        @test errno(() -> rm(J("/"))) == Libc.EBUSY && errno(() -> mkdir(J("/sub/up"))) == Libc.EEXIST
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        cp(J("/sub"), p"$mem/sub"); cp(p"$mem/sub", J("/copied"))
        @test read(p"$outside/jail/copied/inner.txt", String) == "inner" && readlink(J("/copied/up")) == P("../..")
        @test sort(map(e -> String(basename(e)), Paths.children(outside))) == ["jail", "secret.txt"]
        close(sub)
    end
    exercise(Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/"))
    # With the kernel resolving within the root where it can, and then without
    switch = if Sys.islinux() Paths.OPENAT2_AVAILABLE else Ref(false) end
    POSIX && for kernel in (true, false)
        mktempdir() do d
            available = switch[]
            switch[] = kernel && available
            try
                exercise(parse(Paths.LocalFilepath, d))
                kernel && @test switch[] == available
            finally
                switch[] = available
            end
        end
    end
end

@testset "a jail takes an entry's kind from the listing" begin
    counting = Paths.CountingFilesystem(Paths.MemoryFilesystem())
    inner = Paths.root(counting)
    mkdir(p"$inner/dir"); write(p"$inner/file", "abc"); symlink(P("file"), p"$inner/link")
    jail = Paths.JailedFilesystem(inner)
    listed = Dict(String(basename(entry)) => entry for entry in Paths.children(Paths.root(jail)))
    asked(f) = (empty!(counting.calls); f(); sum(values(counting.calls); init = 0))
    @test asked(() -> @test isdir(listed["dir"]) && !isfile(listed["dir"]) && !islink(listed["dir"])) == 0
    @test asked(() -> @test isfile(listed["file"]) && !isdir(listed["file"]) && islink(listed["link"])) == 0
    @test asked(() -> @test isfile(listed["link"]) && !isdir(listed["link"])) > 0
    @test filesize(listed["file"]) == filesize(listed["link"]) == 3
    for entry in Paths.children(inner)
        @test entry.kind == filemode(lstat(entry)) & 0o170000
    end
    POSIX && mktempdir() do dir
        mkdir(joinpath(dir, "dir")); write(joinpath(dir, "file"), "abc"); symlink("file", joinpath(dir, "link"))
        for entry in Paths.children(parse(Paths.LocalFilepath, dir))
            @test iszero(entry.kind) || entry.kind == filemode(lstat(entry)) & 0o170000
        end
    end
    @test all(entry -> entry.kind == filemode(lstat(entry)) & 0o170000, Paths.children(Paths.root(Paths.MergedFilesystem(counting))))
end

@testset "which members of a union" begin
    layers = Paths.with(Paths.with(Paths.Layers(), 5), 2)
    @test collect(layers) == [2, 5] && length(layers) == 2 && 5 in layers && !(3 in layers) && !isempty(layers)
    @test isempty(Paths.Layers()) && isempty(Paths.uppermost(0)) && collect(Paths.uppermost(3)) == [1, 2, 3]
    @test collect(Paths.uppermost(Paths.MAX_MEMBERS)) == 1:Paths.MAX_MEMBERS && Paths.MAX_MEMBERS in Paths.with(Paths.Layers(), Paths.MAX_MEMBERS)
    memory = Paths.MemoryFilesystem()
    @test Paths.MergedFilesystem(ntuple(Returns(memory), Paths.MAX_MEMBERS)...) isa Paths.MergedFilesystem
    @test_throws ArgumentError Paths.MergedFilesystem(ntuple(Returns(memory), Paths.MAX_MEMBERS + 1)...)
    @test Paths.joinname(P("/a/b"), "c") == P("/a/b/c") && Paths.joinname(P("/"), "c") == P("/c") && Paths.joinname(P("."), "c") == P("c")
    @test Paths.joinname(P("a"), SubString("xcx", 2, 2)) == P("a/c") && parent(Paths.joinname(P("/a"), "c")) == P("/a")
    @test Paths.joinname(Paths.MemoryFilepath(memory, "/a"), "c") == Paths.MemoryFilepath(memory, "/a/c")
end

# A union takes paths of one type, and these are POSIX ones over a local directory
POSIX && @testset "a union asks each member as its own type" begin
    mktempdir() do dir
        write(joinpath(dir, "below.txt"), "below")
        symlink("below.txt", joinpath(dir, "link"))
        mkdir(joinpath(dir, "sub"))
        write(joinpath(dir, "sub", "deep.txt"), "deep")
        jail = Paths.JailedFilesystem(parse(Paths.LocalFilepath, dir))
        memory = Paths.MemoryFilesystem()
        write(Paths.MemoryFilepath(memory, "/above.txt"), "above")
        for fs in (Paths.MergedFilesystem(memory, jail), Paths.CopyOnWriteFilesystem(jail, memory))
            @test ispath(@inferred stat(fs, P("/below.txt")))
            @test islink(@inferred lstat(fs, P("/link")))
            @test (@inferred Paths.linktext(fs, P("/link"))) == "below.txt"
            @test sort(map(String ∘ basename, Paths.children(Paths.FilePath(fs, P("/"))))) == ["above.txt", "below.txt", "link", "sub"]
            @test (@inferred Paths.canonical(fs, P("/link"), true)).path == P("/below.txt")
            @test read(open(fs, P("/link")), String) == "below"
            listed = Dict(basename(entry) => entry for entry in Paths.children(Paths.FilePath(fs, P("/"))))
            @test parent(listed["link"]) == Paths.root(fs) && joinpath(listed["link"]) == Paths.FilePath(fs, P("/link"))
            @test joinpath(listed["sub"], P("deep.txt")) == Paths.FilePath(fs, P("/sub/deep.txt"))
            @test islink(listed["link"]) && isfile(listed["link"]) && !islink(listed["below.txt"]) && isdir(listed["sub"])
            @test filesize(listed["link"]) == filesize(listed["below.txt"]) == 5 && islink(lstat(listed["link"]))
            @test read(open(listed["link"]), String) == "below" && read(handle(listed["above.txt"]), String) == "above"
            @test isnothing(Paths.children(listed["below.txt"]))
            @test only(map(entry -> (basename(entry), filesize(entry)), Paths.children(listed["sub"]))) == ("deep.txt", 4)
            @test mapreducepath(_ -> 0, filesize, +, Paths.root(fs)) == 19
            @test sprint(show, listed["sub"]) == "Entry(\"sub\")" && listed["sub"].kind == Base.Filesystem.S_IFDIR
        end
        close(jail)
    end
end

@testset "merged and copy-on-write filesystems" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    names(path) = sort([String(basename(entry)) for entry in Paths.children(path)])
    ensure(dir) = if !ispath(dir)
        ensure(parent(dir))
        mkdir(dir)
    end
    function populated(files...)
        fs = Paths.MemoryFilesystem()
        for (name, content) in files
            path = Paths.MemoryFilepath(fs, name)
            ensure(parent(path))
            if content isa Symbol symlink(P(String(content)), path) else write(path, content) end
        end
        fs
    end
    upper = populated("/a.txt" => "upper", "/dir/x" => "ux", "/link" => :dir, "/clash" => "a file", "/only-upper" => "u", "/deep/abs" => Symbol("/dir/y"))
    lower = populated("/a.txt" => "lower", "/b.txt" => "lower", "/dir/x" => "lx", "/dir/y" => "ly", "/clash/inner" => "hidden", "/dir/sub/z" => "z")
    merged = Paths.MergedFilesystem(upper, lower)
    M(s) = Paths.FilePath(merged, P(s))
    @test isreadonly(merged) && M("/") isa Path && isdir(M("/")) && handle(M("/dir")) isa Paths.PathHandle
    @test read(M("/a.txt"), String) == "upper" && read(M("/b.txt"), String) == "lower" && read(M("/only-upper"), String) == "u"
    @test names(M("/")) == ["a.txt", "b.txt", "clash", "deep", "dir", "link", "only-upper"]
    @test names(M("/dir")) == ["sub", "x", "y"] && read(M("/dir/x"), String) == "ux" && read(M("/dir/sub/z"), String) == "z"
    @test read(M("/link/y"), String) == "ly" && names(M("/link")) == names(M("/dir")) && islink(M("/link")) && isdir(M("/link"))
    @test read(M("/deep/abs"), String) == "ly" && readlink(M("/deep/abs")) == P("/dir/y") && read(M("/dir/../dir/sub/../y"), String) == "ly"
    @test isfile(M("/clash")) && !ispath(M("/clash/inner")) && errno(() -> read(M("/clash/inner"))) == Libc.ENOTDIR
    @test !ispath(stat(M("/nope"))) && !ispath(stat(M("/nope/deeper")))
    @test errno(() -> write(M("/new"), "x")) == errno(() -> mkdir(M("/newdir"))) == errno(() -> rm(M("/a.txt"))) == Libc.EROFS
    @test mapreducepath(_ -> 1, +, M("/")) == 13 && filesize(M("/dir/y")) == 2
    dir = handle(M("/dir"))
    @test read(Paths.RelativePath(dir, P("sub/z")), String) == "z" && islink(stat(handle(M("/link"); follow = false)))
    function exercise(base, delta)
        fs = Paths.CopyOnWriteFilesystem(base, delta)
        C(s) = Paths.FilePath(fs, P(s))
        D(s) = Paths.FilePath(delta, P(s))
        B(s) = Paths.FilePath(base, P(s))
        @test !isreadonly(fs) && read(C("/a.txt"), String) == "lower" && names(C("/")) == ["a.txt", "b.txt", "clash", "dir"]
        write(C("/new.txt"), "new"); write(C("/dir/added"), "added")
        @test read(C("/new.txt"), String) == "new" && names(C("/dir")) == ["added", "sub", "x", "y"] && !ispath(B("/new.txt")) && isfile(D("/dir/added"))
        open(io -> write(io, " more"), C("/a.txt"); append = true)
        @test read(C("/a.txt"), String) == "lower more" && read(B("/a.txt"), String) == "lower" && read(D("/a.txt"), String) == "lower more"
        write(C("/dir/sub/z"), "Z")
        @test read(C("/dir/sub/z"), String) == "Z" && read(B("/dir/sub/z"), String) == "z"
        rm(C("/b.txt"))
        @test !ispath(C("/b.txt")) && isfile(B("/b.txt")) && isfile(D("/.wh.b.txt")) && "b.txt" ∉ names(C("/")) && ".wh.b.txt" ∉ names(C("/"))
        @test errno(() -> read(C("/b.txt"))) == Libc.ENOENT && !ispath(stat(C("/.wh.b.txt")))
        write(C("/b.txt"), "again")
        @test read(C("/b.txt"), String) == "again" && !ispath(D("/.wh.b.txt"))
        @test errno(() -> rm(C("/dir"))) == Libc.ENOTEMPTY
        rm(C("/dir"); recursive = true)
        @test !ispath(C("/dir")) && isdir(B("/dir")) && errno(() -> read(C("/dir/y"))) == Libc.ENOENT
        mkdir(C("/dir"))
        @test isdir(C("/dir")) && isempty(names(C("/dir"))) && !ispath(C("/dir/y"))
        write(C("/dir/fresh"), "f")
        @test names(C("/dir")) == ["fresh"]
        Base.rename(C("/a.txt"), C("/renamed.txt"))
        @test read(C("/renamed.txt"), String) == "lower more" && !ispath(C("/a.txt")) && isfile(B("/a.txt"))
        @test errno(() -> Base.rename(C("/clash"), C("/moved"))) == Libc.EXDEV
        mv(C("/clash"), C("/moved"))
        @test read(C("/moved/inner"), String) == "hidden" && !ispath(C("/clash")) && isdir(B("/clash"))
        Base.rename(C("/moved"), C("/moved2"))
        @test names(C("/moved2")) == ["inner"] && !ispath(C("/moved"))
        symlink(P("renamed.txt"), C("/sym")); hardlink(C("/b.txt"), C("/hard")); touch(C("/touched")); mkdir(C("/moved2/made"))
        @test read(C("/sym"), String) == "lower more" && read(C("/hard"), String) == "again" && isfile(C("/touched")) && isdir(C("/moved2/made"))
        @test errno(() -> mkdir(C("/dir"))) == errno(() -> symlink(P("x"), C("/sym"))) == Libc.EEXIST
        @test errno(() -> mkdir(C("/absent/dir"))) == errno(() -> write(C("/absent/file"), "x")) == Libc.ENOENT
        @test errno(() -> rm(C("/"))) == errno(() -> Base.rename(C("/"), C("/elsewhere"))) == errno(() -> Base.rename(C("/moved2"), C("/"))) == Libc.EBUSY
        @test names(C("/")) == ["b.txt", "dir", "hard", "moved2", "new.txt", "renamed.txt", "sym", "touched"]
        @test names(B("/")) == ["a.txt", "b.txt", "clash", "dir"] && read(B("/dir/x"), String) == "lx"
    end
    exercise(Paths.ReadOnlyFilesystem(lower), Paths.MemoryFilesystem())
    POSIX && mktempdir() do d
        mkdir(joinpath(d, "delta"))
        exercise(Paths.ReadOnlyFilesystem(lower), Paths.JailedFilesystem(parse(Paths.LocalFilepath, joinpath(d, "delta"))))
        @test isfile(joinpath(d, "delta", ".wh.a.txt")) && isfile(joinpath(d, "delta", "dir", ".wh..wh..opq"))
    end
    first = populated("/a" => "1", "/b" => "1", "/dir/x" => "1", "/dir/keep" => "1", "/gone/inner" => "1")
    second = populated("/.wh.b" => "", "/c" => "2", "/dir/y" => "2", "/dir/.wh.x" => "", "/.wh.gone" => "")
    third = populated("/dir/.wh..wh..opq" => "", "/dir/z" => "3", "/gone/back" => "3", "/gone/.wh..wh..opq" => "")
    image = foldl(Paths.CopyOnWriteFilesystem, map(Paths.ReadOnlyFilesystem, (first, second, third)))
    I(s) = Paths.FilePath(image, P(s))
    @test isreadonly(image) && names(I("/")) == ["a", "c", "dir", "gone"] && names(I("/dir")) == ["z"] && names(I("/gone")) == ["back"]
    @test read(I("/a"), String) == "1" && read(I("/c"), String) == "2" && errno(() -> read(I("/b"))) == Libc.ENOENT
    @test errno(() -> write(I("/a"), "x")) == Libc.EROFS
    view = Paths.CopyOnWriteFilesystem(image, Paths.MemoryFilesystem())
    write(Paths.FilePath(view, P("/dir/z")), "changed"); rm(Paths.FilePath(view, P("/gone")); recursive = true)
    @test read(Paths.FilePath(view, P("/dir/z")), String) == "changed" && read(I("/dir/z"), String) == "3" && names(Paths.FilePath(view, P("/"))) == ["a", "c", "dir"]
    overlay = Paths.OverlayFilesystem(Paths.MemoryFilesystem(), upper, lower)
    @test overlay isa Paths.OverlayFilesystem && overlay isa Paths.CopyOnWriteFilesystem && overlay.base isa Paths.MergedFilesystem
    write(Paths.FilePath(overlay, P("/dir/x")), "top")
    @test read(Paths.FilePath(overlay, P("/dir/x")), String) == "top" && read(M("/dir/x"), String) == "ux" && read(Paths.FilePath(overlay, P("/link/y")), String) == "ly"
end

@testset "a tar header that is not one" begin
    @test Paths.extended("12 path=a/b\n") == Dict("path" => "a/b")
    @test_throws ArgumentError Paths.extended("garbage")
end

isnothing(Sys.which("tar")) || @testset "tar archives" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    names(path) = sort([String(basename(entry)) for entry in Paths.children(path)])
    long = "a-directory-with-quite-a-long-name/" ^ 4 * "and-a-file-whose-name-is-long-enough-to-need-more-than-the-header-has-room-for.txt"
    function archived(populate, format)
        mktempdir() do dir
            mkdir(joinpath(dir, "tree"))
            populate(joinpath(dir, "tree"))
            run(`tar --format=$format -C $(joinpath(dir, "tree")) -cf $(joinpath(dir, "archive.tar")) .`)
            IOBuffer(read(joinpath(dir, "archive.tar")))
        end
    end
    gnu = if occursin("GNU", read(`tar --version`, String)) "gnu" else "gnutar" end # as bsdtar calls it
    for format in (gnu, "pax", "ustar")
        io = archived(format) do tree
            write(joinpath(tree, "top.txt"), "top"); mkpath(joinpath(tree, "d", "e")); write(joinpath(tree, "d", "e", "deep.bin"), 0x00:0xff)
            write(joinpath(tree, "run.sh"), "#!/bin/sh"); chmod(joinpath(tree, "run.sh"), 0o755); mkdir(joinpath(tree, "empty"))
            symlink("d/e", joinpath(tree, "short")); symlink("../top.txt", joinpath(tree, "d", "up")); symlink("/d/e/deep.bin", joinpath(tree, "abs"))
            hardlink(joinpath(tree, "top.txt"), joinpath(tree, "hard.txt"))
            format == "ustar" || (mkpath(dirname(joinpath(tree, long))); write(joinpath(tree, long), "long"))
        end
        fs = Paths.TarFilesystem(io)
        T(s) = Paths.FilePath(fs, P(s))
        @test fs isa Paths.TarFilesystem && isreadonly(fs) && isdir(T("/")) && T("/") isa Path
        @test setdiff(names(T("/")), ["a-directory-with-quite-a-long-name"]) == ["abs", "d", "empty", "hard.txt", "run.sh", "short", "top.txt"]
        @test read(T("/top.txt"), String) == read(T("/hard.txt"), String) == read(T("/d/up"), String) == "top"
        @test read(T("/d/e/deep.bin")) == read(T("/short/deep.bin")) == read(T("/abs")) == 0x00:0xff
        @test isdir(T("/d/e")) && isdir(T("/short")) && islink(T("/short")) && readlink(T("/short")) == P("d/e") && names(T("/short")) == ["deep.bin"]
        @test isempty(names(T("/empty"))) && isnothing(Paths.children(T("/top.txt"))) && filesize(T("/d/e/deep.bin")) == 256
        @test (Sys.iswindows() || filemode(T("/run.sh")) & 0o777 == 0o755) && isfile(T("/run.sh")) && mtime(T("/top.txt")) > 1.0e9 # Windows has no executable bit to archive
        format == "ustar" || @test read(T("/" * long), String) == "long"
        @test errno(() -> read(T("/missing"))) == Libc.ENOENT && errno(() -> open(T("/d"))) == Libc.EISDIR
        @test errno(() -> write(T("/new"), "x")) == errno(() -> mkdir(T("/dir"))) == errno(() -> rm(T("/top.txt"))) == Libc.EROFS
        @test mapreducepath(_ -> 0, e -> if isfile(e) filesize(e) else 0 end, +, T("/")) >= 3 + 3 + 256 + 9
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        cp(T("/d"), p"$mem/d")
        @test read(p"$mem/d/e/deep.bin") == 0x00:0xff && readlink(p"$mem/d/up") == P("../top.txt")
    end
    layers = map((
        tree -> (write(joinpath(tree, "a"), "1"); write(joinpath(tree, "b"), "1"); mkdir(joinpath(tree, "dir")); write(joinpath(tree, "dir", "x"), "1")),
        tree -> (touch(joinpath(tree, ".wh.b")); write(joinpath(tree, "c"), "2"); mkdir(joinpath(tree, "dir")); write(joinpath(tree, "dir", "y"), "2")),
        tree -> (mkdir(joinpath(tree, "dir")); touch(joinpath(tree, "dir", ".wh..wh..opq")); write(joinpath(tree, "dir", "z"), "3"); symlink("dir/z", joinpath(tree, "latest"))),
    )) do populate
        Paths.TarArchive(archived(populate, gnu))
    end
    image = foldl(Paths.CopyOnWriteFilesystem, layers)
    I(s) = Paths.FilePath(image, P(s))
    @test isreadonly(image) && names(I("/")) == ["a", "c", "dir", "latest"] && names(I("/dir")) == ["z"]
    @test read(I("/a"), String) == "1" && read(I("/latest"), String) == "3" && errno(() -> read(I("/b"))) == Libc.ENOENT
    container = Paths.CopyOnWriteFilesystem(image, Paths.MemoryFilesystem())
    R(s) = Paths.FilePath(container, P(s))
    write(R("/dir/z"), "changed"); rm(R("/a")); write(R("/dir/new"), "n")
    @test read(R("/latest"), String) == "changed" && names(R("/")) == ["c", "dir", "latest"] && names(R("/dir")) == ["new", "z"]
    @test read(I("/latest"), String) == "3" && read(I("/a"), String) == "1"
end

@testset "metadata, and creating without replacing" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    permissions(path) = filemode(path) & 0o777
    function exercise(root)
        write(p"$root/f", "content"); mkdir(p"$root/d")
        @test chmod(p"$root/f", 0o640) == p"$root/f" && permissions(p"$root/f") == 0o640
        hdl, dir = handle(p"$root/f"), handle(p"$root/d")
        chmod(hdl, 0o600); chmod(dir, P("../f"), 0o604)
        @test permissions(p"$root/f") == 0o604 && isfile(p"$root/f")
        chmod(p"$root/d", 0o700)
        @test permissions(p"$root/d") == 0o700 && isdir(p"$root/d")
        @test Paths.utime(p"$root/f", 1000, 2000.5) == p"$root/f" && mtime(p"$root/f") == 2000.5
        Paths.utime(hdl, 1, 3000.25)
        @test mtime(hdl) == 3000.25
        @test truncate(p"$root/f", 3) == p"$root/f" && read(p"$root/f", String) == "con"
        truncate(hdl, 5)
        @test read(p"$root/f") == [codeunits("con"); 0x00; 0x00] && permissions(p"$root/f") == 0o604
        foreach(close, (hdl, dir))
        @test errno(() -> chmod(p"$root/missing", 0o600)) == errno(() -> Paths.utime(p"$root/missing", 1, 1)) == Libc.ENOENT
        @test errno(() -> truncate(p"$root/missing", 0)) == Libc.ENOENT && errno(() -> truncate(p"$root/d", 0)) == Libc.EISDIR
        open(io -> write(io, "x"), p"$root/private"; write = true, create = true, mode = 0o600)
        @test permissions(p"$root/private") == 0o600
        @test errno(() -> open(p"$root/private"; write = true, create = true, exclusive = true)) == Libc.EEXIST
        open(io -> write(io, "new"), p"$root/fresh"; write = true, create = true, exclusive = true)
        @test read(p"$root/fresh", String) == "new" && read(p"$root/private", String) == "x"
        @test errno(() -> Base.rename(p"$root/fresh", p"$root/private"; replace = false)) == Libc.EEXIST
        @test Base.rename(p"$root/fresh", p"$root/renamed"; replace = false) == p"$root/renamed" && read(p"$root/private", String) == "x"
        @test_throws ArgumentError mv(p"$root/renamed", p"$root/private")
        mv(p"$root/renamed", p"$root/private"; force = true)
        @test read(p"$root/private", String) == "new"
        write(p"$root/script", "#!/bin/sh"); chmod(p"$root/script", 0o750)
        elsewhere = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        cp(p"$root/script", p"$elsewhere/script"); cp(p"$elsewhere/script", p"$root/back")
        @test permissions(p"$elsewhere/script") == permissions(p"$root/back") == 0o750
    end
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    exercise(mem)
    chmod(p"$mem/f", 0o400)
    @test read(p"$mem/f", String) == "con\0\0" && errno(() -> write(p"$mem/f", "x")) == errno(() -> open(handle(p"$mem/f"); append = true)) == Libc.EACCES
    chmod(p"$mem/f", 0o200)
    @test errno(() -> read(p"$mem/f")) == Libc.EACCES && write(p"$mem/f", "ok") == 2
    @test errno(() -> chown(p"$mem/f", 0, 0)) == Libc.EOPNOTSUPP
    readonly = Paths.FilePath(Paths.ReadOnlyFilesystem(Paths.filesystem(mem)), P("/"))
    @test errno(() -> chmod(p"$readonly/f", 0o600)) == errno(() -> Paths.utime(p"$readonly/f", 1, 1)) == errno(() -> truncate(p"$readonly/f", 0)) == Libc.EROFS
    @test errno(() -> chmod(handle(p"$readonly/f"), 0o600)) == Libc.EROFS && permissions(p"$mem/f") == 0o200
    exercise(Paths.FilePath(Paths.JailedFilesystem(p"$mem/d"), P("/")))
    base = Paths.MemoryFilesystem()
    write(Paths.FilePath(base, P("/below")), "b")
    exercise(Paths.FilePath(Paths.CopyOnWriteFilesystem(Paths.ReadOnlyFilesystem(base), Paths.MemoryFilesystem()), P("/")))
    cow = Paths.CopyOnWriteFilesystem(Paths.ReadOnlyFilesystem(base), Paths.MemoryFilesystem())
    chmod(Paths.FilePath(cow, P("/below")), 0o600); truncate(Paths.FilePath(cow, P("/below")), 0)
    @test permissions(Paths.FilePath(cow, P("/below"))) == 0o600 && permissions(Paths.FilePath(base, P("/below"))) == 0o664
    @test isempty(read(Paths.FilePath(cow, P("/below")))) && read(Paths.FilePath(base, P("/below")), String) == "b"
    POSIX && mktempdir() do d
        root = parse(Paths.LocalFilepath, d)
        exercise(root)
        @test chown(p"$root/f", -1, -1) == p"$root/f" && isnothing(chown(handle(p"$root/f"), -1, -1))
        mkdir(p"$root/jail")
        exercise(Paths.FilePath(Paths.JailedFilesystem(p"$root/jail"), P("/")))
    end
end

@testset "every public name has its documentation" begin
    @test isempty(filter(name -> name != :Paths && !haskey(Base.Docs.meta(Paths), Base.Docs.Binding(Paths, name)), names(Paths)))
end

@testset "a tidy path is one that parsing leaves as it is" begin
    texts = filter(text -> Paths.istidy(P, text), [String(rand(b"a./b\0", rand(0:9))) for _ in 1:20_000])
    @test length(texts) > 1000 && all(texts) do text
        parts = split(chopprefix(text, "/"), '/')
        !('\0' in text) && all(part -> part ∉ ("", ".", ".."), parts) && String(P(text)) === text && isabsolute(P(text)) == startswith(text, '/')
    end
    @test Paths.istidy(P, "/usr/lib/.config/x..y/z.jl") && Paths.istidy(P, "a/b") && !any(text -> Paths.istidy(P, text), ("", "/", ".", "a/", "//a", "../a", "a/./b", "./a"))
end

@testset "reading a file by its lines" begin
    mem = Paths.root(Paths.MemoryFilesystem())
    write(p"$mem/poem", "to be\nor not\n")
    dir = handle(mem)
    for file in (p"$mem/poem", p"$dir/poem", handle(p"$mem/poem"))
        @test collect(eachline(file)) == readlines(file) == ["to be", "or not"] && countlines(file) == 2 && readline(file) == "to be"
        @test readlines(file; keep = true) == ["to be\n", "or not\n"] && first(eachline(file; keep = true)) == "to be\n"
    end
    @test_throws Paths.MissingPath eachline(p"$mem/missing")
    mktempdir() do tmp
        local dir = parse(Paths.LocalFilepath, tmp)
        write(p"$dir/poem", "to be\nor not\n")
        descriptors() = if Sys.islinux() length(readdir("/proc/self/fd")) else 0 end
        before = descriptors()
        @test collect(eachline(p"$dir/poem")) == ["to be", "or not"] && countlines(p"$dir/poem") == 2
        @test descriptors() == before
    end
end

@testset "the same file, by its handles" begin
    mem = Paths.root(Paths.MemoryFilesystem())
    write(p"$mem/a", "x"); write(p"$mem/b", "x"); hardlink(p"$mem/a", p"$mem/again"); symlink(P("a"), p"$mem/link")
    @test samefile(handle(p"$mem/a"), handle(p"$mem/again")) && samefile(handle(p"$mem/a"), handle(p"$mem/link"))
    @test !samefile(handle(p"$mem/a"), handle(p"$mem/b")) && !samefile(handle(p"$mem/a"), handle(p"$mem/link"; follow = false))
    other = Paths.root(Paths.MemoryFilesystem())
    write(p"$other/a", "x")
    @test !samefile(handle(p"$mem/a"), handle(p"$other/a"))
    kv = KeyValueFilesystem(Dict("a" => "x", "b" => "x"))
    @test !samefile(handle(Paths.FilePath(kv, P("/a"))), handle(Paths.FilePath(kv, P("/b"))))
    snapshot = Paths.root(Paths.SnapshotFilesystem(Paths.ObjectStore(), mem))
    @test samefile(handle(p"$snapshot/a"), handle(p"$snapshot/b"))
end

@testset "a layer lists what any filesystem lists" begin
    mem = Paths.root(Paths.MemoryFilesystem())
    mkdir(p"$mem/dir"); write(p"$mem/dir/file", "xyz"); write(p"$mem/top", "t")
    kv = Paths.FilePath(KeyValueFilesystem(Dict("dir/file" => "xyz", "top" => "t")), P("/"))
    for inner in (mem, Paths.root(Paths.SnapshotFilesystem(Paths.ObjectStore(), mem)), kv)
        root = Paths.root(Paths.ReadOnlyFilesystem(Paths.filesystem(inner)))
        listed = Dict(basename(entry) => entry for entry in Paths.children(root))
        @test listed["dir"] isa Paths.Entry && isdir(listed["dir"]) && isfile(listed["top"]) && parent(listed["top"]) == root
        @test read(joinpath(only(Paths.children(listed["dir"]))), String) == "xyz"
        @test mapreducepath(_ -> 0, filesize, +, root) == 4
        @test @inferred(mapreducepath(_ -> 1, _ -> 0, +, root)) == 2
    end
end

@testset "snapshots, whose handles are hashes" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    names(path) = sort([String(basename(entry)) for entry in Paths.children(path)])
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    mkdir(p"$mem/src"); mkdir(p"$mem/src/deep"); write(p"$mem/src/a.jl", "same"); write(p"$mem/src/deep/b.jl", "same"); write(p"$mem/readme", "read me")
    write(p"$mem/run", "#!"); chmod(p"$mem/run", 0o755); symlink(P("src/deep"), p"$mem/short"); symlink(P("../a.jl"), p"$mem/src/deep/up"); mkdir(p"$mem/other"); write(p"$mem/other/c", "c")
    store = Paths.ObjectStore()
    fs = Paths.SnapshotFilesystem(store, mem)
    S(s) = Paths.FilePath(fs, P(s))
    @test isreadonly(fs) && isdir(S("/")) && names(S("/")) == ["other", "readme", "run", "short", "src"] && length(store.blobs) == 6
    @test read(S("/src/a.jl"), String) == read(S("/short/b.jl"), String) == read(S("/src/deep/up"), String) == read(S("/src/deep/../a.jl"), String) == "same"
    @test handle(S("/src/a.jl")) === handle(S("/src/deep/b.jl")) && handle(S("/src/a.jl")) isa Paths.ObjectHandle
    @test islink(S("/short")) && readlink(S("/short")) == P("src/deep") && isdir(S("/short")) && names(S("/short")) == ["b.jl", "up"]
    @test filemode(S("/run")) & 0o777 == 0o755 && filemode(S("/readme")) & 0o777 == 0o644 && mtime(S("/readme")) == 0 && filesize(S("/readme")) == 7
    deep = handle(S("/src/deep"))
    @test read(Paths.RelativePath(deep, P("b.jl")), String) == "same" && errno(() -> read(Paths.RelativePath(deep, P("../a.jl")))) == Libc.EXDEV
    @test errno(() -> read(Paths.RelativePath(deep, P("up")))) == Libc.EXDEV && read(Paths.RelativePath(handle(S("/src")), P("deep/up")), String) == "same"
    @test errno(() -> read(S("/missing"))) == Libc.ENOENT && errno(() -> read(S("/readme/x"))) == Libc.ENOTDIR && errno(() -> open(S("/src"))) == Libc.EISDIR
    @test errno(() -> write(S("/new"), "x")) == errno(() -> rm(S("/readme"))) == Libc.EROFS && read(S("/../readme"), String) == "read me"
    @test mapreducepath(_ -> 1, +, S("/")) == 11
    write(p"$mem/readme", "changed"); rm(p"$mem/run")
    later = Paths.SnapshotFilesystem(store, mem)
    @test read(Paths.FilePath(later, P("/readme")), String) == "changed" && read(S("/readme"), String) == "read me" && isfile(S("/run"))
    @test handle(Paths.FilePath(later, P("/src"))).id == handle(S("/src")).id && later.root != fs.root && length(store.blobs) == 7
    out = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    cp(S("/src"), p"$out/src")
    @test read(p"$out/src/deep/b.jl", String) == "same" && readlink(p"$out/src/deep/up") == P("../a.jl")
end

@testset "what an operation costs in calls" begin
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    dir = p"$mem/top"
    mkdir(dir)
    for level in 1:4
        dir = joinpath(dir, P("level$level"))
        mkdir(dir)
        foreach(n -> write(joinpath(dir, P("file$n")), "x"), 1:5)
    end
    fs = Paths.CountingFilesystem(Paths.filesystem(mem))
    fromroot() = sum((count for ((_, root), count) in fs.calls if root); init = 0)
    total() = sum(values(fs.calls); init = 0)
    @test mapreducepath(_ -> 1, +, Paths.FilePath(fs, P("/top"))) == 25 && fromroot() == 1 && total() <= 25
    empty!(fs.calls)
    out = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    cp(Paths.FilePath(fs, P("/top")), p"$out/copy")
    @test read(p"$out/copy/level1/level2/level3/level4/file5", String) == "x"
    @test fromroot() == 2 && total() <= 3 * 25 && get(fs.calls, (:open, false), 0) == 20
    empty!(fs.calls)
    @test read(Paths.FilePath(fs, P("/top/level1/file1")), String) == "x" && fs.calls == Dict((:open, true) => 1)
end

@testset "a layer that leaves out what is ignored" begin
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    for dir in ("build", "src", "src/build", "src/gen", "docs", "docs/out", "logs")
        mkdir(joinpath(mem, P(dir)))
    end
    for file in ("a.jl", "a.o", "notes.txt", "build/x", "src/b.jl", "src/b.o", "src/keep.o", "src/build/y", "src/gen/z.jl", "src/gen/special.jl",
                 "docs/index.md", "docs/out/page.html", "docs/draft.md", "logs/today.log", "logs/keep.log")
        write(joinpath(mem, P(file)), "x")
    end
    write(p"$mem/.gitignore", "# objects and builds\n*.o\nbuild/\n/notes.txt\nlogs/*.log\n!logs/keep.log\n\n")
    write(p"$mem/src/.gitignore", "!keep.o\ngen/**/z.jl\n/gen/z.jl\n")
    write(p"$mem/docs/.gitignore", "out\ndraft.??\n")
    fs = Paths.FilteredFilesystem(Paths.filesystem(mem))
    F(s) = Paths.FilePath(fs, P(s))
    names(path) = sort([String(basename(entry)) for entry in Paths.children(path)])
    @test names(F("/")) == [".gitignore", "a.jl", "docs", "logs", "src"]
    @test names(F("/src")) == [".gitignore", "b.jl", "gen", "keep.o"] && names(F("/src/gen")) == ["special.jl"]
    @test names(F("/docs")) == [".gitignore", "index.md"] && names(F("/logs")) == ["keep.log"]
    @test read(F("/a.o"), String) == "x" && isdir(F("/build")) && names(F("/build")) == ["x"]
    src = handle(F("/src"))
    @test names(src) == names(F("/src")) && names(Paths.RelativePath(src, P("gen"))) == ["special.jl"] && names(Paths.RelativePath(src, P("../docs"))) == [".gitignore", "index.md"]
    @test only(names(entry) for entry in Paths.children(F("/")) if basename(entry) == "src") == names(F("/src"))
    leaves = sort(mapreducepath(_ -> String[], entry -> [String(basename(entry))], vcat, F("/")))
    @test leaves == [".gitignore", ".gitignore", ".gitignore", "a.jl", "b.jl", "index.md", "keep.log", "keep.o", "special.jl"]
    out = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    cp(F("/"), p"$out/clean")
    @test mapreducepath(_ -> 1, +, p"$out/clean") == 14 && !ispath(p"$out/clean/build") && isfile(p"$out/clean/src/keep.o") && !ispath(p"$out/clean/src/b.o")
    write(F("/src/new.o"), "x"); Base.rename(F("/src/new.o"), F("/docs/moved.o"))
    @test isfile(p"$mem/docs/moved.o") && "moved.o" ∉ names(F("/docs"))
    other = Paths.FilteredFilesystem(Paths.filesystem(mem); ignorefile = ".ignore")
    @test "a.o" in names(Paths.FilePath(other, P("/"))) && "build" in names(Paths.FilePath(other, P("/")))
end

@testset "a layer that keeps copies of what is read" begin
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    mkdir(p"$mem/d"); write(p"$mem/d/f", "first")
    source = Paths.CountingFilesystem(Paths.filesystem(mem))
    copies = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    fs = Paths.CachedFilesystem(source, copies)
    C(s) = Paths.FilePath(fs, P(s))
    opens() = get(source.calls, (:open, true), 0) + get(source.calls, (:open, false), 0)
    age(path) = Paths.utime(path, time() - 60, time() - 60) # a file only just changed is not kept
    age(p"$mem/d/f")
    @test read(C("/d/f"), String) == read(C("/d/f"), String) == "first" && opens() == 1 && source.calls[(:stat, true)] == 2
    hdl = handle(C("/d/f"))
    @test read(hdl, String) == "first" && read(Paths.RelativePath(handle(C("/d")), P("f")), String) == "first" && opens() == 1
    @test only(read(entry, String) for entry in Paths.children(C("/d"))) == "first" && opens() == 1
    write(p"$mem/d/f", "second"); age(p"$mem/d/f")
    @test read(C("/d/f"), String) == "second" && read(hdl, String) == "second" && opens() == 2
    write(C("/d/g"), "written through"); age(p"$mem/d/g")
    @test read(p"$mem/d/g", String) == "written through" && read(C("/d/g"), String) == "written through" && length(collect(Paths.children(copies))) == 2
    @test isdir(C("/d")) && filesize(C("/d/f")) == 6
    # Changed again within one tick of a clock, a file has the size and time that it had before
    now = time()
    for content in ("one", "two")
        write(p"$mem/d/h", content); Paths.utime(p"$mem/d/h", now, now)
        @test read(C("/d/h"), String) == content
    end
end

struct PlainRemovals{F <: Paths.AbstractFilesystem, H <: Paths.AbstractFileHandle} <: Paths.PassthroughFilesystem{F, Paths.LayerHandle{PlainRemovals{F, H}, H}}
    fs::F
    PlainRemovals(fs::F) where {H <: Paths.AbstractFileHandle, F <: Paths.AbstractFilesystem{H}} = new{F, H}(fs)
end

Paths.inner(layer::PlainRemovals) = layer.fs
Base.rm(base::Paths.LayerBase{<:PlainRemovals}, path::Paths.AbstractPath) = rm(Paths.inner(base), path)

@testset "operations that come from the rest" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    function exercise(root)
        @test mkpath(p"$root/a/b/c") == p"$root/a/b/c" && isdir(p"$root/a/b/c") && mkpath(p"$root/a/b") == p"$root/a/b"
        write(p"$root/a/file", "x"); write(p"$root/a/b/c/deep", "y"); symlink(P("b"), p"$root/a/link")
        @test errno(() -> mkpath(p"$root/a/file/under")) in (Libc.ENOTDIR, Libc.EEXIST)
        @test readdir(p"$root/a") == ["b", "file", "link"] && readdir(p"$root/a/link") == ["c"] && isempty(readdir(p"$root/a/file"))
        dir = handle(p"$root/a")
        mkpath(Paths.RelativePath(dir, P("x/y")))
        @test readdir(Paths.RelativePath(dir, P("x"))) == ["y"] && isreadable(p"$root/a/file") && !isreadable(p"$root/a/missing")
        @test errno(() -> rm(p"$root/a")) == Libc.ENOTEMPTY
        rm(p"$root/a/link"; recursive = true)
        @test isdir(p"$root/a/b/c") && rm(p"$root/a"; recursive = true) == p"$root/a" && !ispath(p"$root/a")
        close(dir)
    end
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    exercise(mem)
    exercise(Paths.FilePath(PlainRemovals(Paths.filesystem(mem)), P("/")))
    mkdir(p"$mem/jail")
    exercise(Paths.FilePath(Paths.JailedFilesystem(p"$mem/jail"), P("/")))
    exercise(Paths.FilePath(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), PlainRemovals(Paths.MemoryFilesystem())), P("/")))
    POSIX && mktempdir() do d
        exercise(parse(Paths.LocalFilepath, d))
    end
    objects = KeyValueFilesystem(Dict("readme.md" => "hello", "src/a.jl" => "1 + 1"))
    @test isreadable(Paths.FilePath(objects, P("/readme.md"))) && !isexecutable(Paths.FilePath(objects, P("/readme.md"))) && readdir(Paths.FilePath(objects, P("/"))) == ["readme.md", "src"]
    @test isreadable(handle(Paths.FilePath(objects, P("/src/a.jl")))) && isnothing(close(objects))
    isnothing(Sys.which("tar")) || mktempdir() do d
        write(joinpath(d, "f"), "x")
        run(`tar -C $d -cf $(joinpath(d, "a.tar")) f`)
        io = open(joinpath(d, "a.tar"))
        fs = Paths.TarFilesystem(io)
        @test read(Paths.FilePath(fs, P("/f")), String) == "x" && isopen(io)
        close(fs)
        @test !isopen(io)
    end
    # A layer closes what it opened, and not what it was given
    jail = Paths.JailedFilesystem(p"$mem/jail")
    foreach(close, (Paths.ReadOnlyFilesystem(jail), Paths.JailedFilesystem(Paths.root(jail)), Paths.MergedFilesystem(jail, Paths.MemoryFilesystem())))
    @test isopen(jail.root)
    close(jail)
    @test !isopen(jail.root)
end

if Sys.iswindows()

@testset "Paths.jl windows filesystem backend" begin
    mktempdir() do tmp
        write(joinpath(tmp, "a.txt"), "hello")
        mkpath(joinpath(tmp, "sub"))
        write(joinpath(tmp, "sub", "b.txt"), "world")

        dir = parse(Paths.LocalFilepath, tmp)
        @test isabsolute(dir)
        @test length(dir) > 0

        # handle -> stat
        h = handle(dir)
        @test isopen(h)
        @test isdir(h)
        @test islink(h) == false
        st = stat(h)
        @test stat(dir).size == st.size # `Path` resolvable resolves through a handle
        close(h)
        @test !isopen(h)

        # file handle -> stat -> open -> read
        f = joinpath(dir, p"a.txt")
        fh = handle(f)
        @test isfile(fh)
        @test filesize(fh) == 5
        io = open(f; read = true)
        @test read(io, String) == "hello"
        close(io)
        close(fh)

        # a `..` from a handle leads to the parent of its directory
        handle(joinpath(dir, p"sub")) do sub
            @test read(Paths.RelativePath(sub, WindowsPath("..\\a.txt")), String) == "hello"
            @test isdir(Paths.RelativePath(sub, WindowsPath(".."))) && isfile(Paths.RelativePath(sub, WindowsPath("b.txt")))
        end

        # closing a stream opened over a handle must not close the shared OS handle
        fh = handle(f; read = true)
        io = open(fh; read = true)
        @test read(io, String) == "hello"
        close(io)
        @test filesize(fh) == 5 # handle survives `close(io)`
        close(fh)

        # create + write + read back
        g = joinpath(dir, p"new.txt")
        io = open(g; write = true)
        write(io, "abc")
        close(io)
        io = open(g; read = true)
        @test read(io, String) == "abc"
        close(io)

        # append
        io = open(g; append = true)
        write(io, "def")
        close(io)
        io = open(g; read = true)
        @test read(io, String) == "abcdef"
        close(io)

        # directory listing
        entries = collect(Paths.children(dir))
        @test sort(basename.(entries)) == ["a.txt", "new.txt", "sub"]
        sub = only(filter(isdir, entries))
        @test basename(sub) == "sub"
        @test basename.(collect(Paths.children(sub))) == ["b.txt"]
        file_entry = only(filter(e -> basename(e) == "a.txt", entries))
        @test isfile(file_entry)

        # entries resolve relative to the pinned directory handle
        @test filesize(stat(file_entry)) == 5
        @test filesize(handle(file_entry)) == 5
        @test isdir(stat(sub))
        @test parent(file_entry) == dir

        # directory opens follow junctions and directory symlinks
        link = tmp * "_link"
        run(`cmd /c mklink /J $link $tmp`)
        @test sort(basename.(collect(Paths.children(parse(Paths.LocalFilepath, link))))) ==
              ["a.txt", "new.txt", "sub"]

        # `stat` follows the junction to its target; `lstat` stays on the link
        lp = parse(Paths.LocalFilepath, link)
        @test samefile(stat(lp), stat(dir))
        @test !samefile(lstat(lp), stat(dir))

        # so does a handle, unless told not to
        handle(lp) do held
            @test isdir(held) && !islink(held) && handle(d -> samefile(held, d), dir)
            @test read(Paths.RelativePath(held, WindowsPath("a.txt")), String) == "hello"
        end
        @test handle(islink, lp; follow = false) && !handle(islink, dir; follow = false)
        @test_throws SystemError handle(lp; read = true, follow = false)
        @test handle(isfile, joinpath(dir, p"a.txt"); write = true, follow = false)
        @test realpath(lp) == realpath(dir)

        # going up from where the junction leads, and not from where it is
        deep = tmp * "_deep"
        run(`cmd /c mklink /J $deep $(joinpath(tmp, "sub"))`)
        handle(held -> (@test read(Paths.RelativePath(held, WindowsPath("..\\a.txt")), String) == "hello"), parse(Paths.LocalFilepath, deep))
        run(`cmd /c rmdir $deep`)

        # entry nature: links report their target through stat-based queries
        jentry = only(e for e in Paths.children(parse(Paths.LocalFilepath, dirname(tmp))) if
                      basename(e) == basename(tmp) * "_link")
        @test islink(jentry)
        @test isdir(jentry) # the target is a directory
        @test !isfile(jentry)
        @test samefile(stat(jentry), stat(dir))
        @test !samefile(lstat(jentry), stat(dir))

        # children of a handle
        h = handle(dir)
        @test sort(basename.(collect(Paths.children(h)))) == ["a.txt", "new.txt", "sub"]
        close(h)

        # relative paths resolve against the pinned parent handle
        h = handle(dir)
        rel = Paths.RelativePath(h, WindowsPath("a.txt"))
        hr = handle(rel)
        @test filesize(hr) == 5
        close(hr)
        io = open(rel; read = true)
        @test read(io, String) == "hello"
        close(io)
        deep = Paths.RelativePath(h, WindowsPath("sub/b.txt"))
        io = open(deep; read = true)
        @test read(io, String) == "world"
        close(io)
        subrel = Paths.RelativePath(h, WindowsPath("sub"))
        @test basename.(collect(Paths.children(subrel))) == ["b.txt"]
        close(h)

        # `open(::DirEntry)` goes through the pinned directory handle
        io = open(file_entry; read = true)
        @test read(io, String) == "hello"
        close(io)

        # samefile on handles
        h1, h2 = handle(f), handle(f)
        h3 = handle(joinpath(dir, p"sub"))
        @test samefile(h1, h2)
        @test !samefile(h1, h3)
        close(h1); close(h2); close(h3)

        # access checks: same answer through paths, handles and entries
        @test isreadable(f)
        @test iswritable(f)
        @test isexecutable(f)
        fh = handle(f)
        @test isreadable(fh) # permissions of the file, not of the handle's flags
        @test iswritable(fh)
        @test isexecutable(fh)
        close(fh)
        @test isreadable(file_entry)

        # filesystem traversal
        @test mapreducepath(_ -> 1, _ -> 0, +, dir) == 2 # branches: dir + sub
        @test mapreducepath(_ -> 1, +, dir) == 5         # all nodes: dir, sub, 3 files

        run(`cmd /c rmdir $link`)    # the junction only; its target is `tmp`
        close(first(entries).dir)    # release the pinned handles before cleanup
        GC.gc()                      # finalize the readers created inside mapreducepath
    end

    # read-only attribute
    mktempdir() do tmp
        ro = joinpath(tmp, "ro.txt")
        write(ro, "x")
        chmod(ro, 0o444)
        p = parse(Paths.LocalFilepath, ro)
        @test isreadable(p)
        @test !iswritable(p)
        ph = handle(p)
        @test isreadable(ph) # attribute-only handle: the file is still readable
        @test !iswritable(ph)
        close(ph)
        @test_throws Paths.PermissionDenied open(p; write = true)
    end
end

@testset "windows NT helpers" begin
    @test Paths.ntpath("C:\\x") == "\\??\\C:\\x" && Paths.ntpath("C:") == "\\??\\C:\\"
    @test Paths.ntpath("\\\\?\\C:\\x") == "\\??\\C:\\x"
    @test Paths.ntpath("\\\\srv\\share\\f") == "\\??\\UNC\\srv\\share\\f"
    @test Paths.ntpath("\\\\?\\UNC\\srv\\share") == "\\??\\UNC\\srv\\share"
    @test Paths.filetime(UInt32(0), UInt32(0)) < 0 # FILETIME 0 is 1601, before the unix epoch
    @test Paths.filetime(UInt32(Paths.FILETIME_EPOCH_OFFSET & 0xffffffff),
                         UInt32(Paths.FILETIME_EPOCH_OFFSET >> 32)) == 0.0 # exactly 1970-01-01
    @test_throws ArgumentError Paths.ntopen(C_NULL, zeros(UInt16, 32768),
                                            UInt32(Paths.SYNCHRONIZE), Paths.FILE_OPEN, UInt32(0))
end

end
# Passes under Wine, which is as near to Windows as it has been run
Sys.iswindows() && @testset "windows mutation, metadata and links" begin
    mktempdir() do d
        root = parse(Paths.LocalFilepath, d)
        W(s) = joinpath(root, WindowsPath(s))
        @test mkdir(W("dir")) == W("dir") && isdir(W("dir"))
        @test_throws Paths.ExistingPath mkdir(W("dir"))
        write(W("dir\\f.txt"), "one")
        dir = handle(W("dir"))
        beneath(s) = Paths.RelativePath(dir, WindowsPath(s))
        touch(beneath("t"))
        @test isfile(W("dir\\t")) && read(beneath("f.txt"), String) == "one"
        @test Base.rename(beneath("t"), W("moved")) == W("moved") && !ispath(W("dir\\t")) && isfile(W("moved"))
        @test_throws Paths.ExistingPath Base.rename(W("moved"), W("dir\\f.txt"); replace = false)
        @test_throws Paths.ExistingPath open(W("moved"); write = true, create = true, exclusive = true)
        hardlink(W("dir\\f.txt"), beneath("hard"))
        @test read(W("dir\\hard"), String) == "one" && stat(W("dir\\hard")).nlink == 2
        cp(W("dir\\f.txt"), W("copy.txt")); mv(W("copy.txt"), W("dir\\copy.txt"))
        @test read(W("dir\\copy.txt"), String) == "one" && readdir(W("dir")) == ["copy.txt", "f.txt", "hard"]
        Paths.utime(W("moved"), 1.0e9, 1.2e9)
        @test mtime(W("moved")) == 1.2e9
        chmod(W("moved"), 0o444)
        @test !iswritable(W("moved"))
        chmod(W("moved"), 0o644)
        @test iswritable(W("moved")) && truncate(W("dir\\f.txt"), 2) == W("dir\\f.txt") && read(W("dir\\f.txt"), String) == "on"
        linked = try symlink(WindowsPath("dir\\f.txt"), W("link")); true catch; false end # needs developer mode, or privilege
        linked && @test islink(W("link")) && readlink(W("link")) == WindowsPath("dir\\f.txt") && read(W("link"), String) == "on"
        close(dir)
        @test_throws SystemError rm(W("dir"))
        @test rm(W("dir"); recursive = true) == W("dir") && !ispath(W("dir"))
    end
end

Sys.iswindows() || include("local.jl")

Sys.islinux() && include("fuse.jl")

POSIX && @testset "the tour builds" begin
    include(joinpath(@__DIR__, "..", "demos", "generator", "Generator.jl"))
    tour = joinpath(@__DIR__, "..", "demos", "tour")
    page, texts... = mktempdir() do site
        invokelatest(Generator.build, tour, site; budget = 0.0) # each chapter runs, and an error in one is an error here
        map(name -> read(joinpath(site, name), String), ("index.html", "brief.md", "standard.md", "full.md"))
    end
    @test count("<section class=\"chapter\"", page) == count(endswith(".jl"), readdir(tour))
    @test occursin("<svg class=\"plot\"", page) && !occursin("/tmp/jl_", page)
    @test issorted(texts; by = length, lt = <) && allunique(texts)
    for text in texts
        @test count(r"^## "m, text) == count(endswith(".jl"), readdir(tour)) && iseven(count(r"^```"m, text))
        @test !occursin(r"\{(base|paths|bug|standard|full|correctness|ergonomics|performance)\}", text) && !occursin("!!! ", text)
        headed = Set(Generator.slug(m[1]) for m in eachmatch(r"^##+ (.*)$"m, text))
        @test issubset((m[1] for m in eachmatch(r"\]\(#([^)]*)\)", text)), headed) # what is linked to is shown
    end
end

@testset "a path literal says what it means" begin
    literal(source) = Core.eval(@__MODULE__, Meta.parse(source))
    pure(source) = String(literal(source).path)
    # At the start `~` and `@` are shorthands, but for a `\` before them, which is a character like any other further in
    @test p"\@hey" == p"./@hey" && basename(p"\@hey/x") == "x" && pure(raw"""p"\~" """) == "~" && p"\@"posix == P("@")
    @test pure(raw"""p"a/@b" """) == native("a/@b") && P(["a", "\\@b"]) == p"a/\@b"posix && p"C:\x\@types"win == WindowsPath(["C:", "x", "@types"])
    @test pure(raw"""p"\$x/a\$b" """) == native("\$x/a\$b")
    @test_throws raw"p\"\@hey/..." try literal("p\"@hey/x\"") catch err; throw(err isa LoadError ? err.error : err) end
    # What is interpolated is read as any code is
    @test pure("p\"a/\$(\\\"\\u00e9\\\")\"") == native("a/é") && pure("p\"\$(\\\"@hey\\\")/b\"") == native("@hey/b")
    parts = (x = ["a", "b"],)
    @test p"$(first(parts.x))-$(parts.x[2]).txt"posix == P("a-b.txt")
    @test_throws Exception literal(raw"""p"a$ b" """)
    @test_throws Exception literal(raw"""p"a$(b" """)
    # A `\` before a `$` is read as in a string, in pairs, and as itself anywhere else
    name = "x"
    @test p"C:\a\\\$Recycle.Bin"win == WindowsPath(["C:", "a", "\$Recycle.Bin"]) && p"C:\a\\$name"win == p"C:\a\\$name/."win == WindowsPath("C:/a/x")
    @test p"C:\\$name\b\\$name"win == p"C:/$name/b/$name"win && p"$name\b"win == WindowsPath("x/b")
    @test p"a\\\$b"posix == P("a\\\$b") && p"a\\$name"posix == P("a\\x") && p"a\\b"posix == P("a\\\\b") && p"\$$name"posix == P("\$x")
    # and after one it begins an escape, as of a string
    @test p"caf$\u00e9t"posix == P("café" * "t") && p"$\xc3$\xa9/$\U1f600$\t"posix == P("é/😀\t") && p"a$\u200bb$name$\e"posix == P("a\u200bbx\e")
    @test p"$\x7e"posix == P("~") && p"a/$\101b"posix == P("a/Ab") && p"$\x7e" == p"\~"
    @test p"a$\x2fb"posix == P("a/b") # the character it stands for, whichever that is
    for text in ("a\$\\0", "a\$\\q", "a\$\\", "a\$\\u")
        @test_throws Exception Core.eval(@__MODULE__, Expr(:macrocall, Symbol("@p_str"), LineNumberNode(1), text))
    end
    # A path is shown as a literal that gives it
    names = ["@hey", "~", "~x", "\$x", "a\nb", "n\xff", "é", "a\u200bb", "\e[31mred", "a b", "\$(1)", "\u0085a", "\U1f600\ue000f", "\xe2\x82", "\u200b\$", "\x01" * "1"]
    POSIX && append!(names, ["a\"b", "a\\", "a\\\$b", "\\@hey", "\\~", "\\", "a\\\"b", "a\\\e", "\\\\\$x", "\\\xff", "a\\\u200b\\\$"])
    for name in names, path in (Paths.LocalFilepath([name]), Paths.LocalFilepath(["a", name]), Paths.LocalFilepath([name, "b"]),
                                joinpath(p"/", Paths.LocalFilepath([name])))
        @test literal(repr(path)) == path && all(isprint, repr(path))
    end
    @test repr(Paths.LocalFilepath(["n\xff", "a\u200bb"])) == "p\"n\$\\xff/a\$\\u200bb\""
    @test repr(p"\@hey") == raw"""p"\@hey" """[1:end-1] && repr(p"a/b") == "p\"a/b\"" && literal(repr(abspath(p"."))) == abspath(p".")
end

@testset "a path stays within its filesystem" begin
    a, b = Paths.root(Paths.MemoryFilesystem()), Paths.root(Paths.MemoryFilesystem())
    write(p"$a/x", "x")
    @test startswith(p"$a/x", a) && endswith(p"$a/x", p"$a/x")
    @test !startswith(p"$a/x", b) && !startswith(a, b) && !endswith(p"$a/x", p"$b/x")
    # A command, or a C function, would look for it in the local filesystem
    @test_throws "cannot see" `cat $(p"$a/x")`
    @test_throws "cannot see" `cat $(handle(p"$a/x"))`
    @test_throws "cannot see" `cat $(first(Paths.children(a)))`
    @test_throws "cannot see" `cat $(Paths.root(Paths.ReadOnlyFilesystem(Paths.filesystem(a))))`
    @test_throws Exception @ccall strlen(p"$a/x"::Cstring)::Csize_t
    @test `cat $(P("/x"))` == `cat /x` && @ccall(strlen(P("/x")::Cstring)::Csize_t) == 2
    POSIX && mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, realpath(tmp))
        write(p"$dir/f", "x"); hardlink(p"$dir/f", p"$dir/other"); mkdir(p"$dir/d")
        held, within = handle(p"$dir/f"), handle(p"$dir/d")
        at = String(dir) # which is not `tmp` where that is reached through a link, as on macOS
        @test `cat $(p"$dir/f") $held $within $(p"$within/g")` == `cat $at/f $at/f $at/d $at/d/g`
        @test @ccall(strlen(p"$dir/f"::Cstring)::Csize_t) == ncodeunits(String(p"$dir/f"))
        rm(p"$dir/f"); rm(p"$dir/d") # the file has a name still, but not the one that the handle was taken by
        @test isnothing(pathof(held)) && isnothing(pathof(within))
        for gone in (held, within, p"$within/g")
            @test_throws Paths.MissingPath `cat $gone`
            @test_throws Paths.MissingPath realpath(gone)
            @test !isempty(sprint(print, gone)) # which a message can still name
        end
    end
end

@testset "a handle is what it was taken as" begin
    memory = Paths.root(Paths.MemoryFilesystem())
    write(p"$memory/f", "x")
    held = handle(p"$memory/f")
    @test handle(held) === held && handle(identity, held) === held
    @test_throws "already a handle" handle(held; write = true)
    @test_throws "already a handle" handle(identity, held; read = true)
    mktempdir() do tmp
        path = joinpath(parse(Paths.LocalFilepath, tmp), p"f")
        write(path, "x")
        for options in ((;), (; read = true))
            closed = handle(path; options...)
            close(closed)
            @test_throws "has been closed" open(closed; read = true)
            @test_throws "has been closed" read(closed)
        end
    end
end

@testset "a stream goes on being of the file once its handle is closed" begin
    mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, tmp)
        write(p"$dir/other", "OTHER!")
        for access in ((; read = true), (; read = true, write = true))
            write(p"$dir/f", "abcdef")
            held = handle(p"$dir/f"; access...)
            @test read(held, String) == read(held, String) == "abcdef"
            io = open(held; access...)
            @test read(io, 2) == b"ab"
            close(held)
            reused = [handle(p"$dir/other"; read = true, write = true) for _ in 1:4] # one of which has the descriptor that `held` had
            @test read(seekstart(io), String) == "abcdef"
            haskey(access, :write) && write(seekstart(io), "AB")
            close(io)
            @test read(p"$dir/other", String) == "OTHER!" && read(p"$dir/f", String) == if haskey(access, :write) "ABcdef" else "abcdef" end
            foreach(close, reused)
        end
        streamed(path) = open(handle(path; read = true); read = true) # nothing holds the handle once it returns
        io = streamed(p"$dir/other")
        GC.gc()
        @test read(io, String) == "OTHER!"
        close(io)
        POSIX || return
        held = handle(p"$dir/other"; read = true)
        chmod(p"$dir/other", 0o000) # which takes nothing from a handle that has it open
        @test read(held, String) == read(held, String) == "OTHER!"
        close(held)
        run(`mkfifo $dir/pipe`)
        writer = Threads.@spawn write(p"$dir/pipe", "through")
        @test read(handle(p"$dir/pipe"; read = true), String) == "through"
        wait(writer)
    end
end

@testset "a handle gives its own file another name" begin
    function relinks(dir)
        write(p"$dir/first", "one")
        held = handle(p"$dir/first")
        mv(p"$dir/first", p"$dir/moved")
        write(p"$dir/first", "two") # the path now leads to another file
        @test hardlink(held, p"$dir/kept") == p"$dir/kept" && read(p"$dir/kept", String) == "one" && read(p"$dir/first", String) == "two"
        @test samefile(p"$dir/kept", p"$dir/moved") && !samefile(p"$dir/kept", p"$dir/first")
        rm(p"$dir/kept"); rm(p"$dir/moved")
        @test_throws Union{SystemError, Paths.FilesystemError} hardlink(held, p"$dir/again") # a file that has no name left cannot be given one
        close(held)
    end
    memory = Paths.root(Paths.MemoryFilesystem())
    relinks(memory)
    relinks(Paths.root(Paths.JailedFilesystem(memory)))
    @test_throws Paths.UnsupportedOperation hardlink(handle(Paths.root(Paths.ReadOnlyFilesystem(Paths.filesystem(memory)))), p"$memory/no")
    Sys.islinux() && mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, tmp)
        relinks(dir)
        mkdir(p"$dir/jail")
        relinks(Paths.root(Paths.JailedFilesystem(p"$dir/jail")))
        symlink(P("first"), p"$dir/link")
        handle(link -> hardlink(link, p"$dir/alias"), p"$dir/link"; follow = false)
        @test islink(p"$dir/alias") && readlink(p"$dir/alias") == P("first")
        @test_throws Paths.FilesystemError handle(sub -> hardlink(sub, p"$dir/dirlink"), p"$dir/jail")
    end
end

@testset "the text of a link is followed as it was written" begin
    walked(T, text) = ((top, names) = Paths.steps(T, text); (top, collect(names)))
    @test walked(P, "/a/./b//../c/") == (P("/"), ["a", "b", "..", "c"]) && walked(P, "../x") == (nothing, ["..", "x"])
    @test walked(P, "") == (nothing, []) && walked(WindowsPath, "a/..\\b") == (nothing, ["a", "..", "b"])
    @test Paths.final(last(Paths.steps(P, "/a/b/./"))) == ("b", "/a/") && Paths.final(last(Paths.steps(P, "/"))) == (nothing, "/")
    # `l` is `a/../target`, where `a` is a link to a directory elsewhere
    function crossing(dir)
        mkpath(p"$dir/elsewhere/deep"); mkpath(p"$dir/root"); write(p"$dir/elsewhere/target", "physical"); write(p"$dir/root/target", "lexical")
        symlink(P("../elsewhere/deep"), p"$dir/root/a")
        link = p"$dir/root/l"
        symlink(Paths.base(link), link.path, "a/../target")
    end
    function follows(dir)
        @test read(p"$dir/root/l", String) == "physical" && realpath(p"$dir/root/l") == p"$dir/elsewhere/target"
        @test readlink(p"$dir/root/l") == p"$dir/elsewhere/target".path && Paths.linktext(p"$dir/root/l") == "a/../target"
        handle(p"$dir/root") do within
            @test read(p"$within/l", String) == "physical" && realpath(within, "a/../target").path == p"$dir/elsewhere/target".path
            @test realpath(within, "a/..").path == p"$dir/elsewhere".path && pathof(within).path == p"$dir/root".path
        end
        handle(link -> @test(readlink(link) == p"$dir/elsewhere/target".path), p"$dir/root/l"; follow = false)
    end
    memory = Paths.root(Paths.MemoryFilesystem())
    crossing(memory)
    follows(memory)
    follows(Paths.root(Paths.MergedFilesystem(Paths.MemoryFilesystem(), Paths.filesystem(memory))))
    follows(Paths.root(Paths.JailedFilesystem(memory)))
    cp(p"$memory/root", p"$memory/copy")
    @test Paths.linktext(p"$memory/copy/l") == "a/../target"
    write(p"$memory/gone", "x")
    held = handle(p"$memory/gone")
    rm(p"$memory/gone")
    @test isnothing(pathof(held))
    @test_throws Paths.UnsupportedOperation pathof(handle(Paths.root(Paths.SnapshotFilesystem(Paths.ObjectStore(), memory))))
    POSIX && mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, realpath(tmp))
        crossing(dir)
        follows(dir)
        @test realpath(Paths.LocalFilesystem(), String(dir.path) * "/root/a/../target") == p"$dir/elsewhere/target"
        @test invoke(realpath, Tuple{Paths.FilesystemBase, AbstractString}, Paths.LocalFilesystem(), String(dir.path) * "/root/l") == p"$dir/elsewhere/target"
        @test_throws ArgumentError realpath(Paths.LocalFilesystem(), "a\0b")
        jail = Paths.root(Paths.JailedFilesystem(dir))
        follows(jail)
        if Sys.islinux() # elsewhere the jail always walks each name itself
            rooted = Paths.OPENAT2_AVAILABLE[]
            Paths.OPENAT2_AVAILABLE[] = false
            try follows(jail) finally Paths.OPENAT2_AVAILABLE[] = rooted end
        end
        cp(p"$dir/root", p"$memory/across")
        @test Paths.linktext(p"$memory/across/l") == "a/../target"
        write(p"$dir/gone", "x")
        removed = handle(p"$dir/gone")
        rm(p"$dir/gone")
        @test isnothing(pathof(removed))
    end
end

@testset "where a path leads" begin
    errno(f) = try f(); 0 catch e; e.errnum end
    for root in (Paths.root(Paths.MemoryFilesystem()), Paths.root(Paths.ReadOnlyFilesystem(Paths.MemoryFilesystem())))
        inner = Paths.root(Paths.filesystem(root) isa Paths.MemoryFilesystem ? Paths.filesystem(root) : Paths.filesystem(root).fs)
        mkpath(p"$inner/real/deep"); write(p"$inner/real/deep/file", "x")
        symlink(P("real"), p"$inner/link"); symlink(P("/real/deep"), p"$inner/real/abs"); symlink(P("../link/deep/file"), p"$inner/real/up")
        symlink(P("loop"), p"$inner/loop"); symlink(P("nowhere"), p"$inner/broken")
        @test realpath(p"$root/real/deep/file") == p"$root/real/deep/file" && realpath(root) == root
        @test realpath(p"$root/link/deep/file") == p"$root/real/deep/file" && realpath(p"$root/link") == p"$root/real"
        @test realpath(p"$root/link/abs/file") == p"$root/real/deep/file" && realpath(p"$root/link/up") == p"$root/real/deep/file"
        @test errno(() -> realpath(p"$root/loop")) == Libc.ELOOP && errno(() -> realpath(p"$root/broken")) == Libc.ENOENT
        @test errno(() -> realpath(p"$root/real/missing")) == Libc.ENOENT
        @test samefile(p"$root/link/deep/file", p"$root/real/up") && !samefile(p"$root/real", p"$root/real/deep") && !samefile(p"$root/broken", p"$root/broken")
    end
    kv = Paths.FilePath(KeyValueFilesystem(Dict("a" => "x", "b" => "x")), P("/a"))
    @test samefile(kv, kv) && !samefile(kv, Paths.FilePath(Paths.filesystem(kv), P("/b")))
    POSIX && mktempdir() do tmp
        dir = parse(Paths.LocalFilepath, realpath(tmp))
        mkdir(p"$dir/real"); write(p"$dir/real/file", "x"); symlink(P("real"), p"$dir/link"); hardlink(p"$dir/real/file", p"$dir/hard")
        @test realpath(p"$dir/link/file") == p"$dir/real/file" && errno(() -> realpath(p"$dir/missing")) == Libc.ENOENT
        @test samefile(p"$dir/hard", p"$dir/link/file") && !samefile(p"$dir/hard", p"$dir/real") && !samefile(p"$dir/missing", p"$dir/missing")
        held = handle(p"$dir/real")
        @test abspath(p"$dir/real") == p"$dir/real" && abspath(Paths.RelativePath(held, P("file"))) == p"$dir/real/file"
        @test realpath(Paths.RelativePath(handle(p"$dir/link"), P("file"))) == p"$dir/real/file"
        before = pwd()
        @test cd(() -> (abspath(Paths.LocalFilepath("file")), realpath(Paths.LocalFilepath("../link/file")), relpath(p"$dir/hard", abspath(p"."))), p"$dir/real") ==
            (p"$dir/real/file", p"$dir/real/file", P("../hard"))
        @test pwd() == before
        @test cd(pwd, held) == String(p"$dir/real") && pwd() == before && errno(() -> cd(p"$dir/real/file")) == Libc.ENOTDIR
        cd(p"$dir/link")
        @test pwd() == String(p"$dir/real") && abspath(Paths.LocalFilepath(".")) == p"$dir/real" == cwd()
        deep = joinpath(dir, P(join(fill("a-directory-with-quite-a-long-name", 12), '/'))) # longer than the first buffer tried
        mkpath(deep)
        @test cd(cwd, deep) == deep && cwd() == p"$dir/real" && isabsolute(cwd())
        cd(before)
        @test cwd() == parse(Paths.LocalFilepath, before)
    end
end

include("conformance.jl")

@testset "path types keep to their properties" begin
    Conformance.pathtype(PosixPath; roots = ("/",))
    Conformance.pathtype(WindowsPath; roots = ("C:\\", "\\\\server\\share\\"))
end

@testset "every filesystem keeps to the interface" begin
    memory() = Paths.root(Paths.MemoryFilesystem())
    populated() = (root = memory(); (Paths.filesystem(root), Conformance.fixture(root)))
    @testset "memory" Conformance.filesystem(memory())
    @testset "a jail of memory" Conformance.filesystem(Paths.root(Paths.JailedFilesystem(memory())))
    @testset "copy-on-write" Conformance.filesystem(Paths.root(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem())))
    @testset "a jail of copy-on-write" Conformance.filesystem(
        Paths.root(Paths.JailedFilesystem(Paths.root(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem())))))
    @testset "a jail of filtered copy-on-write" Conformance.filesystem(
        Paths.root(Paths.JailedFilesystem(Paths.root(Paths.FilteredFilesystem(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem()))))))
    @testset "a jail of merged" ((fs, links) = populated(); Conformance.reading(Paths.root(Paths.JailedFilesystem(Paths.root(Paths.MergedFilesystem(Paths.MemoryFilesystem(), fs)))); links))
    @testset "cached" Conformance.filesystem(Paths.root(Paths.CachedFilesystem(Paths.MemoryFilesystem(), memory())))
    @testset "counting" Conformance.filesystem(Paths.root(Paths.CountingFilesystem(Paths.MemoryFilesystem())))
    @testset "copy-on-write over what is there" begin
        fs, links = populated()
        root = Paths.root(Paths.CopyOnWriteFilesystem(fs, Paths.MemoryFilesystem()))
        Conformance.reading(root; links); Conformance.writing(root); Conformance.reading(root; links)
    end
    @testset "read-only" ((fs, links) = populated(); Conformance.reading(Paths.root(Paths.ReadOnlyFilesystem(fs)); links))
    @testset "merged" ((fs, links) = populated(); Conformance.reading(Paths.root(Paths.MergedFilesystem(Paths.MemoryFilesystem(), fs)); links))
    @testset "a snapshot" ((fs, links) = populated(); Conformance.reading(Paths.root(Paths.SnapshotFilesystem(Paths.ObjectStore(), Paths.root(fs))); links))
    @testset "a key-value store" Conformance.reading(Paths.FilePath(KeyValueFilesystem(Dict(Conformance.FILES)), P("/")))
    POSIX && mktempdir() do tmp
        dir(name) = parse(Paths.LocalFilepath, mkdir(joinpath(realpath(tmp), name)))
        @testset "local" Conformance.filesystem(dir("local"))
        @testset "local, from a handle" Conformance.filesystem(handle(dir("handle")))
        @testset "a jail of local" Conformance.filesystem(Paths.root(Paths.JailedFilesystem(dir("jail"))))
        @testset "filtered local" Conformance.filesystem(Paths.FilePath(Paths.FilteredFilesystem(Paths.LocalFilesystem()), dir("filtered").path))
        @testset "a tar archive" begin
            links = Conformance.fixture(dir("tree"))
            run(`tar -C $(joinpath(tmp, "tree")) -cf $(joinpath(tmp, "archive.tar")) .`)
            Conformance.reading(Paths.FilePath(Paths.TarFilesystem(IOBuffer(read(joinpath(tmp, "archive.tar")))), P("/")); links)
        end
    end
end

