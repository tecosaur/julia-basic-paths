# What is measured. Each function gives the operations of one table.

using Paths, BufferIO, Random
using Paths: LocalFilepath, children, reader, writer

local_path(text::String) = parse(LocalFilepath, text)

# What is random is the same in every run
const RNG = Xoshiro(1)

word() = randstring(RNG, 'a':'z', rand(RNG, 1:14))

# Paths as text. A processor soon learns how each branch goes for a thousand paths that come round in the same order,
# and with that does some operations in a third of the time that they take on paths it has not just seen. So the
# paths are of irregular shapes, and are gone over in a new order each time.

const NAMES = [string("/home/user/", rand(RNG, ("projects", "work", "notes")), '/', join((word() * "/" for _ in 1:rand(RNG, 0:7))), word(), '.', rand(RNG, ("jl", "md", "toml", "c"))) for _ in 1:1000]
const UNTIDY = map(name -> replace(name, '/' => _ -> rand(RNG, ("/", "/", "//", "/./", "/other/../"))), NAMES)
const COPIES = map(name -> String(copy(codeunits(name))), NAMES) # as two strings that are the one object are equal without being compared
const ORDER = collect(0:length(NAMES) - 1) # from zero, for the other languages

over(f::F, items) where {F} = (n = 0; for i in ORDER n += f(items[i + 1]) end; n)
over(f::F, items, others) where {F} = (n = 0; for i in ORDER n += f(items[i + 1], others[i + 1]) end; n)
length_of(path) = ncodeunits(String(path))

hashed(items) = over(item -> (Base.donotdelete(hash(item)); 1), items)

# Where strings are and how long they are, for the other languages to use the same ones
located(texts) = [(pointer(text), ncodeunits(text)) for text in texts]

function names(libraries)
    for (_, library) in libraries
        given = dlsym(library, :names_given; throw_error = false)
        isnothing(given) || Native(given, "", "", located([NAMES; COPIES; UNTIDY]), length(NAMES))()
    end
    paths, again = local_path.(NAMES), local_path.(COPIES)
    sub, file, below, across = PosixPath("sub"), PosixPath("file.txt"), "/home/user", "/home/user/projects"
    top, away = local_path(below), local_path(across)
    each(name, symbol, paths, base = nothing; q = "") =
        Operation(name, symbol, paths, base; q, data = ORDER, before = () -> shuffle!(ORDER), per = length(NAMES))
    [each("parse, already tidy", :parse, () -> over(length_of ∘ local_path, NAMES)),
     each("parse, with . and ..", :tidy, () -> over(length_of ∘ local_path, UNTIDY), () -> over(ncodeunits ∘ normpath, UNTIDY)),
     each("join two segments", :join, () -> over(x -> length_of(joinpath(x, sub, file)), paths), () -> over(x -> ncodeunits(joinpath(x, "sub", "file.txt")), NAMES)),
     each("join, by a literal", :none, () -> over(x -> length_of(p"$x/sub/file.txt"), paths), () -> over(x -> ncodeunits("$x/sub/file.txt"), NAMES)),
     each("parent", :parent, () -> over(length_of ∘ parent, paths), () -> over(ncodeunits ∘ dirname, NAMES)),
     each("last name", :last_name, () -> over(ncodeunits ∘ basename, paths), () -> over(ncodeunits ∘ basename, NAMES)),
     each("replace the extension", :replace_extension, () -> over(x -> length_of(withext(x, "md")), paths), () -> over(x -> ncodeunits(string(first(splitext(x)), ".md")), NAMES)),
     each("go over the segments", :segments, () -> over(x -> sum(ncodeunits, x) - 1, paths), () -> over(x -> sum(ncodeunits, eachsplit(x, '/')), NAMES)),
     each("equality, of equal paths", :equality, () -> over(==, paths, again), () -> over(==, NAMES, COPIES)),
     each("hash", :hashing, () -> hashed(paths), () -> hashed(NAMES)),
     each("starts with", :starts_with, () -> over(x -> startswith(x, away), paths); q = across),
     each("relative, to one above", :relative_below, () -> over(x -> length_of(relpath(x, top)), paths), () -> over(x -> ncodeunits(relpath(x, below)), NAMES); q = below),
     each("relative, to another", :relative_across, () -> over(x -> length_of(relpath(x, away)), paths), () -> over(x -> ncodeunits(relpath(x, across)), NAMES); q = across)]
end

# Files and directories, small enough that the time is of the calls and not of moving data

const SMALL = rand(UInt8, 200)

# Twenty directories of fifty files
function plant(tree::String, content = "")
    mkdir(tree)
    for i in 0:19
        mkdir(joinpath(tree, "d$i"))
        foreach(j -> write(joinpath(tree, "d$i", "f$j"), content), 0:49)
    end
end

function plant(tree::Path)
    mkdir(tree)
    for i in 0:19
        dir = mkdir(p"$tree/d$(string(i))")
        foreach(j -> write(p"$dir/f$(string(j))", ""), 0:49)
    end
end

count_children(dir) = (n = 0; for _ in children(dir) n += 1 end; n)
size_below(entry) = if isfile(entry) filesize(entry) else 0 end
size_below(tree::String) = sum(sum(file -> filesize(joinpath(dir, file)), files; init = 0) for (dir, _, files) in walkdir(tree))

function files(root::String)
    at(name) = joinpath(root, name)
    write(at("small"), SMALL)
    write(at("medium"), rand(UInt8, 2^16))
    write(at("text"), "x"^200)
    for (dir, entries) in ("fifty" => 50, "many" => 5000, "real" => 1)
        mkdir(at(dir))
        foreach(i -> write(at("$dir/f$i"), SMALL), 1:entries)
    end
    symlink("real", at("link"))
    mkpath(at("real/a/b/c/d/e/f"))
    write(at("real/a/b/c/d/e/f/g"), SMALL)
    plant(at("tree"), SMALL)
    small, medium, text, out, new, missing, fifty, many, linked, linkeddeep, tree, made, deep =
        local_path.(at.(("small", "medium", "text", "out", "new", "missing", "fifty", "many", "link/f1", "link/a/b/c/d/e/f/g", "tree", "made", "deep/a/b")))
    held, dir = handle(small; read = true), handle(local_path(root))
    fd(hdl) = Int(reinterpret(Int32, hdl.fd))
    beneath = joinpath(dir, PosixPath("small"))
    absent(f) = try f(); 0 catch; -1 end
    cleared(name) = () -> rm(at(name); recursive = true)
    [Operation("open and close", :open_close, () -> (close(handle(small; read = true)); 0), () -> (close(open(at("small"))); 0); p = at("small")),
     Operation("stat", :stat_file, () -> filesize(small), () -> filesize(at("small")); p = at("small")),
     Operation("stat, nothing there", :stat_missing, () -> Int(ispath(missing)), () -> Int(ispath(at("missing"))); p = at("missing")),
     Operation("stat, from an open directory", :stat_beneath, () -> filesize(beneath); p = "small", n = fd(dir)),
     Operation("stat of an open file", :stat_handle, () -> filesize(held); n = fd(held)),
     Operation("read 200 B", :read_file, () -> length(read(small)), () -> length(read(at("small"))); p = at("small")),
     Operation("read 200 B as text", :read_text, () -> ncodeunits(read(text, String)), () -> ncodeunits(read(at("text"), String)); p = at("text")),
     Operation("read 200 B of an open file", :read_handle, () -> length(read(held)); n = fd(held)),
     Operation("read 64 kB", :read_file, () -> length(read(medium)), () -> length(read(at("medium"))); p = at("medium")),
     Operation("read, nothing there", :read_missing, () -> absent(() -> read(missing)), () -> absent(() -> read(at("missing"))); p = at("missing")),
     Operation("write 200 B", :write_file, () -> write(out, SMALL), () -> write(at("out"), SMALL); p = at("out"), data = SMALL),
     Operation("change the mode", :change_mode, () -> (chmod(small, 0o644); 0), () -> (chmod(at("small"), 0o644); 0); p = at("small")),
     Operation("make and remove a directory", :mkdir_remove, () -> (rm(mkdir(new)); 0), () -> (rm(mkdir(at("new"))); 0); q = at("new")),
     Operation("rename there and back", :rename_twice, () -> (Base.rename(small, new); Base.rename(new, small); 0), () -> (Base.rename(at("small"), at("new")); Base.rename(at("new"), at("small")); 0); p = at("small"), q = at("new")),
     Operation("link, read the link, remove", :link_read_remove, () -> (symlink(small, new); n = length_of(readlink(new)); rm(new); n), () -> (symlink(at("small"), at("new")); n = ncodeunits(readlink(at("new"))); rm(at("new")); n); p = at("small"), q = at("new")),
     Operation("copy 200 B, remove", :copy_remove, () -> (cp(small, new); rm(new); 200), () -> (cp(at("small"), at("new")); rm(at("new")); 200); p = at("small"), q = at("new"), n = 200),
     Operation("realpath", :real_path, () -> length_of(realpath(small)), () -> ncodeunits(realpath(at("small"))); p = at("small"), n = 1),
     Operation("realpath, through a link", :real_path, () -> length_of(realpath(linked)), () -> ncodeunits(realpath(at("link/f1"))); p = at("link/f1")),
     Operation("realpath, through a link, deep", :real_path, () -> length_of(realpath(linkeddeep)), () -> ncodeunits(realpath(at("link/a/b/c/d/e/f/g"))); p = at("link/a/b/c/d/e/f/g"), n = 2),
     Operation("children, of 50", :children, () -> count_children(fifty); p = at("fifty")),
     Operation("children, of 5000", :children, () -> count_children(many); p = at("many")),
     Operation("readdir, of 50", :list, () -> length(readdir(fifty)), () -> length(readdir(at("fifty"))); p = at("fifty")),
     Operation("readdir, of 5000", :list, () -> length(readdir(many)), () -> length(readdir(at("many"))); p = at("many")),
     Operation("walk 1000 files", :walk_tree, () -> mapreducepath(Returns(0), Returns(1), +, tree), () -> sum(length(files) for (_, _, files) in walkdir(at("tree"))); p = at("tree")),
     Operation("sizes of 1000 files", :tree_size, () -> mapreducepath(size_below, +, tree), () -> size_below(at("tree")); p = at("tree")),
     Operation("make 1000 files", :create_tree, () -> (plant(made); 0), () -> (plant(at("made")); 0); p = at("made"), after = cleared("made")),
     Operation("copy 1000 files", :copy_tree, () -> (cp(tree, made); 0), () -> (cp(at("tree"), at("made")); 0); p = at("tree"), q = at("made"), after = cleared("made")),
     Operation("remove 1000 files", :remove_tree, () -> (rm(made; recursive = true); 0), () -> (rm(at("made"); recursive = true); 0); p = at("made"), before = () -> plant(at("made"))),
     Operation("mkpath, three levels", :make_path, () -> (mkpath(deep); 0), () -> (mkpath(at("deep/a/b")); 0); p = at("deep/a/b"), after = cleared("deep")),
     Operation("mkpath, already there", :path_present, () -> (mkpath(fifty); 0), () -> (mkpath(at("fifty")); 0); p = at("fifty"))]
end

# Reading and writing through a buffer. A path is opened as an `IOStream`, as a string is, or read and written with
# BufferIO. That can work on the text in place where the others do, which an `IOStream` has no way to do.

const PLACES = rand(RNG, 0:2^20 - 8, 1000)
const PIECES = [word() for _ in 1:20_000]
const INTEGERS = rand(RNG, 1:10^9, 20_000) .>> rand(RNG, 0:29, 20_000)

# Fold `f` over what the buffer of `io` holds each time that it is filled
function blocks(f::F, state, io) where {F}
    while (block = get_nonempty_buffer(io)) !== nothing
        state = f(state, block)
        consume(io, length(block))
    end
    state
end

function words((total, within), block)
    for byte in block
        space = (byte == UInt8(' ')) | (byte == UInt8('\n'))
        total += !space & !within
        within = !space
    end
    total, within
end

last_column(line::AbstractString) = parse(Int, SubString(line, findlast(==(','), line) + 1))
last_column(line) = foldl((n, digit) -> 10n + (digit - UInt8('0')), @view line[findlast(==(UInt8(',')), line) + 1:end]; init = 0)

function filtered(from, to)
    kept = 0
    for line in eachline(from; keep = true)
        occursin("ERROR", line) || continue
        write(to, line)
        kept += 1
    end
    kept
end

write_pieces(io) = sum(piece -> write(io, piece), PIECES)

function sum_bytes(io)
    total = 0
    while !eof(io) total += read(io, UInt8) end
    total
end

function read_places(io)
    bytes, total = zeros(UInt8, 8), 0
    for place in PLACES
        seek(io, place)
        read!(io, bytes)
        total += bytes[1]
    end
    total
end

function streams(root::String)
    at(name) = joinpath(root, name)
    write(at("log"), join((string(if rand(RNG) < 0.02 "ERROR" else "INFO" end, ' ', join((word() for _ in 1:rand(RNG, 1:12)), ' '), '\n') for _ in 1:20_000)))
    write(at("csv"), join((string(i, ',', word(), ',', number, '\n') for (i, number) in enumerate(INTEGERS))))
    write(at("bytes"), rand(UInt8, 2^20))
    log, out = local_path(at("log")), local_path(at("out"))
    lengths(io) = sum(ncodeunits, eachline(io))
    # What reads `file` by `f`, as a stream of either kind unless BufferIO has a way of its own
    function reads(name, symbol, f::F, file, buffered::G = f; data = UInt8[]) where {F, G}
        text, path = at(file), local_path(at(file))
        Operation(name, symbol, () -> open(f, path), () -> open(f, text); bufferio = () -> reader(buffered, path), p = text, data)
    end
    [reads("lines, a string for each", :line_strings, lengths, "log"),
     Operation("lines, in place", :line_lengths, nothing; bufferio = () -> reader(io -> sum(length, line_views(io)), log), p = at("log")),
     reads("count the words", :count_words, io -> sum(line -> count(Returns(true), eachsplit(line)), eachline(io)), "log", io -> first(blocks(words, (0, false), io))),
     reads("add up a column of a CSV", :sum_column, io -> sum(last_column, eachline(io)), "csv", io -> sum(last_column, line_views(io))),
     Operation("keep some lines", :filter_lines, () -> open(to -> open(from -> filtered(from, to), log), out; write = true), () -> open(to -> open(from -> filtered(from, to), at("log")), at("out"), "w");
               bufferio = () -> writer(to -> reader(from -> filtered(from, to), log), out), p = at("log"), q = at("out")),
     Operation("write 20,000 short pieces", :write_pieces, () -> open(write_pieces, out; write = true), () -> open(write_pieces, at("out"), "w");
               bufferio = () -> writer(write_pieces, out), p = at("out"), data = located(PIECES)),
     reads("add up bytes, one by one", :sum_bytes, sum_bytes, "log"),
     reads("8 B from each of 1000 places", :read_places, read_places, "bytes"; data = PLACES)]
end

# Moving 64 MB, where the time is of copying memory

function bulk(root::String)
    at(name) = joinpath(root, name)
    content, room = rand(UInt8, 2^26), zeros(UInt8, 2^26)
    write(at("large"), content)
    large, out, new = local_path.(at.(("large", "out", "new")))
    [Operation("read into new memory", :read_file, () -> length(read(large)), () -> length(read(at("large"))); p = at("large")),
     Operation("read into an array", :read_into, () -> length(read!(large, room)), () -> length(read!(at("large"), room)); p = at("large"), data = room),
     Operation("write", :write_file, () -> write(out, content), () -> write(at("out"), content); p = at("out"), data = content),
     Operation("copy, remove", :copy_remove, () -> (cp(large, new); rm(new); 2^26), () -> (cp(at("large"), at("new")); rm(at("new")); 2^26); p = at("large"), q = at("new"), n = 2^26)]
end
