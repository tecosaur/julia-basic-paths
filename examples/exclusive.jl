"""
Creating a file only if it is not there, as a lock or a claim.

Checking and then writing are two steps, and two claimants can both pass the
check before either writes. Asking for the file to be created exclusively is one
step, which only one of them can take.
"""
module Exclusive

using Paths

struct Claimant
    path::String
    name::String
end

check(claimant::Claimant) = !ispath(claimant.path)
act(claimant::Claimant) = (write(claimant.path, claimant.name); true)

function proposed(path::Path, name::String)
    try
        open(io -> write(io, name), path; write = true, create = true, exclusive = true)
        true
    catch err
        err isa SystemError && err.errnum == Libc.EEXIST || rethrow()
        false
    end
end

function demonstrate()
    mktempdir() do dir
        first, second = Claimant(joinpath(dir, "lock"), "first"), Claimant(joinpath(dir, "lock"), "second")
        passed = (check(first), check(second)) # both look before either writes
        claims = (passed[1] && act(first), passed[2] && act(second))
        lock = parse(Paths.LocalFilepath, joinpath(dir, "lock2"))
        (; current = (claims = claims, holder = read(first.path, String)), proposed = (claims = (proposed(lock, "first"), proposed(lock, "second")), holder = read(lock, String)))
    end
end

end
