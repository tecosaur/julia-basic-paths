// The operations as they are plainly written in C, with the C library where it has something for them.
// Every function has the one signature, and uses what it needs of it.

#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define OPERATION(name) long name(const char *p, const char *q, char *data, long n)
#define KEEP(pointer) __asm__ volatile("" : : "r"(pointer) : "memory")

// Paths as text, for which C has no library, with their lengths. `data` lists the `n` to do, in the order to do them.

struct name { const char *text; size_t length; };
static struct name *names, *copies, *untidy;

// `data` is where the texts are, in Julia's memory: `n` names, a copy of each, and `n` that are untidy
OPERATION(names_given) {
    names = malloc(3 * n * sizeof *names);
    memcpy(names, data, 3 * n * sizeof *names);
    copies = names + n;
    untidy = copies + n;
    return n;
}

#define EACH(given, ...) { \
    long total = 0; \
    for (long k = 0; k < n; k++) { long i = ((long *)data)[k]; const char *text = given[i].text; size_t length = given[i].length; __VA_ARGS__ } \
    return total; }
#define EACH_NAME(...) EACH(names, __VA_ARGS__)

// `text`, which is absolute, with no `.`, `..`, or separator that is not needed
static size_t tidied(char *to, const char *text, size_t length) {
    size_t size = 0;
    for (size_t at = 0; at < length;) {
        while (at < length && text[at] == '/') at++;
        size_t start = at;
        while (at < length && text[at] != '/') at++;
        size_t segment = at - start;
        if (segment == 0 || (segment == 1 && text[start] == '.')) continue;
        if (segment == 2 && text[start] == '.' && text[start + 1] == '.') {
            while (size && to[--size] != '/');
        } else {
            to[size++] = '/';
            memcpy(to + size, text + start, segment);
            size += segment;
        }
    }
    if (size == 0) to[size++] = '/';
    to[size] = 0;
    return size;
}

#define PARSE char *made = malloc(length + 2); total += tidied(made, text, length); KEEP(made); free(made);
OPERATION(parse) EACH_NAME(PARSE)
OPERATION(tidy) EACH(untidy, PARSE)

static const char *last_separator(const char *text, size_t length) { return memrchr(text, '/', length); }

OPERATION(join) EACH_NAME(
    char *made = malloc(length + 14);
    memcpy(made, text, length);
    memcpy(made + length, "/sub/file.txt", 14);
    KEEP(made);
    free(made);
    total += length + 13;)
OPERATION(parent) EACH_NAME(
    size_t size = last_separator(text, length) - text;
    char *made = malloc(size + 1);
    memcpy(made, text, size);
    made[size] = 0;
    KEEP(made);
    free(made);
    total += size;)
OPERATION(last_name) EACH_NAME(total += text + length - last_separator(text, length) - 1;)
OPERATION(replace_extension) EACH_NAME(
    size_t stem = (const char *)memrchr(text, '.', length) - text;
    char *made = malloc(stem + 4);
    memcpy(made, text, stem);
    memcpy(made + stem, ".md", 4);
    KEEP(made);
    free(made);
    total += stem + 3;)
OPERATION(segments) EACH_NAME(
    for (const char *at = text + 1; at < text + length;) {
        const char *end = memchr(at, '/', text + length - at);
        if (!end) end = text + length;
        total += end - at;
        at = end + 1;
    })
OPERATION(equality) EACH_NAME(total += length == copies[i].length && !memcmp(text, copies[i].text, length);)
OPERATION(starts_with) EACH_NAME(
    size_t size = strlen(q);
    total += length >= size && !memcmp(text, q, size) && (length == size || text[size] == '/');)

// From `q` to each, up through what they do not share
OPERATION(relative_across) EACH_NAME(
    size_t from = strlen(q), at = 0, shared = 0;
    for (; at < length && at < from && text[at] == q[at]; at++) if (text[at] == '/') shared = at;
    if (at == from && text[at] == '/') shared = at;
    size_t up = 0;
    for (size_t j = shared; j < from; j++) up += q[j] == '/';
    char *made = malloc(3 * up + length - shared);
    for (size_t j = 0; j < up; j++) memcpy(made + 3 * j, "../", 3);
    memcpy(made + 3 * up, text + shared + 1, length - shared);
    KEEP(made);
    free(made);
    total += 3 * up + length - shared - 1;)

OPERATION(relative_below) { return relative_across(p, q, data, n); }

// Files

OPERATION(open_close) { close(open(p, O_RDONLY | O_CLOEXEC)); return 0; }
OPERATION(stat_file) { struct stat s; stat(p, &s); return s.st_size; }
OPERATION(stat_missing) { struct stat s; return stat(p, &s) == 0; }
OPERATION(stat_beneath) { struct stat s; fstatat(n, p, &s, 0); return s.st_size; }
OPERATION(stat_handle) { struct stat s; fstat(n, &s); return s.st_size; }
OPERATION(read_missing) { return open(p, O_RDONLY | O_CLOEXEC) < 0 ? -1 : 0; }

static long contents(int fd) {
    struct stat s;
    fstat(fd, &s);
    char *made = malloc(s.st_size + 1);
    long done = 0;
    for (long got; done < s.st_size && (got = pread(fd, made + done, s.st_size - done, done)) > 0;) done += got;
    KEEP(made);
    free(made);
    return done;
}
OPERATION(read_file) { int fd = open(p, O_RDONLY | O_CLOEXEC); long size = contents(fd); close(fd); return size; }
OPERATION(read_handle) { return contents(n); }

OPERATION(read_into) {
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    long done = 0;
    while (done < n) done += read(fd, data + done, n - done);
    close(fd);
    return done;
}

OPERATION(write_file) {
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
    long done = 0;
    while (done < n) done += write(fd, data + done, n - done);
    close(fd);
    return done;
}

OPERATION(change_mode) { return chmod(p, 0644); }
OPERATION(mkdir_remove) { return mkdir(q, 0777) + rmdir(q); }
OPERATION(rename_twice) { return rename(p, q) + rename(q, p); }

OPERATION(link_read_remove) {
    char text[PATH_MAX];
    symlink(p, q);
    long length = readlink(q, text, sizeof text);
    unlink(q);
    return length;
}

static long copied(int fromdir, const char *from, int todir, const char *to) {
    struct stat s;
    int in = openat(fromdir, from, O_RDONLY | O_CLOEXEC);
    fstat(in, &s);
    int out = openat(todir, to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, s.st_mode & 07777);
    long done = 0;
    while (done < s.st_size) done += copy_file_range(in, 0, out, 0, s.st_size - done, 0);
    close(out);
    close(in);
    return done;
}
OPERATION(copy_remove) { long size = copied(AT_FDCWD, p, AT_FDCWD, q); unlink(q); return size; }
OPERATION(real_path) { char real[PATH_MAX]; return strlen(realpath(p, real)); }

// Directories

static int dots(const char *name) { return !strcmp(name, ".") || !strcmp(name, ".."); }
#define ENTRIES(dir, entry) for (struct dirent *entry; (entry = readdir(dir));) if (!dots(entry->d_name))
static DIR *directory(int at, const char *name) { return fdopendir(openat(at, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC)); }

OPERATION(children) {
    DIR *dir = opendir(p);
    long found = 0;
    ENTRIES(dir, entry) found++;
    closedir(dir);
    return found;
}

static int alphabetical(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

OPERATION(list) {
    DIR *dir = opendir(p);
    long found = 0, room = 16;
    char **listed = malloc(room * sizeof *listed);
    ENTRIES(dir, entry) {
        if (found == room) listed = realloc(listed, (room *= 2) * sizeof *listed);
        listed[found++] = strdup(entry->d_name);
    }
    closedir(dir);
    qsort(listed, found, sizeof *listed, alphabetical);
    for (long i = 0; i < found; i++) free(listed[i]);
    free(listed);
    return found;
}

static long walk(int at, const char *name, int sizes) {
    DIR *dir = directory(at, name);
    long total = 0;
    ENTRIES(dir, entry) {
        struct stat s;
        if (entry->d_type == DT_DIR) total += walk(dirfd(dir), entry->d_name, sizes);
        else if (sizes) { fstatat(dirfd(dir), entry->d_name, &s, 0); total += s.st_size; }
        else total++;
    }
    closedir(dir);
    return total;
}
OPERATION(walk_tree) { return walk(AT_FDCWD, p, 0); }
OPERATION(tree_size) { return walk(AT_FDCWD, p, 1); }

static int removal(const char *path, const struct stat *s, int kind, struct FTW *at) { return remove(path); }
OPERATION(remove_tree) { return nftw(p, removal, 64, FTW_DEPTH | FTW_PHYS); }

OPERATION(create_tree) {
    char path[PATH_MAX];
    mkdir(p, 0777);
    for (int i = 0; i < 20; i++) {
        snprintf(path, sizeof path, "%s/d%d", p, i);
        mkdir(path, 0777);
        for (int j = 0; j < 50; j++) {
            snprintf(path, sizeof path, "%s/d%d/f%d", p, i, j);
            close(open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666));
        }
    }
    return 0;
}

static void copytree(int fromdir, const char *from, int todir, const char *to) {
    DIR *dir = directory(fromdir, from);
    mkdirat(todir, to, 0777);
    int made = openat(todir, to, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    ENTRIES(dir, entry) {
        if (entry->d_type == DT_DIR) copytree(dirfd(dir), entry->d_name, made, entry->d_name);
        else copied(dirfd(dir), entry->d_name, made, entry->d_name);
    }
    close(made);
    closedir(dir);
}
OPERATION(copy_tree) { copytree(AT_FDCWD, p, AT_FDCWD, q); return 0; }

OPERATION(make_path) {
    char path[PATH_MAX];
    strcpy(path, p);
    for (char *at = path + 1; *at; at++) {
        if (*at != '/') continue;
        *at = 0;
        if (mkdir(path, 0777) && errno != EEXIST) return -1;
        *at = '/';
    }
    return mkdir(path, 0777) && errno != EEXIST ? -1 : 0;
}
OPERATION(path_present) { return make_path(p, q, data, n); }

// Streams, each with a buffer of 64 kB

#define SIZE 65536
static char input[SIZE], output[SIZE];
static FILE *reading(const char *p) { FILE *file = fopen(p, "re"); setvbuf(file, input, _IOFBF, SIZE); return file; }
static FILE *writing(const char *p) { FILE *file = fopen(p, "we"); setvbuf(file, output, _IOFBF, SIZE); return file; }

#define LINES(p, ...) { \
    FILE *file = reading(p); \
    char *line = 0; size_t room = 0; long total = 0; \
    for (ssize_t length; (length = getline(&line, &room, file)) > 0;) { __VA_ARGS__ } \
    free(line); fclose(file); return total; }
#define BLOCKS(p, ...) { \
    int fd = open(p, O_RDONLY | O_CLOEXEC); long total = 0; \
    for (ssize_t length; (length = read(fd, input, SIZE)) > 0;) for (ssize_t i = 0; i < length; i++) { char c = input[i]; __VA_ARGS__ } \
    close(fd); return total; }

OPERATION(line_strings) LINES(p, char *made = strndup(line, length - 1); KEEP(made); free(made); total += length - 1;)
OPERATION(line_lengths) LINES(p, total += length - 1;)
OPERATION(count_words) { int within = 0; BLOCKS(p, int space = c == ' ' || c == '\n'; total += !space && !within; within = !space;) }
OPERATION(sum_column) LINES(p, total += atol((char *)memrchr(line, ',', length) + 1);)
OPERATION(sum_bytes) { FILE *file = reading(p); long total = 0; for (int c; (c = getc_unlocked(file)) != EOF;) total += c; fclose(file); return total; }

OPERATION(filter_lines) {
    FILE *to = writing(q), *from = reading(p);
    char *line = 0; size_t room = 0; long total = 0;
    for (ssize_t length; (length = getline(&line, &room, from)) > 0;)
        if (memmem(line, length, "ERROR", 5)) { fwrite_unlocked(line, 1, length, to); total++; }
    free(line); fclose(from); fclose(to);
    return total;
}

// `data` lists `n` pieces of text, by where each is and how long
OPERATION(write_pieces) {
    FILE *file = writing(p);
    const struct name *pieces = (struct name *)data;
    long total = 0;
    for (long i = 0; i < n; i++) total += fwrite_unlocked(pieces[i].text, 1, pieces[i].length, file);
    fclose(file);
    return total;
}

// Eight bytes from each of the `n` places that `data` lists
OPERATION(read_places) {
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    unsigned char bytes[8]; long total = 0;
    for (long i = 0; i < n; i++) { pread(fd, bytes, 8, ((long *)data)[i]); total += bytes[0]; }
    close(fd);
    return total;
}
