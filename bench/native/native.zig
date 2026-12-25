// The operations as they are plainly written with Zig's standard library, as of Zig 0.15.
// Every function has the one signature, and uses what it needs of it.

const std = @import("std");
const text_path = std.fs.path;
const allocator = std.heap.c_allocator;
const Text = [*:0]const u8;

fn must(value: anytype) @typeInfo(@TypeOf(value)).error_union.payload {
    return value catch |err| std.debug.panic("{}", .{err});
}
fn cwd() std.fs.Dir {
    return std.fs.cwd();
}
fn size(n: usize) i64 {
    return @intCast(n);
}
fn integers(data: [*]u8, n: i64) []const i64 {
    return @as([*]const i64, @ptrCast(@alignCast(data)))[0..@intCast(n)];
}
/// The length of what was made, which is then freed
fn finished(made: []const u8) usize {
    std.mem.doNotOptimizeAway(made.ptr);
    allocator.free(made);
    return made.len;
}

// Paths as text. `data` lists the `n` to do, in the order to do them.

var names: [][]const u8 = undefined;
var copies: [][]const u8 = undefined;
var untidy: [][]const u8 = undefined;

/// A piece of text in Julia's memory
const Piece = extern struct { text: [*]const u8, length: usize };
fn pieces(data: [*]u8, n: usize) []const Piece {
    return @as([*]const Piece, @ptrCast(@alignCast(data)))[0..n];
}

// `data` is where the texts are: `n` names, a copy of each, and `n` that are untidy
export fn names_given(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    const count: usize = @intCast(n);
    const texts = must(allocator.alloc([]const u8, 3 * count));
    for (texts, pieces(data, 3 * count)) |*text, piece| text.* = piece.text[0..piece.length];
    names = texts[0..count];
    copies = texts[count .. 2 * count];
    untidy = texts[2 * count ..];
    return n;
}
export fn parse(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += finished(must(allocator.dupe(u8, names[@intCast(i)])));
    return size(total);
}
export fn tidy(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += finished(must(text_path.resolve(allocator, &.{untidy[@intCast(i)]})));
    return size(total);
}
export fn join(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += finished(must(text_path.join(allocator, &.{ names[@intCast(i)], "sub", "file.txt" })));
    return size(total);
}
export fn parent(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += finished(must(allocator.dupe(u8, text_path.dirname(names[@intCast(i)]).?)));
    return size(total);
}
export fn last_name(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += text_path.basename(names[@intCast(i)]).len;
    return size(total);
}
export fn segments(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| {
        const x = names[@intCast(i)];
        var each = must(text_path.componentIterator(x));
        while (each.next()) |segment| total += segment.name.len;
    }
    return size(total);
}
export fn equality(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    var total: i64 = 0;
    for (integers(data, n)) |i| total += @intFromBool(std.mem.eql(u8, names[@intCast(i)], copies[@intCast(i)]));
    return total;
}
export fn hashing(_: Text, _: Text, data: [*]u8, n: i64) i64 {
    for (integers(data, n)) |i| std.mem.doNotOptimizeAway(std.hash.Wyhash.hash(0, names[@intCast(i)]));
    return n;
}
export fn relative_below(_: Text, q: Text, data: [*]u8, n: i64) i64 {
    var total: usize = 0;
    for (integers(data, n)) |i| total += finished(must(text_path.relative(allocator, std.mem.span(q), names[@intCast(i)])));
    return size(total);
}
export fn relative_across(p: Text, q: Text, data: [*]u8, n: i64) i64 {
    return relative_below(p, q, data, n);
}

// Files

export fn open_close(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    must(cwd().openFileZ(p, .{})).close();
    return 0;
}
export fn stat_file(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return @intCast(must(cwd().statFile(std.mem.span(p))).size);
}
export fn stat_missing(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    _ = cwd().statFile(std.mem.span(p)) catch return 0;
    return 1;
}
export fn stat_beneath(p: Text, _: Text, _: [*]u8, n: i64) i64 {
    const dir = std.fs.Dir{ .fd = @intCast(n) };
    return @intCast(must(dir.statFile(std.mem.span(p))).size);
}
export fn stat_handle(_: Text, _: Text, _: [*]u8, n: i64) i64 {
    const file = std.fs.File{ .handle = @intCast(n) };
    return @intCast(must(file.stat()).size);
}
export fn read_missing(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return size(finished(cwd().readFileAlloc(allocator, std.mem.span(p), 1 << 40) catch return -1));
}
export fn read_file(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return size(finished(must(cwd().readFileAlloc(allocator, std.mem.span(p), 1 << 40))));
}
export fn read_into(p: Text, _: Text, data: [*]u8, n: i64) i64 {
    const file = must(cwd().openFileZ(p, .{}));
    defer file.close();
    return size(must(file.readAll(data[0..@intCast(n)])));
}
export fn write_file(p: Text, _: Text, data: [*]u8, n: i64) i64 {
    must(cwd().writeFile(.{ .sub_path = std.mem.span(p), .data = data[0..@intCast(n)] }));
    return n;
}
export fn mkdir_remove(_: Text, q: Text, _: [*]u8, _: i64) i64 {
    must(cwd().makeDirZ(q));
    must(cwd().deleteDirZ(q));
    return 0;
}
export fn rename_twice(p: Text, q: Text, _: [*]u8, _: i64) i64 {
    must(cwd().renameZ(p, q));
    must(cwd().renameZ(q, p));
    return 0;
}
export fn link_read_remove(p: Text, q: Text, _: [*]u8, _: i64) i64 {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    must(cwd().symLinkZ(p, q, .{}));
    const length = must(cwd().readLinkZ(q, &buffer)).len;
    must(cwd().deleteFileZ(q));
    return size(length);
}
export fn copy_remove(p: Text, q: Text, _: [*]u8, n: i64) i64 {
    must(cwd().copyFile(std.mem.span(p), cwd(), std.mem.span(q), .{}));
    must(cwd().deleteFileZ(q));
    return n;
}
export fn real_path(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    return size(must(cwd().realpathZ(p, &buffer)).len);
}

// Directories

fn directory(at: std.fs.Dir, name: []const u8) std.fs.Dir {
    return must(at.openDir(name, .{ .iterate = true }));
}
export fn children(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var dir = directory(cwd(), std.mem.span(p));
    defer dir.close();
    var entries = dir.iterate();
    var total: i64 = 0;
    while (must(entries.next())) |_| total += 1;
    return total;
}
fn alphabetical(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
export fn list(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var dir = directory(cwd(), std.mem.span(p));
    defer dir.close();
    var listed: std.ArrayList([]const u8) = .empty;
    defer listed.deinit(allocator);
    var entries = dir.iterate();
    while (must(entries.next())) |entry| must(listed.append(allocator, must(allocator.dupe(u8, entry.name))));
    std.mem.sortUnstable([]const u8, listed.items, {}, alphabetical);
    for (listed.items) |name| _ = finished(name);
    return size(listed.items.len);
}
fn walk(dir: std.fs.Dir, sizes: bool) i64 {
    var total: i64 = 0;
    var entries = dir.iterate();
    while (must(entries.next())) |entry| {
        if (entry.kind == .directory) {
            var below = directory(dir, entry.name);
            defer below.close();
            total += walk(below, sizes);
        } else if (sizes) total += @intCast(must(dir.statFile(entry.name)).size) else total += 1;
    }
    return total;
}
export fn walk_tree(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var dir = directory(cwd(), std.mem.span(p));
    defer dir.close();
    return walk(dir, false);
}
export fn tree_size(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var dir = directory(cwd(), std.mem.span(p));
    defer dir.close();
    return walk(dir, true);
}
export fn remove_tree(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    must(cwd().deleteTree(std.mem.span(p)));
    return 0;
}
export fn create_tree(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    var name: [8]u8 = undefined;
    must(cwd().makeDirZ(p));
    var root = must(cwd().openDirZ(p, .{}));
    defer root.close();
    for (0..20) |i| {
        const inner = must(std.fmt.bufPrint(&name, "d{d}", .{i}));
        must(root.makeDir(inner));
        var dir = must(root.openDir(inner, .{}));
        defer dir.close();
        for (0..50) |j| must(dir.createFile(must(std.fmt.bufPrint(&name, "f{d}", .{j})), .{})).close();
    }
    return 0;
}
export fn make_path(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    must(cwd().makePath(std.mem.span(p)));
    return 0;
}
export fn path_present(p: Text, q: Text, data: [*]u8, n: i64) i64 {
    return make_path(p, q, data, n);
}

// Streams, each with a buffer of 64 kB

var input: [65536]u8 = undefined;
var output: [65536]u8 = undefined;

/// The sum of what `f` gives for each line of the file at `p`
fn lines(p: Text, context: anytype, f: fn (@TypeOf(context), []const u8) i64) i64 {
    const file = must(cwd().openFileZ(p, .{}));
    defer file.close();
    var reader = file.reader(&input);
    var total: i64 = 0;
    while (must(reader.interface.takeDelimiter('\n'))) |line| total += f(context, line);
    return total;
}
fn as_string(_: void, line: []const u8) i64 {
    return size(finished(must(allocator.dupe(u8, line))));
}
fn as_length(_: void, line: []const u8) i64 {
    return size(line.len);
}
fn last_column(_: void, line: []const u8) i64 {
    return must(std.fmt.parseInt(i64, line[std.mem.lastIndexOfScalar(u8, line, ',').? + 1 ..], 10));
}
fn kept(to: *std.Io.Writer, line: []const u8) i64 {
    if (std.mem.indexOf(u8, line, "ERROR") == null) return 0;
    must(to.writeAll(line));
    must(to.writeByte('\n'));
    return 1;
}
export fn line_strings(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return lines(p, {}, as_string);
}
export fn line_lengths(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return lines(p, {}, as_length);
}
export fn sum_column(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    return lines(p, {}, last_column);
}
export fn filter_lines(p: Text, q: Text, _: [*]u8, _: i64) i64 {
    const file = must(cwd().createFileZ(q, .{}));
    defer file.close();
    var writer = file.writer(&output);
    defer must(writer.interface.flush());
    return lines(p, &writer.interface, kept);
}
export fn count_words(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    const file = must(cwd().openFileZ(p, .{}));
    defer file.close();
    var total: i64 = 0;
    var within = false;
    while (true) {
        const length = must(file.read(&input));
        if (length == 0) return total;
        for (input[0..length]) |c| {
            const space = c == ' ' or c == '\n';
            total += @intFromBool(!space and !within);
            within = !space;
        }
    }
}
export fn sum_bytes(p: Text, _: Text, _: [*]u8, _: i64) i64 {
    const file = must(cwd().openFileZ(p, .{}));
    defer file.close();
    var reader = file.reader(&input);
    var total: i64 = 0;
    while (true) total += reader.interface.takeByte() catch return total;
}
export fn write_pieces(p: Text, _: Text, data: [*]u8, n: i64) i64 {
    const file = must(cwd().createFileZ(p, .{}));
    defer file.close();
    var writer = file.writer(&output);
    var total: usize = 0;
    for (pieces(data, @intCast(n))) |piece| {
        must(writer.interface.writeAll(piece.text[0..piece.length]));
        total += piece.length;
    }
    must(writer.interface.flush());
    return size(total);
}
export fn read_places(p: Text, _: Text, data: [*]u8, n: i64) i64 {
    const file = must(cwd().openFileZ(p, .{}));
    defer file.close();
    var bytes: [8]u8 = undefined;
    var total: i64 = 0;
    for (integers(data, n)) |at| {
        _ = must(file.pread(&bytes, @intCast(at)));
        total += bytes[0];
    }
    return total;
}
