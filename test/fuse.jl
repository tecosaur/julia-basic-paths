# Mounts are reached through other processes: a blocking call into one from here would wait on this process to answer it

@testset "FUSE protocol records" begin
    F = Paths.FUSE
    @test sizeof.((F.InHeader, F.OutHeader, F.Attr, F.EntryOut, F.AttrOut, F.OpenOut, F.InitOut, F.StatfsOut, F.MsgHdr)) ==
        (40, 16, 88, 128, 104, 16, 64, 80, 56)
end

# Standing in for the kernel: requests are written to a socket that the mount serves, and its replies read back
mutable struct Kernel
    socket::RawFD
    unique::UInt64
end

function connected(body, root)
    sockets = zeros(Cint, 2)
    @ccall socketpair(1::Cint, 5::Cint, 0::Cint, sockets::Ptr{Cint})::Cint # SOCK_SEQPACKET keeps each message whole
    mount = Paths.FUSE.Mount(root, RawFD(sockets[1]), p"/nowhere")
    try
        body(Kernel(RawFD(sockets[2]), 0), mount)
    finally
        @ccall close(sockets[2]::Cint)::Cint
        wait(mount)
    end
end

function send(kernel::Kernel, opcode, nodeid, body = UInt8[])
    kernel.unique += 1
    message = IOBuffer()
    write(message, Ref(Paths.FUSE.InHeader(40 + length(body), opcode, kernel.unique, nodeid, 0, 0, 0, 0, 0)), body)
    bytes = take!(message)
    @ccall write(kernel.socket::RawFD, bytes::Ptr{UInt8}, length(bytes)::Csize_t)::Cssize_t
end

function ask(kernel::Kernel, opcode, nodeid, body = UInt8[])
    send(kernel, opcode, nodeid, body)
    buf = zeros(UInt8, 1 << 18)
    n = @ccall gc_safe = true read(kernel.socket::RawFD, buf::Ptr{UInt8}, length(buf)::Csize_t)::Cssize_t
    header = Paths.FUSE.load(Paths.FUSE.OutHeader, buf)
    @test header.len == n && header.unique == kernel.unique
    -header.error, buf[17:n]
end

record(fields...) = (io = IOBuffer(); foreach(field -> write(io, field), fields); take!(io))
named(name) = [codeunits(name); 0x00]

@testset "the FUSE protocol, without the kernel" begin
    F = Paths.FUSE
    mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
    write(p"$mem/f.txt", "hello world"); mkdir(p"$mem/d"); write(p"$mem/d/deep.txt", "x")
    symlink(P("f.txt"), p"$mem/link"); hardlink(p"$mem/f.txt", p"$mem/hard")
    connected(mem) do kernel, mount
        err, data = ask(kernel, 26, 0, record(UInt32(7), UInt32(45), UInt32(131072), typemax(UInt32), zeros(UInt32, 12)))
        init = F.load(F.InitOut, data)
        @test err == 0 && length(data) == 64 && (init.major, init.minor, init.maxwrite) == (7, 31, 131072) && init.flags == 0x29
        err, data = ask(kernel, 3, 1, zeros(UInt8, 16))
        @test err == 0 && F.load(F.AttrOut, data).attr.mode & 0o170000 == 0o040000
        err, data = ask(kernel, 1, 1, named("f.txt"))
        file = F.load(F.EntryOut, data)
        @test err == 0 && file.attr.size == 11 && file.attr.mode & 0o170000 == 0o100000 && file.attr.nlink == 2
        err, data = ask(kernel, 1, 1, named("hard"))
        @test F.load(F.EntryOut, data).nodeid == file.nodeid && mount.nodes[file.nodeid].lookups == 2
        @test first(ask(kernel, 1, 1, named("missing"))) == Libc.ENOENT
        err, data = ask(kernel, 1, 1, named("link"))
        link = F.load(F.EntryOut, data)
        @test link.attr.mode & 0o170000 == 0o120000 && link.nodeid != file.nodeid
        @test ask(kernel, 5, link.nodeid) == (0, codeunits("f.txt"))
        @test first(ask(kernel, 5, file.nodeid)) == Libc.EINVAL
        err, data = ask(kernel, 14, file.nodeid, record(UInt32(0), UInt32(0)))
        fh = F.load(F.OpenOut, data).fh
        @test err == 0
        @test ask(kernel, 15, file.nodeid, record(fh, UInt64(6), UInt32(4096), zeros(UInt8, 20))) == (0, codeunits("world"))
        @test ask(kernel, 15, file.nodeid, record(fh, UInt64(0), UInt32(5), zeros(UInt8, 20))) == (0, codeunits("hello"))
        @test ask(kernel, 15, file.nodeid, record(fh, UInt64(99), UInt32(5), zeros(UInt8, 20))) == (0, UInt8[])
        @test ask(kernel, 25, file.nodeid, record(fh, zeros(UInt8, 16))) == (0, UInt8[])
        @test ask(kernel, 18, file.nodeid, record(fh, zeros(UInt8, 16))) == (0, UInt8[]) && isempty(mount.streams)
        @test first(ask(kernel, 14, 1, record(UInt32(0), UInt32(0)))) == Libc.EISDIR
        @test first(ask(kernel, 27, file.nodeid, record(UInt32(0), UInt32(0)))) == Libc.ENOTDIR
        err, data = ask(kernel, 27, 1, record(UInt32(0), UInt32(0)))
        dh = F.load(F.OpenOut, data).fh
        function listed(offset, size)
            err, data = ask(kernel, 28, 1, record(dh, UInt64(offset), UInt32(size), zeros(UInt8, 20)))
            entries, at = Tuple{String, UInt32, UInt64}[], 0
            while at < length(data)
                next, namelen, kind = F.load(UInt64, data, at + 8), F.load(UInt32, data, at + 16), F.load(UInt32, data, at + 20)
                push!(entries, (String(data[at + 25:at + 24 + namelen]), kind, next))
                at += cld(24 + namelen, 8) * 8
            end
            @test err == 0 && at == length(data)
            entries
        end
        everything = listed(0, 4096)
        @test sort(first.(everything)) == ["d", "f.txt", "hard", "link"]
        @test Dict(first(e) => e[2] for e in everything) == Dict("d" => 4, "f.txt" => 8, "hard" => 8, "link" => 10)
        pieces = Tuple{String, UInt32, UInt64}[]
        while true
            piece = listed(if isempty(pieces) 0 else last(pieces)[3] end, 64)
            isempty(piece) && break
            append!(pieces, piece)
        end
        @test pieces == everything
        @test ask(kernel, 29, 1, record(dh, zeros(UInt8, 16))) == (0, UInt8[]) && isempty(mount.listings)
        err, data = ask(kernel, 17, 1)
        @test err == 0 && length(data) == 80 && F.load(F.StatfsOut, data).namelen == 255
        @test first(ask(kernel, 34, 1, zeros(UInt8, 8))) == Libc.ENOSYS
        send(kernel, 2, file.nodeid, record(UInt64(1)))
        send(kernel, 42, 0, record(UInt32(2), UInt32(0), file.nodeid, UInt64(1), link.nodeid, UInt64(1)))
        @test first(ask(kernel, 3, link.nodeid, zeros(UInt8, 16))) == Paths.ESTALE
        @test first(ask(kernel, 3, file.nodeid, zeros(UInt8, 16))) == Paths.ESTALE && collect(keys(mount.nodes)) == [1]
        err, data = ask(kernel, 1, 1, named("d"))
        dir = F.load(F.EntryOut, data).nodeid
        err, data = ask(kernel, 1, dir, named("deep.txt"))
        @test err == 0 && F.load(F.EntryOut, data).attr.size == 1
        @test ask(kernel, 38, 0) == (0, UInt8[])
    end
end

@testset "changes through the FUSE protocol" begin
    F = Paths.FUSE
    for root in (Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/"),
                 Paths.FilePath(Paths.CopyOnWriteFilesystem(Paths.MemoryFilesystem(), Paths.MemoryFilesystem()), P("/")))
        connected(root) do kernel, mount
            entry(reply) = F.load(F.EntryOut, last(reply))
            @test first(ask(kernel, 26, 0, record(UInt32(7), UInt32(45), UInt32(131072), typemax(UInt32), zeros(UInt32, 12)))) == 0
            made = ask(kernel, 9, 1, record(UInt32(0o755), UInt32(0o022), named("dir")))
            dir = entry(made).nodeid
            @test first(made) == 0 && entry(made).attr.mode == 0o040755 && isdir(p"$root/dir")
            @test first(ask(kernel, 9, 1, record(UInt32(0o755), UInt32(0), named("dir")))) == Libc.EEXIST
            created = ask(kernel, 35, dir, record(UInt32(0x41), UInt32(0o640), UInt32(0), UInt32(0), named("file")))
            file, fh = entry(created).nodeid, F.load(F.OpenOut, last(created), 128).fh
            @test first(created) == 0 && length(last(created)) == 144 && entry(created).attr.mode == 0o100640
            @test first(ask(kernel, 35, dir, record(UInt32(0xc1), UInt32(0o640), UInt32(0), UInt32(0), named("file")))) == Libc.EEXIST
            written(offset, text) = ask(kernel, 16, file, record(fh, UInt64(offset), UInt32(ncodeunits(text)), zeros(UInt8, 20), codeunits(text)))
            @test written(0, "hello world") == (0, record(UInt32(11), UInt32(0))) && written(6, "there") == (0, record(UInt32(5), UInt32(0)))
            @test read(p"$root/dir/file", String) == "hello there"
            setattr(node, valid; fh = 0, size = 0, mtime = 0, mode = 0) =
                ask(kernel, 4, node, record(UInt32(valid), UInt32(0), UInt64(fh), UInt64(size), UInt64(0), UInt64(0), UInt64(mtime), UInt64(0), zeros(UInt32, 3), UInt32(mode), zeros(UInt32, 4)))
            shrunk = setattr(file, 8 | 64; fh, size = 5)
            @test first(shrunk) == 0 && F.load(F.AttrOut, last(shrunk)).attr.size == 5 && read(p"$root/dir/file", String) == "hello"
            @test first(ask(kernel, 18, file, record(fh, zeros(UInt8, 16)))) == 0
            changed = setattr(file, 1 | 8 | 32; size = 2, mtime = 1234, mode = 0o100600)
            attr = F.load(F.AttrOut, last(changed)).attr
            @test first(changed) == 0 && (attr.mode, attr.size, attr.mtime) == (0o100600, 2, 1234) && mtime(p"$root/dir/file") == 1234
            @test first(setattr(file, 16 | 32 | 128 | 256)) == 0 && mtime(p"$root/dir/file") > 1.0e9
            linked = ask(kernel, 6, 1, [named("link"); named("dir/file")])
            @test first(linked) == 0 && entry(linked).attr.mode & 0o170000 == 0o120000 && readlink(p"$root/link") == P("dir/file")
            node = ask(kernel, 8, 1, record(UInt32(0o100644), UInt32(0), UInt32(0o022), UInt32(0), named("node")))
            @test first(node) == 0 && isfile(p"$root/node") && filemode(p"$root/node") & 0o777 == 0o644
            @test first(ask(kernel, 8, 1, record(UInt32(0o010644), UInt32(0), UInt32(0), UInt32(0), named("fifo")))) == Libc.EPERM
            @test first(ask(kernel, 10, 1, named("dir"))) == Libc.EISDIR && first(ask(kernel, 11, 1, named("node"))) == Libc.ENOTDIR
            @test first(ask(kernel, 11, 1, named("dir"))) == Libc.ENOTEMPTY && first(ask(kernel, 10, 1, named("missing"))) == Libc.ENOENT
            @test first(ask(kernel, 45, 1, record(UInt64(dir), UInt32(1), UInt32(0), named("node"), named("file")))) == Libc.EEXIST
            @test first(ask(kernel, 45, 1, record(UInt64(dir), UInt32(2), UInt32(0), named("node"), named("other")))) == Libc.EINVAL
            @test first(ask(kernel, 45, 1, record(UInt64(dir), UInt32(1), UInt32(0), named("node"), named("moved")))) == 0
            @test first(ask(kernel, 12, dir, record(UInt64(1), named("file"), named("node")))) == 0
            @test read(p"$root/node", String) == "he" && isfile(p"$root/dir/moved") && !ispath(p"$root/dir/file")
            @test first(ask(kernel, 10, 1, named("link"))) == 0 && first(ask(kernel, 10, dir, named("moved"))) == 0 && first(ask(kernel, 11, 1, named("dir"))) == 0
            @test sort([String(basename(e)) for e in Paths.children(root)]) == ["node"]
            @test first(ask(kernel, 13, 1, record(UInt64(file), named("hard")))) == Libc.ENOSYS
        end
    end
    # A request that cannot be made sense of is refused, said of once the mount's thread has gone on, and the mount serves on
    connected(Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")) do kernel, mount
        Base.CoreLogging.disable_logging(Base.CoreLogging.Error)
        @test first(ask(kernel, 15, 1, zeros(UInt8, 4))) == Libc.EIO
        @test first(ask(kernel, 3, 1, zeros(UInt8, 16))) == 0
        sleep(0.2)
        Base.CoreLogging.disable_logging(Base.CoreLogging.BelowMinLevel)
    end
    readonly = Paths.FilePath(Paths.ReadOnlyFilesystem(Paths.MemoryFilesystem()), P("/"))
    connected(readonly) do kernel, mount
        @test first(ask(kernel, 9, 1, record(UInt32(0o755), UInt32(0), named("dir")))) == Libc.EROFS
        @test first(ask(kernel, 35, 1, record(UInt32(0x41), UInt32(0o640), UInt32(0), UInt32(0), named("file")))) == Libc.EROFS
        @test first(ask(kernel, 4, 1, record(UInt32(1), zeros(UInt8, 64), UInt32(0o700), zeros(UInt32, 4)))) == Libc.EROFS
    end
end

# Why nothing can be mounted here, if that is so. `fusermount3` mounts by running as root whoever starts it, which a sandbox may rule out
unmountable = if !ispath("/dev/fuse") || isnothing(Sys.which("fusermount3"))
    "/dev/fuse or fusermount3 is unavailable"
elseif !iszero(Libc.geteuid()) && contains(read("/proc/self/status", String), r"^NoNewPrivs:\s*1$"m)
    "this process may not gain the privilege to mount"
end

function mounted(body, root)
    mktempdir() do mountpoint
        mount = Paths.FUSE.mount(root, parse(Paths.LocalFilepath, mountpoint))
        try
            body(mountpoint)
        finally
            close(mount)
        end
    end
end

output(cmd) = chomp(read(cmd, String))

if isnothing(unmountable)
    @testset "a read-only mount" begin
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        write(p"$mem/f.txt", "one"); mkdir(p"$mem/d"); write(p"$mem/d/deep.txt", "x" ^ 300_000)
        symlink(P("f.txt"), p"$mem/link"); symlink(P("/d"), p"$mem/dlink"); hardlink(p"$mem/f.txt", p"$mem/hard")
        mounted(at -> (@test output(`cat $at/f.txt`) == "one"), Paths.filesystem(mem))
        mounted(mem) do at
            @test output(`cat $at/f.txt`) == output(`cat $at/link`) == "one"
            @test split(output(`ls $at`)) == ["d", "dlink", "f.txt", "hard", "link"]
            @test output(`readlink $at/link`) == "f.txt" && output(`readlink $at/dlink`) == "/d"
            @test output(`stat -c %s $at/d/deep.txt`) == "300000" && output(`wc -c $at/d/deep.txt`) == "300000 $at/d/deep.txt"
            @test output(`stat -c %F $at/d`) == "directory" && output(`stat -c %F $at/link`) == "symbolic link"
            @test output(`stat -c %i $at/f.txt`) == output(`stat -c %i $at/hard`) != output(`stat -c %i $at/d`)
            @test output(`tail -c 5 $at/d/deep.txt`) == "xxxxx"
            @test !success(pipeline(`cat $at/missing`; stderr = devnull))
            write(p"$mem/late.txt", "added")
            @test output(`cat $at/late.txt`) == "added"
        end
        mktempdir() do source
            mkpath(joinpath(source, "a", "b")); write(joinpath(source, "a", "b", "c.txt"), rand(UInt8, 200_000))
            write(joinpath(source, "top.txt"), "top"); symlink("a/b", joinpath(source, "ab"))
            # Held in a tuple, these two are read back as an undefined reference by 1.14.0-beta2
            matches(root) = mounted(root) do at
                @test success(`diff -r --no-dereference $source $at`)
                @test output(`find $at -type f`) |> split |> length == 2
            end
            matches(parse(Paths.LocalFilepath, source))
            matches(Paths.FilePath(Paths.ReadOnlyFilesystem(Paths.LocalFilesystem()), P(source)))
        end
    end
    @testset "a read-write mount" begin
        mem = Paths.MemoryFilepath(Paths.MemoryFilesystem(), "/")
        mounted(mem) do at
            sh(script) = success(pipeline(`sh -c $script`; stdout = devnull, stderr = devnull))
            @test sh("cd $at && mkdir -p a/b && echo one > a/b/f && echo two >> a/b/f && cp a/b/f g && ln -s g l")
            @test read(p"$mem/a/b/f", String) == "one\ntwo\n" && read(p"$mem/g", String) == "one\ntwo\n" && readlink(p"$mem/l") == P("g")
            @test sh("cd $at && mv g a/moved && chmod 600 a/moved && truncate -s 3 a/moved && touch -d @1234 a/moved")
            @test read(p"$mem/a/moved", String) == "one" && filemode(p"$mem/a/moved") & 0o777 == 0o600 && mtime(p"$mem/a/moved") == 1234
            @test output(`cat $at/a/moved`) == "one" && !sh("cd $at && rmdir a") && !sh("cd $at && set -C && echo x > a/moved")
            @test sh("cd $at && rm -r a l") && isempty(Paths.children(mem))
        end
        mktempdir() do source
            mounted(Paths.FilePath(Paths.CopyOnWriteFilesystem(Paths.JailedFilesystem(parse(Paths.LocalFilepath, source)), Paths.MemoryFilesystem()), P("/"))) do at
                write(joinpath(source, "kept"), "base")
                @test success(`sh -c "cd $at && echo changed > kept && echo new > added && cat kept added"`)
                @test read(joinpath(source, "kept"), String) == "base" && readdir(source) == ["kept"]
            end
        end
    end
else
    @info "Skipping the FUSE mount tests: $unmountable. `test/fusevm.sh` runs them in a virtual machine."
end
