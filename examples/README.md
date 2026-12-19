# Examples

Each file takes one consideration from the design and implements the same thing
twice: `current`, with strings and what Julia has today, and `proposed`, with
paths. `demonstrate()` runs both and returns what each gave.

Run them all from the root of the repository with:

```
julia --project=. examples/run.jl
```

| Example | Consideration | Compares |
|---|---|---|
| `interpolation.jl` | A name from elsewhere is one component, not text to splice in | correctness |
| `normalisation.jl` | A path has one form, so equal paths are equal | correctness |
| `containment.jl` | A prefix of a path is a prefix of its segments | correctness |
| `platforms.jl` | Paths of another platform can be taken apart anywhere | correctness |
| `checkthenuse.jl` | A handle is what was checked; a name is resolved again | correctness |
| `exclusive.jl` | Creating only if absent is one step, not a check and a write | correctness |
| `workingdirectory.jl` | A directory to work from is a value, not the state of the process | correctness |
| `confinement.jl` | A directory can be a root that no path leads out of | correctness |
| `readonly.jl` | A read-only view of a tree is a value that can be handed over | correctness, ergonomics |
| `ignored.jl` | Filtering as a filesystem applies to any traversal | correctness, ergonomics |
| `testing.jl` | Code for paths in general runs against memory as it is | ergonomics, performance |
| `archives.jl` | An archive is a filesystem, read without unpacking | ergonomics, performance |
| `scratch.jl` | A copy-on-write view copies only what is changed | performance |
| `treesize.jl` | Traversal by handles resolves nothing from the root twice | performance |
| `listing.jl` | A directory entry keeps what the listing already said of it | performance |

The timings are the fastest of a few runs, in milliseconds. They show which way
a difference goes and roughly how far, on the machine they are run on.
