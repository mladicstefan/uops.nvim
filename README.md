# uops.nvim

Extends Neovim's hover (`vim.lsp.buf.hover()`, bound to `K` by default) for x86 assembly. On an
instruction line the hover now also shows what that instruction costs on your CPU: latency,
throughput, micro-op count and port usage from [uops.info](https://uops.info), above the
definition from your language server.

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
uses Intel names, so AT&T spellings are translated, and the hover says how on the next line:

```
`andl` → `AND (R32, I8)` BASE
`andl` is `and` with the AT&T size suffix `l`: 32-bit operands.
```

The same goes for `movzbl` (`movzx` from 8-bit to 32-bit), `jne` (another name for `jnz`) and
`cltq` (another name for `cdqe`).

Made for reading compiler output such as `rustc --emit asm`, `gcc -S` and `clang -S`, including
output with demangled symbol names. AArch64 output works too, without the timings.

## What it does

- Detects the CPU when the first assembly buffer opens and maps it to the matching uops.info
  microarchitecture: Intel Conroe to Arrow Lake, AMD Zen+ to Zen 5. Hybrid Intel CPUs get one
  row for the performance cores and one for the efficiency cores.
- Resolves the line under the cursor to the exact uops.info instruction form, from the mnemonic
  and the operand types. Both AT&T and Intel syntax work.
- Fetches data on demand: the instruction list and the table for your microarchitecture only,
  about 1 MB in total, kept in `stdpath("cache")/uops`. The 140 MB XML dump is never downloaded.
- Shows the timings inline as virtual text on every instruction line, on request, so a whole
  function can be scanned for its expensive lines.
- Maps an instruction back to the source line it was compiled from, when the assembly carries
  debug info, and jumps there.
- Builds the assembly of the Rust or C file you are editing and opens it at the instruction that
  came from the line under the cursor.
- Disassembles a compiled program, library or object file and opens it the same way: one fold per
  function, with timings, hover and jumps.
- Demangles Rust symbol names: `demo::collatz` instead of `_RNvCs81ahtH15XsZ_4demo7collatz`.
- Jumps from a call or branch to the label it names, including demangled names that a language
  server cannot follow.
- Opens an assembly file as a list of its functions, one closed fold each, so one function can be
  found in tens of thousands of lines of compiler output.
- Sends a function or a selection to an AI command of your choice, together with the timings,
  definitions and source lines it needs, so that the model does not have to guess them.
- Keeps the normal hover: the `textDocument/hover` answer of any attached language server, for
  example [asm-lsp](https://github.com/bergercookie/asm-lsp), is shown below the timings. The
  instruction's definition is requested at the mnemonic, so it appears wherever the cursor is on
  the line; on a register you get the register's description as well. Lines that are not
  instructions get the plain language-server hover.
- Does not wait for the language server: the timings appear as soon as you press the key, and the
  definition is added to the same float when the server answers. On a very large file a language
  server can take seconds to analyse the buffer after it opens.

## Requirements

- Neovim 0.12 or newer
- `curl`
- Linux on x86 for CPU detection; elsewhere set `uarch`
- Optional: [asm-lsp](https://github.com/bergercookie/asm-lsp) for the instruction definitions,
  with its diagnostics off (see [below](#demangled-output-and-asm-lsp-errors))
- Optional: assembly compiled with debug info (`-g`) for the source lines
- Optional: `cargo`, `rustc` and `cc` for [`:Uops asm`](#assembly-from-source)
- Optional: [rustfilt](https://crates.io/crates/rustfilt) for readable Rust names,
  `cargo install rustfilt`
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

`cmd` makes `:Uops asm` available in a Rust or C buffer before any assembly file was opened.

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
| `definition_keymap` | Normal-mode key mapped to `require("uops").definition()`, the jump to a label. Off by default; `"gd"` replaces `vim.lsp.buf.definition()` in assembly buffers and still falls back to it. |
| `inline` | Show inline timings in every assembly buffer from the start. |
| `inline_column` | Window column the inline timings are aligned to. Longer lines push them right. |
| `filetypes` | Filetypes that get the mappings and the tree view. |
| `tree` | Open assembly buffers folded to one line per function (see [Tree view](#tree-view)). `false` leaves your fold settings alone. |
| `demangle` | Demangle the output of `:Uops asm` for Rust files and compiled files. |
| `ai_prompt` | The instruction at the top of what `:Uops ai` sends. Words typed after `:Uops ai` replace it for that call. |
| `ai_command` | The command `:Uops ai` sends the prompt to, as a list (see [Send to AI](#send-to-ai)). `false` copies the prompt to the clipboard. |
| `ai_keymap` | Key that sends the function under the cursor in normal mode and the selection in visual mode. Off by default. |
| `uarch` | A uops.info microarchitecture such as `"ZEN4"`, or a list such as `{ "ADL-P", "ADL-E" }`. Overrides detection. |

Microarchitecture names are the ones uops.info uses: `CON WOL NHM WSM SNB IVB HSW BDW SKL SKX KBL
CFL CNL CLX ICL TGL RKL ADL-P ADL-E EMR MTL-P MTL-E ARL-P ARL-E BNL AMT GLM GLP TRM ZEN+ ZEN2 ZEN3
ZEN4 ZEN5`.

## Commands

| Command | Action |
|---------|--------|
| `:Uops` | Show the hover for the current line. |
| `:Uops inline` | Toggle inline timings in the current buffer. |
| `:Uops source` | Jump to the source line the current instruction was compiled from. |
| `:Uops asm [args]` | Build the current Rust or C file to assembly and open it at the current line. |
| `:Uops asm BINARY [function ...]` | Disassemble a [compiled file](#compiled-files), or only the named functions of it. |
| `:Uops ai [instruction]` | Send the function under the cursor, or the selected lines, to an AI command and show the reply. |
| `:Uops definition` | Jump to the label named on the current line. |
| `:Uops demangle` | Replace the mangled Rust names in the current buffer with readable ones. One undo restores them. |
| `:Uops refresh` | Delete the cache so the next lookup fetches fresh data. |
| `:checkhealth uops` | Check the requirements: Neovim, `curl`, the detected CPU, the cache, the compilers, rustfilt, llvm-objdump, the AI command, asm-lsp and its diagnostics setting. |

`require("uops").hover()`, `require("uops").source()`, `require("uops").definition()`,
`require("uops").inline()`, `require("uops").demangle()`, `require("uops").asm({ "--bin", "server" })`
and `require("uops").ai({ "Find", "the", "slow", "part" })` are the functions behind them, for your own
mappings.

## Assembly from source

`:Uops asm` in a Rust or C file compiles that file in the background, opens the assembly in the same
window and puts the cursor on the first instruction that came from the line you were on. A line that
produced no code goes to the next one that did. Ctrl-O returns to the source. The file on disk is
what gets built, so save first. Compiler errors go to the quickfix list. If you are typing when the
build ends, the result opens once you are back in normal mode.

| File | Command |
|------|---------|
| Rust, with a `Cargo.toml` above it | `cargo rustc --release` |
| Rust, no `Cargo.toml` | `rustc -O` |
| C | `cc -O2` |

Words after `asm` are passed on. For a crate, words before a `--` go to cargo and words after it to
rustc:

```
:Uops asm --bin server
:Uops asm -- -C target-cpu=native
```

Without a `Cargo.toml` every word goes straight to `rustc` or `cc`, so leave the `--` out:
`:Uops asm -C target-cpu=native`.

A package with both a library and a binary fails with "extra arguments to `rustc` can only be passed
to one target". Name the one you want: `:Uops asm --lib` or `:Uops asm --bin NAME`. A file that is
not part of the default target needs the same: `--example NAME` or `--test NAME`. Without it the
default target opens and the message says that no instruction maps to your line.

With link-time optimisation (`lto` in the release profile) or several codegen units rustc writes
several assembly files, which cannot be shown as one. For a crate with `lto = "thin"`, use
`:Uops asm --config profile.release.lto=false`.

The build carries line tables only (`-C debuginfo=line-tables-only`, `-g1` for C), and the
`.debug_*` sections are removed before the file opens, which keeps it small and the language server
fast. Crates are built with `codegen-units=1` to get one file, so inlining can differ slightly from
your normal release build. This build also replaces `target/release/NAME` until the next
`cargo build --release`.

The output of a Rust file is demangled with `rustfilt`; `demangle = false` in `setup()` leaves the
names as the compiler wrote them. The hashes in the names are left out unless two functions would end
up with the same name, as the instances of a generic function do with legacy mangling; the whole file
then keeps them (`core::ptr::drop_in_place::h0a1b2c3d4e5f6a7b`). A few names that not even hashes tell
apart, such as two functions called `g` in two blocks of one function, stay mangled. Without
`rustfilt`, or when it fails, all names do. `:Uops demangle` does the same to a file you built some
other way.

The output is written to `stdpath("cache")/uops-asm`, one file per source file and arguments, and
checked on every run. When nothing changed, cargo skips the build and the file opens at once.
If you edited the opened assembly without saving, or ran `:Uops demangle` on it, your version stays
and a message says so. `:e!` and another `:Uops asm` bring the build back.

Neovim takes some short `.s` files for VAX assembly (filetype `vmasm`), and the plugin does not
attach to those. `:Uops asm` corrects that for its own output; for files you open by hand, set
`vim.g.asmsyntax = "asm"`.

## Compiled files

When the first word after `asm` is an existing file that is not Rust or C source, it is disassembled
instead, whatever buffer you are in:

```
:Uops asm target/release/server
:Uops asm target/release/server server::handle_request main
```

The first form opens the whole file at the top, the second only the named functions, at the first
one. Write a name as the disassembly shows it: with its path for Rust (`server::main`), with its
arguments for C++ (`parse(char const*)`), and with a backslash before each space. With
`demangle = false` names are shown, and must be given, mangled.

This runs `llvm-objdump -d --no-show-raw-insn --demangle`. The result is kept in
`stdpath("cache")/uops-asm`, so an unchanged file opens at once the next time, and a rebuilt one is
disassembled again. Each rebuild adds a file there; you can delete them at any time.

`:Uops definition` goes to the address in a call or branch, such as `je 0x1431f <main+0x4f>`, so it
finds the right one of several functions with the same name. The section headings stay visible
between the folds.

Limits:

- At most 16 MB of disassembly, about 400,000 lines, is opened. Above that, name the functions you
  want. This depends on the amount of code, not on the size of the file.
- There are no source lines, also when the file has debug info.
- A stripped file has no function names left. Each section is one fold, and only sections (`.text`)
  and library functions (`puts@plt`) can be named.
- In an object file (`.o`) a call to a function elsewhere has no address until it is linked. It is
  printed with the address of the next instruction, or of the call itself on AArch64.
  `:Uops definition` does not follow such an address and says so.
- Files for a CPU that is neither x86 nor AArch64, such as RISC-V, open without timings.
- asm-lsp needs much longer to read a disassembly than compiler output, about 10 seconds for 70,000
  lines. The timings do not wait for it.
- Use `:Uops asm` rather than a disassembly you made yourself. The jumps work in the output of GNU
  `objdump -d`, but it leaves out the operand size and the timings can be wrong: `push -0x4e0(%rbp)`
  is taken for a 16-bit push. In your own llvm-objdump output an instruction with a `lock` prefix
  shows the timings without it. Listings made with `-l`, `-S`, `--symbolize-operands` or
  `--no-addresses` are not supported.

## Tree view

Assembly buffers open folded, with one line per function:

```
std::rt::lang_start::<()>  10 insns
demo::main  148 insns
data and debug  2,341 lines
```

This changes how every assembly buffer looks when it opens. Set `tree = false` to turn it off;
your own fold settings then apply.

A name too long for the window is shortened in the middle, so the count stays visible.

These are ordinary Neovim folds. A function's fold holds everything from its label to the next
function, and opening it shows all of it. Whatever is not code, such as constants, exception tables
and debug info, is folded into the `data and debug` lines around the functions. The lines before
the first fold stay visible.

| Key | Action |
|-----|--------|
| `zo` / `zc` | Open / close the fold under the cursor. |
| `zR` / `zM` | Open / close all folds. |
| `zi` | Turn folding off and on again in this window. |

`/name` finds a function and opens it. `:Uops definition` and `:Uops asm` open the function they go
to. A function stays open until you close it, also when you visit another file in the same window and
come back, and when you recompile and reload the file: open functions are remembered by name.

Editing does not wait for the folds. They are rebuilt once, a moment after the last change.

Limits:

- A rebuild removes folds you made with `zf` and brings back the ones you deleted with `zE`.
- A window where you set your own `'foldmethod'` or `'foldtext'` after the file opened is left
  alone, but a `'foldmethod'` set by an `ftplugin` is overridden.
- `:diffoff!` turns folding off and drops the folds. `zi` and the next change bring them back.
- Only names that start with `.L` count as local labels (in NASM, names that start with a dot).
  Others, such as `LBB0_4:` on macOS or `loop:` in hand-written code, each start their own fold.
- The instruction count misses inline assembly written in column one, `{vex}`-prefixed lines and an
  instruction on the same line as its label.

## Send to AI

`:Uops ai` sends the function under the cursor to an AI and shows the reply in a window beside the
assembly. Select lines first to send only those. Words after `ai` replace the default instruction:

```
:Uops ai
:'<,'>Uops ai Why is this loop slow?
```

The window opens at once and fills as the command prints. The next `:Uops ai` reuses it, and closing
it stops the command. After 120 seconds the command is stopped. A range inside a closed fold covers
the whole fold, as it does for every Neovim command.

A model that sees only assembly guesses what it does not know. So the prompt carries what the plugin
knows, tells the model to use nothing else for these facts and to say when something is missing:

| Part | Why it is there |
|------|-----------------|
| CPU and microarchitecture | Timings are only true for one CPU. |
| Syntax and operand order | AT&T and Intel put the destination at opposite ends. The registers show which it is, in the lines or at the start of the file. |
| The lines, numbered, with the source line in front of the instructions it became | The reply can name lines, and the model does not have to work out what the code was. |
| Each instruction form once, with its uops.info name and timings | The numbers are measured. A form without a measurement is listed as such. |
| The language server's definition of each mnemonic | What `K` shows. Those that take longer than 3 seconds are listed as missing. |
| Labels, called functions and other symbols, with their line, or "not defined in this file" | The model knows what it cannot see. A name that several functions share, as in demangled code, is listed as ambiguous with all its lines. |

This makes wrong answers less likely, not impossible.

For AArch64, and for any other CPU that is not x86, the prompt says that there are no measurements and
leaves the timings out.

In a [disassembly](#compiled-files) the lines keep their addresses, and calls and branches are looked up
by address, so functions with the same name are told apart. The prompt says that there is no source line
information, and which addresses of an object file are placeholders for the linker.

A prompt over
150,000 bytes gets shorter definitions; if it is still over the limit, nothing is sent. The largest
function of a small Rust program, 1,018 instructions, comes to about 140,000 bytes.

### What leaves your machine

`:Uops ai` sends the prompt to the configured command; with the default, `claude`, it goes to
Anthropic. The prompt holds what the table above lists, including the selected assembly, the source
lines it maps to, the paths of the source files and the name of your CPU.

Source text is read only from files in the project: the nearest directory with a `Cargo.toml` or
`.git` above the assembly file, or above the source file when `:Uops asm` built it. For other files,
such as the standard library, only the path and line number are sent, and so for hidden files and
directories such as `.env`. A relative path in the assembly means the directory of the assembly file.
A home directory with a `.git` does not count as a project.

Claude Code adds its own part to the request. With the default command, version 2.1.354 on Linux
added:

- its own system prompt, version number and the name of the model
- the e-mail address and ID of your Claude account, an ID for this device and one for the session
- the platform, the operating system version, your shell and today's date
- the path of the directory the command runs in, which contains your login name, and whether that
  is in a Git repository

It added no files, no Git status or user name, no `CLAUDE.md` and no tools. The plugin sees to that by
running the command in an empty directory, `stdpath("cache")/uops-ai`, and with these environment
variables:

| Variable | Without it |
|----------|------------|
| `CLAUDE_CODE_DISABLE_ATTACHMENTS=1` | Claude Code replaces `@path` in a prompt with the contents of that file or directory. Assembly is full of `@`, and a comment can name any file you can read. |
| `CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1` | It sends the Git user name, branch, status and recent commits if your home directory is a repository. |

Another version may differ.

### Commands

The command runs directly, without a shell, in the empty directory `stdpath("cache")/uops-ai`. It
ends with the reply window or with Neovim, unless Neovim itself is killed with `SIGKILL`. The prompt goes to its
standard input:

```lua
ai_command = { "some-tool", "--flag" }
```

If a word contains `{prompt}`, the prompt is put there instead. Linux limits the length of one
argument, so the limit is then 100,000 bytes:

```lua
ai_command = { "some-tool", "--ask", "{prompt}" }
```

`ai_command = false` copies the prompt to the clipboard, to paste it anywhere.

Assembly from someone else can contain text that is meant for the model, in a comment or a string.
Use a command that can only answer, without file or shell tools. These two do that:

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
`--safe-mode` and `--setting-sources user` keep a cloned project's own Claude settings from running
hooks or sending the request elsewhere.

Any tool may treat something in the prompt as its own syntax, as Claude Code does with `@path`, so
check that before you use another one. `pi` 1.5.0 sent `@path` in the prompt as plain text, on
standard input and with `{prompt}`. Only an argument that starts with `@` is a file to it, so with
`{prompt}` do not begin your instruction with one. It also sends the path of the directory it runs in.

Both commands print the reply in one piece when it is
complete, so the window says that it is waiting until then.

Ollama reads standard input as well: `ai_command = { "ollama", "run", "MODEL" }`. This one has not
been tried.

## Labels

`:Uops definition` goes to the definition of the label named on the current line: the start of
the function for a `call`, the block for a jump, the data for a `lea`. The cursor can be anywhere
on the line; with several labels on one line the one under the cursor wins. It works on mangled,
demangled and local (`.LBB0_3`) names, and on the addresses in a disassembly. A name that is not defined in the file, such as a function
in another crate, is handed to the language server's `textDocument/definition`.

## Inline timings

`:Uops inline` writes latency/throughput after each instruction, in cycles:

```
	imulq	%rsi, %rcx                          P 3/1.00  E 5/0.50
	leaq	(%rcx,%rcx,2), %r13                 P 2/0.33  E 1/1.00
	jbe	.LBB11_21                           P -/0.50  E -/0.50
```

`P` and `E` are the performance and efficiency cores of a hybrid CPU; other CPUs show one pair.
Only the lines on screen are resolved. The text uses the `UopsInline` highlight group, linked to
`Comment`.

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

Instructions the compiler generated without a source line (line 0 in the debug info) show none.

## Demangled output and asm-lsp errors

If a file of compiler output is full of language-server errors, the cause is asm-lsp's
diagnostics, not the syntax. asm-lsp assembles the buffer to produce them, and demangled output
cannot be assembled: names such as `std::rt::lang_start::<()>` are not valid symbols, so nearly
every line that mentions one is reported. You are reading the file, not writing it, so turn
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
| throughput | Reciprocal throughput: average cycles per instruction when many independent copies run back to back. Lower is faster. |
| uops | Micro-ops, shown as fused/unfused where uops.info reports both. |
| ports | Execution ports. `1*p015+1*p23` is one micro-op on port 0, 1 or 5 and one on port 2 or 3. |

A `-` means uops.info has no measurement for that form on that microarchitecture.

## SSH sessions

Detection reads the CPU of the machine Neovim runs on. Over SSH that is the remote host, not the
computer in front of you, so the detected numbers only describe your own machine in a local,
non-SSH session. The hover says so when it sees an SSH session. Set `uarch` to pin the
microarchitecture you care about.

## Limits

- Timings are for x86 and x86-64 only, because that is what uops.info measures. A disassembly names
  its CPU, and any other gets none. In an AArch64 file
  the source lines, the label jumps and the language server's part of the hover work; the hover
  says there are no measurements and no inline timings are drawn.
- A file counts as AArch64 when its first 2,000 lines hold an AArch64 disassembly header, an
  `.arch armv8` or `armv9` directive, or the `// %bb.` comments clang writes for AArch64. Otherwise
  lines with AArch64 registers are weighed against lines with x86 registers or x86 instructions
  such as `call`, and one line is enough when nothing speaks for x86. A snippet with neither, such
  as a lone `ret`, is taken for x86.
- Not recognised as AArch64: Go assembly, upper-case register names, and hand-written files that
  hide the registers behind macros (`#define z x0`). RISC-V files, whose registers are also named
  `x0`-`x31`, can be taken for AArch64. 32-bit ARM is not supported.
- asm-lsp describes the instruction set named in its config. For AArch64 definitions set
  `instruction_set = "arm64"` in a `.asm-lsp.toml` in the project; with `"x86-64"` it explains the
  x86 instruction of the same name.
- A CPU that uops.info has not measured is mapped to the closest measured core where one exists,
  for example Raptor Lake to Alder Lake. Unknown CPUs need `uarch`.
- x87, gather and APX instructions are not supported.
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
