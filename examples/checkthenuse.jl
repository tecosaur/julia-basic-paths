"""
Checking a file and then using it.

Each use of a path resolves it again, so what is read need not be what was
checked. A handle is resolved once: the check and the read are of one file.

`between` stands for anything else on the system acting at the wrong moment.
"""
module CheckThenUse

using Paths

function current(path::String, between)
    isfile(path) && !islink(path) || return
    between()
    read(path, String)
end

function proposed(path::Path, between)
    file = handle(path; follow = false)
    isfile(file) || return
    between()
    read(file, String)
end

function demonstrate()
    mktempdir() do dir
        settings, secret = joinpath(dir, "settings"), joinpath(dir, "secret")
        write(secret, "secret")
        swap() = (rm(settings); symlink(secret, settings))
        write(settings, "trusted")
        asstring = current(settings, swap)
        rm(settings); write(settings, "trusted")
        ashandle = proposed(parse(Paths.LocalFilepath, settings), swap)
        (; current = asstring, proposed = ashandle)
    end
end

end
