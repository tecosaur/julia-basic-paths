"""
Reading from an archive.

An archive is a tree of files, but with only the disk for a filesystem it must
be unpacked onto the disk to be read as one. As a filesystem itself, whatever
reads a tree of files reads it.
"""
module Archives

using Paths

include("timing.jl")

linecount(file::String) = countlines(file)
linecount(file::Path) = open(countlines, file)

function current(archive::String, member::String)
    mktempdir() do dir
        run(`tar -xf $archive -C $dir`)
        linecount(joinpath(dir, member))
    end
end

proposed(archive::String, member::String) = open(archive) do io
    linecount(Paths.FilePath(Paths.TarFilesystem(io), PosixPath("/" * member)))
end

function demonstrate()
    isnothing(Sys.which("tar")) && return (; skipped = "there is no tar to make an archive with")
    mktempdir() do dir
        archive, base = joinpath(dir, "base.tar"), normpath(Sys.BINDIR, "..", "share", "julia", "base")
        run(`tar -cf $archive -C $base .`)
        (; agree = current(archive, "Base.jl") == proposed(archive, "Base.jl") == linecount(joinpath(base, "Base.jl")),
           current_ms = fastest(() -> current(archive, "Base.jl"); runs = 2), proposed_ms = fastest(() -> proposed(archive, "Base.jl"); runs = 2))
    end
end

end
