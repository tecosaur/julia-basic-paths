"""
    MergedFilesystem(members::AbstractFilesystem...) <: UnionFilesystem

The `members` laid over one another as one read-only filesystem: each name
comes from the first member that has it, and directories are merged.
"""
struct MergedFilesystem{P <: PlainPath{Unhandleable}, M <: Tuple{AbstractFilesystem, Vararg{AbstractFilesystem}}} <:
       UnionFilesystem{PathHandle{MergedFilesystem{P, M}, P}}
    members::M
    MergedFilesystem{P}(members::AbstractFilesystem...) where {P} = new{P, typeof(members)}(members)
end

MergedFilesystem(members::AbstractFilesystem...) = MergedFilesystem{PosixPath}(members...)

members(fs::MergedFilesystem) = fs.members

Base.isreadonly(::MergedFilesystem) = true
