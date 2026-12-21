package main

import (
	"fmt"
	"os"
	"sort"
	"time"

	"github.com/spf13/afero"
)

var sink int

// The least time one call of f takes, in nanoseconds, over batches timed for about a third of a second
func measure(f func()) float64 {
	f()
	batch := 1
	for {
		start := time.Now()
		for i := 0; i < batch; i++ {
			f()
		}
		if time.Since(start) > 200*time.Microsecond {
			break
		}
		batch *= 2
	}
	best := float64(1 << 62)
	deadline := time.Now().Add(300 * time.Millisecond)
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
	report("stat a file", func() {
		info, err := fs.Stat(root + "/a/b/c/file")
		must(err)
		sink += int(info.Size())
	})
	report("stat a missing file", func() {
		if _, err := fs.Stat(root + "/a/b/c/missing"); err == nil {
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
