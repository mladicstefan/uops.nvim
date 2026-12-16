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
uses Intel names, so AT&T spellings are translated: `movl` is `MOV` with 32-bit operands,
`movzbl` is `MOVZX`, `jne` is `JNZ`, `cltq` is `CDQE`.

Made for reading compiler output such as `rustc --emit asm`, `gcc -S` and `clang -S`, including
output with demangled symbol names.

## What it does

- Detects the CPU when the first assembly buffer opens and maps it to the matching uops.info
  microarchitecture: Intel Conroe to Arrow Lake, AMD Zen+ to Zen 5. Hybrid Intel CPUs get one
  row for the performance cores and one for the efficiency cores.
- Resolves the line under the cursor to the exact uops.info instruction form, from the mnemonic
  and the operand types. Both AT&T and Intel syntax work.
- Fetches data on demand: the instruction list and the table for your microarchitecture only,
  about 1 MB in total, kept in `stdpath("cache")/uops`. The 140 MB XML dump is never downloaded.
- Keeps the normal hover: the `textDocument/hover` answer of any attached language server, for
  example [asm-lsp](https://github.com/bergercookie/asm-lsp), is shown below the timings. Lines
  that are not instructions get the plain language-server hover.

## Requirements

- Neovim 0.12 or newer
- `curl`
- Linux on x86 for CPU detection; elsewhere set `uarch`

## Install

```lua
vim.pack.add({ "https://github.com/mladicstefan/uops.nvim" })
require("uops").setup()
```

With lazy.nvim:

```lua
{ "mladicstefan/uops.nvim", ft = { "asm", "nasm" }, opts = {} }
```

## Configuration

These are the defaults.

```lua
require("uops").setup({
	keymap = "K",
	filetypes = { "asm", "nasm" },
	uarch = nil,
})
```

| Option | Meaning |
|--------|---------|
| `keymap` | Normal-mode key mapped to `require("uops").hover()` in assembly buffers, replacing `vim.lsp.buf.hover()` there. `false` maps nothing. |
| `filetypes` | Filetypes that get the mapping. |
| `uarch` | A uops.info microarchitecture such as `"ZEN4"`, or a list such as `{ "ADL-P", "ADL-E" }`. Overrides detection. |

Microarchitecture names are the ones uops.info uses: `CON WOL NHM WSM SNB IVB HSW BDW SKL SKX KBL
CFL CNL CLX ICL TGL RKL ADL-P ADL-E EMR MTL-P MTL-E ARL-P ARL-E BNL AMT GLM GLP TRM ZEN+ ZEN2 ZEN3
ZEN4 ZEN5`.

## Commands

| Command | Action |
|---------|--------|
| `:Uops` | Show the hover for the current line. |
| `:Uops refresh` | Delete the cache so the next lookup fetches fresh data. |
| `:checkhealth uops` | Show the detected CPU, the chosen microarchitectures and the cache. |

`require("uops").hover()` is the function to map yourself if you set `keymap = false`.

## With asm-lsp

asm-lsp assembles the buffer to produce diagnostics. Compiler output read for study, above all
demangled output where names such as `std::rt::lang_start::<()>` are not valid symbols, then fills
with errors. Turn diagnostics off in `~/.config/asm-lsp/.asm-lsp.toml`:

```toml
[default_config]
assembler = "gas"
instruction_set = "x86-64"

[default_config.opts]
diagnostics = false
default_diagnostics = false
```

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

- x86 and x86-64 only, because that is what uops.info measures.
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
