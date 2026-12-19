"""
Building a path from a name that came from elsewhere.

A name is meant as one component. As a string it is whatever text it is,
separators included, and `joinpath` does as the text says: an absolute name
even discards the directory it was to go in.
"""
module Interpolation

using Paths

current(dir, name) = joinpath(dir, name * ".csv")
proposed(dir, name) = p"$dir/$name.csv"

function demonstrate()
    map(("summary", "../../etc/passwd", "/etc/passwd")) do name
        refused = try string(proposed(p"/srv/reports", name)) catch err; "refused: $(nameof(typeof(err)))" end
        (; name, current = current("/srv/reports", name), proposed = refused)
    end
end

end
