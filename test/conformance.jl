# Checks that a path type, or a filesystem, behaves as the interface says, whatever it is.
#
#     Conformance.pathtype(P; roots)   properties of a pure path type, on random paths
#     Conformance.filesystem(root)     every layer of the interface, in an empty writable directory
#     Conformance.fixture(root)        writes the tree that `reading` expects
#     Conformance.reading(root)        the reading layer alone, for a filesystem that cannot be written to
#
# Each property is one test that lists the inputs it failed for.

module Conformance

using Test, Paths
using Paths: PlainPath, FilePath, RelativePath, MissingPath, ExistingPath, UnsupportedOperation, UnrelatedPaths, InsufficientParents,
    genericpath, pseudoparent, pseudoself, separator, children

# Pure paths

# A path is well formed when it is exactly what parsing its own text gives, separator bookkeeping included
function wellformed(path::P) where {P <: PlainPath}
    again = parse(P, String(path))
    path == again && genericpath(path).rootsep == genericpath(again).rootsep && genericpath(path).lastsep == genericpath(again).lastsep
end

holds(property, cases) = @test isempty(first(Iterators.filter(case -> !property(case...), cases), 3))

# What `f` gives, or the exception it throws
attempt(f) = try f() catch err; err end

"""
    pathtype(P; roots, names, trials)

Check the pure path type `P` on `trials` random paths made of `names`: relative
ones, some beginning with `..`, and absolute ones under each of `roots`.
"""
function pathtype(::Type{P}; roots, names = ("a", "bc", "d.e", ".f", "g.h.i"), trials::Int = 300) where {P <: PlainPath}
    sep, up, self = separator(P), pseudoparent(P), pseudoself(P)
    plain() = parse(P, join(rand(names, rand(1:4)), sep))
    relative() = parse(P, join(vcat(fill(up, rand((0, 0, 1, 2))), rand(names, rand(0:4)), [self]), sep))
    absolute() = parse(P, rand(roots) * join(rand(names, rand(0:4)), sep))
    anypath() = rand((plain, relative, absolute))()
    named(path) = !isnothing(basename(path)) && path != parse(P, self) && !isnothing(parent(path)) && String(basename(path)) in names
    @testset "paths of type $P" begin
        each = [anypath() for _ in 1:trials]
        pairs = [(anypath(), rand((plain, relative))()) for _ in 1:trials]
        @testset "a path is what its text parses to" begin
            holds(wellformed, zip(each))
            holds(path -> hash(path) == hash(parse(P, String(path))), zip(each))
            holds(path -> isabsolute(path) == !isnothing(root(path)), zip(each))
        end
        @testset "segments" begin
            holds(path -> length(path) == length(collect(path)), zip(each))
            holds(path -> foldl(joinpath, map(segment -> parse(P, String(segment)), collect(path))) == path, zip(each))
        end
        @testset "parent and basename" begin
            holds(path -> !named(path) || joinpath(parent(path), parse(P, String(basename(path)))) == path, zip(each))
            holds(path -> isnothing(parent(path)) || wellformed(parent(path)), zip(each))
            holds(path -> isnothing(root(path)) || startswith(path, root(path)), zip(each))
        end
        @testset "joining" begin
            holds(pairs) do a, b
                joined = attempt(() -> joinpath(a, b))
                joined isa InsufficientParents || joined == parse(P, String(a) * sep * String(b)) && wellformed(joined)
            end
            holds((a, b) -> joinpath(a, parse(P, self)) == a && attempt(() -> joinpath(a, absolute())) isa Exception, pairs)
            holds(((a, b) for (a, b) in pairs if isnothing(root(a)))) do a, b
                c = plain()
                joinpath(joinpath(a, b), c) == joinpath(a, joinpath(b, c)) == joinpath(a, b, c)
            end
            holds(a -> (b = plain(); startswith(joinpath(a, b), a) && endswith(joinpath(a, b), b)), zip(each))
        end
        @testset "one path from another" begin
            holds([rand(Bool) ? (absolute(), absolute()) : (relative(), relative()) for _ in 1:trials]) do path, start
                from = attempt(() -> relpath(path, start))
                from isa UnrelatedPaths || !isabsolute(from) && wellformed(from) && joinpath(start, from) == path
            end
            holds(a -> (b = plain(); relpath(joinpath(a, b), a) == b), zip(each))
            holds((a, b) -> isabsolute(a) == isabsolute(b) || attempt(() -> relpath(a, b)) isa UnrelatedPaths, [(anypath(), anypath()) for _ in 1:trials])
        end
        @testset "extensions" begin
            holds(zip(filter(named, each))) do path
                x, y = withext(path, "x"), withext(path, ".y")
                wellformed(x) && withext(x, "y") == y && parent(x) == parent(path) && endswith(String(y), ".y") && withext(x, "") == withext(path, "")
            end
        end
    end
end

# Filesystems

const FILES = ("file.txt" => "hello\n", "empty" => "", "dir/inner.txt" => "inner", "dir/deep/leaf" => "leaf")
# `through` leads to `dir/inner.txt`, as `far` is a link; `around` and `lost` have a `..` after what is not one
const LINKS = ("link" => "file.txt", "dirlink" => "dir", "dangling" => "nowhere", "far" => "dir/deep",
               "through" => "far/../inner.txt", "around" => "dir/../file.txt", "lost" => "nowhere/../file.txt")
const Failure = Union{SystemError, Paths.FilesystemError}

within(root, text::String) = joinpath(root, parse(Paths.pathtype(root), text))
thrown(f) = try f(); nothing catch err; err end
names(listing) = sort!([String(basename(entry)) for entry in listing])

"""
    fixture(root) -> Bool

Write the tree that `reading` expects into the empty directory `root`. Returns
whether the filesystem has symbolic links, which are then part of the tree.
"""
function fixture(root)
    for (name, content) in FILES
        mkpath(parent(within(root, name)))
        write(within(root, name), content)
    end
    try
        for (name, target) in LINKS
            link = within(root, name)
            symlink(Paths.base(link), link.path, target)
        end
        true
    catch err
        err isa UnsupportedOperation || rethrow()
        false
    end
end

"""
    reading(root; links::Bool = false)

Check the reading layer on the directory `root`, which holds what `fixture`
writes: with its symbolic links if `links` is set.
"""
function reading(root; links::Bool = false)
    at(text) = within(root, text)
    @testset "reading" begin
        @testset "what is there" begin
            @test isdir(root) && isfile(at("file.txt")) && isdir(at("dir")) && isdir(at("dir/deep")) && !isdir(at("file.txt")) && !isfile(at("dir"))
            @test filesize(at("file.txt")) == 6 && ispath(at("empty")) && filesize(at("empty")) == 0
            @test !ispath(at("missing")) && !isfile(at("missing")) && !isdir(at("dir/missing")) && !ispath(stat(at("missing")))
            @test !ispath(at("file.txt/under"))
            @test samefile(at("file.txt"), at("file.txt")) && !samefile(at("file.txt"), at("empty")) && !samefile(at("missing"), at("missing"))
        end
        @testset "contents" begin
            @test read(at("file.txt"), String) == "hello\n" && read(at("dir/deep/leaf")) == b"leaf" && isempty(read(at("empty")))
            @test readlines(at("file.txt")) == ["hello"] && collect(eachline(at("file.txt"))) == ["hello"]
            @test readuntil(at("dir/inner.txt"), 'e') == "inn" && readuntil(at("dir/inner.txt"), 'e'; keep = true) == "inne"
            @test String(take!(copyuntil(IOBuffer(), at("dir/inner.txt"), 'e'))) == "inn" && String(take!(copyline(IOBuffer(), at("file.txt")))) == "hello"
            @test open(io -> read(io, String), at("dir/inner.txt")) == "inner"
            @test thrown(() -> read(at("missing"))) isa MissingPath
            @test thrown(() -> isempty(read(at("dir"))) || error("A directory was read as a file")) isa Union{Nothing, Failure}
        end
        @testset "listing" begin
            expected = sort!(vcat(["dir", "empty", "file.txt"], if links collect(first.(LINKS)) else String[] end))
            @test names(children(root)) == expected == readdir(root)
            @test names(children(at("dir"))) == ["deep", "inner.txt"] && isnothing(children(at("file.txt")))
            listed = Dict(String(basename(entry)) => entry for entry in children(at("dir"))) # used once the listing has ended
            @test isdir(listed["deep"]) && isfile(listed["inner.txt"]) && !isdir(listed["inner.txt"]) && !islink(listed["deep"])
            @test filesize(listed["inner.txt"]) == 5 && read(listed["inner.txt"], String) == "inner"
            @test joinpath(listed["deep"]) == at("dir/deep") && parent(listed["deep"]) == at("dir") && names(children(listed["deep"])) == ["leaf"]
            @test mapreducepath(_ -> 0, _ -> 1, +, root) == length(FILES) + links * length(LINKS)
        end
        @testset "handles" begin
            handle(at("dir")) do dir
                @test isdir(stat(dir)) && names(children(dir)) == ["deep", "inner.txt"]
                @test read(within(dir, "inner.txt"), String) == "inner" && isfile(within(dir, "deep/leaf")) && !ispath(within(dir, "missing"))
            end
            handle(at("file.txt")) do file
                @test isfile(stat(file)) && filesize(file) == 6 && open(io -> read(io, String), file) == "hello\n" && isnothing(children(file))
            end
        end
        links && @testset "links" begin
            @test islink(at("link")) && isfile(at("link")) && !islink(at("file.txt")) && read(at("link"), String) == "hello\n"
            @test readlink(at("link")) == parse(Paths.pathtype(root), "file.txt") && samefile(at("link"), at("file.txt"))
            @test islink(lstat(at("dangling"))) && !ispath(at("dangling")) && thrown(() -> read(at("dangling"))) isa MissingPath
            @test isdir(at("dirlink")) && names(children(at("dirlink"))) == ["deep", "inner.txt"] && read(at("dirlink/inner.txt"), String) == "inner"
            listed = Dict(String(basename(entry)) => entry for entry in children(root))
            @test islink(listed["link"]) && isfile(listed["link"]) && isdir(listed["dirlink"]) && !ispath(listed["dangling"]) && !islink(listed["dir"])
            @test names(children(listed["dirlink"])) == ["deep", "inner.txt"]
            root isa FilePath && @test realpath(at("dirlink/deep/leaf")) == within(realpath(root), "dir/deep/leaf")
        end
        links && @testset "a link with `..` in its text" begin
            P, fs = Paths.pathtype(root), Paths.filesystem(root)
            @test read(at("through"), String) == "inner" && read(at("around"), String) == "hello\n"
            @test islink(lstat(at("lost"))) && !ispath(at("lost"))
            @test Paths.linktext(Paths.base(at("through")), at("through").path) == "far/../inner.txt"
            @test readlink(at("around")) == readlink(at("lost")) == parse(P, "file.txt")
            @test isabsolute(readlink(at("through"))) && read(FilePath(fs, readlink(at("through"))), String) == "inner"
            listed = Dict(String(basename(entry)) => entry for entry in children(root))
            @test readlink(listed["through"]) == readlink(at("through")) && readlink(listed["around"]) == parse(P, "file.txt")
            handle(at("through"); follow = false) do link
                @test Paths.linktext(link) == "far/../inner.txt"
                @test thrown(() -> readlink(link) == readlink(at("through")) || error("A handle read its link otherwise")) isa Union{Nothing, UnsupportedOperation}
            end
            if root isa FilePath
                real = within(realpath(root), "dir/inner.txt")
                @test realpath(at("through")) == real == realpath(fs, String(at("far").path) * "/../inner.txt")
                handle(root) do dir
                    @test thrown(() -> realpath(dir, "far/../inner.txt").path == real.path || error("A handle resolved the text otherwise")) isa Union{Nothing, UnsupportedOperation}
                end
                @test thrown(() -> realpath(fs, String(at("missing").path))) isa MissingPath
            end
        end
    end
end

"""
    writing(root)

Check the creating and modifying layers in the directory `root`, which is left
as it was found.
"""
function writing(root)
    at(text) = within(root, "scratch/" * text)
    @testset "writing" begin
        mkdir(within(root, "scratch"))
        @testset "creating" begin
            mkdir(at("made")); mkpath(at("a/b/c")); mkpath(at("a/b/c"))
            @test isdir(at("made")) && isdir(at("a/b/c")) && isempty(collect(children(at("made"))))
            @test thrown(() -> mkdir(at("made"))) isa ExistingPath && thrown(() -> mkdir(at("no/such"))) isa MissingPath
            write(at("a/new"), "one")
            @test thrown(() -> mkpath(at("a/new"))) isa ExistingPath && read(at("a/new"), String) == "one"
            @test read(at("a/new"), String) == "one"
            write(at("a/new"), "2")
            @test read(at("a/new"), String) == "2" && filesize(at("a/new")) == 1
            @test thrown(() -> write(at("a/new"))) isa MethodError && read(at("a/new"), String) == "2"
            @test write(at("a/new"), "a", 0x62, "c") == 3 && read(at("a/new"), String) == "abc"
            write(at("a/new"), "2")
            @test thrown(() -> write(at("no/such/file"), "x")) isa MissingPath
            @test thrown(() -> open(at("a/new"); write = true, exclusive = true)) isa ExistingPath
            touch(at("a/touched"))
            @test isfile(at("a/touched")) && filesize(at("a/touched")) == 0 && names(children(at("a"))) == ["b", "new", "touched"]
        end
        @testset "modifying" begin
            open(io -> write(io, "34"), at("a/new"); append = true)
            @test read(at("a/new"), String) == "234"
            truncate(at("a/new"), 2)
            @test read(at("a/new"), String) == "23"
            @test read!(at("a/new"), zeros(UInt8, 2)) == b"23" && thrown(() -> read!(at("a/new"), zeros(UInt8, 3))) isa EOFError
            handle(at("a/new")) do file
                @test thrown(() -> rm(file)) isa ArgumentError && thrown(() -> Base.rename(file, at("a/other"))) isa ArgumentError
                @test write(file, "longer") == 6 && write(file, "32") == 2 && read(file, String) == "32" == read(at("a/new"), String) && write(file, "23") == 2
                root isa FilePath && @test thrown(() -> realpath(file).path == realpath(at("a/new")).path || error("A handle is elsewhere")) isa Union{Nothing, UnsupportedOperation}
                linked = thrown(() -> hardlink(file, at("a/linked")))
                @test linked isa Union{Nothing, UnsupportedOperation} && thrown(() -> hardlink(at("a/new"), file)) isa ArgumentError
                if isnothing(linked)
                    @test read(at("a/linked"), String) == "23" && thrown(() -> hardlink(file, at("a/linked"))) isa ExistingPath
                    rm(at("a/linked"))
                end
            end
            before = mtime(at("a/new"))
            touch(at("a/new"))
            @test mtime(at("a/new")) >= before
        end
        @testset "copying and moving" begin
            write(at("a/b/c/leaf"), "leaf")
            cp(at("a/new"), at("copied")); cp(at("a"), at("tree"))
            @test read(at("copied"), String) == "23" && isfile(at("a/new")) && read(at("tree/b/c/leaf"), String) == "leaf" && isdir(at("a/b/c"))
            @test thrown(() -> cp(at("a/new"), at("copied"))) isa Exception && read(at("copied"), String) == "23"
            @test thrown(() -> Paths.withbases(Paths.copyfile, at("a/touched"), at("copied"))) isa ExistingPath && read(at("copied"), String) == "23"
            if isnothing(thrown(() -> symlink(parse(Paths.pathtype(root), "nowhere"), at("dangling")))) # a link is something, wherever it leads
                @test thrown(() -> cp(at("a/new"), at("dangling"))) isa ArgumentError
                @test thrown(() -> open(at("dangling"); write = true, exclusive = true)) isa ExistingPath
                @test islink(lstat(at("dangling"))) && !ispath(lstat(at("nowhere")))
                rm(at("dangling"))
            end
            cp(at("a/touched"), at("copied"); force = true)
            @test filesize(at("copied")) == 0
            mv(at("copied"), at("moved")); mv(at("tree"), at("grove"))
            @test !ispath(at("copied")) && isfile(at("moved")) && !ispath(at("tree")) && read(at("grove/b/c/leaf"), String) == "leaf"
            @test thrown(() -> mv(at("moved"), at("a/new"))) isa Exception && isfile(at("moved")) && read(at("a/new"), String) == "23"
            @test thrown(() -> mv(at("missing"), at("other"))) isa MissingPath
            if isnothing(thrown(() -> hardlink(at("a/new"), at("a/same")))) # to rename one name of a file to another of it does nothing
                if samefile(stat(at("a/new")), stat(at("a/same")))
                    Base.rename(at("a/new"), at("a/same"))
                    @test isfile(at("a/new")) && isfile(at("a/same"))
                end
                rm(at("a/same"))
            end
            mkdir(at("whole"))
            handle(dir -> cp(joinpath(dir, parse(Paths.pathtype(root), ".")), at("whole"); force = true), at("a"))
            @test names(children(at("whole"))) == names(children(at("a")))
            rm(at("whole"); recursive = true)
        end
        @testset "what is listed, by its entry" begin
            mkdir(at("listed"))
            foreach(name -> write(at("listed/" * name), name), ("kept", "moved", "copied", "removed", "written"))
            entry(listing, name) = only(entry for entry in listing if basename(entry) == name)
            # while its directory is being listed, and once the listing has ended
            for found in (name -> entry(children(at("listed")), name), name -> entry(collect(children(at("listed"))), name))
                write(found("written"), "new")
                @test read(found("written"), String) == "new" == read(at("listed/written"), String) && filesize(found("written")) == 3
                truncate(found("written"), 1)
                @test read(at("listed/written"), String) == "n" && touch(found("written")) isa Paths.Entry
                @test cp(found("copied"), at("listed/copy")) == at("listed/copy") && read(at("listed/copy"), String) == "copied"
                @test thrown(() -> cp(found("kept"), found("copy"))) isa Exception && read(at("listed/copy"), String) == "copied"
                cp(found("kept"), found("copy"); force = true)
                @test read(at("listed/copy"), String) == "kept" && isfile(found("kept"))
                mv(found("moved"), at("listed/elsewhere"))
                @test !ispath(at("listed/moved")) && read(found("elsewhere"), String) == "moved"
                Base.rename(found("elsewhere"), at("listed/moved"))
                rm(found("removed")); rm(found("copy"))
                @test names(children(at("listed"))) == ["copied", "kept", "moved", "written"]
                @test rm(found("kept")) isa Paths.Entry && thrown(() -> rm(at("listed/kept"))) isa MissingPath
                write(at("listed/kept"), "kept"); write(at("listed/removed"), "removed"); write(at("listed/written"), "written")
            end
            mkdir(at("listed/dir")); write(at("listed/dir/inner"), "x")
            dir = entry(children(at("listed")), "dir")
            @test readdir(dir) == ["inner"] && thrown(() -> rm(dir)) isa Failure && rm(dir; recursive = true) === dir && !ispath(at("listed/dir"))
            rm(at("listed"); recursive = true)
        end
        @testset "removing" begin
            rm(at("moved"))
            @test !ispath(at("moved")) && thrown(() -> rm(at("moved"))) isa MissingPath
            @test thrown(() -> rm(at("a"))) isa Failure && isfile(at("a/b/c/leaf"))
            rm(within(root, "scratch"); recursive = true)
            @test !ispath(within(root, "scratch"))
        end
    end
end

"""
    filesystem(root)

Check every layer of the interface in the empty, writable directory `root`.
"""
function filesystem(root)
    links = fixture(root)
    reading(root; links)
    writing(root)
    reading(root; links)
end

end
