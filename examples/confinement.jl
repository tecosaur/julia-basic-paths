"""
Writing files whose names are not trusted, as in unpacking an archive.

Joined onto a destination, a name with `..` in it leaves the destination, and
so does any name that passes through a symbolic link already there. A jail makes
the destination the root of a filesystem that no path leads out of.
"""
module Confinement

using Paths

const MEMBERS = ["notes.txt" => "fine", "../escaped.txt" => "left the destination", "logs/app.log" => "followed a link out"]

current(dest::String) = foreach(((name, content),) -> write(joinpath(dest, name), content), MEMBERS)

function proposed(dest::Path)
    root = handle(Paths.FilePath(Paths.JailedFilesystem(dest), PosixPath("/")))
    foreach(MEMBERS) do (name, content)
        try
            write(Paths.RelativePath(root, PosixPath(name)), content)
        catch err
            err isa SystemError || rethrow() # the link leads nowhere within the jail
        end
    end
end

function demonstrate()
    function unpack(with)
        mktempdir() do dir
            dest, elsewhere = joinpath(dir, "dest"), joinpath(dir, "elsewhere")
            mkdir(dest); mkdir(elsewhere); symlink(elsewhere, joinpath(dest, "logs"))
            with(dest)
            sort!([relpath(joinpath(at, file), dir) for (at, _, files) in walkdir(dir) for file in files])
        end
    end
    (; current = unpack(current), proposed = unpack(dest -> proposed(parse(Paths.LocalFilepath, dest))))
end

end
