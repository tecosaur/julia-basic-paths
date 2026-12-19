"""
Working relative to a directory.

`cd` changes the directory of the whole process, so two tasks that each work
"in" a directory work in whichever was set last. A handle to a directory is a
value: each task resolves from its own.
"""
module WorkingDirectory

using Paths

current(dir::String) = cd(dir) do
    yield()
    read("name", String)
end

function proposed(dir::Path)
    here = handle(dir)
    yield()
    read(Paths.RelativePath(here, PosixPath("name")), String)
end

function demonstrate()
    mktempdir() do root
        dirs = map(("first", "second")) do name
            mkdir(joinpath(root, name))
            write(joinpath(root, name, "name"), name)
            joinpath(root, name)
        end
        attempt(f, input) = try f(input) catch err; "failed: $(nameof(typeof(err)))" end
        together(f, inputs) = fetch.([@async(attempt(f, input)) for input in inputs])
        (; expected = ["first", "second"], current = together(current, dirs), proposed = together(proposed, map(dir -> parse(Paths.LocalFilepath, dir), dirs)))
    end
end

end
