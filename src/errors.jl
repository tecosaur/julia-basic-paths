# What an operation that fails throws

"""
    FilesystemError{Kind} <: Exception

The ways an operation on a path fails that callers act on:
[`MissingPath`](@ref), [`ExistingPath`](@ref), [`UnsupportedOperation`](@ref)
and [`PermissionDenied`](@ref). Any other failure is a `SystemError`.

Each has the `operation` that failed, the `path` it was asked of, as text, and
the `errnum` that the system gave or would have given.
"""
struct FilesystemError{Kind} <: Exception
    operation::String
    path::String
    errnum::Int32
    FilesystemError{Kind}(operation::AbstractString, path, errnum::Integer = first(errnos(FilesystemError{Kind}))) where {Kind} =
        new{Kind}(operation, string(path), errnum)
end

for (name, errnos, what) in ((:MissingPath, (:ENOENT, :ENOTDIR), "The path leads nowhere: nothing has that name, or a component of it is not a directory."),
                             (:ExistingPath, (:EEXIST,), "Something is already at the path, where the operation would make something new."),
                             (:UnsupportedOperation, (:EOPNOTSUPP, :EROFS), "The filesystem does not do the operation, or is read-only."),
                             (:PermissionDenied, (:EACCES, :EPERM), "The operation is not permitted of the path."))
    @eval begin
        @doc $("""
            $name(operation, path, [errnum = $(first(errnos))]) <: FilesystemError

        $what The `errnum` is $(join(map(errno -> "`$errno`", errnos), " or ")).
        """)
        const $name = FilesystemError{$(QuoteNode(name))}
        errnos(::Type{$name}) = $(Expr(:tuple, map(errno -> :(Libc.$errno), errnos)...))
    end
end

function Base.showerror(io::IO, err::FilesystemError{Kind}) where {Kind}
    print(io, Kind, ": ", err.operation)
    isempty(err.path) || print(io, ' ', repr(err.path))
    print(io, ": ", Libc.strerror(err.errnum))
end

# The `errno` of either kind of failure
errorcode(err::FilesystemError) = err.errnum
errorcode(err::SystemError) = err.errnum::Int32 # which Base leaves untyped

"""
    failure(operation, path, [errnum = Libc.errno()]) -> Exception

The exception for `operation` on `path` having failed with `errnum`: the
[`FilesystemError`](@ref) that the number is of, or else a `SystemError`.
"""
function failure(operation::AbstractString, path, errnum::Integer = Libc.errno())
    errnum in errnos(MissingPath) && return MissingPath(operation, path, errnum)
    errnum in errnos(ExistingPath) && return ExistingPath(operation, path, errnum)
    errnum in errnos(UnsupportedOperation) && return UnsupportedOperation(operation, path, errnum)
    errnum in errnos(PermissionDenied) && return PermissionDenied(operation, path, errnum)
    at = string(path)
    SystemError(if isempty(at) String(operation) else string(operation, ' ', repr(at)) end, errnum)
end

failed(operation::AbstractString, path, errnum::Integer = Libc.errno()) = throw(failure(operation, path, errnum))

# The status `st` of what is at `path`, if something is, or the error that its absence is
present(st::AbstractStatus, path = "") = if ispath(st) st else failed("stat", path, Libc.ENOENT) end

# What `f` gives, or the `stat` of nothing, for a filesystem that learns as an error that a path leads nowhere
function orabsent(f)
    try
        f()
    catch err
        err isa Union{SystemError, FilesystemError} || rethrow()
        errorcode(err) in (Libc.ENOENT, Libc.ENOTDIR) || rethrow()
        absent()
    end
end

# The `errno` of a handle to what is no longer there, which Windows has no name for
const ESTALE = @static if isdefined(Libc, :ESTALE) Libc.ESTALE else Int32(116) end

unsupported(f::Fn, base::FilesystemBase, path) where {Fn <: Function} = unsupported(String(nameof(f)), base, path)
unsupported(operation::String, base::FilesystemBase, path) =
    throw(UnsupportedOperation(operation, path, if isreadonly(filesystem(base)) Libc.EROFS else Libc.EOPNOTSUPP end))
