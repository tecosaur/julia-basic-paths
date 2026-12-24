module Paths

export root, isabsolute # `parents` and `basename` are already in `Base`

export @p_str, Path, PosixPath, WindowsPath, handle, AbstractFileHandle, mapreducepath, withext, cwd

public AbstractResolvable, AbstractHandle, AbstractPath, AbstractFilesystem, FilePath, RelativePath, PathHandle, Entry

public filesystem, pathtype, children, copyfile, utime # the interface functions that are not from `Base`

public FilesystemError, MissingPath, ExistingPath, UnsupportedOperation, PermissionDenied

public AbstractStatus, FileStatus, PosixStat, fileid

public ReadOnlyFilesystem, JailedFilesystem, MergedFilesystem, CopyOnWriteFilesystem, OverlayFilesystem, FilteredFilesystem,
    CachedFilesystem

public LocalFilepath, MemoryFilesystem, MemoryFilepath # public so that the `FilePath` aliases are shown by name

include("interfaces/abstracthandles.jl")
include("interfaces/abstractpaths.jl")
include("interfaces/abstractfilesystem.jl")

include("errors.jl")
include("plainpath.jl")
include("genericpath.jl")
include("platformpaths.jl")
include("genericfilesystem.jl")
include("filepath.jl")
include("directories.jl")

include("filesystems/system/local.jl")
include("filesystems/memory.jl")
include("filesystems/layers/layer.jl")
include("filesystems/layers/readonly.jl")
include("filesystems/layers/jail.jl")
include("filesystems/layers/union.jl")
include("filesystems/layers/merged.jl")
include("filesystems/layers/copyonwrite.jl")
include("filesystems/layers/filtered.jl")
include("filesystems/layers/cached.jl")

include("filesystems/ext/tar.jl")
include("filesystems/ext/snapshot.jl")
include("filesystems/ext/counting.jl")

include("macro.jl")

@static Sys.islinux() && include("filesystems/ext/fuse.jl")

end
