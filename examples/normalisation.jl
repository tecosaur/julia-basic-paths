"""
Whether two paths are the same path.

A string compares as text, so each spelling of a path is a different key, and
`normpath` (which must be remembered at every use) still keeps a trailing
separator. A path has one form, which it is given when it is made.
"""
module Normalisation

using Paths

const SPELLINGS = ("data/raw", "data//raw", "data/raw/", "./data/raw", "data/tmp/../raw")

current() = length(Set(SPELLINGS))
careful() = length(Set(map(normpath, SPELLINGS)))
proposed() = length(Set(map(PosixPath, SPELLINGS)))

demonstrate() = (; spellings = length(SPELLINGS), distinct_as_strings = current(), distinct_after_normpath = careful(), distinct_as_paths = proposed())

end
