module Paths

export root, isabsolute # `parents` and `basename` are already in `Base`

export @p_str, Path, PosixPath, WindowsPath, handle, AbstractFileHandle, mapreducepath

public AbstractResolvable, AbstractHandle, AbstractPath, AbstractFilesystem, FilePath, RelativePath, PathHandle

public LocalFilepath, MemoryFilesystem, MemoryFilepath # public so that the `FilePath` aliases are shown by name

include("interfaces/abstracthandles.jl")
include("interfaces/abstractpaths.jl")
include("interfaces/abstractfilesystem.jl")

include("plainpath.jl")
include("genericpath.jl")
include("systems.jl")
include("filepath.jl")

include("filesystems/local.jl")
include("filesystems/memory.jl")

include("macro.jl")

end
