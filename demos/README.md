# Demos

A tour of the design as a page: each chapter under `tour/` is a Julia file that
is run, and what it showed and how long it took is written out as HTML. A
workflow builds the page on each push to `main` and deploys it to GitHub Pages,
whose source for the repository has to be set to "GitHub Actions".

Build it from the root of the repository with:

```
julia --project=. demos/build.jl
```

which writes `site/index.html`, and what the page shows at each level of detail
as `brief.md`, `standard.md` and `full.md` beside it. The timings beside code are
from that run. Those of the benchmarks are read from `bench/results/`, which
`bench/run.sh` writes, and the page says so if the source has changed since.

## Writing a chapter

A chapter is a file that runs as it is. Within it:

| Line          | Is                                                                  |
|---------------|---------------------------------------------------------------------|
| `# text`      | prose, in Markdown; `# # Title` heads the chapter, `# ## Title` a section |
| `## text`     | a comment within the code                                           |
| `#: show`     | code that is run and shown with what each statement gave (the default) |
| `#: hide`     | code that is run and not shown                                      |
| `#: base`, `#: paths` | the two sides of a comparison, when one follows the other   |
| `... throws`  | after any of those: an error is what is being shown                 |
| `#: measure Label` | has the comparison that follows timed, and not shown with results |
| `#: unlike`   | before a comparison whose sides show different things: its code is not sized |
| `#: about tag ...` | after a section's heading: what it compares                    |
| `#: recorded part` | where something that the benchmarks in `bench/` recorded is shown: a part of `RECORDED`, in `generator/recorded.jl` |
| `#: summary times`, `sizes` or `table` | where the times, the code sizes, or a table of every figure is drawn |

Code in a fenced `julia` block within prose is not run: it is set as code is,
without a prompt. `{base}` and `{paths}` before a word give it the colour of that side of a
comparison. A paragraph that begins `{standard}` or `{full}` is shown from that level of
detail up, which is how a note says more in the fuller views. A note written
`!!! design "Design"` gives the reason for a choice that has been argued over.
A note written `!!! practice "In practice"` is drawn with the icon of its kind, and is
where a section points to an issue, pull request or advisory in which the thing
it shows went wrong for someone. Within it, `{bug}` goes where each such report
begins to be told, and becomes a badge numbered through the page; links to the
reports themselves are written `repo#number`. Anywhere in prose, `{correctness}`,
`{ergonomics}` and `{performance}` are the icons that sections are marked with.

The page is read at one of three levels of detail, chosen at its top. `#: brief`,
`#: short`, `#: standard`, `#: full` or `#: all` before a heading, a paragraph, a
block or a comparison says at which it is shown: at the briefest alone (a summary
that the fuller prose replaces), at all but the fullest (an outline that the
fullest fills in), from the standard level up, at the fullest alone, or at
every one. Unmarked, headings and comparisons that are not timed are shown at
every level and everything else from the standard level up. A section's heading
carries the whole section with it.

A statement that ends with `;` is shown without its result. An error in a block
that is not marked `throws` fails the build, as does a block marked `throws` in
which nothing does. Each chapter runs in a module of its own, in which
`scratch(name)` makes an empty directory to work in.

Variables that a measured block uses are passed to it as arguments, so set them
up in a hidden block and the timing is of the operation alone. A measured block
is run many thousands of times, so it must close what it opens: one that leaves
descriptors open fails the build.

## Borrowed

The page is served with the files in `generator/assets/` that are not its own:
ET Book for headings (MIT, from Edward Tufte's
[et-book](https://github.com/edwardtufte/et-book)), and icons from
[Lucide](https://lucide.dev) (ISC): `shield-check`, `parasol`,
`circle-speed-lines`, `search-exclamation-point`, `pencil-ruler`, `menu`, `x`, `bug`, `copy`, `check` and
`sun-moon`, the first four kept under the names of what they mark. Its colours are
[Flexoki](https://stephango.com/flexoki)'s.
