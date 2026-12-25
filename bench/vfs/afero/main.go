package main

import (
	"fmt"
	"math/rand"
	"os"
	"sort"
	"time"

	"github.com/spf13/afero"
)

var sink int

const period = 60 * time.Millisecond

// The least time one call of f takes, in nanoseconds, over batches of about 30 µs. run.jl runs this
// several times, in turn with the others.
func measure(f func()) float64 {
	f()
	batch := 1
	for {
		start := time.Now()
		for i := 0; i < batch; i++ {
			f()
		}
		if time.Since(start) > 30*time.Microsecond {
			break
		}
		batch *= 2
	}
	best := float64(1 << 62)
	deadline := time.Now().Add(period)
	for time.Now().Before(deadline) {
		start := time.Now()
		for i := 0; i < batch; i++ {
			f()
		}
		if per := float64(time.Since(start).Nanoseconds()) / float64(batch); per < best {
			best = per
		}
	}
	return best
}

// As above, for one of `paths`, all of which f is called with in a new order each time: the processor would learn how
// each branch goes for one path, or for many in the same order
func measureEach(paths []string, f func(string)) float64 {
	best := float64(1 << 62)
	deadline := time.Now().Add(period)
	for time.Now().Before(deadline) {
		rand.Shuffle(len(paths), func(i, j int) { paths[i], paths[j] = paths[j], paths[i] })
		start := time.Now()
		for _, path := range paths {
			f(path)
		}
		if per := float64(time.Since(start).Nanoseconds()) / float64(len(paths)); per < best {
			best = per
		}
	}
	return best
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func populate(fs afero.Fs, root string) {
	data := make([]byte, 1024)
	must(fs.MkdirAll(root+"/a/b/c", 0o755))
	must(afero.WriteFile(fs, root+"/a/b/c/file", data, 0o644))
	must(fs.MkdirAll(root+"/wide", 0o755))
	for i := 0; i < 200; i++ {
		must(afero.WriteFile(fs, fmt.Sprintf("%s/wide/file%d", root, i), data[:16], 0o644))
	}
	for d := 0; d < 10; d++ {
		must(fs.MkdirAll(fmt.Sprintf("%s/tree/dir%d", root, d), 0o755))
		for i := 0; i < 100; i++ {
			must(afero.WriteFile(fs, fmt.Sprintf("%s/tree/dir%d/file%d", root, d, i), data[:64], 0o644))
		}
	}
}

func suite(label string, fs afero.Fs, root string, writable bool) {
	data := make([]byte, 1024)
	report := func(name string, f func()) { fmt.Printf("%s\t%s\t%.1f\n", label, name, measure(f)) }
	files, missing := []string{}, []string{}
	for d := 0; d < 10; d++ {
		for i := 0; i < 100; i++ {
			files = append(files, fmt.Sprintf("%s/tree/dir%d/file%d", root, d, i))
			missing = append(missing, fmt.Sprintf("%s/tree/dir%d/gone%d", root, d, i))
		}
	}
	reportEach := func(name string, paths []string, f func(string)) {
		fmt.Printf("%s\t%s\t%.1f\n", label, name, measureEach(paths, f))
	}
	reportEach("stat a file", files, func(path string) {
		info, err := fs.Stat(path)
		must(err)
		sink += int(info.Size())
	})
	reportEach("stat a missing file", missing, func(path string) {
		if _, err := fs.Stat(path); err == nil {
			panic("found")
		}
	})
	report("read a 1 KiB file", func() {
		read, err := afero.ReadFile(fs, root+"/a/b/c/file")
		must(err)
		sink += len(read)
	})
	report("list 200 names, sorted", func() {
		dir, err := fs.Open(root + "/wide")
		must(err)
		names, err := dir.Readdirnames(-1)
		must(err)
		must(dir.Close())
		sort.Strings(names)
		sink += len(names)
	})
	report("walk 1000 files, sum sizes", func() {
		total := 0
		must(afero.Walk(fs, root+"/tree", func(path string, info os.FileInfo, err error) error {
			if err == nil && !info.IsDir() {
				total += int(info.Size())
			}
			return err
		}))
		sink += total
	})
	if !writable {
		return
	}
	report("write a 1 KiB file", func() { must(afero.WriteFile(fs, root+"/a/b/c/out", data, 0o644)) })
	report("make and remove a directory", func() {
		must(fs.Mkdir(root+"/a/b/c/new", 0o755))
		must(fs.Remove(root + "/a/b/c/new"))
	})
}

func main() {
	memory := afero.NewMemMapFs()
	populate(memory, "")
	suite("memory", memory, "", true)

	dir, err := os.MkdirTemp("", "afero")
	must(err)
	defer os.RemoveAll(dir)
	local := afero.NewOsFs()
	populate(local, dir)
	suite("local", local, dir, true)

	suite("jail over local", afero.NewBasePathFs(local, dir), "", true)

	suite("read-only over memory", afero.NewReadOnlyFs(memory), "", false)

	base := afero.NewMemMapFs()
	populate(base, "")
	suite("copy-on-write over memory", afero.NewCopyOnWriteFs(base, afero.NewMemMapFs()), "", true)
	_ = sink
}
