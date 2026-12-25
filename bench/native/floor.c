// The system calls that do each operation in the least time, made without a library: the kernel's share of it.
// Every function has the one signature, and uses what it needs of it.

#define _GNU_SOURCE
#include <fcntl.h>
#include <linux/openat2.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define OPERATION(name) long name(const char *p, const char *q, char *data, long n)

#ifdef __x86_64__
static inline long call6(long number, long a, long b, long c, long d, long e, long f) {
    long result;
    register long r10 __asm__("r10") = d, r8 __asm__("r8") = e, r9 __asm__("r9") = f;
    __asm__ volatile("syscall" : "=a"(result) : "a"(number), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9)
                     : "rcx", "r11", "memory");
    return result;
}
#else
#define call6 syscall
#endif
#define CALL(name, a, b, c, d) call6(SYS_##name, (long)(a), (long)(b), (long)(c), (long)(d), 0, 0)

static char buffer[1 << 16];

static inline long openat_(long dir, const char *p, long flags, long mode) { return CALL(openat, dir, p, flags | O_CLOEXEC, mode); }
static inline void close_(long fd) { CALL(close, fd, 0, 0, 0); }

OPERATION(open_close) { close_(openat_(AT_FDCWD, p, O_RDONLY, 0)); return 0; }

OPERATION(stat_file) { struct stat s; CALL(newfstatat, AT_FDCWD, p, &s, 0); return s.st_size; }
OPERATION(stat_missing) { struct stat s; return CALL(newfstatat, AT_FDCWD, p, &s, 0) == 0; }
OPERATION(stat_beneath) { struct stat s; CALL(newfstatat, n, p, &s, 0); return s.st_size; }
OPERATION(stat_handle) { struct stat s; CALL(fstat, n, &s, 0, 0); return s.st_size; }
OPERATION(read_missing) { return openat_(AT_FDCWD, p, O_RDONLY, 0) < 0 ? -1 : 0; }

OPERATION(read_file) {
    struct stat s;
    long fd = openat_(AT_FDCWD, p, O_RDONLY, 0);
    CALL(fstat, fd, &s, 0, 0);
    int large = s.st_size > (long)sizeof buffer;
    char *to = buffer;
    if (large) to = (char *)call6(SYS_mmap, 0, s.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    long done = 0;
    while (done < s.st_size) done += CALL(pread64, fd, to + done, s.st_size - done, done);
    if (large) CALL(munmap, to, s.st_size, 0, 0);
    close_(fd);
    return done;
}

OPERATION(read_handle) {
    struct stat s;
    CALL(fstat, n, &s, 0, 0);
    return CALL(pread64, n, buffer, s.st_size, 0);
}

OPERATION(read_into) {
    long fd = openat_(AT_FDCWD, p, O_RDONLY, 0), done = 0;
    while (done < n) done += CALL(read, fd, data + done, n - done, 0);
    close_(fd);
    return done;
}

OPERATION(write_file) {
    long fd = openat_(AT_FDCWD, p, O_WRONLY | O_CREAT | O_TRUNC, 0666), done = 0;
    while (done < n) done += CALL(write, fd, data + done, n - done, 0);
    close_(fd);
    return done;
}

OPERATION(change_mode) { return CALL(fchmodat, AT_FDCWD, p, 0644, 0); }
OPERATION(mkdir_remove) { return CALL(mkdirat, AT_FDCWD, q, 0777, 0) + CALL(unlinkat, AT_FDCWD, q, AT_REMOVEDIR, 0); }

OPERATION(rename_twice) {
    return call6(SYS_renameat2, AT_FDCWD, (long)p, AT_FDCWD, (long)q, 0, 0) + call6(SYS_renameat2, AT_FDCWD, (long)q, AT_FDCWD, (long)p, 0, 0);
}

OPERATION(link_read_remove) {
    CALL(symlinkat, p, AT_FDCWD, q, 0);
    long length = CALL(readlinkat, AT_FDCWD, q, buffer, 4096);
    CALL(unlinkat, AT_FDCWD, q, 0, 0);
    return length;
}

OPERATION(copy_remove) {
    struct stat s;
    long from = openat_(AT_FDCWD, p, O_RDONLY, 0), done = 0;
    CALL(fstat, from, &s, 0, 0);
    long to = openat_(AT_FDCWD, q, O_WRONLY | O_CREAT | O_EXCL, s.st_mode & 07777);
    while (done < s.st_size) done += call6(SYS_copy_file_range, from, 0, to, 0, s.st_size - done, 0);
    close_(to);
    close_(from);
    CALL(unlinkat, AT_FDCWD, q, 0, 0);
    return done;
}

// The quickest way depends on the path, of which `n` tells. One with no link in it (1) is its own real path once the
// kernel has found that to be so. The kernel gives the path that a descriptor is of (2) in as long however deep it
// is, but through `/proc`. For a path that is short (0) it is quicker to ask of each part whether it is a link.
OPERATION(real_path) {
    if (n == 1) {
        struct open_how how = {.flags = O_PATH | O_CLOEXEC, .resolve = RESOLVE_NO_SYMLINKS};
        close_(CALL(openat2, AT_FDCWD, p, &how, sizeof how));
        while (p[n]) n++;
        return n;
    }
    if (n == 2) {
        char link[32] = "/proc/self/fd/", digits[12];
        long fd = openat_(AT_FDCWD, p, O_PATH, 0), at = 14, count = 0;
        for (long left = fd; count == 0 || left; left /= 10) digits[count++] = '0' + left % 10;
        while (count) link[at++] = digits[--count];
        link[at] = 0;
        long length = CALL(readlinkat, AT_FDCWD, link, buffer, 4096);
        close_(fd);
        return length;
    }
    char real[4096], text[4096];
    long size = 0;
    while (*p) {
        long above = size;
        do real[size++] = *p++; while (*p && *p != '/');
        real[size] = 0;
        long length = CALL(readlinkat, AT_FDCWD, real, text, sizeof text);
        if (length < 0) continue;
        // The one link here is to a name beside it
        real[above] = '/';
        for (long i = 0; i < length; i++) real[above + 1 + i] = text[i];
        size = above + 1 + length;
    }
    return size;
}

// Directories

struct entry { unsigned long inode; long offset; unsigned short size; unsigned char type; char name[]; };

static inline int dots(const char *name) { return name[0] == '.' && (!name[1] || (name[1] == '.' && !name[2])); }

#define ENTRIES(fd, entries, entry) \
    for (long filled; (filled = CALL(getdents64, fd, entries, sizeof entries, 0)) > 0;) \
        for (struct entry *entry = (void *)entries; (char *)entry < entries + filled; entry = (void *)((char *)entry + entry->size)) \
            if (!dots(entry->name))

OPERATION(children) {
    char entries[32768];
    long fd = openat_(AT_FDCWD, p, O_RDONLY | O_DIRECTORY, 0), count = 0;
    ENTRIES(fd, entries, entry) count++;
    close_(fd);
    return count;
}
OPERATION(list) { return children(p, q, data, n); }

static long walk(long dir, const char *name, int sizes) {
    char entries[32768];
    long fd = openat_(dir, name, O_RDONLY | O_DIRECTORY, 0), total = 0;
    ENTRIES(fd, entries, entry) {
        struct stat s;
        if (entry->type == 4) total += walk(fd, entry->name, sizes);
        else if (sizes) { CALL(newfstatat, fd, entry->name, &s, 0); total += s.st_size; }
        else total++;
    }
    close_(fd);
    return total;
}
OPERATION(walk_tree) { return walk(AT_FDCWD, p, 0); }
OPERATION(tree_size) { return walk(AT_FDCWD, p, 1); }

static void removal(long dir, const char *name) {
    char entries[32768];
    long fd = openat_(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW, 0);
    ENTRIES(fd, entries, entry) {
        if (entry->type == 4) removal(fd, entry->name);
        else CALL(unlinkat, fd, entry->name, 0, 0);
    }
    close_(fd);
    CALL(unlinkat, dir, name, AT_REMOVEDIR, 0);
}
OPERATION(remove_tree) { removal(AT_FDCWD, p); return 0; }

static const char *numbered(char *name, char kind, long i) {
    long at = 1;
    name[0] = kind;
    if (i > 9) name[at++] = '0' + i / 10;
    name[at++] = '0' + i % 10;
    name[at] = 0;
    return name;
}

OPERATION(create_tree) {
    char name[8];
    CALL(mkdirat, AT_FDCWD, p, 0777, 0);
    long root = openat_(AT_FDCWD, p, O_PATH | O_DIRECTORY, 0);
    for (long i = 0; i < 20; i++) {
        CALL(mkdirat, root, numbered(name, 'd', i), 0777, 0);
        long dir = openat_(root, name, O_PATH | O_DIRECTORY, 0);
        for (long j = 0; j < 50; j++) close_(openat_(dir, numbered(name, 'f', j), O_WRONLY | O_CREAT | O_TRUNC, 0666));
        close_(dir);
    }
    close_(root);
    return 0;
}

// The last three levels of `p`, which are known to be missing
OPERATION(make_path) {
    char path[4096];
    long length = 0, cuts[2], left = 2;
    while ((path[length] = p[length])) length++;
    for (long i = length; left; i--) if (path[i] == '/') cuts[--left] = i;
    for (long i = 0; i < 2; i++) {
        path[cuts[i]] = 0;
        CALL(mkdirat, AT_FDCWD, path, 0777, 0);
        path[cuts[i]] = '/';
    }
    CALL(mkdirat, AT_FDCWD, path, 0777, 0);
    return 0;
}
OPERATION(path_present) { struct stat s; return CALL(newfstatat, AT_FDCWD, p, &s, 0); }
