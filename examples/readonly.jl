"""
Handing a directory to code that should only read it.

With strings there is nothing to hand over but the name, and with it everything
the process may do. A read-only view of a filesystem is a value like any other,
and refuses what it should.
"""
module ReadOnlyViews

using Paths

tidy(dir::String) = rm(joinpath(dir, "cache"); recursive = true)
tidy(dir::Path) = rm(p"$dir/cache"; recursive = true)

function demonstrate()
    mktempdir() do dir
        mkdir(joinpath(dir, "cache")); write(joinpath(dir, "cache", "kept"), "x")
        view = Paths.FilePath(Paths.ReadOnlyFilesystem(Paths.LocalFilesystem()), PosixPath(dir))
        refusal = try tidy(view) catch err; Libc.strerror(err.errnum) end
        survived = isfile(joinpath(dir, "cache", "kept"))
        tidy(dir)
        (; proposed = (refusal, survived), current = (survived = ispath(joinpath(dir, "cache")),))
    end
end

end
