# uops.nvim

uops.nvim is a Neovim plugin for reading assembly. It builds the assembly of the Rust, C or C++
file you are editing, or disassembles a compiled file, and opens the result folded to one line per
function. On an instruction line the hover, `vim.lsp.buf.hover()` on `K`, also shows what that
instruction costs on your CPU: latency, throughput, micro-op count and port usage from
[uops.info](https://uops.info). The definition from your language server follows below.

## Try it

Run `:checkhealth uops` first. It shows which of the optional tools you have.

1. Build the assembly of the file you are editing. Open a Rust, C or C++ file, put the cursor
   on a line inside a function, and run:

   ```
   :Uops asm
   ```

   The assembly opens at the first instruction that came from that line. Ctrl-O returns to the
   source. A second run without changes reopens the saved result.

2. Choose a target or pass flags. In a crate, words before a `--` go to cargo and words after it
   go to rustc. For a C or C++ file every word goes to the compiler, which comes from
   `compile_commands.json`, `$CC` or `$CXX`.

   ```
   :Uops asm --bin server
   :Uops asm -- -C target-cpu=native
   :Uops asm -O3 -march=native
   ```

3. Disassemble a compiled file, or only the functions you name:

   ```
   :Uops asm target/release/server
   :Uops asm target/release/server server::handle_request main
   ```

4. Move between functions. Every assembly buffer opens with one closed fold per function. `zo`
   opens the fold under the cursor, `zc` closes it, `zR` opens them all and `zM` closes them all.

5. Read the timings. `K` on an instruction shows its latency, throughput, micro-op count and
   ports on your CPU. `:Uops inline` writes latency and throughput after every instruction, so
   you can scan a function for its expensive lines.

6. Follow a call or a branch. `:Uops definition` on a `call` or `jmp` line jumps to the label it
   names and opens that function's fold. `:Uops source` jumps to the source line the instruction
   came from. Give both a key in `setup()`:

   ```lua
   require("uops").setup({ source_keymap = "gs", definition_keymap = "gd" })
   ```

7. Make the names readable. `:Uops asm` already demangles Rust and C++ names. In a `.s` file you
   built some other way, run `:Uops demangle`. One undo restores the mangled names.

8. Ask an AI about the code. `:Uops ai` sends the function under the cursor. With a visual
   selection it sends only those lines. Words after `ai` replace the default instruction.

   ```
   :Uops ai
   :'<,'>Uops ai Why is this loop slow?
   ```

   The prompt carries the timings, definitions and source lines, and the reply opens in a
   window. `ai_command = false` copies the prompt to the clipboard instead.

## The hover

The hover on a `movl` line:

```
`movl` → `MOV_89 (R32, R32)` BASE
uarch  latency  throughput  uops  ports
MTL-P  [0;1]    0.16        1/0   -
MTL-E  0        0.16        1     -
Intel(R) Core(TM) Ultra 7 155U
https://uops.info/html-instr/MOV_89_R32_R32.html
──────────────────────────────────────────────
mov [x86-64]
Move
...
```

The first line shows the mnemonic as written and the uops.info form it resolved to. uops.info
uses Intel names, so the plugin translates AT&T spellings, and the hover says how on the next
line:

```
`andl` → `AND (R32, I8)` BASE
`andl` is `and` with the AT&T size suffix `l`: 32-bit operands.
```

The same goes for `movzbl`, which is `movzx` from 8-bit to 32-bit, and for `jne` and `cltq`,
which are other names for `jnz` and `cdqe`.

The plugin is made for reading compiler output such as `rustc --emit asm`, `gcc -S` and
`clang -S`, including output with demangled symbol names. AArch64 output works too, without the
timings.

## What it does

- Detects the CPU when the first assembly buffer opens and maps it to the matching uops.info
  microarchitecture: Intel Conroe to Arrow Lake, AMD Zen+ to Zen 5. Hybrid Intel CPUs get one
  row for the performance cores and one for the efficiency cores.
- Resolves the line under the cursor to the exact uops.info instruction form, from the mnemonic
  and the operand types. Both AT&T and Intel syntax work.
- Fetches data on demand: the instruction list and the table for your microarchitecture only,
  about 1 MB in total, kept in `stdpath("cache")/uops`. It never downloads the 140 MB XML dump.
- Shows the timings inline as virtual text on every instruction line, on request, so you can
  scan a whole function for its expensive lines.
- Maps an instruction back to the source line it was compiled from, when the assembly carries
  debug info, and jumps there.
- Builds the assembly of the Rust, C or C++ file you are editing and opens it at the instruction
  that came from the line under the cursor. A C or C++ project is built with its own compiler and
  flags, from `compile_commands.json`.
- Disassembles a compiled program, library or object file and opens it the same way: one fold per
  function, with timings, hover and jumps.
- Demangles Rust and C++ symbol names: `demo::collatz` instead of `_RNvCs81ahtH15XsZ_4demo7collatz`
  and `Foo::bar(int)` instead of `_ZN3Foo3barEi`.
- Jumps from a call or branch to the label it names, including demangled names that a language
  server cannot follow.
- Opens an assembly file as a list of its functions, one closed fold each, so you can find one
  function in tens of thousands of lines of compiler output.
- Sends a function or a selection to an AI command of your choice, together with the timings,
  definitions and source lines it needs, so that the model does not have to guess them.
- Keeps the normal hover. The `textDocument/hover` answer of any attached language server, for
  example [asm-lsp](https://github.com/bergercookie/asm-lsp), appears below the timings. The
  plugin requests the instruction's definition at the mnemonic, so it appears wherever the cursor
  is on the line. On a register you get the register's description as well. Lines that are not
  instructions get the plain language-server hover.
- Does not wait for the language server. The timings appear as soon as you press the key, and
  the definition joins the same float when the server answers. A language server can take
  seconds to analyse a large file after it opens.

## Requirements

- Neovim 0.12 or newer
- `curl`
- Linux on x86 for CPU detection; elsewhere set `uarch`
- Optional: [asm-lsp](https://github.com/bergercookie/asm-lsp) for the instruction definitions,
  with its diagnostics off as described [below](#demangled-output-and-asm-lsp-errors)
- Optional: assembly compiled with debug info, `-g`, for the source lines
- Optional: `cargo`, `rustc` or a C and C++ compiler for [`:Uops asm`](#assembly-from-source)
- Optional: [rustfilt](https://crates.io/crates/rustfilt) for readable Rust names, installed
  with `cargo install rustfilt`
- Optional: `c++filt`, part of GNU binutils, or `llvm-cxxfilt`, part of LLVM, for readable C++
  names
- Optional: `llvm-objdump`, part of LLVM, for [`:Uops asm` on a compiled file](#compiled-files)
- Optional: `claude` or another AI command for [`:Uops ai`](#send-to-ai)

`:checkhealth uops` checks each of these.

## Install

```lua
vim.pack.add({ "https://github.com/mladicstefan/uops.nvim" })
require("uops").setup()
```

With lazy.nvim:

```lua
{ "mladicstefan/uops.nvim", ft = { "asm", "nasm" }, cmd = "Uops", opts = {} }
```

`cmd` makes `:Uops asm` available in a Rust, C or C++ buffer before you open any assembly file.

## Configuration

These are the defaults.

```lua
require("uops").setup({
	keymap = "K",
	source_keymap = false,
	definition_keymap = false,
	inline = false,
	inline_column = 48,
	filetypes = { "asm", "nasm" },
	tree = true,
	demangle = true,
	ai_prompt = "Explain the following assembly snippet to the user.",
	ai_command = {
		"claude", "-p", "--safe-mode", "--setting-sources", "user", "--strict-mcp-config",
		"--no-session-persistence", "--tools", "",
	},
	ai_keymap = false,
	uarch = nil,
})
```

| Option | Meaning |
|--------|---------|
| `keymap` | Normal-mode key mapped to `require("uops").hover()` in assembly buffers, replacing `vim.lsp.buf.hover()` there. `false` maps nothing. |
| `source_keymap` | Normal-mode key mapped to `require("uops").source()`, the jump to the source line. Off by default. |
| `definition_keymap` | Normal-mode key mapped to `require("uops").definition()`, the jump to a label. Off by default. `"gd"` replaces `vim.lsp.buf.definition()` in assembly buffers and still falls back to it. |
| `inline` | Show inline timings in every assembly buffer from the start. |
| `inline_column` | Window column the inline timings are aligned to. Longer lines push them right. |
| `filetypes` | Filetypes that get the mappings and the tree view. |
| `tree` | Open assembly buffers folded to one line per function, as [Tree view](#tree-view) describes. `false` leaves your fold settings alone. |
| `demangle` | Demangle the output of `:Uops asm`. |
| `ai_prompt` | The instruction at the top of what `:Uops ai` sends. Words typed after `:Uops ai` replace it for that call. |
| `ai_command` | The command `:Uops ai` sends the prompt to, as a list. [Send to AI](#send-to-ai) has the details. `false` copies the prompt to the clipboard. |
| `ai_keymap` | Key that sends the function under the cursor in normal mode and the selection in visual mode. Off by default. |
| `uarch` | A uops.info microarchitecture such as `"ZEN4"`, or a list such as `{ "ADL-P", "ADL-E" }`. Overrides detection. |

Microarchitecture names are the ones uops.info uses: `CON WOL NHM WSM SNB IVB HSW BDW SKL SKX KBL
CFL CNL CLX ICL TGL RKL ADL-P ADL-E EMR MTL-P MTL-E ARL-P ARL-E BNL AMT GLM GLP TRM ZEN+ ZEN2 ZEN3
ZEN4 ZEN5`.

## Commands

| Command | Action |
|---------|--------|
| `:Uops`, `:Uops hover` | Show the hover for the current line. |
| `:Uops inline` | Toggle inline timings in the current buffer. |
| `:Uops source` | Jump to the source line the current instruction was compiled from. |
| `:Uops asm [args]` | Build the current Rust, C or C++ file to assembly and open it at the current line. |
| `:Uops asm FILE [function ...]` | Disassemble a [compiled file](#compiled-files), or only the named functions of it. |
| `:Uops ai [instruction]` | Send the function under the cursor, or the selected lines, to an AI command and show the reply. |
| `:Uops definition` | Jump to the label named on the current line. |
| `:Uops demangle` | Replace the mangled Rust and C++ names in the current buffer with readable ones. One undo restores them. |
| `:Uops refresh` | Delete the cache so the next lookup fetches fresh data. |
| `:checkhealth uops` | Check the requirements: Neovim, `curl`, the detected CPU, the cache, the compilers, rustfilt, c++filt, llvm-objdump, the AI command, asm-lsp and its diagnostics setting. |

`require("uops").hover()`, `require("uops").source()`, `require("uops").definition()`,
`require("uops").inline()`, `require("uops").demangle()`,
`require("uops").asm({ "--bin", "server" })` and
`require("uops").ai({ "Find", "the", "slow", "part" })` are the functions behind them, for your
own mappings.

## Assembly from source

`:Uops asm` in a Rust, C or C++ file compiles that file in the background. It opens the assembly in
the same window and puts the cursor on the first instruction that came from the line you were on. A
line that produced no code goes to the next one that did. In a Rust file a message says so when that
code is outside the function you were in. Ctrl-O returns to the source. The file on disk is what gets
built, so save first. Compiler errors go to the quickfix list. If you are typing when the build ends,
the result opens once you are back in normal mode.

| File | Command |
|------|---------|
| Rust, with a `Cargo.toml` above it | `cargo rustc --release` |
| Rust, no `Cargo.toml` | `rustc -O` |
| C or C++, with a `compile_commands.json` | the compiler and flags it names |
| C, no `compile_commands.json` | `$CC -O2`, or `cc -O2` |
| C++, no `compile_commands.json` | `$CXX -O2`, or `c++ -O2` |

Words after `asm` go to the compiler. For a crate, words before a `--` go to cargo and words
after it to rustc:

```
:Uops asm --bin server
:Uops asm --profile dev
:Uops asm +stable -- -C target-cpu=native
```

Without a `Cargo.toml` every word goes straight to the compiler, so leave the `--` out:
`:Uops asm -C target-cpu=native`, or `:Uops asm -O3` in a C file. In a C or C++ project they come
after the project's own flags and override them.

The plugin builds a lone Rust file in the 2021 edition. Code with let chains needs
`:Uops asm --edition 2024`. Code that only the 2015 edition takes, such as bare trait objects,
`async` as a name, `try!` or the `use` paths of that time, needs `:Uops asm --edition 2015`. A file
without a `main` function is built as a library.

In a package with several targets, such as a library and binaries, `:Uops asm` builds the target
the current file belongs to: `src/bin/server.rs` gives `--bin server`, and a file under
`examples/`, `tests/` or `benches/` gives that example, test or benchmark. It turns on the
features the target requires. A module such as `src/util.rs` goes to the target whose main file
declares it with `mod util;`. When several targets declare it, or none does, the nearest main file
above it decides, and the library comes before a binary beside it. A file with no main file above it
goes to the library, or to the first target in a package without one. A message says so when the
file turns out not to be part of the target. To build another target, name it: `:Uops asm --lib`,
`:Uops asm --bin NAME`, `--example NAME` or `--test NAME`.

`rustc` alone builds a build script and a file that belongs to no package. It then knows neither
your dependencies nor cargo's options.

Not every line of a file has instructions:

- Generic, inlined and very small functions are compiled into the code that calls them. For a
  library the message names other targets and the workspace members that depend on the package.
  `:Uops asm --bin NAME` or `:Uops asm -p PACKAGE --bin NAME` from the same line opens the code as
  that binary uses it, if it does.
- `:Uops asm -- -C link-dead-code` keeps the functions that are not generic, used or not. In a file
  without a `Cargo.toml` that is `:Uops asm -C link-dead-code`. Rustc then inlines less, so the
  other functions can look different too.
- Unit tests are compiled only for a test build. `:Uops asm --profile bench` shows them optimised,
  and `--profile test` as `cargo test` builds them.

With `--target` a library needs only the standard library for that target. A binary also needs a
linker for it. `:Uops asm --target aarch64-unknown-linux-gnu -- -C linker=true` skips the linking,
but then every run compiles the crate again.

With link-time optimisation, `lto` in the release profile, or with several codegen units, rustc
writes several assembly files, and the plugin cannot show them as one. For a crate with
`lto = "thin"`, use `:Uops asm --config profile.release.lto=false`.

The build carries line tables only: `-C debuginfo=line-tables-only` for Rust and `-g1` for C and
C++. The plugin removes the `.debug_*` sections before the file opens, which keeps the file small
and the language server fast. It builds crates with `codegen-units=1` to get one file, so inlining
can differ from your normal release build. This build also replaces `target/release/NAME` until
the next `cargo build --release`.

`:Uops asm` demangles Rust and C++ names. `demangle = false` in `setup()` leaves them as the compiler
wrote them. Rust names go through `rustfilt`. They lose their hashes unless two functions would end up
with the same name, as the instances of a generic function do with legacy mangling. The whole file
then keeps the hashes, as in `core::ptr::drop_in_place::h0a1b2c3d4e5f6a7b`. A few names that not even
hashes tell apart, such as two functions called `g` in two blocks of one function, stay mangled.
Without `rustfilt`, or when it fails, all Rust names stay mangled.

C++ names go through `c++filt`. `llvm-cxxfilt` gets the ones that `c++filt` does not know, such as
functions with a concept from Clang, and all of them when `c++filt` is missing or fails. These names
stay mangled:

- Different names that would become the same text, such as the destructors `_ZN3FooD0Ev` and
  `_ZN3FooD2Ev` of a class with a virtual one, the constructors of a class with virtual bases, or two
  static variables called `n` in one function. A constructor with two names for one address does
  become `Foo::Foo()`.
- Section names such as `.text._ZN3Foo3barEi`. The name after them, of the group that the linker
  merges, becomes readable, so `:Uops definition` still finds it. GCC's names for a group of
  constructors or destructors, such as `_ZN3FooC5Ei`, stay as they are, because nothing has that name.
- The contents of strings, and file names.
- Names with letters outside ASCII.
- Names with a comparison or shift that leaves a bracket without a partner, such as
  `std::enable_if<sizeof (char) < 4, int>::type f<char>(char)` or a constraint with
  `requires { a < b; }`. The plugin could not tell where such a name ends in an operand.

`:Uops demangle` does the same to a file you built some other way. When a tool is missing, `:Uops asm`
says so once. After you install it, the next `:Uops asm` builds the file again.

`:Uops asm` keeps its output in `stdpath("cache")/uops-asm`, one file per source file, build command
and `demangle` setting, so each set of flags you try keeps its own. The plugin never removes anything
there. You can delete all of it at any time. A second run without changes opens that file again and
does not demangle it a second time. For a crate, cargo decides whether anything changed. Like
`cargo build`, that misses a source file you replaced with an older copy, as `mv` and `rsync -a` do.
Save the file to build it again.

A file without a `Cargo.toml` is compiled again only when it changed, a file it pulls in with `mod`
or `#include` did, you changed the Rust toolchain, or the command that builds a C or C++ file is
another one, for example after a change to `$CC`, `$PATH`, `$CPATH` or `compile_commands.json`, or
when `cc` becomes a link to another compiler. Without a `compile_commands.json` the compiler runs in
Neovim's current directory, so after `:cd` it builds the file again. The plugin does not notice some
changes: an environment variable that Rust code reads with `env!`, a new version of the C compiler,
an edited wrapper script around it, another compiler behind a `cc` that is a link to `ccache`, a new
header that comes earlier on the `-I` path or that `__has_include` asks for, a response file named in
another response file, and a C++ module that clang imports. Save the source file to build it again.
`zig cc` does not report which files it read, so the plugin runs it every time.

If you edited the opened assembly without saving, or ran `:Uops demangle` on it, your version stays
and a message says so. `:e!` and another `:Uops asm` bring the build back.

Neovim takes some short `.s` files for VAX assembly and gives them the filetype `vmasm`. The
plugin does not attach to those. `:Uops asm` corrects that for its own output. For files you open
by hand, set `vim.g.asmsyntax = "asm"`.

### C and C++ projects

`:Uops asm` runs the compiler that `compile_commands.json` names, with the flags it lists. That file
decides which program is executed, so look at it before you run `:Uops asm` in a project you do not
trust. The message at the start of a build says which directory it is in. The plugin ignores a
`compile_commands.json` that belongs to another user than you or root, and says so. It starts the
compiler directly, without a shell.

The plugin looks for the file where clangd does: in the directory of the source file and its `build`
directory, then the same in each directory above. CMake writes it with
`-DCMAKE_EXPORT_COMPILE_COMMANDS=ON`, and Meson always does. If your build directory has another
name, link the file into the project: `ln -s out/compile_commands.json .`

The compiler runs in the directory the entry names, and relative paths after `:Uops asm` start there
too. The plugin keeps the project's flags, including its optimisation level. It leaves out the ones
that set the output or the format of the messages, those for link-time optimisation, which make the
compiler write something other than assembly, and those that write more files, such as dependency
files, dumps and split debug info. The files of your own build stay as they are. When a file has
several entries, the first one counts.

- A source file without an entry, such as a new one, gets the flags of a source file in the same
  language: one in the same directory, or else the nearest one. Of equally near ones, those in `test`,
  `tests` and `build` directories come last. The message names that file.
- For a header the plugin builds the source file of the same name, wherever it is: `src/json.cpp`
  for `include/json.hpp`. Of several, it takes the one whose directories have the same names, such as
  `src/b/util.cpp` for `include/b/util.hpp`. Without one of the same name it builds the nearest
  source file. It opens at the code that came from the header, and the message names the file it
  built. When that file does not include the header, or does not use the line you are on, there is no
  code for the line.
- Without a `compile_commands.json` the plugin compiles a header itself. Inline functions, unused
  `static` functions and templates have no code there.
- gcc does not find the profile for `-fprofile-use`, because it looks beside the output. The code
  you see is built without it, and a message says so. With `-Werror` the build fails.
- With gcc, Meson and `cpp_pch`, a release build stops with "No such file or directory" for the
  precompiled header. gcc cannot combine line tables with a header that was precompiled without
  them, and Meson does not tell it where the plain header is. Name that directory, seen from the
  build directory: `:Uops asm -I../pch`.
- Precompiled headers with clang, C++ modules and generated headers exist only after a build, so
  build the project first. `:Uops asm` in a module interface file writes the compiled module again,
  and the next build compiles the files that import it.

`$CC` and `$CXX` can hold several words, such as `ccache gcc` or `zig cc`.

## Compiled files

When the first word after `asm` is an existing file that is not Rust, C or C++ source, the plugin
disassembles it instead, whatever buffer you are in:

```
:Uops asm target/release/server
:Uops asm target/release/server server::handle_request main
```

The first form opens the whole file at the top. The second opens only the named functions, at
the first one. Write a name as the disassembly shows it: with its path for Rust, as in
`server::main`, with its arguments for C++, as in `parse(char const*)`, and with a backslash
before each space. With `demangle = false` the disassembly shows mangled names, and you must give
them mangled.

This runs `llvm-objdump -d --no-show-raw-insn --demangle`. The plugin keeps the result in
`stdpath("cache")/uops-asm`, so an unchanged file opens at once the next time, and it
disassembles a rebuilt file again. Each rebuild adds a file there. You can delete them at any
time.

`:Uops definition` goes to the address in a call or branch, such as `je 0x1431f <main+0x4f>`, so
it finds the right one of several functions with the same name. The section headings stay visible
between the folds.

Limits:

- The plugin opens at most 16 MB of disassembly, about 400,000 lines. Above that, name the
  functions you want. The bound depends on the amount of code, not on the size of the file.
- There are no source lines, even when the file has debug info.
- A stripped file has no function names left. Each section is one fold, and you can name only
  sections such as `.text` and library functions such as `puts@plt`.
- In an object file, `.o`, a call to a function elsewhere has no address until the linker sets
  it. llvm-objdump prints the address of the next instruction instead, or of the call itself on
  AArch64. `:Uops definition` does not follow such an address and says so.
- Files for a CPU that is neither x86 nor AArch64, such as RISC-V, open without timings.
- asm-lsp needs about 10 seconds to read a disassembly of 70,000 lines, longer than for compiler
  output. The timings do not wait for it.
- Use `:Uops asm` rather than a disassembly you made yourself. The jumps work in the output of
  GNU `objdump -d`, but it leaves out the operand size and the timings can be wrong. For example,
  the plugin takes `push -0x4e0(%rbp)` for a 16-bit push. In your own llvm-objdump output an
  instruction with a `lock` prefix shows the timings without it. The plugin does not support
  listings made with `-l`, `-S`, `--symbolize-operands` or `--no-addresses`.

## Tree view

Assembly buffers open folded, with one line per function:

```
std::rt::lang_start::<()>  10 insns
demo::main  148 insns
data and debug  2,341 lines
```

This changes how every assembly buffer looks when it opens. Set `tree = false` to turn it off.
Your own fold settings then apply.

The fold line shortens a name too long for the window in the middle, so the count stays visible.

These are ordinary Neovim folds. A function's fold holds everything from its label to the next
function, and opening it shows all of it. Whatever is not code, such as constants, exception
tables and debug info, goes into the `data and debug` folds around the functions. The lines
before the first fold stay visible.

| Key | Action |
|-----|--------|
| `zo` / `zc` | Open / close the fold under the cursor. |
| `zR` / `zM` | Open / close all folds. |
| `zi` | Turn folding off and on again in this window. |

`/name` finds a function and opens it. `:Uops definition` and `:Uops asm` open the function they
go to. A function stays open until you close it. That holds when you visit another file in the
same window and come back, and when you recompile and reload the file, because the plugin
remembers open functions by name.

Editing does not wait for the folds. The plugin rebuilds them once, 200 ms after the last change.

Limits:

- A rebuild removes folds you made with `zf` and brings back the ones you deleted with `zE`.
- The plugin leaves alone a window where you set your own `'foldmethod'` or `'foldtext'` after
  the file opened. It overrides a `'foldmethod'` set by an `ftplugin`.
- `:diffoff!` turns folding off and drops the folds. `zi` and the next change bring them back.
- Only names that start with `.L` count as local labels. In NASM, names that start with a dot
  count. Others, such as `LBB0_4:` on macOS or `loop:` in hand-written code, each start their own
  fold.
- The instruction count misses inline assembly written in column one, `{vex}`-prefixed lines and
  an instruction on the same line as its label.

## Send to AI

`:Uops ai` sends the function under the cursor to an AI command and shows the reply in a window
beside the assembly. Select lines first to send only those. Words after `ai` replace the default
instruction:

```
:Uops ai
:'<,'>Uops ai Why is this loop slow?
```

The window opens at once and fills as the command prints. The next `:Uops ai` reuses it, and
closing it stops the command. The plugin stops the command after 120 seconds. A range inside a
closed fold covers the whole fold, as it does for every Neovim command.

A model that sees only assembly guesses what it does not know. So the prompt carries what the
plugin knows. It tells the model to use nothing else for these facts and to say when something is
missing:

| Part | Why it is there |
|------|-----------------|
| CPU and microarchitecture | Timings hold for one CPU only. |
| Syntax and operand order | AT&T and Intel put the destination at opposite ends. The registers show which it is, in the lines or at the start of the file. |
| The lines, numbered, with the source line in front of the instructions it became | The reply can name lines, and the model does not have to work out what the code was. |
| Each instruction form once, with its uops.info name and timings | uops.info measured the numbers. The prompt marks a form without a measurement. |
| The language server's definition of each mnemonic | This is what `K` shows. The prompt lists definitions that take longer than 3 seconds as missing. |
| Labels, called functions and other symbols, with their line, or "not defined in this file" | The model knows what it cannot see. The prompt lists a name that several functions share, as in demangled code, as ambiguous with all its lines. |

This makes wrong answers less likely, not impossible.

For AArch64, and for any other CPU that is not x86, the prompt says that there are no
measurements and leaves the timings out.

In a [disassembly](#compiled-files) the lines keep their addresses, and the plugin looks calls
and branches up by address, so it tells functions with the same name apart. The prompt says that
there is no source line information, and which addresses of an object file are placeholders for
the linker.

A prompt over 150,000 bytes gets shorter definitions. If it is still over the limit, the plugin
sends nothing. The largest function of a small Rust program, 1,018 instructions, comes to about
140,000 bytes.

### What leaves your machine

`:Uops ai` sends the prompt to the configured command. With the default, `claude`, the prompt
goes to Anthropic. The prompt holds what the table above lists, including the selected assembly,
the source lines it maps to, the paths of the source files and the name of your CPU.

The plugin reads source text only from files in the project. The project is the nearest directory
with a `Cargo.toml` or `.git` above the assembly file, or above the source file when `:Uops asm`
built it. For other files, such as the standard library, it sends only the path and line number.
The same holds for hidden files and directories such as `.env`. A relative path in the assembly
is relative to the directory of the assembly file. A home directory with a `.git` does not count
as a project.

Claude Code adds its own part to the request. With the default command, version 2.1.354 on Linux
added:

- its own system prompt, version number and the name of the model
- the e-mail address and ID of your Claude account, an ID for this device and one for the session
- the platform, the operating system version, your shell and today's date
- the path of the directory the command runs in, which contains your login name, and whether that
  is in a Git repository

It added no files, no Git status or user name, no `CLAUDE.md` and no tools. The plugin prevents
those by running the command in an empty directory, `stdpath("cache")/uops-ai`, with these
environment variables:

| Variable | Without it |
|----------|------------|
| `CLAUDE_CODE_DISABLE_ATTACHMENTS=1` | Claude Code replaces `@path` in a prompt with the contents of that file or directory. Assembly contains many `@`, and a comment can name any file you can read. |
| `CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1` | Claude Code sends the Git user name, branch, status and recent commits if your home directory is a repository. |

Another version may differ.

### AI commands

The command runs directly, without a shell, in the empty directory `stdpath("cache")/uops-ai`. It
ends with the reply window or with Neovim, unless Neovim itself is killed with `SIGKILL`. The
prompt goes to its standard input:

```lua
ai_command = { "some-tool", "--flag" }
```

If a word contains `{prompt}`, the prompt goes there instead. Linux limits the length of one
argument, so the limit is then 100,000 bytes:

```lua
ai_command = { "some-tool", "--ask", "{prompt}" }
```

`ai_command = false` copies the prompt to the clipboard, so you can paste it anywhere.

Assembly from someone else can contain text that is meant for the model, in a comment or a
string. Use a command that can only answer, without file or shell tools. These two do that:

```lua
-- Claude Code, the default
ai_command = {
	"claude", "-p", "--safe-mode", "--setting-sources", "user", "--strict-mcp-config",
	"--no-session-persistence", "--tools", "",
}
-- pi
ai_command = {
	"pi", "-p", "--no-tools", "--no-mcp", "--no-extensions", "--no-skills", "--no-context-files",
	"--no-approve", "--no-session",
}
```

For `claude`, `--tools ""` removes the built-in tools and `--strict-mcp-config` the MCP servers.
`--safe-mode` and `--setting-sources user` keep a cloned project's own Claude settings from
running hooks or sending the request elsewhere.

Any tool may treat something in the prompt as its own syntax, as Claude Code does with `@path`,
so check that before you use another one. `pi` 1.5.0 sent `@path` in the prompt as plain text, on
standard input and with `{prompt}`. Only an argument that starts with `@` is a file to it, so
with `{prompt}` do not begin your instruction with one. It also sends the path of the directory
it runs in.

Both commands print the reply in one piece when it is complete, so the window says that it is
waiting until then.

Ollama reads standard input as well: `ai_command = { "ollama", "run", "MODEL" }`. This command is
untested.

## Labels

`:Uops definition` goes to the definition of the label named on the current line: the start of
the function for a `call`, the block for a jump, the data for a `lea`. The cursor can be anywhere
on the line. With several labels on one line, the one under the cursor is used, otherwise the
first. It works on mangled and demangled names, on local names such as `.LBB0_3` and `1b`, on a
second name that `.set` gives an address, and on the addresses in a disassembly. A name that is not
defined in the file, such as a function in another crate, goes to the language server's
`textDocument/definition`.

## Inline timings

`:Uops inline` writes latency and throughput after each instruction, in cycles:

```
	imulq	%rsi, %rcx                          P 3/1.00  E 5/0.50
	leaq	(%rcx,%rcx,2), %r13                 P 2/0.33  E 1/1.00
	jbe	.LBB11_21                           P -/0.50  E -/0.50
```

`P` and `E` are the performance and efficiency cores of a hybrid CPU. Other CPUs show one pair.
The plugin resolves only the lines on screen. The text uses the `UopsInline` highlight group,
linked to `Comment`.

## Source lines

Compile with debug info and the assembly carries `.loc` directives. The hover then starts with
the source location and the source line, and `:Uops source` jumps to it.

```sh
rustc -O -g --emit asm main.rs
RUSTFLAGS="--emit asm -C debuginfo=1" cargo build --release
gcc -O2 -g -S main.c
```

```
`src/main.rs:20`
while n != 1 {
──────────────────────────────────────────────
`cmpq` → `CMP (R64, I8)` BASE
...
```

Instructions the compiler generated without a source line, line 0 in the debug info, show none.

Compilers can write a relative path such as `main.c`. With DWARF 5, the default of GCC and Clang,
the assembly also names the directory the compiler ran in, and the plugin looks there first. Then
it looks beside the assembly file, and last in Neovim's current directory.

## Demangled output and asm-lsp errors

If a file of compiler output is full of language-server errors, the cause is asm-lsp's
diagnostics, not the syntax. asm-lsp assembles the buffer to produce them, and demangled output
cannot be assembled. Names such as `std::rt::lang_start::<()>` are not valid symbols, so asm-lsp
reports nearly every line that mentions one. You are reading the file, not writing it, so turn
diagnostics off in `~/.config/asm-lsp/.asm-lsp.toml`:

```toml
[default_config]
assembler = "gas"
instruction_set = "x86-64"

[default_config.opts]
diagnostics = false
default_diagnostics = false
```

Hover, timings, label jumps and source lookup all keep working on demangled files.
`:checkhealth uops` warns while diagnostics are still on.

## Reading the table

| Column | Meaning |
|--------|---------|
| latency | Cycles from an input being ready to the result being ready. `[a;b]` is the range over operand pairs, `≤` marks an upper bound. |
| throughput | Average cycles per instruction when many independent copies run back to back, called reciprocal throughput. Lower is faster. |
| uops | Micro-ops, shown as fused/unfused where uops.info reports both. |
| ports | Execution ports. `1*p015+1*p23` is one micro-op on port 0, 1 or 5 and one on port 2 or 3. |

A `-` means uops.info has no measurement for that form on that microarchitecture.

## SSH sessions

Detection reads the CPU of the machine Neovim runs on. Over SSH that is the remote host, not the
computer in front of you. The detected numbers describe your own machine only in a local session.
The hover says so when it sees an SSH session. Set `uarch` to pin the microarchitecture you care
about.

## Limits

- Timings are for x86 and x86-64 only, because that is what uops.info measures. A disassembly
  names its CPU, and any other CPU gets no timings. In an AArch64 file the source lines, the
  label jumps and the language server's part of the hover work. The hover says there are no
  measurements, and the plugin draws no inline timings.
- A file counts as AArch64 when its first 2,000 lines hold an AArch64 disassembly header, an
  `.arch armv8` or `armv9` directive, or the `// %bb.` comments clang writes for AArch64.
  Otherwise the plugin weighs lines with AArch64 registers against lines with x86 registers or
  x86 instructions such as `call`. One AArch64 line is enough when no line has x86 evidence. A
  snippet with neither, such as a lone `ret`, counts as x86.
- The plugin does not recognise these as AArch64: Go assembly, upper-case register names, and
  hand-written files that name the registers through macros such as `#define z x0`. It can take
  RISC-V files, whose registers are also named `x0` to `x31`, for AArch64. It does not support
  32-bit ARM.
- asm-lsp describes the instruction set named in its config. For AArch64 definitions set
  `instruction_set = "arm64"` in a `.asm-lsp.toml` in the project. With `"x86-64"` it explains
  the x86 instruction of the same name.
- The plugin maps a CPU that uops.info has not measured to the closest measured core where one
  exists, for example Raptor Lake to Alder Lake. Unknown CPUs need `uarch`.
- The plugin does not support x87, gather or APX instructions.
- uops.info measured 64-bit code. In the output of `-m32`, `push`, `pop` and jumps and calls
  through a 32-bit register have no timings.
- `:Uops definition` does not follow `1b` or `1f` when the text does not show which label is meant:
  inside or past a `.macro`, `.rept` or `.if` with a label of that number, and after an `#include`,
  a `#define`, an `#if` or a comment of several lines.
- In AArch64 code, `:Uops definition` on `csel w0, w1, w2, eq` or `[x0, x1, lsl #2]` goes to a C
  function called `eq` or `lsl` if the file has one. Registers are not taken for names.
- When inline assembly puts `lock` on a line of its own, the instruction on the next line shows the
  timings without it.
- The numbers are per instruction and say nothing about how a whole loop behaves. Use
  `llvm-mca` or a profiler for that.

## Tests

```sh
nvim -l tests/run.lua
```

The first run fetches the instruction list from uops.info.

## Credits

All measurements are by Andreas Abel and Jan Reineke, published at [uops.info](https://uops.info).
This plugin only looks them up.
