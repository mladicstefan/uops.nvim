vim.opt.rtp:prepend(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))

local arm = require("uops.arm")
local asm = require("uops.asm")
local build = require("uops.build")
local cpu = require("uops.cpu")
local data = require("uops.data")
local demangle = require("uops.demangle")
local forms = require("uops.forms")
local labels = require("uops.labels")
local source = require("uops.source")
local tree = require("uops.tree")

local lines = {
	["\tmovq\t%rdi, %rax"] = "MOV_89 (R64, R64)",
	["\taddq\t$8, %rsp"] = "ADD (R64, I8)",
	["\taddl\t$100000, %ecx"] = "ADD (R32, I32)",
	["\taddl\t$100000, %eax"] = "ADD (EAX, I32)",
	["\tandl\t$8, %eax"] = "AND (R32, I8)",
	["\trep\t\tbsf\teax, r12d"] = "TZCNT (R32, R32)",
	["\trepz retq"] = "RET_NEAR",
	["\tmovl\t(%rdi), %eax"] = "MOV (R32, M32)",
	["\tmovq\t%rax, 8(%rsp)"] = "MOV (M64, R64)",
	["\tmovl\t$1, %eax"] = "MOV (R32, I32)",
	["\tmovabsq\t$-6148914691236517205, %rcx"] = "MOV (R64, I64)",
	["\tleaq\t(%rdi,%rsi,4), %rax"] = "LEA_B_IS (R64)",
	["\tleaq\t.L__unnamed_1(%rip), %rdi"] = "LEA_R_D32 (R64)",
	["\tleal\t1(%rdi), %eax"] = "LEA_B_D8 (R32)",
	["\tleaq\t(,%rax,8), %rcx"] = "LEA_IS_D32 (R64)",
	["\tjne\t.LBB0_2"] = "JNZ (Rel32)",
	["\tjmp\t.LBB0_1"] = "JMP (Rel32)",
	["\tcallq\t*_ZN4core3fmt9Formatter9write_str17h0a1b2c3d4e5f6a7bE@GOTPCREL(%rip)"] = "CALL_NEAR (M64)",
	["\tcallq\t_ZN3std2io5stdio6_print17h0a1b2c3d4e5f6a7bE@PLT"] = "CALL_NEAR (Rel32)",
	["\tjmpq\t*%rax"] = "JMP (R64)",
	["\tretq"] = "RET_NEAR",
	["\tmovzbl\t%dil, %eax"] = "MOVZX (R32, R8l)",
	["\tmovzbl\t(%rdi), %eax"] = "MOVZX (R32, M8)",
	["\tmovslq\t%edi, %rax"] = "MOVSXD (R64, R32)",
	["\tcqto"] = "CQO",
	["\tidivq\t%rsi"] = "IDIV (R64)",
	["\timulq\t%rsi, %rax"] = "IMUL (R64, R64)",
	["\tshrq\t%rax"] = "SHR (R64, 1)",
	["\tshlq\t$3, %rax"] = "SHL (R64, I8)",
	["\tshlq\t%cl, %rax"] = "SHL (R64, CL)",
	["\txorl\t%eax, %eax"] = "XOR_31 (R32, R32)",
	["\ttestq\t%rax, %rax"] = "TEST (R64, R64)",
	["\tcmpb\t$0, 16(%rdi)"] = "CMP (M8, I8)",
	["\tcmovgeq\t%rsi, %rax"] = "CMOVNL (R64, R64)",
	["\tsete\t%al"] = "SETZ (R8l)",
	["\tpushq\t%rbp"] = "PUSH (R64)",
	["\tlock\t\tincq\t(%rdi)"] = "INC_LOCK (M64)",
	["\trep;movsq\t(%rsi), %es:(%rdi)"] = "MOVSQ_REPE",
	["\tud2"] = "UD2",
	["\tmovsd\t(%rax), %xmm0"] = "MOVSD_XMM (XMM, M64)",
	["\tmovq\t%xmm0, %rax"] = "MOVQ (R64, XMM)",
	["\tcvtsi2sdq\t%rdi, %xmm0"] = "CVTSI2SD (XMM, R64)",
	["\tpshufd\t$238, %xmm0, %xmm1"] = "PSHUFD (XMM, XMM, I8)",
	["\tvpaddd\t%ymm1, %ymm0, %ymm0"] = "VPADDD (YMM, YMM, YMM)",
	["\tvmovdqu\t(%rdi), %ymm0"] = "VMOVDQU (YMM, M256)",
	["\tvpaddd\t%zmm1, %zmm2, %zmm0 {%k1} {z}"] = "VPADDD_Z (ZMM, K, ZMM, ZMM)",
	["\tvpaddd\t(%rdi){1to16}, %zmm2, %zmm0"] = "VPADDD (ZMM, ZMM, M32_1to16)",
	["main:\tnop"] = "NOP",
	["\tmovl\t$1, %eax # one"] = "MOV (R32, I32)",
	["\tcmpunordsd\t%xmm3, %xmm1"] = "CMPSD_XMM (XMM, XMM, I8)",
	["\tvcmpltpd\t%ymm1, %ymm0, %ymm2"] = "VCMPPD (YMM, YMM, YMM, I8)",
	["\tcallq\tstd::sys::backtrace::__rust_begin_short_backtrace::<fn(), ()>"] = "CALL_NEAR (Rel32)",
	["\tcallq\tcore::ptr::drop_in_place::<(alloc::string::String, usize)>@PLT"] = "CALL_NEAR (Rel32)",
	["\tcallq\tstd::rt::lang_start::<()>::{closure#0}"] = "CALL_NEAR (Rel32)",
	["\tjmpq\t*<str as core::fmt::Display>::fmt@GOTPCREL(%rip)"] = "JMP (M64)",
	["\tleaq\t<(u8, u16) as core::fmt::Debug>::fmt(%rip), %rax"] = "LEA_R_D32 (R64)",
	["\tmovq\t<[u8; 4] as core::fmt::Debug>::fmt@GOTPCREL(%rip), %rax"] = "MOV (R64, M64)",
	["\tmovq\t<fn(u8, u8) -> u8 as core::fmt::Debug>::fmt@GOTPCREL(%rip), %rax"] = "MOV (R64, M64)",
	["\tcall\tcore::ptr::drop_in_place::<[u8; 4]>"] = "CALL_NEAR (Rel32)",
	["\tcall\tqword ptr [rip + <(u8, u16) as core::fmt::Debug>::fmt@GOTPCREL]"] = "CALL_NEAR (M64)",
	["\tlea\trax, [rip + <(u8, u16) as core::fmt::Debug>::fmt]"] = "LEA_R_D32 (R64)",
	["\tcallq\tcore[ca6b92032f8209e6]::ptr::replace::precondition_check"] = "CALL_NEAR (Rel32)",
	["\tcall\tcore[ca6b92032f8209e6]::ptr::drop_in_place::<alloc[da121800ca3a425d]::vec::Vec<u64>>"] = "CALL_NEAR (Rel32)",
	["\tleaq\tdemo::split::<'(', -5>(%rip), %rax"] = "LEA_R_D32 (R64)",
	["\tleaq\tdemo::split::<'>', 1>(%rip), %rax"] = "LEA_R_D32 (R64)",
	["std[228bdc9d2b636708]::rt::lang_start::<()>:"] = false,
	["\tlea\trax, [rip + demo::split::<'%', 'F'>]"] = "LEA_R_D32 (R64)",
	["std::rt::lang_start::<()>:"] = false,
	["<str as core::fmt::Display>::fmt:"] = false,
	["\tmov\trax, qword ptr [rdi + 8]"] = "MOV (R64, M64)",
	["\tlea\trax, [rdi + 4*rsi + 16]"] = "LEA_B_IS_D8 (R64)",
	["\tlea\trdi, [rip + .L__unnamed_1]"] = "LEA_R_D32 (R64)",
	["\tadd\tdword ptr [rsp + 12], 1"] = "ADD (M32, I8)",
	["\tvfmadd231pd\tymm0, ymm1, ymmword ptr [rax]"] = "VFMADD231PD (YMM, YMM, M256)",
	["\tcall\tqword ptr [rip + _ZN4core3fmt5write17h$u7b$0a1b$u7d$E@GOTPCREL]"] = "CALL_NEAR (M64)",
	["\tmovzx\teax, byte ptr [rdi]"] = "MOVZX (R32, M8)",
	["\tje\t.LBB0_4"] = "JZ (Rel32)",
	["\tret"] = "RET_NEAR",
	["\tsar\trax"] = "SAR (R64, 1)",
	["\tMOV\tRAX, QWORD PTR [RDI]"] = "MOV (R64, M64)",
	["\t.cfi_def_cfa_offset 16"] = false,
	[".LBB0_3:"] = false,
	["\t.p2align\t4"] = false,
	["# comment"] = false,
	[""] = false,
}

local cpus = {
	[{ "GenuineIntel", 6, 170, 4 }] = "MTL-P MTL-E",
	[{ "GenuineIntel", 6, 151, 2 }] = "ADL-P ADL-E",
	[{ "GenuineIntel", 6, 198, 2 }] = "ARL-P ARL-E",
	[{ "GenuineIntel", 6, 85, 4 }] = "SKX",
	[{ "GenuineIntel", 6, 85, 7 }] = "CLX",
	[{ "GenuineIntel", 6, 158, 9 }] = "KBL",
	[{ "GenuineIntel", 6, 158, 10 }] = "CFL",
	[{ "GenuineIntel", 6, 94, 3 }] = "SKL",
	[{ "AuthenticAMD", 23, 8, 2 }] = "ZEN+",
	[{ "AuthenticAMD", 23, 113, 0 }] = "ZEN2",
	[{ "AuthenticAMD", 25, 33, 0 }] = "ZEN3",
	[{ "AuthenticAMD", 25, 97, 2 }] = "ZEN4",
	[{ "AuthenticAMD", 25, 116, 1 }] = "ZEN4",
	[{ "AuthenticAMD", 26, 68, 0 }] = "ZEN5",
	[{ "GenuineIntel", 6, 1, 0 }] = "",
	[{ "ARM", 8, 1, 0 }] = "",
}

local failed, total, skipped = 0, 0, 0
local function check(label, got, want)
	total = total + 1
	if got ~= want then
		failed = failed + 1
		print(("FAIL %s\n  want %s\n  got  %s"):format(vim.inspect(label), want, got))
	end
end

local function skip(label)
	skipped = skipped + 1
	print("SKIP " .. label)
end

for id, want in pairs(cpus) do
	check(id, table.concat(cpu.resolve(unpack(id)) or {}, " "), want)
end

-- /proc/cpuinfo as an ARM64 kernel prints it: no vendor_id, family or model.
local open = io.open
io.open = function()
	local file = assert(io.tmpfile())
	file:write("processor\t: 0\nmodel name\t: ARMv8 Processor rev 0 (v8l)\nCPU implementer\t: 0x41\n")
	file:seek("set")
	return file
end
local host = cpu.detect()
io.open = open
check(
	"ARM host has no x86 id",
	vim.inspect({ host.id, host.archs, host.name }),
	vim.inspect({ nil, nil, "ARMv8 Processor rev 0 (v8l)" })
)

local index
data.get("instructions.csv", forms.index, function(value, err)
	index = value or error(err)
end)
vim.wait(60000, function()
	return index ~= nil
end)

for line, want in pairs(lines) do
	local insn = asm.parse(line)
	local hit = insn and forms.match(index, insn, function()
		return true
	end)
	check(line, hit and hit.form or false, want)
end

local notes = {
	["\tandl\t$8, %ecx"] = "`andl` is `and` with the AT&T size suffix `l`: 32-bit operands.",
	["\tcmovneq\t%rax, %rcx"] = "`cmovneq` is `cmovne` with the AT&T size suffix `q`: 64-bit operands. "
		.. "`cmovne` is another name for `cmovnz`.",
	["\tjne\t.LBB0_2"] = "`jne` is another name for `jnz`.",
	["\tmovzbl\t%dil, %eax"] = "`movzbl` is `movzx` from 8-bit to 32-bit in AT&T spelling.",
	["\tcltq"] = "`cltq` is another name for `cdqe`.",
	["\tcmpunordsd\t%xmm3, %xmm1"] = "`cmpunordsd` is `cmpsd` with the comparison predicate as an immediate.",
	["\tmovq\t%xmm0, %rax"] = false,
	["\tmov\trax, qword ptr [rdi + 8]"] = false,
	["\tvpaddd\t%ymm1, %ymm0, %ymm0"] = false,
}
for line, want in pairs(notes) do
	local _, note = forms.match(index, asm.parse(line), function()
		return true
	end)
	check("note " .. line, note or false, want)
end

local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
	"f:",
	'\t.file\t1 "/src/app" "main.rs"',
	"\t.loc\t1 10 5",
	"\t.cfi_startproc",
	"\tpushq\t%rbp",
	'\t.file\t2 "/abs/lib.rs"',
	"\t.loc\t2 7 3 prologue_end",
	"\tmovq\t%rdi, %rax",
	"\t.loc\t1 0 0",
	"\tretq",
	"\t.cfi_endproc",
	"g:",
	"\tretq",
})
for row, want in pairs({ [5] = "/src/app/main.rs:10:5", [8] = "/abs/lib.rs:7:3", [10] = false, [13] = false }) do
	local at = source.locate(buf, row)
	check("source row " .. row, at and ("%s:%d:%d"):format(at.path, at.lnum, at.col) or false, want)
end

local code = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(code, 0, -1, false, {
	"main::hash_fast:",
	"\tretq",
	"<str as core::fmt::Display>::fmt:",
	"\tjmp\t.LBB0_10",
	".LBB0_1:",
	"\tcallq\tmain::hash_fast",
	".LBB0_10:                               # %bb.10",
	"\tcallq\t*<str as core::fmt::Display>::fmt@GOTPCREL(%rip)",
	"\tleaq\tmain::hash_fast(%rip), %rax",
	"\tcallq\tmain::hash_fast_extra",
	"\tmovq\t%rax, %rcx",
	"_ZN4main4main17h0a1b2c3d4e5f6a7bE:",
	"\tjmp\t_ZN4main4main17h0a1b2c3d4e5f6a7bE",
})
for row, want in pairs({ [4] = 7, [6] = 1, [8] = 3, [9] = 1, [10] = false, [11] = false, [13] = 12, [1] = false }) do
	check("label row " .. row, labels.target(code, row, 1) or false, want)
end

-- Demangled `rustc` output, shortened: `dep::apply::<dep::mix>` is in another crate, and `usize`, `closure` and `core`
-- are `#[no_mangle]` functions.
local inner = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(inner, 0, -1, false, {
	"dep::mix:",
	"\tcallq\t*dep::apply::<dep::mix>@GOTPCREL(%rip)",
	"\tcallq\tdep::mix",
	"mods::main::{closure#0}:",
	"\tcallq\tmods::engine::apply::<mods::main::{closure#0}>",
	"mods::engine::apply::<mods::twice>:",
	"mods::twice:",
	"\tcallq\tmods::engine::apply::<mods::twice>",
	"usize:",
	"\tmovq\t<usize as core::fmt::Display>::fmt@GOTPCREL(%rip), %rcx",
	"\tcallq\tcore::fmt::num::imp::<impl core::fmt::Display for usize>::fmt::h4fc94a72f199f709@PLT",
	"closure:",
	"\tcallq\tmods::other::{closure#1}",
	"\tcallq\tmods::main::{closure#0}",
	"core:",
	"\tcallq\tcore[ca6b92032f8209e6]::fmt::write",
	"core::ops::function::FnOnce::call_once:",
	"\tcallq\tcore::ops::function::FnOnce::call_once{{vtable.shim}}",
	"\tcallq\tcore::ops::function::FnOnce::call_once<usize>",
	"<fn(u8) -> u8 as mods::Go>::go:",
	"\tleaq\tmods::split::<'<'>(%rip), %rax",
	"\tcallq\t<fn(u8) -> u8 as mods::Go>::go",
	"\tmovq\t$mods::split::<'<'>, usize(%rip)",
	"\tcallq\tmods::run::<fn(u8) -> u8, usize>",
})
for row, want in pairs({
	[2] = false,
	[3] = 1,
	[5] = false,
	[6] = false,
	[8] = 6,
	[10] = false,
	[11] = false,
	[13] = false,
	[14] = 4,
	[16] = false,
	[18] = false,
	[19] = false,
	[21] = false,
	[22] = 20,
	[23] = 9,
	[24] = false,
}) do
	check("label inside a name, row " .. row, labels.target(inner, row, 1) or false, want)
end
check("label inside a name, under the cursor", labels.target(inner, 8, 38), 6)

do
	local fixtures = {
		llvm = {
			text = {
				'\t.file\t"t.c"',
				'\t.section\t.rodata.cst16,"aM",@progbits,16',
				".LCPI0_0:",
				"\t.zero\t16,128",
				'\t.section\t.text._ZN4main1f17h0a1b2c3d4e5f6a7bE,"ax",@progbits',
				"_ZN4main1f17h0a1b2c3d4e5f6a7bE:         # @f",
				".Lfunc_begin0:",
				"\t.cfi_startproc",
				"# %bb.0:",
				"\tpushq\t%rbp",
				".Ltmp12:",
				"\tjne\t.LBB0_3",
				"# %bb.1:",
				"\tnop",
				".LBB0_3:",
				"\tretq",
				".Lfunc_end0:",
				'\t.section\t.gcc_except_table,"a",@progbits',
				"GCC_except_table0:",
				"\t.byte\t255",
				"\t.text",
				"_RNvCshc65oa5DHTx_1t4main:",
				"\tcallq\t_ZN4main1f17h0a1b2c3d4e5f6a7bE",
				"\tretq",
				"\t.type\tstr.0,@object",
				"str.0:",
				'\t.ascii\t"hi"',
				'\t.section\t.debug_info,"",@progbits',
				".L__unnamed_1:",
				"\t.long\t1",
			},
			folds = {
				"2-5 data and debug  4 lines",
				"6-17 _ZN4main1f17h0a1b2c3d4e5f6a7bE  4 insns",
				"18-21 data and debug  4 lines",
				"22-25 _RNvCshc65oa5DHTx_1t4main  2 insns",
				"26-30 data and debug  5 lines",
			},
		},
		-- GCC writes the jump table `.L4` between two halves of `sw`, and inline asm brings its own numeric labels.
		gcc = {
			text = {
				"\t.text",
				"sw:",
				".LFB0:",
				"\tjmp\t*.L4(,%rdi,8)",
				"\t.section\t.rodata",
				".L4:",
				"\t.quad\t.L3",
				"\t.text",
				".L3:",
				".LVL3:",
				"#APP",
				"1:",
				"\tdec\t%eax",
				"\tjnz\t1b",
				"#NO_APP",
				"\tret",
				".LFE0:",
				"\t.section\t.rodata.str1.1",
				".LC0:",
				'\t.string\t"hi"',
				'\t.section\t.text.startup,"ax",@progbits',
				"main:",
				"    ret",
				"\t.data",
				"counter:",
				"\t.long\t5",
			},
			folds = {
				"2-17 sw  4 insns",
				"18-21 data and debug  4 lines",
				"22-24 main  1 insn",
				"25-26 data and debug  2 lines",
			},
		},
		demangled = {
			text = {
				"std::rt::lang_start::<()>:",
				"\tjmp\t<str as core::fmt::Display>::fmt",
				"<str as core::fmt::Display>::fmt:",
				"\tje\t.LBB1_1",
				"\tnop",
				".LBB1_1:",
				"\tretq",
			},
			folds = { "1-2 std::rt::lang_start::<()>  1 insn", "3-7 <str as core::fmt::Display>::fmt  3 insns" },
		},
		nasm = {
			filetype = "nasm",
			text = {
				"; helper that adds:",
				"section .data",
				"arr:",
				"\tdd 1, 2, 3",
				"\tTIMES 4 db 0",
				"section .bss",
				"buf:",
				"\tresb 64",
				"    section .text",
				"    global _start",
				"_start:",
				"\tmov eax, 1",
				".loop:",
				"\tdec eax",
				"; note:",
				"\tjnz .loop",
			},
			folds = { "2-10 data and debug  9 lines", "11-16 _start  3 insns" },
		},
		arm = {
			text = { "add:", "// %bb.0:", "\tadd\tw0, w1, w0", "\tret" },
			folds = { "1-4 add  2 insns" },
		},
		data = {
			text = { '\t.file\t"d.c"', "\t.data", "table:", "\t.long\t1", "\t.long\t2" },
			folds = { "3-5 data and debug  3 lines" },
		},
	}
	local win = vim.api.nvim_get_current_win()
	local function show(text)
		local shown = vim.api.nvim_create_buf(true, true)
		vim.api.nvim_buf_set_lines(shown, 0, -1, false, text)
		vim.api.nvim_win_set_buf(win, shown)
		return shown
	end
	local function folds()
		local out, row = {}, 1
		while row <= vim.fn.line("$") do
			local last = vim.fn.foldclosedend(row)
			if last > 0 then
				out[#out + 1] = ("%d-%d %s"):format(row, last, vim.fn.foldtextresult(row))
			end
			row = math.max(row, last) + 1
		end
		return table.concat(out, "\n")
	end
	for name, fixture in pairs(fixtures) do
		local shown = show(fixture.text)
		vim.bo[shown].filetype = fixture.filetype or ""
		tree.apply(win)
		check("folds " .. name, folds(), table.concat(fixture.folds, "\n"))
		local functions = {}
		for _, fn in ipairs(tree.functions(shown)) do
			functions[#functions + 1] = ("%d-%d %s  %d insn%s"):format(
				fn.first,
				fn.last,
				fn.name,
				fn.count,
				fn.count == 1 and "" or "s"
			)
		end
		local named = vim.tbl_filter(function(line)
			return not line:find("data and debug", 1, true)
		end, fixture.folds)
		check("functions " .. name, table.concat(functions, "\n"), table.concat(named, "\n"))
	end

	local long = ("core::ptr::drop_in_place::<%s>"):format(("é"):rep(200))
	show({ long .. ":", "\tret" })
	tree.apply(win)
	vim.wo[win][0].number = true
	for _, width in ipairs({ 70, 41 }) do
		vim.cmd("botright vsplit | vertical resize " .. width)
		local cut = vim.fn.foldtextresult(1)
		check(
			"long name at " .. width,
			vim.fn.strdisplaywidth(cut),
			width - vim.fn.getwininfo(vim.fn.win_getid())[1].textoff
		)
		check("long name keeps its ends", cut:find("^core::ptr.*….*é>  1 insn$") ~= nil, true)
		vim.cmd.close()
	end

	local listing = show(fixtures.llvm.text)
	check("function at a row", tree.at(listing, 12).name, "_ZN4main1f17h0a1b2c3d4e5f6a7bE")
	check("no function at a data row", tree.at(listing, 19), nil)
	tree.apply(win)
	check("jump to a function", labels.jump(listing, 23, 1) and vim.fn.foldclosed(6), -1)
	vim.cmd("normal! zM")
	check("jump to a branch target", labels.jump(listing, 12, 1) and vim.fn.foldclosed(15), -1)
	vim.cmd("26foldopen")
	local kept = "2-5 data and debug  4 lines\n18-21 data and debug  4 lines\n22-25 _RNvCshc65oa5DHTx_1t4main  2 insns"
	local other = show({ "fn main() {", "}" })
	check("other buffer's foldtext", vim.wo.foldtext, "foldtext()")
	check("other buffer has no folds", vim.fn.foldlevel(1), 0)
	vim.api.nvim_win_set_buf(win, listing)
	tree.apply(win)
	check("open folds after another buffer", folds(), kept)
	vim.cmd.split()
	tree.apply(0)
	check("open folds in a split", folds(), kept)
	vim.cmd.close()
	vim.api.nvim_buf_set_lines(listing, 22, 22, false, { "\tnop" })
	tree.apply(win)
	check("open folds after an edit", folds(), (kept:gsub("22%-25(.*)2 insns", "22-26%13 insns")))
	vim.cmd("setlocal nofoldenable")
	vim.api.nvim_buf_set_lines(listing, 22, 23, false, {})
	tree.apply(win)
	check("folding stays off after an edit", vim.wo.foldenable, false)
	vim.cmd("setlocal foldenable")
	check("open folds after an edit with folding off", folds(), kept)

	-- A replacement of the whole text, with a different number of lines, keeps open what was open by name.
	local function fn(name, size)
		local text = { name .. ":" }
		for i = 1, size do
			text[i + 1] = "\tnop"
		end
		return text
	end
	local function program(...)
		return vim.iter({ ... }):flatten():totable()
	end
	local built = show(program(fn("sw", 9), fn("cold", 5), fn("rd", 5), fn("fl", 5), fn("rd", 5)))
	tree.apply(win)
	vim.cmd("23foldopen")
	tree.apply(win)
	for size, want in pairs({
		[40] = "1-41 sw  40 insns\n42-47 cold  5 insns\n48-53 rd  5 insns\n60-65 rd  5 insns",
		[2] = "1-3 sw  2 insns\n4-9 cold  5 insns\n10-15 rd  5 insns\n22-27 rd  5 insns",
	}) do
		vim.api.nvim_buf_set_lines(
			built,
			0,
			-1,
			false,
			program(fn("sw", size), fn("cold", 5), fn("rd", 5), fn("fl", 5), fn("rd", 5))
		)
		tree.apply(win)
		check("open by name, sw with " .. size, folds(), want)
	end
	vim.cmd("normal! zR")
	vim.cmd("22foldclose")
	vim.api.nvim_buf_set_lines(built, 1, 2, false, {})
	tree.apply(win)
	check("functions with one name are told apart", folds(), "21-26 rd  5 insns")

	local tall = {}
	for i = 1, 40 do
		vim.list_extend(tall, fn("f" .. i, 9))
	end
	local views = show(tall)
	tree.apply(win)
	vim.cmd("30split")
	local below = vim.api.nvim_get_current_win()
	for _, at in ipairs({ win, below }) do
		vim.api.nvim_win_call(at, function()
			vim.cmd("191foldopen")
			vim.fn.cursor(195, 1)
			vim.cmd("redraw | normal! 3\5")
			vim.cmd.redraw()
		end)
	end
	local function view(at)
		return vim.api.nvim_win_call(at, function()
			local now = vim.fn.winsaveview()
			return now.topline .. " " .. now.lnum
		end)
	end
	local before = { view(win), view(below) }
	vim.api.nvim_buf_set_lines(views, 195, 196, false, { "\tret" })
	tree.apply(win)
	tree.apply(below)
	check("view after a rebuild", view(win), before[1])
	check("view of a second window after a rebuild", view(below), before[2])
	vim.api.nvim_win_close(below, true)

	-- A view with local options restores the folds and 'foldtext' that another process left.
	vim.cmd("normal! zE")
	vim.cmd("5,14fold")
	vim.wo[win][0].foldtext = vim.wo.foldtext:gsub("%(%d+", "(1")
	tree.apply(win)
	check("folds of another process", vim.fn.foldclosedend(1) .. " " .. vim.fn.foldclosed(12), "10 11")

	vim.cmd("1foldopen")
	vim.wo[win][0].foldtext = "'mine'"
	vim.api.nvim_buf_set_lines(views, 1, 2, false, {})
	tree.apply(win)
	check("the user's own foldtext", vim.wo.foldtext .. vim.fn.foldclosed(1), "'mine'-1")

	show(fixtures.demangled.text)
	tree.apply(win)
	vim.wo[win][0].foldmethod = "indent"
	vim.api.nvim_buf_set_lines(0, 1, 1, false, { "\tnop" })
	tree.apply(win)
	check("the user's own foldmethod", vim.wo.foldmethod, "indent")
	show(fixtures.demangled.text)
	vim.wo[win][0].diff = true
	vim.wo[win][0].foldmethod = "diff"
	tree.apply(win)
	check("diff windows", vim.wo.foldmethod .. vim.wo.foldtext, "difffoldtext()")

	-- Without data the plugin loads nothing, so setup() can run here offline.
	data.get = function() end
	local function open(filetype, enabled)
		require("uops").setup({ uarch = "ZEN4", tree = enabled })
		local shown = vim.api.nvim_create_buf(true, true)
		vim.api.nvim_buf_set_lines(shown, 0, -1, false, fixtures.demangled.text)
		vim.bo[shown].filetype = filetype
		vim.api.nvim_win_set_buf(win, shown)
		local early = folds()
		vim.wait(20)
		return early, folds()
	end
	vim.wo[win].foldmethod, vim.wo[win].foldlevel = "indent", 7
	local early, late = open("asm", false)
	check(
		"tree = false",
		early .. late .. vim.wo.foldmethod .. vim.wo.foldlevel .. vim.wo.foldtext,
		"indent7foldtext()"
	)
	early, late = open("asm", true)
	check("folded when first shown", early, table.concat(fixtures.demangled.folds, "\n"))
	check("folded after attach", late, early)
	open("rust", true)
	check("other filetypes", vim.wo.foldmethod .. vim.wo.foldlevel, "indent7")
	other = show(fixtures.demangled.text)
	vim.bo[other].filetype = "asm"
	vim.wait(20)
	check("filetype set after the buffer is shown", folds(), early)
	vim.cmd("normal! zE")
	vim.cmd("2,5fold")
	vim.api.nvim_exec_autocmds("SessionLoadPost", { buffer = other })
	check("folds a session restored", folds(), early)

	-- Edits: nothing scans until they stop, then one scan rebuilds the folds.
	local scans, get_lines = 0, vim.api.nvim_buf_get_lines
	vim.api.nvim_buf_get_lines = function(at, from, to, strict)
		scans = scans + ((from == 0 and to == -1) and 1 or 0)
		return get_lines(at, from, to, strict)
	end
	local function added()
		return folds():find("new  1 insn", 1, true) ~= nil or vim.fn.foldlevel("$") == 1
	end
	vim.fn.cursor(1, 1)
	for _, line in ipairs({ "new:", "\tret" }) do
		vim.fn.append("$", line)
		vim.cmd.redraw()
	end
	check("fold text while the folds are old", folds(), early)
	check("no scan while editing", scans, 0)
	local mode = vim.api.nvim_get_mode
	vim.api.nvim_get_mode = function()
		return { mode = "i" }
	end
	vim.wait(500)
	check("no scan in insert mode", scans, 0)
	vim.api.nvim_get_mode = mode
	vim.wait(2000, added)
	check("a function added by an edit", folds(), early .. "\n8-9 new  1 insn")
	check("one scan for all edits", scans, 1)
	vim.fn.append("$", { "typed:", "\tret" })
	vim.fn.cursor("$", 1)
	vim.cmd.redraw()
	vim.wait(2000, function()
		return vim.fn.foldlevel("$") == 1
	end)
	check("a function typed at the cursor stays open", vim.fn.foldlevel("$") .. vim.fn.foldclosed("$"), "1-1")
	check("the others stay closed", folds(), early .. "\n8-9 new  1 insn")
	vim.api.nvim_buf_get_lines = get_lines
	vim.api.nvim_buf_delete(other, { force = true })
	vim.wait(300)
	check("nothing runs for a deleted buffer", vim.v.errmsg, "")

	-- The later checks count what setup() does for each assembly buffer.
	for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
		vim.api.nvim_buf_delete(info.bufnr, { force = true })
	end
	vim.cmd("set foldmethod& foldlevel&")
end

local function buffer(text)
	local new = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(new, 0, -1, false, vim.split(text, "\n"))
	return new
end

-- Real `rustc -O -g --emit asm --target aarch64-unknown-linux-gnu` output, shortened.
local aarch64 = buffer([[
.Lfunc_begin0:
	.file	1 "/rust/deps/hashbrown-0.16.1" "src/raw/mod.rs"
	.loc	1 999 0
	.cfi_startproc
	sub	sp, sp, #144
	.cfi_def_cfa_offset 144
	stp	x29, x30, [sp, #48]
	add	x29, sp, #48
	.cfi_def_cfa w29, 96
	.loc	1 2794 31 prologue_end
	ldr	x27, [x0, #24]
	adds	x10, x27, #1
	b.hs	.LBB0_42
	ret]])
local dump = buffer([[

arm.o:	file format elf64-littleaarch64

Disassembly of section .text:

0000000000000000 <main>:
       0:      	ret]])
local intel = buffer([[
	push	rbp
	mov	rbp, rsp
	mov	rax, qword ptr [rdi + 8]
	lea	rcx, [rax + 1]
	jae	.LBB0_42
	ret]])
local symbol = buffer([[
	call	x0
	mov	rax, x0
	call	x0
	call	x0
	ret]])
local conditions = buffer([[
	cmp	x0, x1
	cset	w0, cs
	csel	x0, x1, x2, al
	ret]])
-- Real output for one-line functions. The clang store, multiply and load leave out their `// %bb.0:` lines.
local rust_add = buffer([[
	.globl	add
	.p2align	2
	.type	add,@function
add:
	.cfi_startproc
	add	x0, x1, x0
	ret]])
local rust_float = buffer("f:\n\t.cfi_startproc\n\tfmul\td0, d0, d1\n\tret")
local clang_float = buffer([[
	.globl	f                               // -- Begin function f
f:                                      // @f
	.cfi_startproc
// %bb.0:
	fmul	d0, d0, d1
	ret]])
local clang_store = buffer("s:\n\tstr\tw1, [x0]\n\tret")
local clang_multiply = buffer("m:\n\tmov\tw8, #7                          // =0x7\n\tmadd\tw0, w1, w0, w8\n\tret")
local clang_load = buffer("l:\n\tldp\tw8, w9, [x0]\n\tadd\tw0, w9, w8\n\tret")
-- clang, for C with globals named `si` and `dx`; its `// %bb` lines are left out so that the operands decide.
local register_names = buffer([[
g:
	cmp	w1, #1
	b.lt	.LBB0_4
	adrp	x9, dx
	adrp	x10, si
	mov	w8, wzr
	ldr	w12, [x9, :lo12:dx]
	ldr	w10, [x10, :lo12:si]
	ret]])
-- gcc -O2 -S -masm=intel, for functions that tail-call x0, x1 and w2.
local tail_calls = buffer([[
	.intel_syntax noprefix
	.globl	"a"
"a":
	.cfi_startproc
	jmp	"x0"@PLT
"b":
	jmp	"x1"@PLT
"c":
	jmp	"w2"@PLT]])
-- gcc -O2 -S -masm=intel, for `int x0, x1, w2; int f(void) { return x0 + x1 * w2; }`.
local globals = buffer([[
"f":
	mov	eax, DWORD PTR "x1"[rip]
	imul	eax, DWORD PTR "w2"[rip]
	add	eax, DWORD PTR "x0"[rip]
	ret]])
local nasm = buffer([[
section .data
table:	dq x0, x1
	dq x1, x0
other	dq x0, x1
section .text
extern x0, x1
global main
main:
	call x0
	ret]])
for name, case in pairs({
	["rustc integer function"] = { rust_add, true },
	["rustc float function"] = { rust_float, true },
	["clang float function"] = { clang_float, true },
	["clang store"] = { clang_store, true },
	["clang multiply"] = { clang_multiply, true },
	["clang load"] = { clang_load, true },
	["symbols named si and dx"] = { register_names, true },
	["Intel tail calls to x0"] = { tail_calls, false },
	["Intel globals named x0"] = { globals, false },
	["nasm table of x0"] = { nasm, false },
	["x86 disassembly header"] = { buffer("a.o:\tfile format elf64-x86-64\n\n       0:      \tret"), false },
	["Go x86 SSE"] = { buffer("\tPXOR X0, X1\n\tPXOR X1, X2\n\tRET"), false },
	["compiler output"] = { aarch64, true },
	["disassembly header"] = { dump, true },
	[".arch directive"] = { buffer("\t.arch armv8-a\n\tret"), true },
	["condition codes"] = { conditions, true },
	["AT&T"] = { code, false },
	["AT&T with .loc"] = { buf, false },
	["Intel"] = { intel, false },
	["Intel with a symbol x0"] = { symbol, false },
	["one operand"] = { buffer("\tcall\tx0\n\tret"), false },
}) do
	check("arm " .. name, arm.detect(case[1]), case[2])
end

local branches = buffer([[
foo:
.LBB0_3:                                // =>This Inner Loop Header: Depth=1
.LBB0_4:
.LBB0_5:
.L.str:
sym:
ns::f(int):                              // @ns::f(int)
	bl	foo
	b	.LBB0_3
	b.ne	.LBB0_3
	cbz	x0, .LBB0_4
	tbnz	w1, #3, .LBB0_5
	adrp	x0, .L.str
	add	x0, x0, :lo12:.L.str
	ldr	x1, [x0, :got_lo12:sym]
	bl	ns::f(int)
	bl	other:foo
	bl	main::foo]])
for row, want in pairs({
	[8] = 1,
	[9] = 2,
	[10] = 2,
	[11] = 3,
	[12] = 4,
	[13] = 5,
	[14] = 5,
	[15] = 6,
	[16] = 7,
	[17] = false,
	[18] = false,
}) do
	check("aarch64 label row " .. row, labels.target(branches, row, 1) or false, want)
end

local uops = require("uops")
for name, case in pairs({ aarch64 = { aarch64, false }, intel = { intel, true } }) do
	vim.b[case[1]].uops_inline = true
	check("timed " .. name, uops.timed(case[1]), case[2])
end

local shown, warned, fetched, provider = nil, {}, 0, nil
vim.lsp.util.open_floating_preview = function(text)
	shown = table.concat(text, "\n")
end
vim.notify = function(text)
	warned[#warned + 1] = text
end
data.get = function(name, _, cb)
	fetched = fetched + 1
	cb(name == "instructions.csv" and index or {})
end
vim.api.nvim_set_decoration_provider = function(_, callbacks)
	provider = callbacks
end
uops.setup({ uarch = "ZEN4", inline = true })

local function open_file(from)
	vim.cmd.edit(vim.fn.tempname() .. ".s")
	vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.api.nvim_buf_get_lines(from, 0, -1, false))
	vim.bo.modified = false
	vim.bo.filetype = "asm"
	vim.wait(1000, function()
		return vim.b.uops_inline ~= nil
	end)
	return vim.api.nvim_get_current_buf()
end

local arm_file = open_file(aarch64)
check("aarch64 file is attached", vim.b.uops_inline, true)
vim.api.nvim_win_set_cursor(0, { 14, 0 })
uops.hover()
check(
	"aarch64 hover",
	shown,
	"`/rust/deps/hashbrown-0.16.1/src/raw/mod.rs:2794`\n---\nuops.info has no ARM measurements"
)
uops.inline(false)
uops.inline(true)
check("aarch64 inline", table.concat(warned, "\n"), "uops: uops.info has no ARM measurements")
check("aarch64 fetches nothing", fetched, 0)

local x86_file = open_file(intel)
check("x86 file fetches the tables", fetched, 2)
check("x86 file is drawn", provider.on_win(nil, nil, x86_file), true)
check("aarch64 file is not drawn", provider.on_win(nil, nil, arm_file), false)

vim.api.nvim_buf_set_lines(arm_file, 0, -1, false, { "\tmovq\t%rdi, %rax", "\tretq" })
check("arm after an edit to x86", arm.detect(arm_file), false)
vim.api.nvim_buf_set_lines(arm_file, 0, -1, false, { "\tadd\tx0, x1, x0", "\tret" })
check("arm after an edit back", arm.detect(arm_file), true)

-- Two instances of one generic function and a caller, from real `rustc -O` output with legacy names, shortened.
local twice = {
	"\t.type\t_ZN4demo4show17h06733a99d05e6dd9E,@function",
	"_ZN4demo4show17h06733a99d05e6dd9E:",
	"\tretq",
	"\t.size\t_ZN4demo4show17h06733a99d05e6dd9E, .Lfunc_end0-_ZN4demo4show17h06733a99d05e6dd9E",
	"_ZN4demo4show17hc68ffc0ad7d124dbE:",
	"\tretq",
	"_ZN4demo4main17h926b88e422323937E:",
	"\tcallq\t_ZN4demo4show17hc68ffc0ad7d124dbE",
	"\tcallq\t_ZN4demo4show17h06733a99d05e6dd9E",
	"\tretq",
}
if vim.fn.executable("rustfilt") == 0 then
	skip("rustfilt")
else
	local function demangled(old)
		local new
		demangle.lines(old, function(...)
			new = { ... }
		end)
		vim.wait(5000, function()
			return new ~= nil
		end, 1)
		return new[1] or new[2]
	end
	for name, case in pairs({
		["v0 and legacy names"] = {
			{
				"\t.type\t_RNvCs81ahtH15XsZ_4demo7collatz,@function",
				"_RNvCs81ahtH15XsZ_4demo7collatz:",
				"\tcallq\t_ZN4core3ptr13drop_in_place17h0a1b2c3d4e5f6a7bE@PLT",
				"\tcallq\t*_ZN42_$LT$str$u20$as$u20$core..fmt..Display$GT$3fmt17h0a1b2c3d4e5f6a7bE@GOTPCREL(%rip)",
				"\t.size\t_RNvCs81ahtH15XsZ_4demo7collatz, .Lfunc_end0-_RNvCs81ahtH15XsZ_4demo7collatz",
				"",
			},
			{
				"\t.type\tdemo::collatz,@function",
				"demo::collatz:",
				"\tcallq\tcore::ptr::drop_in_place@PLT",
				"\tcallq\t*<str as core::fmt::Display>::fmt@GOTPCREL(%rip)",
				"\t.size\tdemo::collatz, .Lfunc_end0-demo::collatz",
				"",
			},
		},
		["two labels that differ in the hash"] = {
			twice,
			{
				"\t.type\tdemo::show::h06733a99d05e6dd9,@function",
				"demo::show::h06733a99d05e6dd9:",
				"\tretq",
				"\t.size\tdemo::show::h06733a99d05e6dd9, .Lfunc_end0-demo::show::h06733a99d05e6dd9",
				"demo::show::hc68ffc0ad7d124db:",
				"\tretq",
				"demo::main::h926b88e422323937:",
				"\tcallq\tdemo::show::hc68ffc0ad7d124db",
				"\tcallq\tdemo::show::h06733a99d05e6dd9",
				"\tretq",
			},
		},
		["the same label twice"] = {
			{ "_ZN4demo4main17h926b88e422323937E:", "_ZN4demo4main17h926b88e422323937E:" },
			{ "demo::main:", "demo::main:" },
		},
		["a call to an instance in another crate"] = {
			{ "_ZN4demo4show17h06733a99d05e6dd9E:", "\tcallq\t_ZN4demo4show17hc68ffc0ad7d124dbE@PLT" },
			{ "demo::show::h06733a99d05e6dd9:", "\tcallq\tdemo::show::hc68ffc0ad7d124db@PLT" },
		},
		["string constants"] = {
			{
				'\t.ascii\t"_ZN4demo4main17h926b88e422323937E"',
				'\t.asciz\t"_ZN4demo4main17h926b88e422323937E"',
				'\t.string\t"_ZN4demo4main17h926b88e422323937E"',
				"\t.quad\t_ZN4demo4main17h926b88e422323937E",
			},
			{
				'\t.ascii\t"_ZN4demo4main17h926b88e422323937E"',
				'\t.asciz\t"_ZN4demo4main17h926b88e422323937E"',
				'\t.string\t"_ZN4demo4main17h926b88e422323937E"',
				"\t.quad\tdemo::main",
			},
		},
		-- `fn a() { { fn g() {} } { fn g() {} } }`
		["names that hashes do not tell apart"] = {
			{
				"_RNvNvCsjQmlx147OeI_3blk1a1g:",
				"_RNvNvCsjQmlx147OeI_3blk1as_1g:",
				"_RNvCsjQmlx147OeI_3blk1a:",
				"\tcallq\t_RNvNvCsjQmlx147OeI_3blk1as_1g",
				"\tmovq\t$_RNvNvCsjQmlx147OeI_3blk1as_1g, _RNvCsjQmlx147OeI_3blk1b(%rip)",
				'\t.section\t.text._RNvNvCsjQmlx147OeI_3blk1as_1g,"ax",@progbits',
			},
			{
				"_RNvNvCsjQmlx147OeI_3blk1a1g:",
				"_RNvNvCsjQmlx147OeI_3blk1as_1g:",
				"blk::a:",
				"\tcallq\t_RNvNvCsjQmlx147OeI_3blk1as_1g",
				"\tmovq\t$_RNvNvCsjQmlx147OeI_3blk1as_1g, blk::b(%rip)",
				'\t.section\t.text._RNvNvCsjQmlx147OeI_3blk1as_1g,"ax",@progbits',
			},
		},
		-- Cut by the wrong length, the first name in the last line would be the label above.
		["two symbols on a line"] = {
			{
				"_RNvNtNtNtNtNtCs81ahtH15XsZ_4demo1a1b1c1d1e1f:",
				"_RNCNvNtNtNtNtNtCs81ahtH15XsZ_4demo1a1b1c1d1e1f0:",
				"\t.size\t_RNCNvNtNtNtNtNtCs81ahtH15XsZ_4demo1a1b1c1d1e1f0, .Lfunc_end1-_RNCNvNtNtNtNtNtCs81ahtH15XsZ_4demo1a1b1c1d1e1f0",
			},
			{
				"demo::a::b::c::d::e::f:",
				"demo::a::b::c::d::e::f::{closure#0}:",
				"\t.size\tdemo::a::b::c::d::e::f::{closure#0}, .Lfunc_end1-demo::a::b::c::d::e::f::{closure#0}",
			},
		},
	}) do
		check("demangle " .. name, table.concat(demangled(case[1]), "\n"), table.concat(case[2], "\n"))
	end
	check("rustfilt error", demangled({ "\255" }), "rustfilt failed (exit code 1)")

	local function finish()
		local tick, count = vim.b.changedtick, #warned
		vim.wait(5000, function()
			return vim.b.changedtick ~= tick or #warned > count
		end, 1)
	end
	local function text()
		return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
	end
	local mangled = table.concat(twice, "\n")
	local file = vim.fn.tempname() .. ".s"
	vim.fn.writefile(twice, file)
	vim.cmd("noswapfile edit " .. file)
	vim.api.nvim_win_set_cursor(0, { 8, 3 })
	vim.cmd("2mark a | 2,4fold")
	vim.cmd("Uops demangle")
	check("demangle does not wait", text(), mangled)
	finish()
	check("demangle buffer", text(), table.concat(demangled(twice), "\n"))
	check("demangle keeps the cursor line", vim.fn.line("."), 8)
	check("demangle keeps marks and folds", vim.fn.line("'a") .. " " .. vim.fn.foldclosed(3), "2 2")
	check("call to the second instance", labels.target(0, 8, 1), 5)
	check("call to the first instance", labels.target(0, 9, 1), 2)
	vim.cmd("silent normal! u")
	check("one undo restores the text", text(), mangled)

	-- Every function gets another name, and the tree remembers the open ones by name.
	vim.cmd("normal! zE")
	tree.apply(0, true)
	vim.cmd("5foldopen")
	tree.apply(0)
	for _, step in ipairs({ { "demangled", "Uops demangle" }, { "mangled again", "silent undo" } }) do
		vim.cmd(step[2])
		if step[1] == "demangled" then
			finish()
		end
		tree.apply(0)
		check("folds " .. step[1], table.concat(vim.tbl_map(vim.fn.foldclosed, { 2, 5, 7 }), " "), "2 -1 7")
		local name = labels.name(vim.fn.getline(2))
		check("fold line " .. step[1], vim.fn.foldtextresult(2), name .. "  1 insn")
	end
	check("one undo is all there was", vim.bo.modified, false)

	local count = #warned
	vim.cmd("Uops demangle\nUops demangle")
	finish()
	vim.wait(200)
	check("demangled twice at once", text(), table.concat(demangled(twice), "\n"))
	check("demangled twice at once says nothing", #warned, count)
	vim.cmd("silent undo")

	for _, gone in ipairs({ "bunload!", "bwipeout!" }) do
		vim.cmd("noswapfile new " .. vim.fn.tempname() .. ".s")
		vim.api.nvim_buf_set_lines(0, 0, -1, false, twice)
		local closing = vim.api.nvim_get_current_buf()
		warned = {}
		vim.cmd("Uops demangle\n" .. gone)
		finish()
		check("demangle, then " .. gone, warned[1], "uops: not demangled, the buffer changed in the meantime")
		check(gone .. " stays in effect", vim.api.nvim_buf_is_loaded(closing), false)
	end

	vim.cmd("Uops demangle")
	vim.api.nvim_buf_set_lines(0, 0, 1, false, { "# edited" })
	finish()
	check("edited buffer", warned[#warned], "uops: not demangled, the buffer changed in the meantime")
	check("edited buffer is left alone", text(), "# edited" .. mangled:match("\n.*$"))
	vim.api.nvim_buf_set_lines(0, 0, -1, false, { "main:", "\tretq" })
	vim.bo.modified = false
	vim.cmd("Uops demangle")
	finish()
	check("nothing to demangle", warned[#warned], "uops: no mangled Rust names in this buffer")
	check("nothing to demangle changes nothing", vim.bo.modified, false)
	for _, option in ipairs({ "readonly", "modifiable" }) do
		vim.bo[option] = not vim.bo[option]
		vim.cmd("Uops demangle")
		check("demangle with " .. option, warned[#warned], "uops: this buffer is read-only")
		vim.bo[option] = not vim.bo[option]
	end
end

local tmp = vim.fn.tempname()
local function write(name, text)
	local path = vim.fs.joinpath(tmp, name)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	vim.fn.writefile(vim.split(text, "\n"), path)
	return path
end
local program = 'fn main() {\n    let n = std::env::args().count();\n\n    println!("{}", n * 3);\n}'
local crate = write("crate/src/main.rs", program)
write("crate/Cargo.toml", '[package]\nname = "uops-test"\nversion = "0.1.0"\nedition = "2021"')
local loose = write("loose.rs", program)
local c = write(
	"sum.c",
	"int sum(int *a, int n) {\n\tint s = 0;\n\tfor (int i = 0; i < n; i++)\n\t\ts += a[i];\n\treturn s;\n}"
)
build.dir = vim.fs.joinpath(tmp, "out")
vim.fn.mkdir(build.dir, "p")

local cargo = "cargo rustc --release --message-format=json "
local cargo_flags = "-- --emit asm=o.s -C debuginfo=line-tables-only -C codegen-units=1"
for _, case in ipairs({
	{ crate, "", cargo .. cargo_flags, vim.fs.joinpath(tmp, "crate") },
	{ crate, "--bin a", cargo .. "--bin a " .. cargo_flags, vim.fs.joinpath(tmp, "crate") },
	{
		crate,
		"--lib -- -C target-cpu=native",
		cargo .. "--lib " .. cargo_flags .. " -C target-cpu=native",
		vim.fs.joinpath(tmp, "crate"),
	},
	{ loose, "--test", "rustc -O -C debuginfo=line-tables-only --emit asm -o o.s --test " .. loose },
	{ c, "-m32 -DN=1", "cc -O2 -g1 -S -o o.s -m32 -DN=1 " .. c },
	{ "/a/b.cpp", "", false },
	{ "", "", false },
}) do
	local cmd, cwd = build.command(case[1], vim.split(case[2], " ", { trimempty = true }), "o.s")
	check("command " .. case[1] .. " " .. case[2], cmd and table.concat(cmd, " ") or false, case[3])
	check("cwd " .. case[1] .. " " .. case[2], cwd, case[4])
end

check(
	"crate without an output path",
	table.concat(build.command(crate, {}), " "),
	(cargo .. cargo_flags:gsub("=o.s", ""))
)

local stripped = table.concat({
	'\t.section\t.text.f,"ax",@progbits',
	'\t.file\t1 "/src/app" "main.rs"',
	"\t.loc\t1 10 5",
	"\tretq",
	'\t.section\t".rodata.cst8","aM",@progbits,8',
	"\t.quad\t1",
	"\t.text",
	"\tnop",
	'\t.section\t".note.GNU-stack","",@progbits',
	"",
}, "\n")
local full = stripped
	:gsub("\t%.text\n", '\t.section\t.debug_abbrev,"",@progbits\n\t.byte\t1\n%0')
	:gsub("\t%.section\t%.text", '\t.section\t.debug_gdb_scripts,"aMS",@progbits,1\n\t.asciz\t"x"\n%0')
	:gsub('\t%.section\t"%.note', '\t.section\t.debug_str,"MS",@progbits,1\n.Linfo_string0:\n\t.asciz\t"y"\n%0')
check("strip", build.strip(full), stripped)
check("strip twice", build.strip(stripped), stripped)

local mapped = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(mapped, 0, -1, false, {
	'\t.file\t1 "/src/app" "src/main.rs"',
	'\t.file\t2 "/src/app/src/main.rs"',
	'\t.file\t3 "/src/other" "src/main.rs"',
	'\t.file\t4 "in.rs"',
	"\t.loc\t3 20 1",
	"\tnop",
	"\t.loc\t1 30 1",
	"\tnop",
	"\t.loc\t2 20 1",
	".Ltmp0:",
	"\t.cfi_def_cfa_offset 16",
	"\tretq",
	"\t.loc\t1 25 1",
	"\tnop",
	"\t.loc\t4 5 1",
	"\tnop",
	"\t.loc\t1 40 1",
	"\t.loc\t1 41 1",
	"\tnop",
	"\t.loc\t1 40 2",
	"\tnop",
	'\t.file\t5 "/src/jos\\303\\251" "a\\"b\\\\1.c"',
	"\t.loc\t5 1 1",
	"\tnop",
	'\t.file\t6 "/src/app" "src/../../up.rs"',
	"\t.loc\t6 1 1",
	"\tnop",
})
for _, case in ipairs({
	{ "/src/app/src/main.rs", 20, 12 },
	{ "/src/app/src/main.rs", 21, 14 },
	{ "/src/app/src/main.rs", 30, 8 },
	{ "/src/app/src/main.rs", 31, 21 },
	{ "/src/app/src/main.rs", 40, 21 },
	{ "/src/app/src/main.rs", 42, false },
	{ '/src/josé/a"b\\1.c', 1, 24 },
	{ "/src/up.rs", 1, 27 },
	{ "/src/app/../up.rs", 1, 27 },
	{ "/src/app/src/lib.rs", 20, false },
	{ "/src/in.rs", 5, 16 },
	{ "/src/main.rs", 5, false },
}) do
	check(("find %s:%d"):format(case[1], case[2]), source.find(mapped, case[1], case[2]) or false, case[3])
end

local building = "uops: building…"
vim.cmd("filetype on")
local function assemble(path, lnum, args)
	vim.cmd("silent only | hide edit " .. vim.fn.fnameescape(path))
	vim.api.nvim_win_set_cursor(0, { lnum, 0 })
	warned = {}
	vim.cmd("Uops asm " .. (args or ""))
	vim.wait(60000, function()
		return vim.startswith(vim.api.nvim_buf_get_name(0), build.dir) or (warned[#warned] or building) ~= building
	end, 5)
	return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), vim.api.nvim_buf_get_name(0)
end
local function landed(label, path, lnum)
	local row = vim.fn.line(".")
	local at = source.locate(vim.api.nvim_get_current_buf(), row)
	check(label .. " opens the output", vim.startswith(vim.api.nvim_buf_get_name(0), build.dir), true)
	check(label .. " cursor", at and ("%s:%d"):format(at.path, at.lnum) or false, path .. ":" .. lnum)
	check(label .. " cursor is on an instruction", asm.parse(vim.fn.getline(row)) ~= nil, true)
	vim.wait(1000, function()
		return vim.fn.foldlevel(row) == 1 and vim.fn.foldclosed(row) == -1
	end)
	local level = tree.at(0, row) and 1 or 0
	check(label .. " opens the function", vim.fn.foldlevel(row) .. " " .. vim.fn.foldclosed(row), level .. " -1")
	check(label .. " filetype", vim.bo.filetype, "asm")
	check(label .. " has no debug sections", vim.fn.search([[\.section\s\+"\?\.debug_]], "nw"), 0)
end

if vim.fn.executable("rustc") == 0 then
	skip("rustc")
else
	local text = assemble(loose, 4)
	landed("rustc", loose, 4)
	check("demangled by default", text:find("\nloose::main:", 1, true) ~= nil, vim.fn.executable("rustfilt") == 1)
	vim.cmd("normal! \15")
	check("jump back", vim.api.nvim_buf_get_name(0) .. ":" .. vim.fn.line("."), loose .. ":4")
	assemble(loose, 4, "-C lto=thin")
	check("rustc several files", warned[#warned]:find("several assembly files", 1, true) ~= nil, true)

	if vim.fn.executable("rustfilt") == 1 then
		local generic = write(
			"generic.rs",
			'#[inline(never)]\nfn show<T: std::fmt::Debug>(t: T) -> usize {\n    format!("{:?}", t).len()\n}\n'
				.. "fn main() {\n    let n = std::env::args().count();\n"
				.. '    std::process::exit((show(n) + show(n as u8) + show("x")) as i32);\n}'
		)
		-- Legacy names, whatever the toolchain's default is. Nightly wants the flag, stable the variable as well.
		vim.env.RUSTC_BOOTSTRAP = "1"
		local legacy = "-Z unstable-options -C symbol-mangling-version=legacy"
		local function targets()
			local rows = {}
			for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
				rows[#rows + 1] = line:find("%scall") and row .. ">" .. (labels.target(0, row, 1) or "") or nil
			end
			return table.concat(rows, " "), rows
		end
		uops.setup({ demangle = false })
		local raw = assemble(generic, 7, legacy)
		landed("mangled", generic, 7)
		local jumps, rows = targets()
		uops.setup({ demangle = true })
		local readable = assemble(generic, 7, legacy)
		landed("demangled", generic, 7)
		vim.env.RUSTC_BOOTSTRAP = nil
		check("demangle = false", raw:find("\n_ZN7generic4show17h%x+E:") ~= nil, true)
		check("demangle = true", readable:find("_ZN7generic", 1, true) == nil, true)
		check("equal names keep the hash", select(2, readable:gsub("\ngeneric::show::h%x+:", "")), 3)
		check("every call has the same target", targets(), jumps)
		local distinct = {}
		for _, row in ipairs(rows) do
			local from, to = row:match("^(%d+)>(%d+)$")
			if to and vim.fn.getline(from):find("generic::show", 1, true) then
				distinct[to] = true
			end
		end
		check("the calls to the instances land on each of them", vim.tbl_count(distinct), 3)
	end
end

if vim.fn.executable("cc") == 0 then
	skip("cc")
else
	assemble(c, 4)
	landed("cc", c, 4)
	local odd = write('a b%/jos\\é"/naïve 100%#.c', "int f(int a) {\n\treturn a * 3;\n}")
	assemble(odd, 2)
	landed("cc odd path", odd, 2)
	assemble(odd, 1)
	check("cc opening line", warned[#warned], building)
	assemble(odd, 1, "-g0")
	check("filetype of short output with .ident", vim.bo.filetype, "asm")
	check(
		"no function is open without a line",
		vim.wait(300, function()
			return vim.fn.foldclosed(tree.functions(0)[1].first) == -1
		end),
		false
	)

	local function opened()
		vim.wait(20)
		return vim.iter(tree.functions(0))
			:filter(function(fn)
				return vim.fn.foldclosed(fn.first) == -1
			end)
			:map(function(fn)
				return fn.name
			end)
			:join(" ")
	end
	local three =
		"int one(int a) {\n%s\treturn a * 3;\n}\nint two(int a) {\n\treturn a * 5;\n}\nint six(int a) {\n\treturn a * 7;\n}\n// end"
	local many = write("many.c", three:format(""))
	assemble(many, 5)
	landed("first build", many, 5)
	check("first build opens one function", opened(), "two")
	vim.cmd.redraw()
	vim.wait(400)
	write("many.c", three:format("\tfor (int i = 0; i < a; i++)\n\t\ta ^= a * i;\n"))
	assemble(many, 10)
	landed("second build", many, 10)
	check("second build keeps the first function open", opened(), "two six")
	vim.cmd.redraw()
	vim.wait(400)
	assemble(many, 12)
	check("a line without code opens nothing", opened() .. vim.fn.line("."), "two six1")
end

if vim.fn.executable("cargo") == 0 then
	skip("cargo")
else
	local manifest = vim.fs.joinpath(tmp, "crate/Cargo.toml")
	local plain = vim.fn.readfile(manifest)
	local function profile(line)
		vim.fn.writefile(vim.list_extend({ "[profile.release]", line, "" }, plain), manifest)
	end
	local first, out = assemble(crate, 4)
	landed("cargo", crate, 4)
	profile("opt-level = 0")
	local second = assemble(crate, 4)
	vim.fn.writefile(plain, manifest)
	check("cargo setting switched", second ~= first, true)
	check("cargo setting switched back", assemble(crate, 4) == first, true)
	vim.env.RUSTFLAGS = "-C opt-level=0"
	second = assemble(crate, 4)
	vim.env.RUSTFLAGS = nil
	check("RUSTFLAGS set", second ~= first, true)
	check("RUSTFLAGS unset", assemble(crate, 4) == first, true)
	vim.fn.writefile({}, out)
	check("emptied output", assemble(crate, 4) == first, true)
	vim.fn.writefile({ "# edited" }, out, "a")
	check("edited output", assemble(crate, 4) == first, true)

	local reads, stamp = 0, vim.inspect(vim.uv.fs_stat(out).mtime)
	local reading = vim.api.nvim_create_autocmd("BufReadPost", {
		callback = function()
			reads = reads + 1
		end,
	})
	assemble(crate, 3)
	landed("unchanged output", crate, 4)
	check("unchanged output is not written", vim.inspect(vim.uv.fs_stat(out).mtime), stamp)
	check("unchanged output is not read", reads, 0)

	local edited = "uops: not updated, this buffer has unsaved changes (:e! drops them)"
	vim.fn.append(0, "# mine")
	check("unsaved changes in the output", assemble(crate, 4), "# mine\n" .. first:gsub("\n$", ""))
	check("unsaved changes are reported", warned[#warned], edited)
	landed("unsaved changes", crate, 4)
	local original = vim.fn.readfile(crate)
	write("crate/src/main.rs", (program:gsub("n %* 3", "n * 5")))
	check("unsaved changes and another build", assemble(crate, 4), "# mine\n" .. first:gsub("\n$", ""))
	check("another build is reported", warned[#warned], edited)
	vim.cmd("silent undo")
	check("undone changes", vim.bo.modified, false)
	local changed = assemble(crate, 4)
	check("then the build is shown", changed ~= first and not changed:find("# mine", 1, true), true)
	vim.fn.writefile(original, crate)
	check("the first build again", assemble(crate, 4) == first, true)
	vim.api.nvim_del_autocmd(reading)

	local spawned, spawn = 0, vim.system
	vim.system = function(cmd, ...)
		spawned = spawned + (cmd[1] == "cargo" and 1 or 0)
		return spawn(cmd, ...)
	end
	assemble(crate, 4)
	check("one cargo run is enough", spawned, 1)
	local dir = vim.fs.joinpath(tmp, "crate/target")
	for _, file in
		ipairs(vim.fs.find(function(name)
			return vim.endswith(name, ".s")
		end, { path = dir, type = "file", limit = math.huge }))
	do
		vim.fs.rm(file)
	end
	check("cargo's file deleted", assemble(crate, 4) == first, true)
	check("then the crate is compiled again", spawned, 3)
	vim.system = spawn

	profile('lto = "thin"')
	assemble(crate, 4)
	local advice = (warned[#warned]:match("several assembly files.*try :Uops asm (.*)$"))
	check("thin LTO", advice, "--config profile.release.lto=false")
	assemble(crate, 4, advice)
	landed("thin LTO with the advice", crate, 4)
	vim.fn.writefile(plain, manifest)

	local example = write("crate/examples/ex.rs", program)
	assemble(example, 4)
	check("wrong target", warned[#warned]:find("needs --bin, --example or --test NAME", 1, true) ~= nil, true)
	assemble(example, 4, "--example ex")
	landed("example", example, 4)

	write("crate/src/main.rs", "fn main() {\n    nope();\n}")
	assemble(crate, 2)
	local entry = vim.iter(vim.fn.getqflist()):find(function(item)
		return item.valid == 1
	end)
	check("cargo error", entry and ("%s:%d"):format(vim.api.nvim_buf_get_name(entry.bufnr), entry.lnum), crate .. ":2")
end

-- Shell scripts in place of the compiler, to make it fail on purpose. They are not files: /tmp can be `noexec`.
local command, script, cwd = build.command, nil, nil
build.command = function(_, _, out)
	return { "/bin/sh", "-c", script, "cc", "-o", out }, cwd
end
local emit = ([[printf '\t.file 1 "%s"\n\t.loc 1 4 1\n\tnop\n' > "$2"]]):format(c)

script = ("echo '" .. c .. ":2:3: error: no' >&2; exit 1")
assemble(c, 4)
check("failure", warned[#warned], "uops: /bin/sh failed (exit code 1)")
local item = vim.fn.getqflist()[1] or {}
check("failure entry", ("%s:%s %s"):format(vim.fn.bufname(item.bufnr), item.lnum, item.text), c .. ":2 error: no")
check("quickfix window is open", vim.fn.getqflist({ winid = 0 }).winid ~= 0, true)
check("failure keeps the window", vim.api.nvim_buf_get_name(0), c)

script = emit .. "; kill -9 $$"
assemble(c, 4)
check("killed compiler", warned[#warned], "uops: /bin/sh failed (signal 9)")
check("killed compiler opens nothing", vim.api.nvim_buf_get_name(0), c)

local rust_script = ([[printf '\t.file 1 "%s"\n_ZN4demo4main17h926b88e422323937E:\n\t.loc 1 4 1\n\tnop\n' > "$2"]]):format(
	loose
)
script = rust_script
local env_path = vim.env.PATH
vim.env.PATH = "/missing"
local seen = {}
for _ = 1, 2 do
	local text = assemble(loose, 4)
	check("without rustfilt the names stay", text:find("_ZN4demo4main17h926b88e422323937E:", 1, true) ~= nil, true)
	vim.list_extend(seen, warned)
end
local missing = "uops: rustfilt not found, names stay mangled (cargo install rustfilt)"
local notices = vim.tbl_filter(function(text)
	return text == missing
end, seen)
vim.cmd("Uops demangle")
check("demangle without rustfilt", warned[#warned], "uops: rustfilt not found (cargo install rustfilt)")
vim.env.PATH = env_path
-- On a machine with rustc but without rustfilt, an earlier test has shown the message already.
local fresh = vim.fn.executable("rustfilt") == 1 or vim.fn.executable("rustc") == 0
check("missing rustfilt is reported once", #notices, fresh and 1 or 0)
check("a C file is not demangled", assemble(c, 4):find("_ZN4demo", 1, true) ~= nil, true)

if vim.fn.executable("rustfilt") == 1 then
	local spawn, limit, calls = vim.system, demangle.timeout, 0
	local rustfilt
	vim.system = function(cmd, ...)
		if cmd[1] == "rustfilt" then
			calls = calls + 1
			cmd = vim.list_extend({ rustfilt and "/bin/sh" or "/missing", "-c", rustfilt or "", "rustfilt" }, cmd, 2)
		end
		return spawn(cmd, ...)
	end
	local listing = vim.api.nvim_create_buf(true, true)
	vim.api.nvim_buf_set_lines(listing, 0, -1, false, twice)
	for _, case in ipairs({
		{ "kill -9 $$", "uops: rustfilt failed (signal 9)" },
		{ "exit 3", "uops: rustfilt failed (exit code 3)" },
		{ "exit 0", "uops: rustfilt gave no usable output" },
		{ 'echo x > "$2"', "uops: rustfilt gave no usable output" },
		{ "sleep 3; exit 0", "uops: rustfilt did not finish in 0.2 s" },
		{ nil, "uops: rustfilt cannot be started" },
	}) do
		rustfilt = case[1]
		demangle.timeout = 200
		local label = "rustfilt with " .. tostring(rustfilt)
		check(label .. " leaves the names", assemble(loose, 4):find("_ZN4demo4main17h", 1, true) ~= nil, true)
		check(label .. " is reported", table.concat(warned, "\n"), building .. "\n" .. case[2])
		vim.cmd("hide buffer " .. listing)
		warned = {}
		vim.cmd("Uops demangle")
		vim.wait(2000, function()
			return #warned > 0
		end, 5)
		check(label .. " in a buffer", table.concat(warned, "\n"), case[2])
		check(
			label .. " changes no buffer",
			table.concat(vim.api.nvim_buf_get_lines(listing, 0, -1, false), "\n"),
			table.concat(twice, "\n")
		)
	end
	demangle.timeout = limit

	-- The first result must be open before another build can start, or it would replace the second.
	rustfilt, calls = 'sleep 0.3; exec rustfilt "$@"', 0
	vim.cmd("hide edit " .. loose)
	warned = {}
	vim.cmd("Uops asm")
	vim.wait(5000, function()
		return calls == 1
	end, 1)
	vim.cmd("Uops asm")
	check("a build while names are demangled", warned[#warned], "uops: a build is already running")
	vim.wait(5000, function()
		return vim.api.nvim_buf_get_name(0) ~= loose
	end, 5)
	check("then the first one opens", vim.fn.search("^demo::main:$", "nw") > 0, true)
	rustfilt = 'exec rustfilt "$@"'
	assemble(loose, 4)
	check("then another one can start", table.concat(warned, "\n"), building)
	vim.system = spawn
end

cwd = "/missing"
for _ = 1, 2 do
	assemble(c, 4)
	check("compiler cannot start", #warned == 1 and warned[1]:find("^uops: ENOENT[^\n]*$") ~= nil, true)
end

script, cwd = 'mkdir "$2"', nil
for _ = 1, 2 do
	assemble(c, 4)
	check("unreadable output does not block the next build", warned[1], building)
	check("unreadable output opens nothing", vim.api.nvim_buf_get_name(0), c)
end

script = emit
assemble(c, 4)
vim.fn.append(0, "# mine")
local edited = vim.api.nvim_get_current_buf()
vim.cmd("hide edit " .. c)
vim.api.nvim_win_set_cursor(0, { 4, 0 })
warned = {}
vim.cmd("Uops asm")
vim.cmd("hide buffer " .. edited)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.wait(5000, function()
	return #warned > 1
end, 5)
check(
	"edited output already in the window",
	table.concat(warned, "\n"),
	building .. "\nuops: not updated, this buffer has unsaved changes (:e! drops them)"
)
check("edited output already in the window: cursor", vim.fn.line("."), 4)
vim.cmd("edit!")

vim.cmd("hide edit " .. c)
warned = {}
vim.cmd("Uops asm")
vim.cmd("Uops asm")
check("second build", table.concat(warned, "\n"), building .. "\nuops: a build is already running")
vim.wait(5000, function()
	return vim.api.nvim_buf_get_name(0) ~= c
end, 5)
landed("script", c, 4)

vim.cmd("hide edit " .. c)
vim.wo.winfixbuf = true
warned = {}
vim.cmd("Uops asm")
vim.wait(5000, function()
	return #warned > 1
end, 5)
check("fixed window", warned[#warned]:find("^uops: [^\n]*E1513[^\n]*$") ~= nil, true)
vim.wo.winfixbuf = false
local cache = build.dir
build.dir = c .. "/out"
assemble(c, 4)
check("no cache directory", #warned == 1 and warned[1]:find("^uops: [^\n]*E739[^\n]*$") ~= nil, true)
build.dir = cache

vim.fn.setline(1, "// edited")
warned = {}
vim.cmd("Uops asm")
check("unsaved changes", warned[1], "uops: building… the file on disk, without your unsaved changes")
vim.wait(5000, function()
	return vim.api.nvim_buf_get_name(0) ~= c
end, 5)
check("unsaved changes are kept", vim.bo[vim.fn.bufnr(c)].modified, true)
vim.bo[vim.fn.bufnr(c)].modified = false

-- A second Neovim, because keys are only typed there: a build that ends in insert mode waits for normal mode.
local typing = vim.fn.jobstart({ vim.v.progpath, "--clean", "--embed", "--headless" }, { rpc = true })
local function child(code, ...)
	return vim.rpcrequest(typing, "nvim_exec_lua", code, { ... })
end
local function type_during(action)
	local gate = vim.fs.joinpath(tmp, "gate")
	child(
		"local s = ... require('uops.build').command = function(_, _, out) return { '/bin/sh', '-c', s, 'cc', '-o', out } end",
		('while [ ! -e "%s" ]; do :; done; %s'):format(gate, action)
	)
	child("vim.cmd('silent only | edit! ' .. ...)", c)
	child("vim.cmd('Uops asm')")
	vim.rpcrequest(typing, "nvim_input", "Ohello")
	write("gate", "")
	vim.wait(300)
	local during =
		child("return vim.api.nvim_get_mode().mode .. #vim.api.nvim_list_wins() .. vim.api.nvim_buf_get_name(0)")
	vim.rpcrequest(typing, "nvim_input", " there<Esc>")
	vim.wait(300)
	vim.fs.rm(gate)
	return during, child("return vim.fn.getbufline(..., 1)[1]", c)
end
child("vim.opt.rtp:prepend(...)", vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
child("require('uops.build').dir = ...; require('uops').setup({ uarch = {} })", build.dir)
local during, typed = type_during(emit)
check("typing goes on", during, "i1" .. c)
check("typed text", typed, "hello there")
check("then the output opens", child("return vim.api.nvim_buf_get_name(0)"), build.output(c, {}))
during, typed = type_during("exit 1")
check("typing goes on after a failure", during, "i1" .. c)
check("typed text after a failure", typed, "hello there")
check("then the quickfix list opens", child("return #vim.api.nvim_list_wins()"), 2)
check("and the cursor stays", child("return vim.api.nvim_buf_get_name(0)"), c)
vim.fn.jobstop(typing)
build.command = command

vim.cmd.enew()
vim.b.uops_inline = nil
for _, want in ipairs({ true, false, true }) do
	vim.cmd("Uops inline")
	check("inline toggles", vim.b.uops_inline, want)
end
vim.cmd("Uops inline x")
check("inline takes no words", vim.b.uops_inline, true)
check("extra word", warned[#warned], "uops: inline takes no arguments")
vim.cmd("Uops bogus x")
check("unknown subcommand", warned[#warned], "uops: unknown subcommand bogus")
write("with space.txt", "")
for typed_line, want in pairs({
	["Uops as"] = "asm",
	["Uop as"] = "asm",
	["1,2Uops as"] = "asm",
	["Uops hover "] = "",
	["Uops asm " .. tmp .. "/lo"] = loose,
	["Uops asm " .. tmp .. "/wi"] = tmp .. "/with\\ space.txt",
	["Uops asm " .. tmp .. "/with\\ s"] = tmp .. "/with\\ space.txt",
}) do
	check("complete " .. typed_line, table.concat(vim.fn.getcompletion(typed_line, "cmdline"), " "), want)
end
vim.fs.rm(tmp, { recursive = true })

print(("%d/%d passed, %d skipped"):format(total - failed, total, skipped))
os.exit(failed == 0 and 0 or 1)
