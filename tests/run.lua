vim.opt.rtp:prepend(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
-- The tests edit temporary files; without this each one leaves a swap file in the real state directory.
vim.o.swapfile = false
vim.env.CC, vim.env.CXX = nil, nil

local arm = require("uops.arm")
local asm = require("uops.asm")
local build = require("uops.build")
local compiler = require("uops.compiler")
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
	-- GCC and Clang on C and C++, mangled and demangled.
	["\tlea\trdx, 1[rax]"] = "LEA_B_D8 (R64)",
	["\tlea\tr10, -144[rbp+rax*4]"] = "LEA_B_IS_D32 (R64)",
	['\tlea\trax, "vtable for Foo<int, char>"[rip+16]'] = "LEA_R_D32 (R64)",
	["\tlea\trax, name[abi:cxx11](int, char)[rip]"] = "LEA_R_D32 (R64)",
	["\tlea\trax, [rip + name[abi:cxx11](int, char)]"] = "LEA_R_D32 (R64)",
	["\tmov\tQWORD PTR [rax], OFFSET FLAT:vtable for Foo+16"] = "MOV (M64, I32)",
	['\tcall\t[QWORD PTR "operator new(unsigned long)"@GOTPCREL[rip]]'] = "CALL_NEAR (M64)",
	["\tcall\toperator new[](unsigned long)"] = "CALL_NEAR (Rel32)",
	["\tleaq\tVec::operator,(int)(%rip), %rax"] = "LEA_R_D32 (R64)",
	["\tleaq\tVec::operator<<(int, char)(%rip), %rax"] = "LEA_R_D32 (R64)",
	["\tleaq\tf(std::map<int, char>, void (*)(int))::{lambda(int, char)#1}::operator()(int, char) const(%rip), %rax"] = "LEA_R_D32 (R64)",
	["\tmovl\tf(int, char)::x(%rip), %eax"] = "MOV (R32, M32)",
	["\timull\ttotal<LinearOperator>(%rip), %eax"] = "IMUL (R32, M32)",
	["\tmovl\ttotal<Operator>(%rip), %eax"] = "MOV (R32, M32)",
	["\tmovl\ttotal<my_operator>(%rip), %eax"] = "MOV (R32, M32)",
	["\tmovl\ttotal<&Foo::operator> >(%rip), %eax"] = "MOV (R32, M32)",
	["\t{evex} movl\t(%rsi), %eax"] = "MOV (R32, M32)",
	["\trex.W fs movl\t(%rsi), %eax"] = "MOV (R32, M32)",
	["\tmovq\t$(anonymous namespace)::f(int, char), %rdi"] = "MOV (R64, I32)",
	["\txchgq\t(%rsi), %rax"] = "XCHG (M64, R64)",
	["\txchg\teax, DWORD PTR [rsi]"] = "XCHG (M32, R32)",
	["\tcvttsd2sil\t(%rsi,%rax,8), %edx"] = "CVTTSD2SI (R32, M64)",
	["\tvcvttpd2dqy\t(%rsi), %xmm0"] = "VCVTTPD2DQ (XMM, M256)",
	["\tvcvttpd2dqx\t(%rsi), %xmm0"] = "VCVTTPD2DQ (XMM, M128)",
	["\tvcvtqq2psz\t(%rsi), %ymm0"] = "VCVTQQ2PS (YMM, M512)",
	["\tvcvttsd2usil\t(%rsi), %eax"] = "VCVTTSD2USI (R32, M64)",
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
	["    13a4:      \tje\t0x1346 <pick+0x36>"] = "JZ (Rel32)",
	["    11b8:      \tcallq\t0x1300 <helper>"] = "CALL_NEAR (Rel32)",
	["    11b8:      \tcallq\t0x1300"] = "CALL_NEAR (Rel32)",
	["   15900:      \tcallq\t0x159a0 <core::ptr::drop_in_place::<(alloc::string::String, alloc::vec::Vec<u64>)>>"] = "CALL_NEAR (Rel32)",
	["    10a6:      \tsubq\t$0x328, %rsp            # imm = 0x328"] = "SUB (R64, I32)",
	["    11fd:      \tandq\t$-0x10, %rsp"] = "AND (R64, I8)",
	["    10be:      \tmovq\t%r8, 0x318(%rsp)"] = "MOV (M64, R64)",
	["    10b5:      \tmovq\t%fs:0x28, %r8"] = "MOV (R64, M64)",
	["       a:      \tleal\t0x10(%rdi), %eax"] = "LEA_B_D8 (R32)",
	["    131d:      \tleaq\t0xcf8(%rip), %rax       # 0x201c <_IO_stdin_used+0x1c>"] = "LEA_R_D32 (R64)",
	["    1026:      \tjmpq\t*0x2fcc(%rip)           # 0x3ff8 <_GLOBAL_OFFSET_TABLE_+0x10>"] = "JMP (M64)",
	["    11e2:      \tnopw\t%cs:(%rax,%rax)"] = "NOP (M16)",
	["   15826:      \tint3"] = "INT3",
	["  1c689c:      \taddr32\t\tcallq\t0x3cedf0 <error+0x35770>"] = "CALL_NEAR (Rel32)",
	["   1f93b:      \tlock decq\t(%rax)"] = "DEC_LOCK (M64)",
	["1400011bd:     \tandl\t$0x1, %eax"] = "AND (R32, I8)",
	["    11b8:\te8 43 01 00 00       \tcall   1300 <helper>"] = "CALL_NEAR (Rel32)",
	["    109d:\t66 0f 6f ec          \tmovdqa %xmm4,%xmm5"] = "MOVDQA_0F6F (XMM, XMM)",
	["    11e2:\t66 2e 0f 1f 84 00 00 \tcs nopw 0x0(%rax,%rax,1)"] = "NOP (M16)",
	["    1484: 48 83 c4 08                  \tadd\trsp, 0x8"] = "ADD (R64, I8)",
	["    10b4:\t00 "] = false,
	["0000000000001300 <helper>:"] = false,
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
do
	local root, start = vim.fn.tempname(), vim.fn.getcwd()
	local dwarf5 = vim.api.nvim_create_buf(false, true)
	for _, path in ipairs({ "src/a.c", "include/a.h", "build/a.h", "beside/a.h" }) do
		vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
		vim.fn.writefile({}, root .. "/" .. path)
	end
	vim.uv.fs_symlink(root, root .. "-link")
	local function shows(files, id)
		vim.api.nvim_buf_set_lines(dwarf5, 0, -1, false, files)
		vim.api.nvim_buf_set_lines(dwarf5, -1, -1, false, { ("\t.loc %d 2 1"):format(id), "\tnop" })
		return source.locate(dwarf5, #files + 2).path
	end
	local function place(path)
		return vim.fs.normalize(root .. "/" .. path)
	end
	local zero = ('\t.file\t0 "%s/build" "../src/a.c" md5 0x2d37635169b5729d5e759dcdde90891a'):format(root)
	vim.b[dwarf5].uops_source = root .. "/beside/a.s"
	check("the compiler's directory first", shows({ zero, '\t.file\t1 "a.h"' }, 1), place("build/a.h"))
	check(
		"the directory of file 0 only",
		shows({ '\t.file\t1 "/x" "b.h"', zero, '\t.file\t2 "a.h"' }, 2),
		place("build/a.h")
	)
	check("a directory of its own", shows({ zero, '\t.file\t1 "../include" "a.h"' }, 1), place("include/a.h"))
	check("a line in it", source.find(dwarf5, place("include/a.h"), 2), 4)
	check("a line of a file under another path", source.find(dwarf5, root .. "-link/include/a.h", 2), 4)
	check("a relative path with no file", shows({ zero, '\t.file\t1 "b.h"' }, 1), "b.h")
	vim.b[dwarf5].uops_source = nil
	-- Prefix maps make the directory of file 0 relative or one that does not exist.
	for name, case in pairs({
		["clang in src"] = { "", { '\t.file\t0 "./src" "a.c"' }, 0, "src/a.c" },
		["clang in build"] = { "", { '\t.file\t0 "./build" "../src/a.c"' }, 0, "src/a.c" },
		["gcc in build"] = { "", { '\t.file 0 "./build" "./src/a.c"', '\t.file 1 "./src/a.c"' }, 1, "src/a.c" },
		["gcc in src"] = { "/src", { '\t.file 0 "./src" "a.c"', '\t.file 1 "a.c"' }, 1, "a.c" },
		["gcc in src, mapped to /work"] = { "/src", { '\t.file 0 "/work/src" "a.c"', '\t.file 1 "a.c"' }, 1, "a.c" },
	}) do
		vim.cmd.cd(root .. case[1])
		check("prefix map, " .. name, shows(case[2], case[3]), case[4])
	end
	vim.cmd.cd(start)
	vim.fs.rm(root, { recursive = true })
	vim.fs.rm(root .. "-link")
end
for row, want in pairs({ [5] = "/src/app/main.rs:10:5", [8] = "/abs/lib.rs:7:3", [10] = false, [13] = false }) do
	local at = source.locate(buf, row)
	check("source row " .. row, at and ("%s:%d:%d"):format(at.path, at.lnum, at.col) or false, want)
end
do
	local listing = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(listing, 0, -1, false, { "\t.loc\t1 10 5", "0000000000001300 <helper>:", "\tretq" })
	source.locate(listing, 3)
	local reads, get_lines = 0, vim.api.nvim_buf_get_lines
	vim.api.nvim_buf_get_lines = function(...)
		reads = reads + 1
		return get_lines(...)
	end
	local at = source.locate(listing, 3)
	vim.api.nvim_buf_get_lines = get_lines
	check("no source lines without .file", at == nil and reads, 0)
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

for _, line in ipairs({
	"foo(int):",
	"operator new(unsigned long):           # @operator new(unsigned long)",
	"foo(int) = bar(int)",
	"\trex64",
}) do
	check("no instruction in " .. line, asm.parse(line), nil)
end

check("alias of a destructor is no label", labels.name("A::~A() = A::~A()"), nil)

-- The first label of a line with several, unless the cursor is on another one.
local twosome = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(twosome, 0, -1, false, { "f:", ".Lend_of_f:", "\t.size\tf, .Lend_of_f-f" })
check("first label of a line", labels.target(twosome, 3, 1), 1)
check("label under the cursor", labels.target(twosome, 3, 12), 2)
check("first label of a line, by name", (labels.reference(twosome, 3, "f, .Lend_of_f-f")), "f")

-- What GCC and Clang write around a name, and the names of C++. Each line is followed by the one it leads to.
local cases = {
	-- Two names for one address, a chain of them, and static data without a label.
	{ "\tcall\t_ZN1AC1Ev", "_ZN1AC2Ev:" },
	{ "\tcall\tlast", "_ZN1AC2Ev:" },
	{ "\tcall\tclang_name", "_ZN1AC2Ev:" },
	{ "\taddl\t$1, counter.0(%rip)", "\t.comm\tcounter.0,4,4" },
	{ "\tcall\tB::B(int, char)", "B::B(long, char):" },
	{ "\tmovq\t$_ZN1AC2Ev, 8(%rax)", "_ZN1AC2Ev:" },
	{ "\tmov\tedi, OFFSET FLAT:_ZN1AC2Ev", "_ZN1AC2Ev:" },
	{ "\tmovb\t$1, %fs:tls_flag@tpoff", "tls_flag:" },
	{ '\tmov\tBYTE PTR fs:"quoted"@tpoff, 1', '"quoted":' },
	-- `4:` in inline assembly is no name for the number.
	{ "\tleaq\t4(%rax), %rcx", false },
	{ "\tmov\teax, 4", false },
	{ "\tjmp\t4f", "4:" },
	-- A name in the parameters of another one, and names that only begin or end like a label.
	{ "\tcall\tuse(f(int), foo)", false },
	{ "\tcall\tfoo(foo)@PLT", false },
	{ "\tcall\tf(int)@PLT", "f(int):" },
	{ "\tcall\tf(int) const", false },
	{ "\tjmp\tf(int) [clone .cold]", "f(int) [clone .cold]:" },
	{ "\tjmp\tf(int) (.part.0)", false },
	{ "\tjmp\tf(int) [clone .isra.0]", false },
	{ "\tcall\tfoo[abi:v2]()", false },
	{ "\tleaq\tguard variable for f(int)::x(%rip), %rax", false },
	{ "\tleaq\tvtable for Foo+16(%rip), %rax", "vtable for Foo:" },
	{ "\tlea\trax, vtable for Foo[rip+16]", "vtable for Foo:" },
	{ "\tcall\tnon-virtual thunk to f(int)", false },
	{ "\tcall\t(anonymous namespace)::f(int)", "(anonymous namespace)::f(int):" },
	{
		"\tcall\tm(int)::{lambda(int, char)#1}::operator()(int, char) const",
		"m(int)::{lambda(int, char)#1}::operator()(int, char) const:",
	},
	{ "\tcallq\t*std::cout@GOTPCREL(%rip)", "std::cout:" },
	{ "\tcall\tvoid g<int>(int) requires std::integral<int>", false },
	{ "\tcall\t$_0::operator()() const", "$_0::operator()() const:" },
	{ "\tcall\toperator new[](unsigned long)", "operator new[](unsigned long):" },
	{ "\tcall\tVec::operator<(Vec const&) const", "Vec::operator<(Vec const&) const:" },
	{ "\tcall\tVec::operator,(int)", "Vec::operator,(int):" },
	-- As llvm-cxxfilt writes `operator< <foo>`, and an overload for constant objects.
	{ "\tcall\tbool operator<<foo>(foo, foo)", "bool operator<<foo>(foo, foo):" },
	{ "\tcall\tbool operator<<(anonymous namespace)::T>(foo)", "bool operator<<(anonymous namespace)::T>(foo):" },
	{ "\tcall\tVec::operator int&() const", false },
	-- `operator` is a word of its own, and `Operator` a class.
	{ "\tleaq\ttotal<LinearOperator>(%rip), %rax", "total<LinearOperator>:" },
	{ "\tcall\tuse<my_operator>[abi:v2](int)", "use<my_operator>[abi:v2](int):" },
	{ "\tcall\tbool operator< <int>(int, int)", "bool operator< <int>(int, int):" },
	{ "\tcall\tFoo::operator<[abi:v2](Foo)", "Foo::operator<[abi:v2](Foo):" },
	{ "\tcall\t*Foo::operator<@GOTPCREL(%rip)", "Foo::operator<:" },
	{ "\tjmp\t*foo(,%rax,8)", "foo:" },
	{ '\t.string\t"foo"', false },
	{ "\t.set\tB::B(int, char),B::B(long, char)", "B::B(long, char):" },
	{ "\t.quad\ttypeinfo for foo", false },
	{ "\t.set\tlast,_ZN1AC1Ev", "_ZN1AC2Ev:" },
	{ "\t.set\t_ZN1AC1Ev,_ZN1AC2Ev", "_ZN1AC2Ev:" },
}
local cxx = vim.tbl_map(function(case)
	return case[1]
end, cases)
vim.list_extend(cxx, {
	"clang_name = _ZN1AC2Ev",
	"_ZN1AC2Ev:",
	"\tret",
	"\tret",
	"\tret",
	"\t.comm\tcounter.0,4,4",
	"B::B(long, char):",
	"\tret",
	"tls_flag:",
	'"quoted":',
	"4:",
	"foo:",
	"f(int):",
	"f(int) [clone .cold]:",
	"vtable for Foo:",
	"(anonymous namespace)::f(int):",
	"m(int)::{lambda(int, char)#1}::operator()(int, char) const:",
	"std::cout:",
	"void g<int>(int):",
	"$_0::operator()() const:",
	"operator new[](unsigned long):",
	"Vec::operator<(Vec const&) const:",
	"Vec::operator,(int):",
	"bool operator<<foo>(foo, foo):",
	"bool operator<<(anonymous namespace)::T>(foo):",
	"Vec::operator int&():",
	"total<LinearOperator>:",
	"use<my_operator>[abi:v2](int):",
	"bool operator< <int>(int, int):",
	"Foo::operator<[abi:v2](Foo):",
	"Foo::operator<:",
})
local cbuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(cbuf, 0, -1, false, cxx)
for row, case in ipairs(cases) do
	check("C++ reference " .. case[1], cxx[labels.target(cbuf, row, 1)] or false, case[2])
end
vim.api.nvim_buf_set_lines(cbuf, -1, -1, false, { "4:", "\tjb\t4b" })
check("nearest numeric label", labels.target(cbuf, #cxx + 2, 1), #cxx + 1)

-- Local labels as inline assembly brings them: GCC puts a tab before the first line of a template. The row that each
-- reference means is the one that the assemblers give it.
local function numeral(name, lines, wants)
	local numbered = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(numbered, 0, -1, false, lines)
	for row, want in pairs(wants) do
		check(("%s, %s"):format(name, lines[row]), labels.target(numbered, row, 1) or false, want)
	end
	return numbered
end
numeral("numeric label", {
	"a:",
	"1:\tpause",
	"\tjne 1b",
	"\tjmp 1f",
	"b:",
	"\t1:\tpause",
	"\tjne 1b # 1:",
	"\tnop; jne 1b",
	"\tleaq 1b(%rip), %rax",
	"\tnop #1:; 1: x",
	"\tnop /* 1: */; jmp 1b",
	'\t.string "a; 1: b"',
	"\t.long 1f - ., (1b) - .",
	"\tnop; 1: 2: jmp 1b",
	"\tjmp 2b",
	"\tret # 1b",
}, { [3] = 2, [4] = 6, [7] = 6, [8] = 6, [9] = 6, [11] = 6, [13] = 14, [14] = 14, [15] = 14, [16] = false })
numeral("numeric label", { "1:", '\t.string "a; 1: b"', "\tjmp 1b" }, { [3] = 1 })
numeral("AArch64 numeric label", {
	"a:",
	"1:\tldr w1, [x0]",
	"b:",
	"\t1:\tldr w1, [x0]",
	"\tb.ne 1b",
	"\tcbz x0, 1b // 1:",
	"\tadr x0, 1b",
	"\ttbz w0, #3, 1f; 1: nop",
	"\tret // a; 1: b",
	"\tb 1b",
}, { [5] = 4, [6] = 4, [7] = 4, [8] = 8, [10] = 8 })
local pair = numeral("two numeric references", { "1:", "\t.long 1b, 2f, foo", "2:", "foo:" }, { [2] = 1 })
check("numeric reference under the cursor", labels.target(pair, 2, 12), 3)
check("name beside a numeric reference", labels.target(pair, 2, 17), 4)
numeral("character constant", {
	"1:",
	"\tcmpb $'#', %al; 1: nop",
	"\tjne,pt 1b",
	"\tcmpb $'\"', %al; 1: nop; cmpb $'\"', %al",
	"\tjne 1b",
	"\tcmpb $'\\\"', %al; 1: nop; cmpb $';', %al",
	"\tjne 1b",
	"\tcmpb $'#, %al; 1: nop",
	"\tjne 1b",
	'\t.string "\\"; 1: b"',
	"\tjne 1b",
}, { [3] = 2, [5] = 4, [7] = 6, [9] = 8, [11] = 8 })
local edited = numeral("before an edit", { "1:", "\tnop", "\tjmp 1b" }, { [3] = 1 })
vim.api.nvim_buf_set_lines(edited, 1, 2, false, { "\t1: nop" })
check("numeric label after an edit", labels.target(edited, 3, 1), 2)
-- The first line is from Clang with -masm=intel.
numeral("function called like an instruction with a prefix", {
	"\tlock\t\tadd\tdword ptr [rip + counter], 7",
	"add:",
	"\tlock incl\t(%rax)",
	"inc:",
	"incl:",
	"\tnotrack jmp\t*%rax",
	"jmp:",
	"\trep movsb",
	"movsb:",
	"\tlock; add foo",
	"foo:",
	"\tnop; add $1, foo(%rip)",
	"1:lock add $1, foo(%rip)",
	"lock:",
	"\tcall\tlock",
	"counter:",
}, { [1] = 16, [3] = false, [6] = false, [8] = false, [10] = 11, [12] = 11, [13] = 11, [15] = 14 })
numeral("function called like a prefix", {
	"\txacquire lock xadd\t%eax, counter(%rip)",
	"lock:",
	"\tLOCK add\tdword ptr [rip + counter], 7",
	"LOCK:",
	"\tfs addl\t$1, counter(%rip)",
	"fs:",
	"addl:",
	"\trex.W addl\t$1, counter(%rip)",
	"rex.W:",
	"\t{evex} addl\t$1, counter(%rip)",
	"counter:",
}, { [1] = 11, [3] = 11, [5] = 11, [8] = 11, [10] = 11 })
-- Clang puts neither `ptr` nor `xword` in quotes, but `"offset"` and `"dword"`.
local intel = numeral("symbol called like a word of Intel syntax", {
	"\tadd\teax, dword ptr [rip + counter]",
	"\tmov\teax, dword ptr [rip + ptr]",
	"ptr:",
	"\tfld\txword ptr [rip + counter]",
	"\tcmp\tbyte ptr fs:[rax], 1",
	"xword:",
	"\tjmp\tptr",
	"\tmov\tDWORD PTR ptr[rip], eax",
	"\tcall\txword",
	"\tcall\tptr f<int>(int)",
	"counter:",
	"ptr f<int>(int):",
	"\tadd\teax, DWORD PTR counter[rip]",
	"PTR:",
}, { [13] = 11, [1] = 11, [2] = 3, [4] = 11, [5] = false, [7] = 3, [8] = 3, [9] = 6, [10] = 12 })
check("reference beside `ptr`", labels.reference(intel, 1, "eax, dword ptr [rip + counter]"), "counter")
-- The size of an operand is no symbol, and a symbol called like one is. The cursor can be anywhere on the line.
for size in ("byte word dword fword qword mmword tbyte xword oword xmmword ymmword zmmword"):gmatch("%a+") do
	local sized = vim.api.nvim_create_buf(false, true)
	for text, want in pairs({
		["\tcmp\tbyte ptr [rip + counter], 0"] = 3,
		["\tcmp\tbyte ptr[rip + counter], 0"] = 3,
		["\tcmp\tBYTE PTR counter[rip], 0"] = 3,
		["\tmov\teax, offset byte"] = 2,
		["\tcall\tbyte"] = 2,
		["\tlea\trax, byte[rip]"] = 2,
		["\tmov\trax, qword ptr byte[rip]"] = 2,
		["\tmov\trax, qword ptr [rip + byte]"] = 2,
		["\tmov\tbyte ptr byte[rip], 1"] = 2,
	}) do
		text = text:gsub("byte", size):gsub("BYTE", size:upper())
		vim.api.nvim_buf_set_lines(sized, 0, -1, false, { text, size .. ":", "counter:" })
		local seen = {}
		for col = 1, #text do
			seen[labels.target(sized, 1, col) or 0] = true
		end
		check("symbol called like a size," .. text, vim.inspect(vim.tbl_keys(seen)), ("{ %d }"):format(want))
	end
end
numeral("symbol called like a register", {
	"\taddl\t%eax, counter(%rip)",
	"\tmovl\teax(%rip), %ecx",
	"\tcall\t*%rax",
	"eax:",
	"rax:",
	"rip:",
	"counter:",
	"\tmovl\t%eax, x1(%rip)",
	"x1:",
}, { [1] = 7, [2] = 4, [3] = false, [8] = 9 })
numeral("symbol called like a register of AArch64", {
	"\tstr\tw2, [x9, :lo12:counter]",
	"\tldr\tw2, [x9, :lo12:w2]",
	"\tadd\tw8, w8, w2",
	"\tadrp\tx9, w2",
	"\tbl\tx9",
	"\tblr\tx9",
	"1:\tcbnz\tw2, x9",
	"\t.xword\tx9",
	"\tstp\tx29, x30, [sp, #-16]!",
	"w2:",
	"x9:",
	"sp:",
	"counter:",
}, { [1] = 13, [2] = 10, [3] = false, [4] = 10, [5] = 11, [6] = false, [7] = 11, [8] = 11, [9] = false })
numeral("function called like an instruction", {
	"add:",
	"\taddl\tfoo(%rip), %eax",
	"foo:\tadd\tfoo, %eax",
	"1:\tadd\t%ecx, %eax",
	"\tadd\tfoo(%rip), %eax",
	"\tcall\tadd",
}, { [2] = 3, [4] = false, [5] = 3, [6] = 1 })
-- No jump where the text does not show which label is the nearest, and none from the bytes of a disassembly.
numeral("uncertain", { "1:", "\t.macro m", "1:\tnop", "\t.endm", "\tm", "\tjmp 1b" }, { [6] = false })
numeral("uncertain", { "1:", "\t.rept 2", "\tjmp 1b", "\t.endr", "\tjmp 1b" }, { [3] = false, [5] = 1 })
numeral("uncertain", { "1:", "\tnop; .rept 2", "1:", "\t.endr", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { "1:", "\t.irp x,a,b", "1:", "\t.endr", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { "1:", "\t.irpc x,ab", "1:", "\t.endr", "\tjmp 1b" }, { [5] = false })
for _, condition in ipairs({ "#if X", "#ifdef X", "#ifndef X" }) do
	numeral("uncertain past " .. condition, { "\tjmp 1f", condition, "1:", "#endif" }, { [1] = false })
end
numeral("uncertain", { "1:", "\t.rept 2; jmp 1b; .endr" }, { [2] = false })
numeral("word in column one", { "foo:", "foo x" }, { [2] = 1 })
numeral("uncertain", { "1:", "#if 0", "1:", "#endif", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { "1:", "#ifdef X", "1:", "#else", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { '#include "m.h"', "1:", "X", "\tjmp 1b" }, { [4] = false })
numeral("uncertain", { "1:", "\t.if X", "1:", "\t.endif", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { "1:", "/* a", "1:", "*/", "\tjmp 1b" }, { [5] = false })
numeral("uncertain", { "#define X 1: nop", "1:", "X", "\tjmp 1b" }, { [4] = false })
numeral("uncertain", { "1:", '\t.include "m.s"', "\tjmp 1b" }, { [3] = false })
numeral("disassembly", { "   1:\tc3 1b \tret", "  1f:\tjne    1b <f+0x1b>" }, { [1] = false, [2] = false })

-- Compilers write the names of C++ in more ways than the references above show.
local names = numeral("name", {
	"\taddl\t$1, f(int, char)::n(%rip)",
	"\tcall\tg()",
	"\tcall\tg() volatile",
	"\tcall\tg() &",
	"\tcall\tg() &&",
	"\tcall\tg()::'lambda'(int)::operator()(int) const",
	"\tcall\tg()::'lambda'",
	"\tcall\th(" .. ("int, "):rep(25) .. "int)",
	"\tcall\tx::operator()",
	"\t.comm\tf(int, char)::n,4,4",
	"g():",
	"h(" .. ("int, "):rep(25) .. "int):",
	"g()::'lambda'(int)::operator()(int) const:",
	"x::operator:",
	"g:",
	'"main":',
	'\t.string\t"main"',
	-- `operator` is a function of C.
	"\tcall\toperator new(unsigned long)",
	"operator:",
	"operator new(unsigned long):",
	"\t.set\toperator,g",
	"\tcall\toperator",
	"\tcall\tunsigned long long const* const* f<int>(int)",
	"unsigned long long const* const* f<int>(int):",
	"\tcall\tf()::'lambda'(g)",
	"\tcall\ty::operator()(g)",
}, {
	[1] = 10,
	[2] = 11,
	[3] = false,
	[4] = false,
	[5] = false,
	[6] = 13,
	[7] = false,
	[8] = 12,
	[9] = false,
	[17] = false,
	[18] = 20,
	[22] = 19,
	[23] = 24,
	[25] = false,
	[26] = false,
})
local both = "operator new(unsigned long)"
check("longest name that starts at one place", (labels.reference(names, 18, both)), both)
check("first of two names", (labels.reference(names, 18, "g(), " .. both)), "g()")

-- A chain of second names in the worst order.
local chain = {}
for i = 3000, 1, -1 do
	chain[#chain + 1] = ("\t.set\tx%d,x%d"):format(i, i - 1)
end
chain[#chain + 1] = "x0:"
local clock = vim.uv.hrtime()
local ends = labels.scan(chain)
check("chain of aliases in the worst order is quick", (vim.uv.hrtime() - clock) / 1e9 < 1, true)
check("short chain of aliases", ends.x3, #chain)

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
vim.api.nvim_buf_set_lines(inner, 0, 0, false, { "self: jmp self" })
check("label on its own line", labels.target(inner, 1, 1), nil)
vim.api.nvim_buf_set_lines(inner, 0, 1, false, {})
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
		-- clang -O2, shortened.
		hexnames = {
			text = {
				"deadbeef:                               # @deadbeef",
				"# %bb.0:",
				"\tretq",
				"cafebabe:                               # @cafebabe",
				"\tjmp\tdeadbeef",
			},
			folds = { "1-3 deadbeef  1 insn", "4-5 cafebabe  1 insn" },
		},
		-- GNU objdump --no-show-raw-insn.
		wide = {
			text = { "0000000140001090 <main>:", "140001090:\tpush   %rbp", "140001091:\tret" },
			folds = { "1-3 main  2 insns" },
		},
		-- llvm-objdump of `helper` and part of `pick` in an object file and of `main` there, with a relocation as `-r` adds.
		disassembly = {
			text = {
				"",
				"/src/s.o:\tfile format elf64-x86-64",
				"",
				"Disassembly of section .text:",
				"",
				"0000000000000000 <helper>:",
				"       0:      \tleal\t(,%rdi,8), %eax",
				"       7:      \tsubl\t%edi, %eax",
				"       9:      \taddl\t$0x3, %eax",
				"       c:      \tretq",
				"       d:      \tnopl\t(%rax)",
				"",
				"00000000000000a0 <pick>:",
				"      a0:      \txorl\t%eax, %eax",
				"      a2:      \ttestl\t%edx, %edx",
				"      a4:      \tje\t0xa9 <pick+0x9>",
				"\t\t\ta5: R_X86_64_PLT32\tputs-0x4",
				"",
				"Disassembly of section .text.startup:",
				"",
				"0000000000000000 <main>:",
				"       0:      \tpushq\t%rbp",
				"       1:      \tmovd\t%edi, %xmm6",
			},
			folds = { "6-12 helper  5 insns", "13-18 pick  3 insns", "21-23 main  2 insns" },
		},
		archive = {
			text = {
				"",
				"lib.a(a1.o):\tfile format elf64-x86-64",
				"",
				"Disassembly of section .text:",
				"",
				"0000000000000000 <a>:",
				"       0:      \tleal\t0x1(%rdi), %eax",
				"       3:      \tretq",
				"",
				"lib.a(b1.o):\tfile format elf64-x86-64",
				"",
				"Disassembly of section .text:",
				"",
				"0000000000000000 <b>:",
				"       0:      \tleal\t0x2(%rdi), %eax",
				"       3:      \tretq",
			},
			folds = { "6-9 a  2 insns", "14-16 b  2 insns" },
		},
		-- GNU objdump with bytes, one instruction on two lines, and addresses that leave no margin.
		bytes = {
			text = {
				"0000000140001090 <main>:",
				"140001090:\t55                   \tpush   %rbp",
				"1400010ad:\t66 0f 6f 15 8b 0f 00 \tmovdqa 0xf8b(%rip),%xmm2        # 140002040 <x>",
				"1400010b4:\t00 ",
				"1400010b5:\tc3                   \tret",
			},
			folds = { "1-5 main  3 insns" },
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

	show({ '"main":', "\txor\teax, eax", "\tret" })
	tree.apply(win)
	check("fold of a name that GCC quotes", vim.fn.foldtextresult(1), "main  2 insns")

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

for _, line in ipairs({ "Disassembly of section .text:", "t.o:\tfile format elf64-x86-64" }) do
	check("no instruction in " .. line, asm.parse(line), nil)
end

for line, want in pairs({
	["00000000000142d0 <demo::main>:"] = "demo::main",
	["0000000000015900 <core::ptr::drop_in_place::<(alloc::string::String, u64)>>:"] = "core::ptr::drop_in_place::<(alloc::string::String, u64)>",
	["ffffffff81001300 <helper>:"] = "helper",
	["Disassembly of section .text:"] = false,
	["/path/to/t:\tfile format elf64-x86-64"] = false,
	["t:\tfile format elf64-x86-64"] = false,
	["t:     file format elf64-x86-64"] = false,
	["   142d0:      \tpushq\t%r15"] = false,
	["       a:      \tretq"] = false,
	["40001300:      \tleal\t(,%rdi,8), %eax"] = false,
	["140001300:\tc3                   \tret"] = false,
	["deadbeef:"] = "deadbeef",
	["deadbeef:                               # @deadbeef"] = "deadbeef",
	["deadbeef:                               // @deadbeef"] = "deadbeef",
	["deadbeef0:\t# comment"] = "deadbeef0",
	["cafebabe: ; comment"] = "cafebabe",
	["feedface:  // comment"] = "feedface",
	["facefeed: ret"] = "facefeed",
	["facefeed:\tret"] = "facefeed",
	["facefeed:\tdb 10\t; ten"] = "facefeed",
	["1:\tdec\t%eax"] = "1",
	["Disassembly:"] = "Disassembly",
}) do
	check("name " .. line, labels.name(line) or false, want)
end

-- Real llvm-objdump output, shortened: a linked program, where `pick` has a second function of the same name behind it.
local linked = buffer([[

s:	file format elf64-x86-64

Disassembly of section .plt:

0000000000001030 <puts@plt>:
    1030:      	jmpq	*0x2fca(%rip)           # 0x4000 <_GLOBAL_OFFSET_TABLE_+0x18>

Disassembly of section .text:

0000000000001300 <helper>:
    1300:      	leal	(,%rdi,8), %eax
    130c:      	retq

0000000000001310 <pick>:
    1310:      	subq	$0x18, %rsp
    1317:      	ja	0x1080 <pick.cold>
    133d:      	callq	0x1300 <helper>
    1346:      	addq	$0x18, %rsp
    135b:      	callq	0x1030 <puts@plt>
    13a4:      	je	0x1346 <pick+0x36>

00000000000013b0 <pick>:
    13b0:      	leaq	-0xb7(%rip), %rdi      # 0x1300 <helper>
    13b7:      	leaq	-0x78(%rip), %rdi      # 0x1346 <pick+0x36>
    13be:      	jmp	0x13b7 <pick+0x7>
    13c0:	e8 eb ff ff ff       	call   13b0 <pick>
    13c5:	74 f7                	je     13be <pick+0xe>
    13c7:      	pushq	%rbx]])
for row, want in pairs({
	[7] = false,
	[17] = false,
	[18] = 11,
	[20] = 6,
	[21] = 19,
	[24] = 11,
	[25] = false,
	[26] = 25,
	[27] = 23,
	[28] = 26,
	[29] = false,
	[23] = false,
}) do
	check("address row " .. row, labels.target(linked, row, 1) or false, want)
end

-- An AArch64 object file: every section starts at zero.
local sections = buffer([[

arm.o:	file format elf64-littleaarch64

Disassembly of section .text.f:

0000000000000000 <f>:
       0:      	adrp	x8, 0x0 <f>
       4:      	tbz	w8, #0x3, 0xc <f+0xc>
       8:      	ret
       c:      	ret

Disassembly of section .text.g:

0000000000000000 <g>:
       0:      	b.hs	0x8 <g+0x8>
       4:      	bl	0x0 <g>
       8:      	b	0x10 <g+0x10>
       c:      	bl	0xc <g+0xc>]])
for row, want in pairs({ [7] = false, [8] = 10, [15] = 17, [16] = 14, [17] = false, [18] = false }) do
	check("object file row " .. row, labels.target(sections, row, 1) or false, want)
end
check("a placeholder on AArch64", select(2, labels.target(sections, 18, 1)), true)
check("no placeholder", select(2, labels.target(sections, 16, 1)), nil)

-- gcc -Os, for `one` that ends with a call to a function elsewhere, and g++ -O2 with a call that ends its section.
local unlinked = buffer([[

os.o:	file format elf64-x86-64

Disassembly of section .text:

0000000000000000 <one>:
       0:      	incl	%edi
       2:      	jmp	0x7 <two>

0000000000000007 <two>:
       7:      	callq	0xc <two+0x5>
       c:      	retq

Disassembly of section .text.unlikely:

0000000000000000 <main.cold>:
       0:      	jmp	0x0 <main.cold>
       2:      	callq	0x7 <main.cold+0x7>]])
for _, row in ipairs({ 8, 11, 17, 18 }) do
	local target, placeholder = labels.target(unlinked, row, 1)
	check("placeholder row " .. row, tostring(target) .. tostring(placeholder), "niltrue")
end

-- Two sections of a static program as GNU objdump prints them: the names can count from a symbol of another section.
local other = buffer([[
Disassembly of section .plt:

0000000000401020 <.plt>:
  401020:	push   0xa7fca(%rip)        # 4a8ff0 <_GLOBAL_OFFSET_TABLE_+0x8>
  401028:	jmp    *0xa7fca(%rip)        # 4a8ff8 <_GLOBAL_OFFSET_TABLE_+0x10>

Disassembly of section .text:

0000000000402f10 <main>:
  402f10:	call   401028 <_init+0x28>
  402f15:	jmp    401020 <_init+0x20>
  402f1a:	call   401020 <helper>
  402f1f:	ret]])
for row, want in pairs({ [10] = 5, [11] = 3, [12] = false }) do
	check("other section row " .. row, labels.target(other, row, 1) or false, want)
end

for format, want in pairs({
	["elf64-x86-64"] = false,
	["elf32-i386"] = false,
	["elf32-x86-64"] = false,
	["elf32-iamcu"] = false,
	["coff-x86-64"] = false,
	["coff-i386"] = false,
	["pe-x86-64"] = false,
	["pei-i386"] = false,
	["mach-o 64-bit x86-64"] = false,
	["mach-o 32-bit i386"] = false,
	["binary"] = false,
	["elf64-littleaarch64"] = "uops.info has no ARM measurements",
	["mach-o arm64"] = "uops.info has no ARM measurements",
	["elf64-littleriscv"] = "uops.info has no measurements for elf64-littleriscv",
	["elf64-powerpcle"] = "uops.info has no measurements for elf64-powerpcle",
	["wasm"] = "uops.info has no measurements for wasm",
}) do
	local listing = buffer(("\n/%s.o:\tfile format %s\n\n       0:      \tret"):format(("d/"):rep(150), format))
	check("format " .. format, arm.untimed(listing) or false, want)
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
local riscv_file =
	open_file(buffer("t.o:\tfile format elf64-littleriscv\n\n0000000000000000 <f>:\n      16:      \tret"))
vim.api.nvim_win_set_cursor(0, { 4, 0 })
uops.hover()
check("RISC-V hover", shown, "uops.info has no measurements for elf64-littleriscv")
check("RISC-V file is not drawn", provider.on_win(nil, nil, riscv_file), false)
warned = {}
uops.inline(true)
check("RISC-V inline", table.concat(warned), "uops: uops.info has no measurements for elf64-littleriscv")

local unlinked_file = open_file(unlinked)
vim.api.nvim_win_set_cursor(0, { 8, 0 })
warned = {}
uops.definition()
check("placeholder", table.concat(warned):find("^uops: no jump, the address is this line or the next") ~= nil, true)
check("placeholder keeps the cursor", vim.fn.line("."), 8)
vim.api.nvim_buf_delete(unlinked_file, {})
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
	-- With filetype detection the tree was there already, and `apply` opens the function under the cursor.
	vim.cmd("normal! zM")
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
	check("nothing to demangle", warned[#warned], "uops: no mangled names to replace in this buffer")
	check("nothing to demangle changes nothing", vim.bo.modified, false)
	for _, option in ipairs({ "readonly", "modifiable" }) do
		vim.bo[option] = not vim.bo[option]
		vim.cmd("Uops demangle")
		check("demangle with " .. option, warned[#warned], "uops: this buffer is read-only")
		vim.bo[option] = not vim.bo[option]
	end
end

local _, cached = debug.getupvalue(labels.forget, 1)
check("labels of a buffer", cached[edited] ~= nil, true)
vim.api.nvim_buf_delete(edited, { force = true })
check("labels of a wiped buffer", cached[edited], nil)

local gnu, llvm = vim.fn.executable("c++filt") == 1, vim.fn.executable("llvm-cxxfilt") == 1
if not gnu and not llvm then
	skip("c++filt and llvm-cxxfilt")
else
	local function demangled(old)
		local new
		demangle.lines(old, function(...)
			new = { ... }
		end)
		vim.wait(5000, function()
			return new ~= nil
		end, 1)
		return table.concat(new[1], "\n"), new[2], new[3]
	end
	for name, case in pairs({
		["C++ names"] = {
			{
				'\t.section\t.text._ZN3Foo3barEi,"axG",@progbits,_ZN3Foo3barEi,comdat',
				"\t.type\t_ZN3Foo3barEi, @function",
				"_ZN3Foo3barEi:",
				"\tcall\t_ZlsRSoRK3Foo@PLT",
				"\tmovq\t$_ZTV3Foo+16, (%rdi)",
				"\tjmp\t_ZN3Foo3barEi.cold",
				"\tcallq\t_ZNK3$_0clEv",
				'\tcall\t"_Znwm"@PLT',
				'\t.string\t"_ZN3Foo3barEi"',
				'\t.file\t1 "_ZN3Foo3barEi"',
				'\t.ident\t"_ZN3Foo3barEi"',
			},
			{
				'\t.section\t.text._ZN3Foo3barEi,"axG",@progbits,Foo::bar(int),comdat',
				"\t.type\tFoo::bar(int), @function",
				"Foo::bar(int):",
				"\tcall\toperator<<(std::basic_ostream<char, std::char_traits<char> >&, Foo const&)@PLT",
				"\tmovq\t$vtable for Foo+16, (%rdi)",
				"\tjmp\tFoo::bar(int) [clone .cold]",
				"\tcallq\t$_0::operator()() const",
				'\tcall\t"operator new(unsigned long)"@PLT',
				'\t.string\t"_ZN3Foo3barEi"',
				'\t.file\t1 "_ZN3Foo3barEi"',
				'\t.ident\t"_ZN3Foo3barEi"',
			},
		},
		-- Two destructors of one class, two statics of one name in one function, and a constructor defined elsewhere.
		["C++ names that would be equal"] = {
			{
				"_ZN3FooD0Ev:",
				"_ZN3FooD2Ev:",
				"\t.comm\t_ZZ1fvE1x,4,4",
				'"_ZZ1fvE1x_0":',
				"_ZN3BarC2Ev:",
				"\tcall\t_ZN3BarC1Ev",
				"\tcall\t_ZN3FooD1Ev",
				"_Z1gv:",
			},
			{
				"_ZN3FooD0Ev:",
				"_ZN3FooD2Ev:",
				"\t.comm\t_ZZ1fvE1x,4,4",
				'"_ZZ1fvE1x_0":',
				"_ZN3BarC2Ev:",
				"\tcall\t_ZN3BarC1Ev",
				"\tcall\t_ZN3FooD1Ev",
				"g():",
			},
		},
		-- GCC at -O0. `C5` is the group of both constructors.
		["a constructor of GCC"] = {
			{
				'\t.section\t.text._ZN3FooC2Ei,"axG",@progbits,_ZN3FooC5Ei,comdat',
				"_ZN3FooC2Ei:",
				"\t.set\t_ZN3FooC1Ei,_ZN3FooC2Ei",
				"\tcall\t_ZN3FooC1Ei",
			},
			{
				'\t.section\t.text._ZN3FooC2Ei,"axG",@progbits,_ZN3FooC5Ei,comdat',
				"Foo::Foo(int):",
				"\t.set\tFoo::Foo(int),Foo::Foo(int)",
				"\tcall\tFoo::Foo(int)",
			},
		},
		["C++ names defined elsewhere that would be equal"] = {
			{ "\t.quad\t_ZN1FD1Ev", "\t.quad\t_ZN1FD0Ev", "\t.quad\t_Z1gv" },
			{ "\t.quad\t_ZN1FD1Ev", "\t.quad\t_ZN1FD0Ev", "\t.quad\tg()" },
		},
		["labels in quotes that would be equal"] = {
			{ '"_ZN3FooD0Ev":', '"_ZN3FooD2Ev":', '\tcall\t"_ZN3FooD2Ev"', '"_Z1gv":' },
			{ '"_ZN3FooD0Ev":', '"_ZN3FooD2Ev":', '\tcall\t"_ZN3FooD2Ev"', '"g()":' },
		},
		["two names in quotes for one address"] = {
			{ '"_ZN3BarC2Ev":', '\t.set\t"_ZN3BarC1Ev","_ZN3BarC2Ev"', '\tcall\t"_ZN3BarC1Ev"' },
			{ '"Bar::Bar()":', '\t.set\t"Bar::Bar()","Bar::Bar()"', '\tcall\t"Bar::Bar()"' },
		},
		-- `decltype ({parm#1}<{parm#2}) lt<int, int>(int, int)` has a bracket without a partner.
		["C++ names with an expression"] = {
			{ "_Z5totalI14LinearOperatorE:", "_Z2f2IcENSt9enable_ifIXltstT_Li4EEiE4typeES1_:" },
			{ "total<LinearOperator>:", "_Z2f2IcENSt9enable_ifIXltstT_Li4EEiE4typeES1_:" },
		},
		["two C++ names for one address"] = {
			{ "_ZN3BarC2Ev:", "\t.set\t_ZN3BarC1Ev,_ZN3BarC2Ev", "\tcall\t_ZN3BarC1Ev" },
			{ "Bar::Bar():", "\t.set\tBar::Bar(),Bar::Bar()", "\tcall\tBar::Bar()" },
		},
	}) do
		-- The two tools write these differently.
		local want = table.concat(case[2], "\n")
		want = gnu and want
			or want:gsub("%[clone (%.cold)%]", "(%1)"):gsub("std::basic_ostream<.-> >&", "std::ostream&")
		check("demangle " .. name, (demangled(case[1])), want)
	end
	-- Every operator as a template, `int operator==<int, char>(int, char)`, and nothing in it is a name of its own.
	local codes =
		[[eq ne lt gt le ge ss pl mi ml dv rm eo an or co nt aS pL mI mL dV rM aN oR eO ls rs lS rS aa oo pp mm
		cm pm pt cl ix nw na dl da aw]]
	for op in codes:gmatch("%a+") do
		local name = ("_Z%sIicEiT_T0_"):format(op)
		local text =
			demangled({ name .. ":", "\tleaq\t" .. name .. "(%rip), %rax", "\tcall\t" .. name, "int:", "char:" })
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
		local lines, seen = vim.api.nvim_buf_get_lines(buf, 0, -1, false), {}
		for row = 2, 3 do
			for col = 1, #lines[row] do
				seen[labels.target(buf, row, col) or 0] = true
			end
		end
		check("operator " .. lines[1], text:find("_Z") or vim.inspect(vim.tbl_keys(seen)), "{ 1 }")
		check("operator without syntax " .. lines[1], asm.plain(lines[1]):find("operator%p"), nil)
		check("operand " .. lines[2], #asm.parse(lines[2]).ops, 2)
		check("operand " .. lines[3], asm.parse(lines[3]).ops[1].kind, "rel")
	end
	if vim.fn.executable("rustfilt") == 1 then
		check(
			"Rust and C++ names in one file",
			(demangled({ "_ZN4demo4main17h926b88e422323937E:", "\tcall\t_ZN3Foo3barEi" })),
			"demo::main:\n\tcall\tFoo::bar(int)"
		)
		check(
			"two instances of a Rust function elsewhere",
			(demangled({ "\tcall\t_ZN1f1g17h926b88e422323937E", "\tcall\t_ZN1f1g17h926b88e422323938E" })),
			"\tcall\tf::g\n\tcall\tf::g"
		)
	end

	local spawn, limit, script, both = vim.system, demangle.timeout, nil, true
	local last = llvm and "llvm-cxxfilt" or "c++filt"
	vim.system = function(cmd, ...)
		local fake = cmd[4] == "c++filt" or both and cmd[4] == "llvm-cxxfilt"
		cmd = fake and { "sh", "-c", ('{ %s; } > "$1"'):format(script), cmd[4], cmd[5] } or cmd
		return spawn(cmd, ...)
	end
	demangle.timeout = 200
	for command, want in pairs({
		["kill -9 $$"] = "failed (signal 9)",
		["exit 3"] = "failed (exit code 3)",
		["exit 0"] = "gave no usable output",
		["echo x"] = "gave no usable output",
		["echo x; echo y"] = "gave no usable output",
		["exec sleep 3"] = "did not finish in 0.2 s",
	}) do
		script = command
		local text, err = demangled({ "_Z1gv:" })
		check("c++filt with " .. script, text .. " " .. tostring(err), ("_Z1gv: %s %s"):format(last, want))
	end
	demangle.timeout = limit
	-- The first as in `reference temporary #0 for x`, the last two as in `f() requires { {a < b} -> C, D; }`.
	for _, name in ipairs({
		"a #0 b",
		"a ;b",
		"x //y",
		"f() requires {a < b}",
		"f() requires a, b",
		"operator x)(",
		"decltype ({parm#1}<{parm#2}) lt<int, int>(int, int)",
		"bool Q<&n::operator<>::operator><V<int> >(V<int>)",
		"decltype ((({parm#1}>{parm#2}))+({parm#1}<{parm#2})) ltgt<int, int>(int, int)",
		"std::enable_if<sizeof (char) < 4, int>::type f2<char>(char)",
	}) do
		script = ("printf 'uops\\n%s\\n'"):format(name)
		check("a C++ name that cannot be found again, " .. name, (demangled({ "_Z1:" })), "_Z1:")
	end
	-- The first two are how llvm-cxxfilt writes `operator< <foo>`.
	for _, name in ipairs({
		"bool operator<<foo>(foo, foo)",
		"bool operator<<(anonymous namespace)::T>(foo)",
		"Foo::operator>>=(int)",
		"Foo::operator->()",
		"operator<=>(Foo, Foo)",
		"f<&(operator>(Foo, Foo))>()",
		"decltype ({parm#1}->m) arrow<Foo*>(Foo*)",
		"std::enable_if<(I < 4), int>::type each(int)",
	}) do
		script = ("printf 'uops\\n%s\\n'"):format(name)
		check("a C++ name with brackets of its own, " .. name, (demangled({ "_Z1:" })), name .. ":")
	end
	script = "exit 3"
	local kept = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(kept, 0, -1, false, { "_Z1gv:" })
	vim.api.nvim_win_set_buf(0, kept)
	local notify, said = vim.notify, {}
	vim.notify = function(message)
		said[#said + 1] = message
	end
	demangle.buffer()
	vim.api.nvim_buf_set_lines(kept, -1, -1, false, { "\tret" })
	vim.wait(5000, function()
		return #said > 0
	end, 1)
	vim.wait(50)
	vim.notify = notify
	check(
		"a failed demangler is all the message",
		table.concat(said, "\n"),
		"uops: " .. last .. " failed (exit code 3)"
	)
	local text = table.concat(vim.api.nvim_buf_get_lines(kept, 0, -1, false), "\n")
	check("a failed demangler changes nothing", text, "_Z1gv:\n\tret")
	both = false
	if not (gnu and llvm) then
		skip("c++filt before llvm-cxxfilt")
	else
		for _, command in ipairs({ "cat", "exit 3" }) do
			script = command
			local text, err = demangled({ "_Z1gv:" })
			check("llvm-cxxfilt after c++filt with " .. script, text .. tostring(err), "g():nil")
		end
	end
	vim.system = spawn
	local path = vim.env.PATH
	vim.env.PATH = "/missing"
	local text, err, missing = demangled({ "_Z1gv:" })
	vim.env.PATH = path
	check("without c++filt the names stay", text, "_Z1gv:")
	check("missing c++filt", err, "no c++filt, C++ names stay mangled (install binutils or LLVM)")
	check("missing c++filt is not a failure", missing, true)
	local executable = vim.fn.executable
	vim.fn.executable = function(tool)
		return tool == "rustfilt" and 0 or executable(tool)
	end
	vim.system = function(cmd, ...)
		return spawn({ "sh", "-c", "exit 3" }, ...)
	end
	missing = select(3, demangled({ "_ZN4demo4main17h926b88e422323937E:", "_Z1gv:" }))
	vim.fn.executable, vim.system = executable, spawn
	check("a failure beside a missing tool is one", missing, false)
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
local rustc = "rustc -O -C debuginfo=line-tables-only --emit asm --emit dep-info=o.s.d -o o.s "
local plain = "-S -o o.s -gdwarf-5 -g1 -gno-split-dwarf -Wno-invalid-pch "
local ours = plain .. "-MD -MF o.s.d "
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
	{
		crate,
		"+stable --profile fast",
		"cargo +stable rustc --message-format=json --profile fast " .. cargo_flags,
		vim.fs.joinpath(tmp, "crate"),
	},
	{ crate, "-r", "cargo rustc --message-format=json -r " .. cargo_flags, vim.fs.joinpath(tmp, "crate") },
	{ loose, "--test", rustc .. "--edition=2021 --test " .. loose },
	{ loose, "+stable -- --edition 2015", (rustc:gsub("rustc", "%0 +stable")) .. "--edition 2015 " .. loose },
	{
		write("no main.rs", "fn f() { if let Some(x) = o.filter(|v| *v > 3 && *v < 9) {} }"),
		"",
		rustc .. "--edition=2021 --crate-type=lib --crate-name=no_main " .. tmp .. "/no main.rs",
	},
	{
		write("a-größe.rs", "fn f() {}"),
		"--crate-type=cdylib",
		rustc .. "--edition=2021 --crate-type=cdylib " .. tmp .. "/a-größe.rs",
	},
	{
		write("my.prog.rs", '#![crate_type = "lib"]\n#![crate_name = "foo"]\nfn f() {}'),
		"",
		rustc .. "--edition=2021 " .. tmp .. "/my.prog.rs",
	},
	{ c, "-m32 -DN=1", "cc -O2 " .. ours .. "-m32 -DN=1 -fno-lto " .. c, nil, vim.uv.cwd() },
	{ "/a/b.cpp", "", "c++ -O2 " .. ours .. "-fno-lto /a/b.cpp", nil, vim.uv.cwd() },
	{ "/a/b.hpp", "", "c++ -O2 -x c++ " .. ours .. "-fno-lto /a/b.hpp", nil, vim.uv.cwd() },
	{ "/a/b.py", "", false },
	{ "", "", false },
}) do
	local cmd, cwd, dir = build.command(case[1], vim.split(case[2], " ", { trimempty = true }), "o.s")
	check("command " .. case[1] .. " " .. case[2], cmd and table.concat(cmd, " ") or false, case[3])
	check("cwd " .. case[1] .. " " .. case[2], cwd, case[4])
	check("directory " .. case[1] .. " " .. case[2], dir, case[5])
end

for text, want in pairs({
	["  gcc  -O2\t-c "] = "gcc|-O2|-c",
	[ [[g\ cc -DA="a b" '-DB="c d"' "-DC=\"e\"" -DD=\"f\ g\"]] ] = [[g cc|-DA=a b|-DB="c d"|-DC="e"|-DD="f g"]],
	[ [["a\-b" a\-b 'a\' "\\" "" x''y]] ] = [[a\-b|a-b|a\|\||xy]],
	["$(id) `id` ; $HOME *"] = "$(id)|`id`|;|$HOME|*",
	[ [["open a\]] ] = [[open a\]],
	["gcc \\\n -O2 \\\n-c a\\\nb"] = "gcc|-O2|-c|ab",
	[""] = "",
}) do
	check("words of " .. text, table.concat(compiler.words(text), "|"), want)
end

-- `true`: all of it stays.
for text, want in pairs({
	["-Xclang -fcolor-diagnostics -O2"] = true,
	["-Xarch_host -c -Xlinker -o"] = true,
	["-Xclang -include -Xclang pch.h -Xpreprocessor -DX"] = true,
	["-Xpreprocessor -MMD -Xpreprocessor m.d -Xpreprocessor -DX"] = "-Xpreprocessor -DX",
	["-Xclang -dependency-file -Xclang m.d -Xclang -MT -Xclang m.o -Xclang -sys-header-deps -O1"] = "-O1",
	["-Xclang -MT -Xclang -MF -Xclang -O1"] = "-Xclang -O1",
	["-Xclang -header-include-file -Xclang h.txt -Xclang -MP -O1"] = "-O1",
	["-Wp,-MMD -Wp,m.d -Wp,-MMD -O1 -Wp,m.d,-DX"] = "-O1 -Wp,-DX",
	["-save-stats -save-stats=obj --save-stats=cwd -O1"] = "-O1",
	["-fdeps-file=d -fdeps-target=t -fdeps-format=p1689r5 --lto=thin -O1"] = "-O1",
	["--debug-prefix-map=/p=. --file-prefix-map=/p=. --macro-prefix-map=/p=."] = "-fmacro-prefix-map=/p=. --macro-prefix-map=/p=.",
	["-mllvm -openmp-opt-disable=true -mllvm -opt-bisect-limit=-1"] = true,
	["-I -o -D -c -U -S -include -MD -isystem -flto -x c --param -M --sysroot -E"] = true,
	["-include /p/a.c -DX"] = true,
	["-O2 -Xclang"] = true,
	["-o a.o -MF -c -MT -x -MQ -Xclang -MJ -I -O2"] = "-O2",
	["-dumpdir d --serialize-diagnostics -c -gen-cdb-fragment-path c -fdiagnostics-format msvc -O1"] = "-O1",
	["-O1 -- /p/a.c"] = "-O1",
	["--output=a.o -O1"] = "-O1",
	["-fsyntax-only -O1"] = "-O1",
	["-fcolor-diagnostics -O1"] = "-O1",
	["-fdiagnostics-format=sarif-file -O1"] = "-O1",
	["-fdiagnostics-add-output=sarif:file=x -O1"] = "-O1",
	["--save-temps -save-temps=obj -O1"] = "-O1",
	["-ftime-trace=t.json -O1"] = "-O1",
	["-fopt-info-vec=v.txt -O1"] = "-O1",
	["-fdump-tree-all=t.txt -O1"] = "-O1",
	["-fsave-optimization-record -foptimization-record-file=r.yml -O1"] = "-O1",
	["-fproc-stat-report=p.csv -fprofile-note=n.gcno -O1"] = "-O1",
	["-Wp,-DX,-MMD,f.d,-UY -Wp,-MD,f.d -Wp,-MP,-DZ -Wp,-DA"] = "-Wp,-DX,-UY -Wp,-DZ -Wp,-DA",
	["-fdebug-prefix-map=/p=. -ffile-compilation-dir=. -ffile-prefix-map=/p=."] = "-fmacro-prefix-map=/p=.",
}) do
	local kept = compiler.flags({ words = "cc " .. text, dir = "/p", path = "/p/a.c" })
	check("flags of " .. text, table.concat(kept, " "), "cc " .. (want == true and text or want))
end

-- Whatever is in the entry that would change what is written, or where, goes. The rest stays in its order.
do
	local function database(name, entries)
		return write(name, type(entries) == "string" and entries or vim.json.encode(entries))
	end
	local function command(path, ...)
		local cmd, root, dir, about = build.command(vim.fs.joinpath(tmp, path), { ... }, "o.s")
		return cmd and table.concat(cmd, " ") or root, dir, about
	end
	local at = vim.fs.joinpath(tmp, "db")
	database("db/build/compile_commands.json", {
		"not an entry",
		{ file = "no directory", command = "gcc" },
		{
			directory = "..",
			file = "src/main.c",
			arguments = vim.split(
				"tools/cc -c -Iinc -o main.o -DX=1 -MD -MT x -MFmain.d -MQ y -MP -Wp,-MMD,z --write-dependencies -flto=thin "
					.. "-fwhole-program-vtables -emit-llvm -save-temps=obj -fdiagnostics-color=always -O1 -x c ./src/main.c -g3",
				" "
			),
		},
		{ directory = "..", file = "src/main.c", command = "gcc -O3 -c src/main.c" },
		{
			directory = at,
			file = at .. "/src/widget.cpp",
			command = "g++ -std=c++20 -o w.o -c " .. at .. "/src/widget.cpp",
		},
		{ directory = at, file = at .. "/lib/other.cpp", command = "g++ -DLIB -c lib/other.cpp" },
		{ directory = at, file = at .. "/src/hidden.cc", command = "g++ @all.rsp" },
	})
	local want = at .. "/tools/cc -Iinc -DX=1 -O1 -x c -g3 " .. ours
	local got, dir, about = command("db/src/main.c", "-O3")
	check("entry", got, want .. "-O3 -fno-lto ./src/main.c")
	check("entry runs in its directory", dir, at)
	check("entry has no stand-in", about.source, nil)
	check("entry names its compile_commands.json", about.database, vim.fn.fnamemodify(at, ":~") .. "/build")
	check("an entry is not changed by using it", command("db/src/main.c"), want .. "-fno-lto ./src/main.c")
	check("source file in a response file", command("db/src/hidden.cc"), "g++ @all.rsp " .. ours .. "-fno-lto")

	local widget = "g++ -std=c++20 " .. ours .. "-fno-lto " .. at .. "/src/"
	got, dir, about = command("db/include/widget.hpp")
	check("a header is built in the source file of its name", got, widget .. "widget.cpp")
	check("a header has a stand-in", about.source .. tostring(about.header), "src/widget.cpptrue")
	got, dir, about = command("db/src/new.cpp")
	check("a file without an entry gets the flags of its neighbour", got, widget .. "new.cpp")
	check("borrowed flags have a source", about.source .. tostring(about.header), "src/widget.cppfalse")
	check("the nearest neighbour", command("db/lib/new.cpp"):find("-DLIB", 1, true) ~= nil, true)
	check("a C file gets no C++ flags", command("db/lib/new.c"), want .. "-fno-lto " .. at .. "/lib/new.c")

	-- As clangd does: the nearest directory, and there the file itself before the one in build/.
	database("db/lib/compile_commands.json", { { directory = at, file = "lib/new.c", command = "near -c lib/new.c" } })
	check("the nearest compile_commands.json", command("db/lib/new.c"), "near " .. ours .. "-fno-lto lib/new.c")
	database(
		"db/lib/build/compile_commands.json",
		{ { directory = at, file = "lib/new.c", command = "deep lib/new.c" } }
	)
	check("build/ comes second", command("db/lib/new.c"):find("^near ") ~= nil, true)
	database("db/lib/compile_commands.json", { { directory = at, file = "lib/new.c", command = "newer -c lib/new.c" } })
	check("a regenerated compile_commands.json", command("db/lib/new.c"):find("^newer ") ~= nil, true)

	-- A directory of that name, and a file somebody else could have put there.
	vim.fn.mkdir(tmp .. "/db/src/compile_commands.json", "p")
	check("a directory is no compile_commands.json", command("db/src/main.c"), want .. "-fno-lto ./src/main.c")
	vim.uv.fs_symlink(write("db/src/main.c", ""), tmp .. "/linked.c")
	check("a link to a file with an entry", command("linked.c"), want .. "-fno-lto ./src/main.c")
	local owner, stat = nil, vim.uv.fs_stat
	vim.uv.fs_stat = function(path)
		local found = stat(path)
		if found and vim.fs.basename(path) == "compile_commands.json" then
			found.uid = owner
		end
		return found
	end
	owner = 0
	check("root's compile_commands.json", command("db/src/main.c"), want .. "-fno-lto ./src/main.c")
	owner = vim.uv.getuid() + 1
	got, dir, about = command("db/src/main.c")
	check("another user's compile_commands.json", got:find("^cc %-O2 ") ~= nil, true)
	check("it is reported", about.ignored, vim.fn.fnamemodify(at, ":~") .. "/build/compile_commands.json")
	vim.uv.fs_stat = stat

	-- Which source file stands in for one without an entry.
	local function entries(...)
		return vim.tbl_map(function(file)
			return { directory = tmp .. "/near", file = file, command = "cc -c " .. file }
		end, { ... })
	end
	local files = entries(
		"src/avx512/sum.c",
		"src/avx512/util.c",
		"src/main.c",
		"top.c",
		"src/a/util.cpp",
		"src/b/util.cpp",
		"inc/other.cpp",
		"app/main.cpp",
		"src/json.cpp",
		"pair/one.c",
		"pair/two.c",
		"tie/y/z/f.cpp",
		"even/tests/net/socket.cpp",
		"even/build/mocs_compilation.cpp",
		"even/src/net/socket.cpp",
		"even/src/main.cpp"
	)
	files[#files + 1] = { directory = tmp, file = "near/inc/c/cmake_pch.hxx.cxx", command = "c++ -x c++-header" }
	files[#files + 1] = { directory = tmp, file = "near/inc/c/pch.cpp", arguments = { "c++", "-xc++-header", 3 } }
	files[#files + 1] = { directory = tmp, file = "near/inc/c/pch.h", arguments = { "c++", "-x", "c++-header" } }
	vim.list_extend(files, { 1, true, vim.NIL })
	files[#files + 1] = { directory = tmp, file = "near/null.c", arguments = vim.NIL, command = "null -c near/null.c" }
	database("near/compile_commands.json", files)
	for path, name in pairs({
		["src/avg.c"] = "src/main.c",
		["src/avx512/new.c"] = "src/avx512/sum.c",
		["src/avx/new.c"] = "src/main.c",
		["src/new/util.c"] = "src/main.c",
		["pair/new/two.c"] = "pair/two.c",
		["tie/x/new.cpp"] = "tie/y/z/f.cpp",
		["even/include/net/socket.hpp"] = "even/src/net/socket.cpp",
		["even/include/app.hpp"] = "even/src/main.cpp",
		["even/tests/new.cpp"] = "even/tests/net/socket.cpp",
		["app/json.hpp"] = "src/json.cpp",
		["inc/b/util.hpp"] = "src/b/util.cpp",
		["inc/a/util.hpp"] = "src/a/util.cpp",
		["inc/new.hpp"] = "inc/other.cpp",
		["inc/c/new.hpp"] = "inc/other.cpp",
		["inc/c/pch.h"] = "inc/other.cpp",
	}) do
		check("nearest to " .. path, select(3, command("near/" .. path)).source, name)
	end
	check("arguments of null", command("near/null.c"), "null " .. ours .. "-fno-lto near/null.c")
	local unclear = tmp .. "/lone.h"
	check("a header of a C++ buffer", build.command(unclear, {}, "o.s", false, "cpp")[1], "c++")
	check("a header of a C buffer", build.command(unclear, {}, "o.s", false, "c")[1], "cc")

	vim.env.CC, vim.env.CXX = "ccache 'my cc'", ""
	check("no entries", command("lone.c"), "ccache my cc -O2 " .. ours .. "-fno-lto " .. tmp .. "/lone.c")
	check("empty CXX", command("lone.cc"), "c++ -O2 " .. ours .. "-fno-lto " .. tmp .. "/lone.cc")
	vim.env.CC = "/opt/zig cc"
	check("zig", command("lone.c"), "/opt/zig cc -O2 " .. plain .. "-fno-lto " .. tmp .. "/lone.c")
	vim.env.CC = "ccache zig cc"
	check("zig after a wrapper", command("lone.c"), "ccache zig cc -O2 " .. plain .. "-fno-lto " .. tmp .. "/lone.c")
	vim.env.CC, vim.env.CXX = nil, nil
	database("empty/compile_commands.json", "[]")
	check("empty compile_commands.json", command("empty/a.c"), "cc -O2 " .. ours .. "-fno-lto " .. tmp .. "/empty/a.c")
	for bad, why in pairs({
		['[{"directory": '] = "T_END at byte 17",
		['[{"directory": <<<<'] = "invalid token at byte 16",
		['{"a": 1}'] = "not a list",
		["3"] = "not a list",
		[""] = "T_END at byte 2",
	}) do
		local file = database("bad/compile_commands.json", bad)
		check("broken " .. bad, command("bad/a.c"), vim.fn.fnamemodify(file, ":~") .. ": " .. why)
	end
end

do
	local manifest = vim.uv.fs_realpath(vim.fs.joinpath(tmp, "crate/Cargo.toml"))
	local at = vim.uv.fs_realpath(tmp)
	local function package(targets)
		for i, target in ipairs(targets) do
			local kind, name, src, features = unpack(vim.split(target, " "))
			targets[i] = {
				kind = { kind },
				name = name,
				src_path = vim.fs.joinpath(at, "p", src),
				["required-features"] = features and { features },
			}
		end
		return targets
	end
	local function target(file, targets, from)
		local packages = {
			{ manifest_path = "/other/Cargo.toml", targets = {} },
			{ manifest_path = manifest, targets = package(targets) },
			{
				manifest_path = vim.fs.joinpath(tmp, "loose.rs"),
				name = "app",
				dependencies = { { path = vim.fs.joinpath(tmp, "crate") } },
				targets = package({ "bin main src/x.rs" }),
			},
		}
		local words, others = build.target(vim.fs.joinpath(at, "p", file), { packages = packages }, from or manifest)
		return words and table.concat(words, " "), table.concat(others or {}, ",")
	end
	local _, others = target("src/lib.rs", { "lib m src/lib.rs", "bin a src/main.rs cli" })
	check("the other targets", others, "--bin a --features cli,-p app --bin main")
	_, others = target("src/main.rs", { "lib m src/lib.rs", "bin a src/main.rs", "bin b src/bin/b.rs" })
	check("no other target uses the code of a binary", others, "")
	write("p/src/cli.rs", "")
	write("p/src/bin/one.rs", "")
	write("p/src/bin/two.rs", "pub(crate) mod shared;")
	write("p/tests/it.rs", '#[path = "../deep/helper.rs"]\nmod helper;')
	for file, want in pairs({
		["src/bin/asp04.rs"] = "--bin asp04",
		["src/bin/tool/parse.rs"] = "--bin tool",
		["src/lib.rs"] = "--lib",
		["src/linkedlist.rs"] = "--lib",
		["src/bin/shared.rs"] = "--bin two",
		["examples/demo.rs"] = "--example demo",
		["examples/gated.rs"] = "--example gated --features cli",
		["tests/it.rs"] = "--test it",
		["benches/b.rs"] = "--bench b",
		["deep/helper.rs"] = "--test it",
		["build.rs"] = false,
		["scripts/run.rs"] = "--lib",
	}) do
		local targets = {
			"lib asp src/lib.rs",
			"bin asp04 src/bin/asp04.rs",
			"bin one src/bin/one.rs",
			"bin two src/bin/two.rs",
			"bin tool src/bin/tool/main.rs",
			"example demo examples/demo.rs",
			"example gated examples/gated.rs cli",
			"test it tests/it.rs",
			"bench b benches/b.rs",
			"custom-build build-script-build build.rs",
		}
		check("target of " .. file, target(file, targets) or false, want)
	end
	check("a file beside the first binary", target("shared/x.rs", { "bin a src/main.rs", "bin b src/b.rs" }), "--bin a")
	check("target in another package", target("src/lib.rs", { "lib m src/lib.rs" }, "/elsewhere/Cargo.toml"), nil)
	check(
		"a proc macro is the library",
		target("src/x.rs", { "proc-macro m src/lib.rs", "bin m src/main.rs" }),
		"--lib"
	)
	local both = { "lib m src/lib.rs", "bin m src/main.rs" }
	check("main.rs beside lib.rs", target("src/main.rs", vim.list_slice(both)), "--bin m")
	write("p/src/main.rs", "mod cli;\nmod link;\nfn main() {}")
	check("a module of main.rs", target("src/cli.rs", vim.list_slice(both)), "--bin m")
	write("p/src/lib.rs", "pub mod cli;")
	check("a module of both", target("src/cli.rs", vim.list_slice(both)), "--lib")
	write("elsewhere.rs", "")
	vim.uv.fs_symlink(vim.fs.joinpath(tmp, "elsewhere.rs"), vim.fs.joinpath(tmp, "p/src/link.rs"))
	check("a module that is a link", target("src/link.rs", vim.list_slice(both)), "--bin m")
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
check("strip at both ends", build.strip("\t.section\t.debug_a\n1\n\t.bss\n2\n\t.section\t.debug_b\n3\n"), "\t.bss\n2\n")
check("nothing to strip", build.strip("\n\nnop"), "\n\nnop")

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
-- File 0 names the directory the compiler ran in. Meson runs it in the build directory.
local relative = write("ninja/src/a.c", "int a;")
write("ninja/src/a.h", "")
vim.fn.mkdir(tmp .. "/ninja/build")
vim.uv.fs_symlink(tmp .. "/ninja", tmp .. "/ninja-link")
vim.api.nvim_buf_set_lines(mapped, 0, -1, false, {
	('\t.file\t0 "%s/ninja/build" "../src/a.c"'):format(tmp),
	'\t.file\t1 "../src/a.c"',
	'\t.file\t2 "../src" "a.h"',
	"\t.loc\t1 3 1",
	"\tnop",
	"\t.loc\t2 4 1",
	"\tnop",
})
check("relative to file 0", source.find(mapped, relative, 3), 5)
check("relative directory", source.locate(mapped, 7).path, tmp .. "/ninja/src/a.h")
check("another path to the same file", source.find(mapped, tmp .. "/ninja-link/src/a.c", 3), 5)
-- With a prefix map file 0 is relative itself, and with another one it is a directory that does not exist.
local start = vim.fn.getcwd()
vim.cmd("cd " .. tmp .. "/ninja")
for _, base in ipairs({ "./build", "/missing/build" }) do
	vim.api.nvim_buf_set_lines(mapped, 0, 1, false, { ('\t.file\t0 "%s" "a.c"'):format(base) })
	vim.b[mapped].uops_source = relative
	check("relative paths with file 0 in " .. base, source.locate(mapped, 5).path, relative)
	vim.b[mapped].uops_source = nil
end
vim.cmd("cd " .. start)

local building = "uops: building…"
vim.cmd("filetype on")
-- `cached`: keep the records that let an unchanged build open at once. Most tests swap the tools, not the source.
local function assemble(path, lnum, args, cached)
	for _, record in ipairs(cached and {} or vim.fn.glob(build.dir .. "/*.from", true, true)) do
		vim.fs.rm(record)
	end
	vim.cmd("silent only | hide edit " .. vim.fn.fnameescape(path))
	vim.api.nvim_win_set_cursor(0, { lnum, 0 })
	warned = {}
	vim.cmd("Uops asm " .. (args or ""))
	vim.wait(60000, function()
		return vim.startswith(vim.api.nvim_buf_get_name(0), build.dir)
			or not vim.startswith(warned[#warned] or building, building)
	end, 5)
	-- A longer one makes Neovim wait for ENTER, and the build waits with it. A command to type stays whole.
	for _, message in ipairs(warned) do
		local fits = message:find(":Uops asm", 1, true) or vim.fn.strdisplaywidth(message) <= vim.v.echospace
		check("fits the command line: " .. message, fits and true, true)
	end
	return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), vim.api.nvim_buf_get_name(0)
end
-- How many compilers `action` starts.
local function compilers(action)
	local count, run = 0, vim.system
	vim.system = function(cmd, ...)
		count = count + (vim.list_contains({ "rustc", "cc", "c++", "/bin/sh" }, cmd[1]) and 1 or 0)
		return run(cmd, ...)
	end
	action()
	vim.system = run
	return count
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
	check(label .. " remembers the source file", vim.b.uops_source, path)
	check(label .. " has no debug sections", vim.fn.search([[\.section\s\+"\?\.debug_]], "nw"), 0)
end

-- Types `:Uops asm` for each case: a label, a file, a line and the keys that change it. Only a terminal shows whether
-- Neovim waits for ENTER. Two messages of one command make it wait as well. While it waits it answers nothing but
-- `nvim_get_mode` and `nvim_input`, so the child writes down what it opens. Returns what the terminal showed.
local function typed_in_terminal(cases)
	local socket, shown = vim.fn.tempname(), ""
	local opened = socket .. "-opened"
	local terminal = vim.fn.jobstart({
		vim.v.progpath,
		"--clean",
		"-n",
		"--cmd",
		"set rtp^=" .. vim.fn.getcwd(),
		"-c",
		("lua require('uops').setup({ uarch = {} }) require('uops.build').dir = '%s-out'"):format(socket),
		"-c",
		("autocmd BufWinEnter *.s call writefile([expand('<afile>')], '%s', 'a')"):format(opened),
		"-c",
		("autocmd VimEnter * call serverstart('%s')"):format(socket),
	}, {
		pty = true,
		width = 80,
		height = 24,
		on_stdout = function(_, data)
			shown = shown .. table.concat(data, "\n")
		end,
	})
	vim.wait(5000, function()
		return vim.uv.fs_stat(socket) ~= nil
	end, 20)
	local terminal_nvim = vim.fn.sockconnect("pipe", socket, { rpc = true })
	local function waits()
		return vim.startswith(vim.rpcrequest(terminal_nvim, "nvim_get_mode").mode, "r")
	end
	for i, case in ipairs(cases) do
		local keys = (":hide edit %s<CR>%s%dG"):format(case[2], case[4] or "", case[3])
		vim.rpcrequest(terminal_nvim, "nvim_input", keys)
		-- As typed, not in one go, which hides the prompt.
		vim.wait(200)
		vim.rpcrequest(terminal_nvim, "nvim_input", (":Uops asm %s<CR>"):format(case.args or ""))
		vim.wait(20000, function()
			return vim.fn.filereadable(opened) == 1 and #vim.fn.readfile(opened) == i or waits()
		end, 20)
		local prompt = vim.wait(case.prompt and 5000 or 100, waits, 20)
		local count = vim.fn.filereadable(opened) == 1 and #vim.fn.readfile(opened) or 0
		check(case[1] .. " opens by itself", count, i)
		check(case[1] .. " prompt", prompt, case.prompt or false)
		vim.rpcrequest(terminal_nvim, "nvim_input", "<Esc>")
		vim.wait(100)
	end
	vim.fn.jobstop(terminal)
	return shown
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

	-- Without `main` the file is a library, whose functions nothing calls.
	local body = [[
pub fn generic<T: Copy>(t: T) -> T {
    t
}
// the fn below is cold
#[inline(never)]
pub fn cold(
    n: usize,
) -> usize
where
    usize: Copy,
{
    fn nested(n: usize) -> usize {
        n / 7
    }
    // like fn nested
    nested(n) ^ %d
}
pub struct Unit;
#[cfg(test)]
mod tests {
    #[test]
    fn works() {
        assert_eq!(super::cold(9), 1);
    }
}
#[inline(never)]
pub fn last(n: usize) -> usize {
    n ^ 3
}
pub fn after<T: Copy>(t: T) -> T {
    t
}]]
	local parts = write("parts.rs", body:format(9))
	local nine = assemble(parts, 16)
	landed("a file without main", parts, 16)
	check("a line with code gives no message", #warned, 1)
	local unused = " (unused or inlined, try :Uops asm -C link-dead-code; generic code needs a caller)"
	for lnum, want in pairs({
		[2] = ", showing line N" .. unused,
		[4] = "",
		[7] = "",
		[12] = "",
		[15] = "",
		[18] = ", showing line N",
		[23] = ", showing line N (test code needs :Uops asm --test)",
		[31] = unused,
	}) do
		assemble(parts, lnum, nil, true)
		local told = (warned[1] or ""):gsub("showing line %d+", "showing line N")
		check("message on line " .. lnum, told, want == "" and "" or "uops: no code for line " .. lnum .. want)
	end
	assemble(parts, 31, "-C link-dead-code", true)
	check("the message does not repeat the words", warned[2], "uops: no code for line 31 (generic code needs a caller)")

	local spawn, active = vim.system, nil
	if vim.fn.executable("rustup") == 1 then
		active = vim.fn.system({ "rustup", "show", "active-toolchain" }):match("^%S+")
	end
	vim.env.RUSTUP_TOOLCHAIN = active or "other"
	local function again()
		return compilers(function()
			assemble(parts, 16, nil, true)
		end)
	end
	check("another toolchain is another output", again() .. again(), "10")
	vim.env.RUSTUP_TOOLCHAIN = nil
	check("the first toolchain again", again(), 0)
	-- An update of a toolchain changes a file in the directory of rustup.
	local rustup = vim.env.RUSTUP_HOME or vim.fs.joinpath(vim.uv.os_homedir(), ".rustup")
	vim.env.RUSTUP_HOME = vim.fs.dirname(vim.fs.dirname(write("rustup/update-hashes/nightly", "1")))
	for _, name in ipairs({ "toolchains", "settings.toml" }) do
		vim.uv.fs_symlink(vim.fs.joinpath(rustup, name), vim.fs.joinpath(tmp, "rustup", name))
	end
	local before = again() .. again()
	write("rustup/update-hashes/nightly", "22")
	check("an updated toolchain", before .. again(), "101")
	vim.env.RUSTUP_HOME = rustup

	vim.uv.fs_utime(parts, 1e9, 1e9)
	assemble(parts, 16, nil, true)
	write("parts.rs", body:format(7))
	vim.uv.fs_utime(parts, 1e9, 1e9)
	local seven = assemble(parts, 16, nil, true)
	check("a change that keeps size and time is seen", seven ~= nine, true)
	-- The compiler has read the file, and it is saved once more before the result is there.
	vim.system = function(cmd, opts, done)
		return spawn(
			cmd,
			opts,
			vim.schedule_wrap(function(result)
				write("parts.rs", body:format(9))
				vim.system = spawn
				done(result)
			end)
		)
	end
	write("parts.rs", body:format(7) .. "\n")
	assemble(parts, 16, nil, true)
	check("a file saved during its build is built again", assemble(parts, 16, nil, true) == nine, true)
	vim.cmd("hide edit " .. tmp .. "/unsaved.rs")
	warned = {}
	vim.cmd("Uops asm")
	check("a file that is not on disk", table.concat(warned, "\n"), "uops: save the file first, it is not on disk yet")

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
	write("k.h", "#define K 3")
	local user = write("uses k.c", '#include "k.h"\nint f(int a) {\n\treturn a * K;\n}')
	local three, same = assemble(user, 3)
	check("an unchanged C file is not compiled", compilers(function()
		same = assemble(user, 3, nil, true)
	end) .. tostring(same == three), "0true")
	write("k.h", "#define K 5")
	check("a changed header is compiled", compilers(function()
		same = assemble(user, 3, nil, true)
	end) .. tostring(same ~= three), "1true")
	local odd = write('a b%/jos\\é"/naïve $100%#.c', "int f(int a) {\n\treturn a * 3;\n}")
	assemble(odd, 2)
	landed("cc odd path", odd, 2)
	check(
		"an unchanged file with an odd path is not compiled",
		compilers(function()
			assemble(odd, 2, nil, true)
		end),
		0
	)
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

	-- A lone file is compiled again only when it, or a file it pulls in, changed.
	local part = "#[inline(never)]\npub fn triple(n: usize) -> usize {\n    n.wrapping_mul(3)\n}"
	write("part.rs", part)
	local whole =
		write("whole.rs", 'mod part;\nfn main() {\n    println!("{}", part::triple(std::env::args().count()));\n}')
	local before, again, out = assemble(whole, 3)
	landed("a file with a module", whole, 3)
	check(
		"an unchanged file is not compiled",
		compilers(function()
			again, out = assemble(whole, 3, nil, true)
		end),
		0
	)
	check("an unchanged file opens the same", again == before, true)
	landed("an unchanged file", whole, 3)
	write("part.rs", (part:gsub("%(3%)", "(7)")))
	check("a changed module is compiled", compilers(function()
		again = assemble(whole, 3, nil, true)
	end) .. tostring(again ~= before), "1true")
	vim.fn.writefile({ "# edited" }, out, "a")
	check("an edited output is made again", compilers(function()
		before = assemble(whole, 3, nil, true)
	end) .. tostring(again == before), "1true")
	uops.setup({ demangle = false })
	check("another demangle setting is another output", compilers(function()
		again = select(2, assemble(whole, 3, nil, true))
	end) .. tostring(again ~= out), "1true")
	uops.setup({ demangle = true })
	local spawn = vim.system
	vim.system = function(cmd, ...)
		return spawn(cmd[1] == "rustfilt" and { "sh", "-c", "exit 3" } or cmd, ...)
	end
	local mangled = assemble(whole, 3)
	vim.system = spawn
	check(
		"names that could not be demangled are tried again",
		assemble(whole, 3, nil, true) ~= mangled,
		vim.fn.executable("rustfilt") == 1
	)
end

if vim.fn.executable("cc") == 0 or vim.fn.executable("c++") == 0 then
	skip("compile_commands.json")
else
	-- As Meson writes it: relative paths, from a build directory.
	local main = write("ninja/src/main.c", '#include "k.h"\nint f(int a) {\n\treturn a * K + twice(a) + R;\n}')
	local header = write("ninja/inc/k.h", "#define K 3\nstatic inline int twice(int a) {\n\treturn a * a;\n}\n// end")
	local function configure(flags)
		local cmd = "cc -I../inc @flags.rsp -fdiagnostics-color=always "
			.. flags
			.. " -MD -MF m.d -o m.o -c ../src/main.c"
		local entry = { directory = "build", file = "../src/main.c", command = cmd }
		write("ninja/compile_commands.json", vim.json.encode({ entry }))
	end
	write("ninja/build/flags.rsp", "-DR=1")
	configure("-O2")
	local first = assemble(main, 3)
	landed("compile_commands.json", main, 3)
	local function rebuilt(label, count)
		local text
		check(label, compilers(function()
			text = assemble(main, 3, nil, true)
		end) .. tostring(text ~= first), count .. tostring(count == 1))
		first = text
	end
	rebuilt("nothing changed", 0)
	write("ninja/inc/k.h", "#define K 5\nstatic inline int twice(int a) {\n\treturn a * a;\n}\n// end")
	rebuilt("a changed header from -I", 1)
	write("ninja/build/flags.rsp", "-DR=77")
	rebuilt("a changed response file", 1)
	configure("-O0")
	rebuilt("other flags", 1)
	configure("-O0")
	rebuilt("the same flags again", 0)
	local text = assemble(header, 3)
	landed("a header", header, 3)
	check(
		"a header says what is built",
		vim.startswith(warned[1], building .. " from src/main.c for this header, in "),
		true
	)
	check("and where the flags are from", vim.endswith(warned[1], "/ninja"), true)
	local built = "built from src/main.c, the source file closest to this header"
	assemble(header, 3, nil, true)
	check("so does an unchanged one", table.concat(warned, "\n"), "uops: " .. built)
	assemble(header, 5)
	local nowhere = "uops: no code for line 5 (built from src/main.c)"
	check("a header line without code", warned[#warned], nowhere)
	assemble(header, 5, nil, true)
	check("an unchanged one says it once", table.concat(warned, "\n"), nowhere)
	vim.cmd("silent only | hide edit " .. header)
	vim.api.nvim_buf_set_lines(0, -1, -1, false, { "// unsaved" })
	vim.api.nvim_win_set_cursor(0, { 3, 0 })
	warned = {}
	-- Without the redraw two messages of one command make Neovim wait for ENTER.
	rawset(vim.cmd, "redraw", function()
		warned[#warned + 1] = "redraw"
	end)
	vim.cmd("Uops asm")
	rawset(vim.cmd, "redraw", nil)
	check(
		"and with unsaved changes",
		table.concat(warned, "\n"),
		"redraw\nuops: " .. built .. "\nredraw\nuops: this is the file on disk, without your unsaved changes"
	)
	configure("-O1")
	vim.cmd("silent hide buffer " .. vim.fn.bufnr(header))
	warned = {}
	vim.cmd("Uops asm")
	local named = #warned == 2 and vim.startswith(warned[1], building .. " from src/main.c for this header, in ")
	check("unsaved changes do not hide where the flags are from", named, true)
	vim.wait(5000, function()
		return vim.startswith(vim.api.nvim_buf_get_name(0), build.dir)
	end, 5)
	vim.cmd("silent hide buffer " .. vim.fn.bufnr(header) .. " | edit!")
	check("a header is built in its source file", text:find("\nf:", 1, true) ~= nil, true)

	-- A path longer than the command line, a file without an entry, and flags that another user could have written.
	local deep = ("deep/%s/src/"):format(("directory"):rep(12))
	local listed = write(deep .. "listed.c", "int f(int a) {\n\treturn a * 3;\n}")
	local unlisted = write(deep .. "unlisted.c", "int g(int a) {\n\treturn a * 5;\n}")
	local base = vim.fs.dirname(vim.fs.dirname(listed))
	local entry = { directory = base, file = "src/listed.c", command = "cc -O1 -c src/listed.c" }
	write(base:sub(#tmp + 2) .. "/compile_commands.json", vim.json.encode({ entry }))
	assemble(listed, 2)
	landed("a long path", listed, 2)
	check(
		"a long path is cut in the middle",
		warned[1]:find("^uops: building… with the flags from .+….+$") ~= nil,
		true
	)
	assemble(unlisted, 2)
	landed("a long path without an entry", unlisted, 2)
	check("its message names both", warned[1]:find("with the flags of src/listed.c in .+….+$") ~= nil, true)
	assemble(unlisted, 2, nil, true)
	local flags_of = "uops: built with the flags of src/listed.c, it has none of its own"
	check("an unchanged one names the flags", warned[1], flags_of)
	local inner = "far/" .. ("directory"):rep(12) .. "/a"
	local file = write(inner .. ".c", '#include "a.h"\nint f(int a) {\n\treturn twice(a);\n}')
	entry = { directory = tmp .. "/far", file = file, command = "cc -O1 -c " .. file }
	write("far/compile_commands.json", vim.json.encode({ entry }))
	local above = write(inner .. ".h", "static inline int twice(int a) {\n\treturn a * a;\n}")
	assemble(above, 2)
	assemble(above, 2, nil, true)
	check(
		"a long source file is cut, not the words",
		warned[1]:find("^uops: built from .+….+, the source file closest to this header$") ~= nil,
		true
	)
	local stat = vim.uv.fs_stat
	vim.uv.fs_stat = function(path)
		local found = stat(path)
		if found and vim.fs.basename(path) == "compile_commands.json" then
			found.uid = vim.uv.getuid() + 1
		end
		return found
	end
	assemble(listed, 2)
	landed("another user's compile_commands.json", listed, 2)
	local last = "^uops: ignored .+….+%.json: it belongs to another user$"
	check("and it is reported", warned[#warned]:find(last) ~= nil, true)
	assemble(write(deep .. "broken.c", "int f(int a) {"), 1)
	check("and when the build fails", warned[2]:find(last) ~= nil, true)
	vim.uv.fs_stat = stat
	write(vim.fs.dirname(inner) .. "/compile_commands.json", "[\n<<<<<<< HEAD")
	assemble(above, 2)
	local wrong = "^uops: .+….+/compile_commands%.json: invalid token at byte 3$"
	check("a broken one keeps its name and what is wrong", warned[1]:find(wrong) ~= nil, true)

	typed_in_terminal({
		{ "a build", listed, 2 },
		{ "a command wider than the screen", listed, 2, args = "-DN=" .. ("1"):rep(100) },
		{ "an unsaved file", listed, 2, "Go// x<Esc>" },
		{ "an unsaved header", header, 5, "Go// x<Esc>" },
		{ "an unchanged one", header, 5 },
		{ "an unchanged one with code", header, 3 },
	})

	-- The compiler names both files relative to where it ran.
	write("ninja/inc/k.h", "#define K oops\nstatic inline int twice(int a) {\n\treturn b;\n}")
	assemble(main, 3)
	check("a failed build", warned[#warned], "uops: cc failed (exit code 1)")
	local places = {}
	for _, item in ipairs(vim.fn.getqflist()) do
		if item.valid == 1 and item.text:find("error", 1, true) then
			local name = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.bufname(item.bufnr), ":p"))
			places[#places + 1] = name .. ":" .. item.lnum
		end
	end
	local errors = table.concat(places, " ") .. " "
	check("an error in the header", errors:find(header .. ":3 ", 1, true) ~= nil, true)
	check(
		"an error in the source file",
		errors:find("main.c:3 ", 1, true) ~= nil or errors:find("k.h:1 ", 1, true) ~= nil,
		true
	)
	vim.cmd.cclose()

	local plus = write(
		"ninja-less/a.cpp",
		"template <class T> T f(T a) {\n\treturn a * 3;\n}\nint g(int a) {\n\treturn f(a);\n}"
	)
	assemble(plus, 2)
	landed("C++", plus, 2)
	local lines = demangle.lines
	demangle.lines = nil
	assemble(c, 4)
	demangle.lines = lines
	landed("C without a look at its names", c, 4)

	local shapes = write(
		"shapes.cpp",
		[[
struct V {
	int x;
	__attribute__((noinline)) V operator+(const V &o) const {
		return {x * o.x};
	}
};
template <class T> __attribute__((noinline)) T thrice(T a) {
	return a * 3;
}
int g(int a, V *v) {
	auto f = [](int b) __attribute__((noinline)) {
		return b / 7;
	};
	return thrice(a) + f(a) + (*v + v[1]).x;
}]]
	)
	uops.setup({ demangle = false })
	local mangled = assemble(shapes, 8)
	landed("mangled C++", shapes, 8)
	check("mangled C++ names", mangled:find("\n_Z6thriceIiET_S0_:") ~= nil and not mangled:find("thrice<"), true)
	uops.setup({ demangle = true })
	if vim.fn.executable("c++filt") == 0 and vim.fn.executable("llvm-cxxfilt") == 0 then
		skip("c++filt")
	else
		local readable = assemble(shapes, 8, nil, true)
		for lnum, name in pairs({
			[8] = "int thrice<int>(int)",
			[4] = "V::operator+(V const&) const",
			[12] = "::operator()(",
		}) do
			assemble(shapes, lnum, nil, true)
			landed("C++ line " .. lnum, shapes, lnum)
			local at = tree.at(0, vim.fn.line(".")) or {}
			check("C++ line " .. lnum .. " is in " .. name, tostring(at.name):find(name, 1, true) ~= nil, true)
		end
		vim.fn.search([[^\s\+\(call\|bl\).*thrice<int>]], "w")
		uops.definition()
		check("definition of a template", vim.fn.getline("."), "int thrice<int>(int):")

		local text, runs
		local function again()
			runs = compilers(function()
				text = assemble(shapes, 8, nil, true)
			end)
			return runs
		end
		uops.setup({ demangle = false })
		check("back to mangled C++ names", again() .. tostring(text == mangled), "0true")
		uops.setup({ demangle = true })
		check("back to readable C++ names", again() .. tostring(text == readable), "0true")
		local spawn = vim.system
		vim.system = function(cmd, ...)
			local filter = cmd[4] == "c++filt" or cmd[4] == "llvm-cxxfilt"
			return spawn(filter and { "sh", "-c", "exit 3" } or cmd, ...)
		end
		local notify, level = vim.notify, nil
		vim.notify = function(text, at)
			level = at
			notify(text, at)
		end
		check("a C++ demangler that fails leaves the names", assemble(shapes, 8), mangled)
		vim.notify = notify
		check("that is an error", level, vim.log.levels.ERROR)
		check("and is reported", warned[#warned]:find("filt failed (exit code 3)", 1, true) ~= nil, true)
		vim.system = spawn
		check("then the names are tried again", again() .. tostring(text == readable), "1true")
	end
	-- The name alone says C or C++, depending on the version of Neovim. The buffer knows better.
	local headers = {
		c = write("typed/c.h", "int f(int class) {\n\treturn class * 3;\n}\n// vim: ft=c"),
		cpp = write(
			"typed/cpp.h",
			"template <class T> T f(T a) { return a; }\nint g(int a) { return f(a); }\n// vim: ft=cpp"
		),
	}
	for ft, file in pairs(headers) do
		assemble(file, 2)
		landed("a header of a " .. ft .. " buffer", file, 2)
		vim.env[ft == "c" and "CC" or "CXX"] = "/missing/" .. ft
		assemble(file, 2)
		check("the compiler for " .. ft, table.concat(warned, "\n"), "uops: /missing/" .. ft .. " not found")
		vim.env[ft == "c" and "CC" or "CXX"] = nil
	end
	vim.cmd("silent only | hide edit " .. c)
	check(
		"a C++ file is source code, not a compiled file",
		compilers(function()
			vim.cmd("Uops asm " .. plus)
		end),
		1
	)
	vim.wait(60000, function()
		return warned[#warned] ~= building
	end, 5)

	for text, want in pairs({
		["static int f(int a) { return a; }"] = "the file has no code",
		["#define ONLY 1"] = "the file has no code",
	}) do
		assemble(write("nothing.c", text), 1)
		check("no code in " .. text, warned[#warned]:find(want, 1, true) ~= nil, true)
	end
	assemble(c, 4, "-g0")
	check("no line tables", warned[#warned], "uops: no code for line 4 (built without line tables)")
	assemble(c, 4, "@" .. write("words.rsp", "-DN=1"))
	landed("a response file after asm", c, 4)
	assemble(c, 4, "-flto")
	landed("link-time optimisation", c, 4)

	vim.cmd("silent only | hide edit " .. tmp .. "/unsaved.c")
	warned = {}
	vim.cmd("Uops asm")
	check("a file that is not on disk", table.concat(warned, "\n"), "uops: save the file first, it is not on disk yet")

	-- The compiler has read the file, and it is saved again before the build ends.
	vim.env.CC = "/bin/sh " .. write("slow.sh", 'cc "$@"\nfor last; do :; done\necho "// saved" >> "$last"')
	local racing = write("racing.c", "int f(int a) {\n\treturn a * 3;\n}")
	assemble(racing, 2)
	landed("$CC with several words", racing, 2)
	vim.env.CC = "/bin/sh " .. write("quick.sh", 'exec cc "$@"')
	local function runs()
		local count, run = 0, vim.system
		vim.system = function(...)
			count = count + 1
			return run(...)
		end
		assemble(racing, 2, nil, true)
		vim.system = run
		return count
	end
	check("another $CC is another build", runs(), 1)
	check("the same $CC is not", runs(), 0)
	vim.env.CC = "/bin/sh " .. tmp .. "/slow.sh"
	check("back to the first $CC", runs(), 1)
	check("a file saved during the build is built again", runs(), 1)
	vim.env.CC = nil
	assemble(racing, 2)
	check("nothing changed for a lone file", runs(), 0)
	-- The compiler behind a wrapper: another one in $PATH, then the same link to another one.
	local path, first, second = vim.env.PATH, tmp .. "/first", tmp .. "/second"
	for dir, tool in pairs({ [first] = "cc", [second] = "false" }) do
		vim.fn.mkdir(dir)
		vim.uv.fs_symlink(vim.fn.exepath(tool), dir .. "/mycc")
	end
	vim.env.CC, vim.env.PATH = "env mycc", first .. ":" .. path
	check("a compiler behind a wrapper", runs() .. runs(), "10")
	vim.env.PATH = second .. ":" .. path
	check("another one in $PATH is another build", runs(), 1)
	vim.env.PATH = first .. ":" .. path
	check("the first one again", runs(), 0)
	vim.uv.fs_rename(second .. "/mycc", first .. "/mycc")
	check("a link to another one is another build", runs(), 1)
	vim.cmd.cclose()
	vim.env.CC, vim.env.PATH = nil, path
	-- The compiler does not see them, because some values break it.
	local variables =
		"CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH GCC_EXEC_PREFIX COMPILER_PATH SDKROOT CCC_OVERRIDE_OPTIONS"
	vim.env.CC = "/bin/sh " .. write("unset.sh", "unset " .. variables .. '\nexec cc "$@"')
	runs()
	for name in variables:gmatch("%S+") do
		vim.env[name] = tmp
		check("another $" .. name .. " is another build", runs(), 1)
		vim.env[name] = nil
		check("no $" .. name .. " again", runs(), 0)
	end
	-- What gcc prints when it does not find the profile.
	vim.env.CC = "/bin/sh " .. write("pgo.sh", 'echo "a.c:3:1: warning: [-Wmissing-profile]" >&2\nexec cc "$@"')
	check("without a profile", runs(), 1)
	local profile = "uops: gcc did not find the profile, this code is built without it"
	check("it says so", warned[#warned], profile)
	check("without a profile again", runs() .. tostring(warned[#warned]), "1" .. profile)
	vim.env.CC = nil
	local before = vim.fn.getcwd()
	vim.cmd("cd " .. tmp)
	check("another directory is another build", runs(), 1)
	vim.cmd("cd " .. before)
	vim.env.CC = "/missing/cc -O1"
	assemble(racing, 2)
	check("a compiler that is not there", table.concat(warned, "\n"), "uops: /missing/cc not found")
	vim.env.CC = nil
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
	check("the next line of the same function needs no message", #warned, 1)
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

	local spawned, filtered, spawn = 0, 0, vim.system
	vim.system = function(cmd, ...)
		spawned = spawned + (cmd[1] == "cargo" and cmd[2] == "rustc" and 1 or 0)
		filtered = filtered + (cmd[1] == "rustfilt" and 1 or 0)
		return spawn(cmd, ...)
	end
	assemble(crate, 4)
	check("one compiler run is enough", spawned, 1)
	check("names are demangled", filtered > 0, vim.fn.executable("rustfilt") == 1)
	filtered = 0
	check("an unchanged crate opens the same", assemble(crate, 4, nil, true) == first, true)
	check("an unchanged crate is not demangled again", spawned .. " " .. filtered, "2 0")
	local dir = vim.fs.joinpath(tmp, "crate/target")
	for _, file in
		ipairs(vim.fs.find(function(name)
			return vim.endswith(name, ".s")
		end, { path = dir, type = "file", limit = math.huge }))
	do
		vim.fs.rm(file)
	end
	check("cargo's file deleted", assemble(crate, 4) == first, true)
	check("then the crate is compiled again", spawned, 4)

	-- Before 1.100 cargo gives a cdylib no hash, and with a build directory of its own the file is not where it says.
	write("dynamic/Cargo.toml", '[package]\nname = "dynamic"\nversion = "0.1.0"\n[lib]\ncrate-type = ["cdylib"]')
	write("dynamic/.cargo/config.toml", '[build]\nbuild-dir = "inner"')
	local dynamic = write("dynamic/src/lib.rs", "#[inline(never)]\npub fn f(n: usize) -> usize {\n    n ^ 5\n}")
	spawned = 0
	assemble(dynamic, 3, "-- -C link-dead-code")
	landed("a cdylib", dynamic, 3)
	check("a cdylib is compiled once", spawned, 1)
	assemble(dynamic, 3, "--lib -- -C link-dead-code")
	landed("a cdylib that is named", dynamic, 3)
	check("a cdylib that is named is compiled once", spawned, 2)
	vim.system = spawn

	-- No target has the build script, and cargo cannot emit its assembly.
	local script =
		write("dynamic/build.rs", 'fn main() {\n    println!("cargo::rustc-env=N={}", std::env::args().count());\n}')
	assemble(script, 2)
	landed("a file in no target", script, 2)
	check(
		"a file in no target is reported",
		warned[2],
		"uops: building… with rustc alone, which takes no cargo options"
	)
	typed_in_terminal({ { "a file built with rustc alone", script, 2 } })

	-- Every command fails, and only the words matter.
	local commands = {}
	vim.system = function(cmd, _, done)
		commands[#commands + 1] = table.concat(cmd, " ", 1, 3)
		commands[#commands] = commands[#commands] .. (cmd[7] and " " .. table.concat(cmd, " ", 7, 8) or "")
		done({ code = 1, signal = 0, stdout = "", stderr = "" })
	end
	assemble(crate, 4, "+some --manifest-path other/Cargo.toml")
	vim.system = spawn
	check("cargo is asked with the same words", commands[2], "cargo +some metadata --manifest-path other/Cargo.toml")

	profile('lto = "thin"')
	assemble(crate, 4)
	local advice = (warned[#warned]:match("several assembly files.*try :Uops asm (.*)$"))
	check("thin LTO", advice, "--config profile.release.lto=false")
	assemble(crate, 4, advice)
	landed("thin LTO with the advice", crate, 4)
	vim.fn.writefile(plain, manifest)

	local example = write("crate/examples/ex.rs", program)
	assemble(example, 4)
	landed("example", example, 4)
	assemble(example, 4, "--bin uops-test")
	-- Its assembly was deleted above, so the plugin does not know what cargo read.
	check("wrong target", warned[2], "uops: no code for line 4")

	write("crate/src/main.rs", "fn main() {\n    nope();\n}")
	assemble(crate, 2)
	local entry = vim.iter(vim.fn.getqflist()):find(function(item)
		return item.valid == 1
	end)
	check("cargo error", entry and ("%s:%d"):format(vim.api.nvim_buf_get_name(entry.bufnr), entry.lnum), crate .. ":2")

	-- A library with binaries: cargo builds nothing unless told which target, so the file decides.
	local uses = 'fn main() {\n    let n = std::env::args().count();\n\n    println!("{}", multi::triple(n));\n}'
	local member = '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n%s'
	write("multi/Cargo.toml", member:format("multi", '[workspace]\nmembers = ["user"]'))
	write("multi/user/Cargo.toml", member:format("user", '[dependencies]\nmulti = { path = ".." }'))
	-- From before it joined the workspace.
	write("multi/user/Cargo.lock", "")
	local user = write(
		"multi/user/src/main.rs",
		(uses:gsub("triple%(n%)", "times(n as u32)")) .. "\nfn unused() {\n    main()\n}"
	)
	local lib = write(
		"multi/src/lib.rs",
		"#[inline(never)]\npub fn triple(n: usize) -> usize {\n    n.wrapping_mul(3) ^ 5\n}\n"
			.. "pub fn times<T: Into<u64>>(n: T) -> u64 {\n    (n.into() * 7) ^ 5\n}\npub mod imp;\n"
			.. "#[test]\nfn works() {\n    assert_eq!(triple(std::env::args().count()), 1);\n}"
	)
	local scale =
		"use crate::triple;\n#[inline(never)]\npub fn scale(n: usize) -> usize {\n    triple(n) ^ 9\n}\n#[allow(dead_code)]\nfn unused() {\n    scale(1);\n}"
	local outside = write("multi/kernels/scale.rs", scale)
	write("multi/src/imp.rs", '#[path = "../kernels/scale.rs"]\npub mod scale;')
	local main = write("multi/src/main.rs", uses)
	local other = write("multi/src/bin/other.rs", uses)
	assemble(main, 4)
	landed("main.rs beside a library", main, 4)
	assemble(other, 4)
	landed("src/bin beside a library", other, 4)
	assemble(lib, 3)
	landed("the library beside binaries", lib, 3)
	assemble(lib, 6)
	check(
		"generic code names the other targets",
		warned[#warned],
		"uops: no code for line 6 (unused or inlined, try :Uops asm -- -C link-dead-code;"
			.. " generic, maybe :Uops asm --bin multi or --bin other or -p user --bin user)"
	)
	local shown = typed_in_terminal({ { "a message wider than the screen", lib, 6, prompt = true } })
	local folded, told = shown:find("insns", 1, true), shown:find("no code for line 6", 1, true)
	check("the assembly is on the screen before it", folded and told and folded < told, true)
	assemble(lib, 6, "--release -- -C opt-level=1")
	check(
		"the message keeps the words",
		warned[2]:match("inlined, try (.-);"),
		":Uops asm --release -- -C opt-level=1 -C link-dead-code"
	)
	assemble(lib, 11)
	check("a unit test", warned[2], "uops: no code for line 11 (test code needs :Uops asm --profile bench)")
	assemble(lib, 11, "--profile bench")
	landed("a unit test as the message says", lib, 11)
	assemble(lib, 11, "--release")
	check(
		"a unit test with a profile",
		warned[2],
		"uops: no code for line 11 (test code needs :Uops asm --profile bench, no other profile)"
	)

	assemble(outside, 4)
	landed("a module outside src", outside, 4)
	-- Its name goes through `..` in what cargo read.
	assemble(outside, 8)
	check("a module outside src is known", warned[2]:match("%((.-),"), "unused or inlined")

	local parse = write("multi/src/bin/tool/parse.rs", "pub fn parse(n: usize) -> usize {\n    n ^ 77\n}")
	assemble(parse, 2)
	check("a file that no target has", warned[2], "uops: no code for line 2 (parse.rs is not a file of this target)")
	write(
		"multi/src/bin/tool/main.rs",
		'mod parse;\nfn main() {\n    println!("{}", parse::parse(std::env::args().count()));\n}'
	)
	assemble(parse, 2, nil, true)
	landed("a target that was added", parse, 2)
	-- The code of a member as another one uses it.
	local count = 0
	vim.system = function(cmd, ...)
		count = count + 1
		return spawn(cmd, ...)
	end
	assemble(lib, 6, "-p user --bin user")
	vim.system = spawn
	landed("a package that uses the library", lib, 6)
	check("another package is compiled once", count, vim.fn.executable("rustfilt") == 1 and 2 or 1)
	assemble(main, 4, "--bin other")
	check("a named target is built", warned[2], "uops: no code for line 4 (main.rs is not a file of this target)")
	-- Without a linker's output the plugin does not find what cargo wrote, and has it compiled once more.
	for _, args in ipairs({ "", "-- -C linker=true" }) do
		assemble(user, 7, args)
		check("a member's file " .. args, warned[2]:match("%((.-),"), "unused or inlined")
	end
	count = 0
	vim.system = function(cmd, ...)
		count = count + (cmd[2] == "rustc" and 1 or 0)
		return spawn(cmd, ...)
	end
	assemble(crate, 2, "--manifest-path=" .. tmp .. "/multi/Cargo.toml --bin other")
	vim.system = spawn
	check("another manifest is compiled once", count, 1)
	local renamed = '\n[[bin]]\nname = "again"\npath = "src/bin/other.rs"'
	write("multi/Cargo.toml", member:format("multi", '[workspace]\nmembers = ["user"]' .. renamed))
	assemble(other, 4)
	landed("a target that got another name", other, 4)
	write("multi/user/src/main.rs", "fn main() {\n    nope();\n}")
	assemble(user, 2)
	entry = vim.iter(vim.fn.getqflist()):find(function(item)
		return item.valid == 1
	end)
	check(
		"error in a member",
		entry and ("%s:%d"):format(vim.api.nvim_buf_get_name(entry.bufnr), entry.lnum),
		user .. ":2"
	)
end

if vim.fn.executable("cc") == 0 or vim.fn.executable("llvm-objdump") == 0 then
	skip("llvm-objdump")
else
	local code = write(
		"tool.c",
		[[int one(int a) {
	return a * 3;
}
int shared;
int main(int n, char **v) {
	__sync_fetch_and_add(&shared, 1);
	return one(n);
}]]
	)
	local binary = vim.fs.joinpath(tmp, "my tool")
	local function compile(...)
		local result = vim.system({ "cc", "-O2", "-fno-inline", "-o", binary, code, ... }):wait()
		assert(result.code == 0, result.stderr)
	end
	compile()
	local spawned, spawn, last = 0, vim.system, nil
	vim.system = function(cmd, ...)
		spawned, last = spawned + 1, table.concat(cmd, " ")
		return spawn(cmd, ...)
	end
	local function disassemble(path, names)
		vim.cmd("silent only | hide edit " .. vim.fn.fnameescape(c))
		warned = {}
		vim.cmd("Uops asm " .. path:gsub(" ", "\\ ") .. " " .. (names or ""))
		vim.wait(20000, function()
			return vim.api.nvim_buf_get_name(0) ~= c
				or (warned[#warned] or "uops: disassembling…") ~= "uops: disassembling…"
		end, 5)
		vim.wait(20)
		return vim.api.nvim_buf_get_name(0)
	end
	local function functions()
		return vim.iter(tree.functions(0))
			:map(function(fn)
				return fn.name
			end)
			:totable()
	end

	local whole = disassemble(binary)
	check("binary opens", vim.startswith(whole, build.dir) and vim.bo.filetype, "asm")
	check("binary is attached", vim.b.uops_inline, true)
	check("binary functions", vim.list_contains(functions(), "one") and vim.list_contains(functions(), "main"), true)
	check("binary opens at the top", vim.fn.line("."), 1)
	check("binary is folded", vim.fn.foldclosed(tree.functions(0)[1].first), tree.functions(0)[1].first)
	check("lock is on the line of its instruction", vim.fn.search([[^\s\+\x\+:\s\+lock \+addl\t]], "nw") > 0, true)
	check("disassembler runs", spawned, 1)
	check("disassembler demangles", last, "llvm-objdump -d --no-show-raw-insn --demangle " .. binary)
	vim.cmd("bwipeout!")
	check("same file for an unchanged binary", disassemble(binary), whole)
	check("no second run for an unchanged binary", spawned .. #warned, "10")

	for label, change in pairs({ emptied = { "" }, edited = { "changed" } }) do
		vim.api.nvim_buf_set_lines(0, 0, label == "emptied" and -1 or 1, false, change)
		vim.cmd("silent write")
		spawned = 0
		check(label .. " and saved output is the same file", disassemble(binary), whole)
		check(label .. " and saved output is made again", spawned, 1)
		check(label .. " text is gone", #functions() > 2 and vim.fn.getline(1), "")
	end
	local stat = assert(vim.uv.fs_stat(binary))
	vim.fn.writefile({}, whole)
	vim.uv.fs_utime(whole, stat.mtime.sec, stat.mtime.sec)
	spawned = 0
	disassemble(binary)
	check("an empty output is made again", spawned, 1)

	disassemble(binary, "one main")
	check("named functions", table.concat(functions(), " "), "main one")
	check("cursor on the first name", vim.fn.getline("."):match("<(.*)>:$"), "one")
	check("which is open", vim.fn.foldclosed("."), -1)
	check("the other is closed", vim.fn.foldclosed(6), 6)
	local row = vim.fn.line(".")
	vim.cmd("normal! zM")
	vim.fn.search("one>$")
	uops.definition()
	check("jump by address", vim.fn.line(".") .. " " .. vim.fn.foldclosed("."), row .. " -1")

	uops.setup({ demangle = false })
	check("mangled names are another file", disassemble(binary) ~= whole, true)
	check("no demangling", last, "llvm-objdump -d --no-show-raw-insn " .. binary)
	uops.setup({ demangle = true })
	disassemble(binary, "one a,b")
	check("names with a comma", last:find("--disassemble-symbols=one --disassemble=a,b", 1, true) ~= nil, true)

	disassemble(binary, "nope one")
	check(
		"one of two names missing",
		table.concat(functions(), " ") .. warned[2],
		"oneuops: no function named nope in my tool"
	)
	for args, want in pairs({
		[{ binary, "nope" }] = "uops: no function named nope in my tool",
		[{ code:gsub("c$", "txt") }] = "The file was not recognized",
	}) do
		write("tool.txt", "text")
		check("failure stays " .. want, disassemble(args[1], args[2]), c)
		check(want, warned[2]:find(want, 1, true) ~= nil, true)
		check("one line " .. want, #warned .. #vim.api.nvim_list_wins(), "21")
	end

	spawned = 0
	compile()
	check("a rebuilt binary gets another file", disassemble(binary) ~= whole, true)
	check("a rebuilt binary is disassembled", spawned, 2)

	local limit = build.limit
	build.limit = 1000
	compile()
	check("too large opens nothing", disassemble(binary), c)
	local instead = "uops: over 0 MB of assembly, name functions: :Uops asm %s NAME"
	check("too large", warned[2], instead:format((binary:gsub(" ", "\\ "))))
	local long = vim.fs.joinpath(tmp, "a-tool-with-a-long-name")
	vim.uv.fs_symlink(binary, long)
	disassemble(long)
	check("a command to type is not cut", warned[2], instead:format(long))
	check("too large leaves no file", #vim.fn.glob(build.dir .. "/*.part", false, true), 0)
	check("a function of a large binary", vim.startswith(disassemble(binary, "one"), build.dir), true)
	vim.system = function(_, ...)
		return spawn({ "yes" }, ...)
	end
	disassemble(binary)
	check("a disassembler that never ends is stopped", (warned[2] or ""):find("over 0 MB", 1, true) ~= nil, true)
	build.limit = limit

	-- The disassembler's output arrives in pieces, here cut after a `lock` and in the middle of a line.
	vim.system = function(_, ...)
		local pieces =
			[[printf '\nx:\tfile format elf64-x86-64\n\n0000000000000000 <url=%s>:\n   0:\tlock\n' "$DEBUGINFOD_URLS"
			sleep 0.1; printf '   1:\tdecq\t(%%rax)\n   4:\tre'; sleep 0.1; printf 'tq\n   5:\tlock\n   6:\tincq\t(%%rax)\n']]
		return spawn({ "/bin/sh", "-c", pieces }, ...)
	end
	compile()
	local servers = vim.env.DEBUGINFOD_URLS
	vim.env.DEBUGINFOD_URLS = "https://example.org"
	disassemble(binary)
	vim.env.DEBUGINFOD_URLS = servers
	check(
		"output in pieces, without a debuginfod server",
		table.concat(vim.api.nvim_buf_get_lines(0, 3, -1, false), "\n"),
		"0000000000000000 <url=>:\n   0:\tlock decq\t(%rax)\n   4:\tretq\n   5:\tlock incq\t(%rax)"
	)
	vim.system = spawn

	local executable = vim.fn.executable
	vim.fn.executable = function()
		return 0
	end
	disassemble(binary, "main one")
	vim.fn.executable = executable
	check("no llvm-objdump", table.concat(warned, "\n"), "uops: llvm-objdump not found")
end

for _, path in ipairs({
	"./missing",
	".missing",
	"~missing",
	"/missing",
	"~/missing/file",
	tmp .. "/missing",
	"missing/file",
}) do
	vim.cmd("silent only | hide edit " .. vim.fn.fnameescape(c))
	warned = {}
	vim.cmd("Uops asm " .. path)
	check("no file " .. path, table.concat(warned, "\n"), "uops: no such file: " .. path)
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
local cpp = write("names.cpp", "\n\n\nvoid g();")
local any_cpp = vim.fn.executable("c++filt") == 1 or vim.fn.executable("llvm-cxxfilt") == 1
local executable = vim.fn.executable
vim.fn.executable = function()
	return 0
end
check("the demanglers that are not there", table.concat(demangle.absent(), " "), "rustfilt c++filt llvm-cxxfilt")
vim.fn.executable = executable
for _, case in ipairs({
	{
		loose,
		"_ZN4demo4main17h926b88e422323937E:",
		"uops: no rustfilt, Rust names stay mangled (cargo install rustfilt)",
		vim.fn.executable("rustfilt") == 1,
		vim.fn.executable("rustc") == 1,
	},
	{
		cpp,
		"_Z1gv:",
		"uops: no c++filt, C++ names stay mangled (install binutils or LLVM)",
		any_cpp,
		vim.fn.executable("cc") == 1 and vim.fn.executable("c++") == 1,
	},
}) do
	local path, name, missing, installed, tested = unpack(case)
	script = ([[printf '\t.file 1 "%s"\n%s\n\t.loc 1 4 1\n\tnop\n' > "$2"; echo "x: %s" > "$2.d"]]):format(
		path,
		name,
		path
	)
	vim.fn.executable = function(tool)
		return tool:find(path == loose and "^rustfilt$" or "^[cl].*filt$") and 0 or executable(tool)
	end
	local seen = {}
	local function mangled(args)
		return compilers(function()
			local text = assemble(path, 4, args, true)
			check("without a demangler the names stay", text:find(name, 1, true) ~= nil, true)
			vim.list_extend(seen, warned)
		end)
	end
	check("a demangler that is not there is no reason to build again " .. name, mangled() .. mangled(), "10")
	mangled("-DN=2")
	-- On a machine with the compiler but without the demangler, an earlier test has shown the message already.
	local told = vim.iter(seen):fold(0, function(count, text)
		return count + (text == missing and 1 or 0)
	end)
	check("it is reported once " .. name, told, (installed or not tested) and 1 or 0)
	if path == loose then
		vim.cmd("Uops demangle")
		check("demangle without rustfilt", warned[#warned], missing)
	end
	vim.fn.executable = executable
	check("installing it replaces them " .. name, assemble(path, 4, nil, true):find(name, 1, true) == nil, installed)
end
script = rust_script
local readable = assemble(c, 4):find("\ndemo::main:", 1, true) ~= nil
check("names in the output of a C file", readable, vim.fn.executable("rustfilt") == 1)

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
local typing = vim.fn.jobstart({ vim.v.progpath, "--clean", "-n", "--embed", "--headless" }, { rpc = true })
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
check("then the output opens", vim.startswith(child("return vim.api.nvim_buf_get_name(0)"), build.dir .. "/sum-"), true)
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

local ai = require("uops.ai")
ai.dir = vim.fs.joinpath(tmp, "ai")
-- The clipboard of whoever runs the tests is out of reach from here on.
local clipboard, provider, features = nil, 1, vim.fn.has
vim.g.loaded_clipboard_provider = 1
vim.fn.setreg = function(name, text)
	clipboard = name .. text
end
vim.fn.has = function(feature)
	return feature == "clipboard" and provider or features(feature)
end
local measured = setmetatable({}, {
	__index = function(_, row)
		return row == forms.match(index, asm.parse("\tcqto"), function() end).row and "|||||" or "3|0.50|0.25|1|2|1*p06"
	end,
})
data.get = function(name, _, cb)
	cb(name == "instructions.csv" and index or measured)
end

local function replies()
	return vim.tbl_filter(function(win)
		return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "markdown"
	end, vim.api.nvim_list_wins())
end
local function reply()
	local win = replies()[1]
	return win and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n") or ""
end
-- Runs the command and returns the reply once it contains `want`, or what there is after 10 seconds.
local function ask(line, want)
	warned = {}
	vim.cmd(line)
	vim.wait(10000, function()
		return reply():find(want or "## Definitions.*\n$") ~= nil
	end, 5)
	return reply()
end
local function has(label, text, part, want)
	local found = text:find(part, 1, true) ~= nil
	check("ai " .. label, found == (want ~= false) or ("%s in\n%s"):format(vim.inspect(part), text), true)
end
local function open_asm(path)
	vim.cmd("silent only | hide edit " .. vim.fn.fnameescape(path))
	vim.bo.filetype = "asm"
	vim.wait(1000, function()
		return vim.b.uops_inline ~= nil
	end)
	vim.cmd("normal! zR")
end
local function use(command)
	uops.setup({ ai_command = command })
end
local function shell(code)
	use({ "/bin/sh", "-c", code })
end

write("proj/.git/HEAD", "")
write("proj/a.rs", "fn main() {\n\tlet secret_sauce = 1;\n}")
write("proj2/b.rs", "outside_text")
vim.uv.fs_symlink("/etc/passwd", vim.fs.joinpath(tmp, "proj/link.rs"))
local passwd = vim.fn.readfile("/etc/passwd")[1]
local att_file = write(
	"proj/target/a.s",
	([[
	.file	1 "TMP/proj" "a.rs"
	.file	2 "/etc/passwd"
	.file	3 "TMP/proj/link.rs"
	.file	4 "TMP/proj" "../proj2/b.rs"
	.file	5 "TMP/proj/x\012y.rs"
helper:
	retq
main:
	.loc	1 2 5 prologue_end
	.cfi_startproc
	movq	%rdi, %rax
	.loc	1 2 9
	movq	%rsi, %rcx                      # movl %eax, %eax
	.loc	2 1 1
	movzbl	(%rdi), %edx
	.loc	3 1 1
	cqto
	.loc	4 1 1
	callq	helper
	.loc	5 1 1
	callq	*memcpy@GOTPCREL(%rip)
	.loc	1 0 0
	bogusq	%rax
	jne	.LBB1_9
.LBB1_2:
	jmp	malloc@PLT
	jmp	1f
.LBB1_9:
	callq	*%rax
	.cfi_endproc
data:
	.long	1]]):gsub("TMP", tmp)
)

use({ "cat" })
open_asm(att_file)
local asm_win = vim.api.nvim_get_current_win()
local text = ask("8,27Uops ai")
check("ai keeps the cursor in the assembly", vim.api.nvim_get_current_win(), asm_win)
check("ai opens one window beside it", vim.fn.winnr("l"), 2)
check("ai shows the start of the reply", vim.api.nvim_win_get_cursor(replies()[1])[1], 1)
check("ai starts with the instruction", vim.split(text, "\n")[1], "Explain the following assembly snippet to the user.")
local headings = {}
for heading in text:gmatch("\n## (%u[%l ]+)") do
	headings[#headings + 1] = heading
end
check(
	"ai sections",
	table.concat(headings, ", "),
	"Rules, Reference system, Syntax, Snippet, Instructions used, Definitions, References"
)
has("microarchitecture", text, "uops.info measurements for ZEN4.")
has("AT&T", text, "AT&T syntax: source first, destination last.")
has("line numbers", text, "\n11: \tmovq\t%rdi, %rax\n")
local top = ask("1,12Uops ai")
for _, directive in ipairs({ ".cfi_", ".loc", ".file" }) do
	has("drops " .. directive, top, directive, false)
end
has("source line once per run", text, "a.rs:2: let secret_sauce = 1;\n11: \tmovq\t%rdi, %rax\n13: \tmovq\t%rsi")
has("names /etc/passwd", text, "# /etc/passwd:1\n15:")
has("no text from /etc/passwd or a link to it", text, passwd, false)
has("no text from a sibling directory", text, "outside_text", false)
has("a file name stays on its line", text, "x y.rs:1\n21:")
has("end of the mapping", text, "# no source line\n23: \tbogusq")
has(
	"form",
	text,
	"`movq` → `MOV_89 (R64, R64)` BASE\n`movq` is `mov` with the AT&T size suffix `q`: 64-bit operands.\n"
)
has("measurement", text, "\nZEN4: latency 3, throughput 0.25, uops 1/2, ports 1*p06\n")
check("ai form once", select(2, text:gsub("MOV_89", "")), 1)
has("note", text, "`movzbl` is `movzx` from 8-bit to 32-bit in AT&T spelling.")
has("no measurement", text, "`cqto` is another name for `cqo`.\nZEN4: no uops.info measurement\n")
has("no form", text, "`bogusq`: no uops.info form matches, no uops.info measurement\n")
has("no language server", text, "No language server is attached: definitions not available.")
check(
	"ai references",
	text:match("snippet names%.\n\n(.*)\n\n?$"),
	table.concat({
		"- `helper`: line 6, outside the snippet",
		"- `memcpy`: not defined in this file",
		"- `.LBB1_9`: line 28, outside the snippet",
		"- `malloc`: not defined in this file",
	}, "\n")
)

open_asm(
	write("proj/ended.s", ('\t.file 1 "%s/proj" "a.rs"\n\t.loc 1 2 1\n\tnop\n\t.cfi_endproc\ng:\n\tnop'):format(tmp))
)
has("mapping ends with the function", ask("%Uops ai"), "secret_sauce = 1;\n3: \tnop\n5: g:\n# no source line\n6: \tnop")
open_asm(att_file)

local home = vim.env.HOME
vim.env.HOME = vim.fs.joinpath(tmp, "proj")
has("no text from a home directory under git", ask("8,26Uops ai"), "secret_sauce", false)
vim.env.HOME = "/missing"
has("home directory that does not exist", ask("8,26Uops ai"), "secret_sauce")
vim.env.HOME = home

vim.api.nvim_win_set_cursor(0, { 13, 0 })
local reply_win = replies()[1]
text = ask("Uops ai Find the slow part")
check("ai typed instruction", vim.split(text, "\n")[1], "Find the slow part")
has("function under the cursor", text, "Lines 8 to 30,")
has("label in the snippet", text, "`.LBB1_9`: line 28, inside the snippet")
check("ai reuses the window", vim.inspect(replies()), vim.inspect({ reply_win }))
vim.cmd("normal! zM")
vim.api.nvim_win_set_cursor(0, { 8, 0 })
check("ai fold is closed", vim.fn.foldclosed("."), 8)
has("closed fold", ask("Uops ai"), "Lines 8 to 30,")
vim.cmd("normal! zR")

local sent = 0
local send = ai.send
ai.send = function(...)
	sent = sent + 1
	return send(...)
end
vim.cmd("silent only")
vim.api.nvim_win_set_cursor(0, { 2, 0 })
warned = {}
vim.cmd("Uops ai")
check("ai outside a function", table.concat(warned), "uops: the cursor is not in a function, select the lines to send")
vim.cmd("hide edit " .. loose)
warned = {}
vim.cmd("%Uops ai")
check("ai outside assembly", table.concat(warned), "uops: this is not an assembly buffer")
check("ai then sends nothing", sent .. " " .. #replies(), "0 0")

vim.cmd("hide buffer " .. vim.fn.bufnr(att_file))
check("ai completion", table.concat(vim.fn.getcompletion("Uops ai ", "cmdline")), "")
uops.setup({ ai_keymap = "gA", ai_prompt = "Short." })
vim.bo.filetype = "asm"
vim.wait(1000, function()
	return vim.fn.maparg("gA", "x") ~= ""
end)
vim.api.nvim_win_set_cursor(0, { 11, 0 })
vim.api.nvim_feedkeys("VjjgA", "mx", false)
vim.wait(10000, function()
	return reply():find("## Definitions") ~= nil
end, 5)
has("visual keymap", reply(), "Short.\n\n## Rules")
has("visual keymap sends the selection", reply(), "Lines 11 to 13,")
vim.api.nvim_feedkeys("gA", "mx", false)
vim.wait(10000, function()
	return reply():find("Lines 8 to 30,", 1, true) ~= nil
end, 5)
has("normal keymap", reply(), "Lines 8 to 30,")

-- A file `:Uops asm` wrote is outside the project; the source file it was built from tells the project.
local cached = write("cache/a.s", table.concat(vim.fn.readfile(att_file), "\n"))
open_asm(cached)
has("no project", ask("8,13Uops ai"), "secret_sauce", false)
vim.b.uops_source = vim.fs.joinpath(tmp, "proj/a.rs")
has("project of the built file", ask("8,13Uops ai"), "secret_sauce")

local intel_file = write("intel.s", table.concat(vim.api.nvim_buf_get_lines(intel, 0, -1, false), "\n"))
open_asm(intel_file)
has("Intel", ask("%Uops ai"), "Intel syntax: destination first, source last.")
has("Intel from the rest of the file", ask("6Uops ai"), "Intel syntax: destination first, source last.")
open_asm(write("arm.s", table.concat(vim.api.nvim_buf_get_lines(aarch64, 0, -1, false), "\n") .. "\n\tbl\tmemcpy"))
text = ask("%Uops ai")
has("AArch64", text, "The code is AArch64. uops.info has no ARM measurements, so there are no timings.")
has("AArch64 order", text, "AArch64 syntax: destination first")
has("AArch64 without timings", text, "## Instructions used", false)
has("AArch64 without latencies", text, "latency", false)
has("AArch64 source", text, "// /rust/deps/hashbrown-0.16.1/src/raw/mod.rs:2794\n")
has("AArch64 call", text, "- `memcpy`: not defined in this file")
local detect = cpu.detect
cpu.detect = function()
	return { name = "Old CPU" }
end
uops.setup({ uarch = false })
open_asm(intel_file)
has("unknown CPU", ask("%Uops ai"), "The CPU (Old CPU) is not one uops.info has measured, so there are no timings.")
cpu.detect = detect
uops.setup({ uarch = "ZEN4" })

local stub = data.get
local arrive
data.get = function(name, parse, cb)
	arrive = function()
		stub(name, parse, cb)
	end
	return name == "instructions.csv" and arrive() or nil
end
uops.setup({})
ask("%Uops ai", "collecting")
vim.wait(100)
check("ai waits for the tables", reply(), "uops: collecting the context…")
arrive()
vim.wait(5000, function()
	return reply():find("ZEN4: latency 3", 1, true) ~= nil
end, 5)
has("then has the timings", reply(), "ZEN4: latency 3")
data.get = function(_, _, cb)
	cb(nil, "no network\n")
end
uops.setup({})
sent = 0
check("ai without the tables", ask("%Uops ai", "unavailable"), "uops: nothing sent, uops.info unavailable: no network")
check("ai without the tables sends nothing", sent, 0)
data.get = stub
uops.setup({})

-- A language server that describes every mnemonic but one, `addl` and `addq` alike.
local defined =
	write("lsp.s", "f:\n\taddl\t%eax, %ecx\n\taddq\t%rax, %rcx\n\tnopw\t(%rax)\n\tnop\n\taddq\t%rax, %rcx\n\tretq")
open_asm(defined)
local asked = {}
vim.lsp.start({
	name = "fake",
	cmd = function()
		return {
			request = function(method, params, cb)
				if method == "initialize" then
					cb(nil, { capabilities = { hoverProvider = true } })
				elseif method == "textDocument/hover" then
					local word =
						vim.fn.getline(params.position.line + 1):sub(params.position.character + 1):match("^%a+")
					asked[#asked + 1] = word
					if word == "svc" or word == "madd" then
						cb(nil, word == "madd" and { contents = "madd [ARM]" } or nil)
					elseif word ~= "nop" then
						cb(nil, {
							contents = (word:gsub("^add.", "add"))
								.. " [x86-64]\nWhat it does\n\n\n## Forms\n\nlong list",
						})
					end
				end
				return true, #asked + 1
			end,
			notify = function() end,
			is_closing = function() end,
			terminate = function() end,
		}
	end,
})
vim.wait(1000, function()
	return #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/hover" }) > 0
end)
local started = vim.uv.hrtime()
vim.cmd("%Uops ai")
local blocked = (vim.uv.hrtime() - started) / 1e9
text = ask("echo")
local took = (vim.uv.hrtime() - started) / 1e9
check("ai waits three seconds for definitions", took > 2.9 and took < 4, true)
check("ai does not block Neovim meanwhile", blocked < 1, true)
check("ai asks once per mnemonic", table.concat(asked, " "), "addl addq nop retq")
has(
	"shared definition",
	text,
	"\n`addl`, `addq`\n`````\nadd [x86-64]\nWhat it does\n\n\n## Forms\n\nlong list\n`````\n"
)
has("missing definition", text, "\n`nop`: definition not available\n")
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "\tsvc\t#0", "\tmadd\tx0, x1, x2, x3", "\tadd\tx0, x1, x0", "\tret" })
asked, started = {}, vim.uv.hrtime()
has("x86 definition of an AArch64 instruction", ask("%Uops ai"), "`add`: definition not available")
check("ai stops asking a server that only knows x86", table.concat(asked, " "), "svc madd add")
has("AArch64 definition", reply(), "madd [ARM]")
check("ai does not wait for it", (vim.uv.hrtime() - started) / 1e9 < 2, true)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "f:", "\tnop" })
sent = 0
vim.cmd("%Uops ai")
vim.api.nvim_win_close(replies()[1], true)
vim.wait(3300)
check("ai sends nothing once the window is closed", sent, 0)
vim.bo.modified = false
vim.lsp.get_clients({ bufnr = 0 })[1]:stop(true)

local facts = {
	instruction = "Go.",
	archs = { "ZEN4" },
	origins = {},
	forms = {},
	references = {},
	definitions = { { mnemonic = "add", text = "add\nWhat it does\n\n" .. ("long "):rep(100) } },
}
local whole = ai.prompt({ "\tnop" }, 1, facts, 1e5)
has("definition", whole, "long long")
check("ai at the limit", ai.prompt({ "\tnop" }, 1, facts, #whole), whole)
local short = ai.prompt({ "\tnop" }, 1, facts, #whole - 1)
has("shortened definition", short, "`````\nadd\nWhat it does\n`````")
check("ai above the limit", vim.inspect({ ai.prompt({ "\tnop" }, 1, facts, #short - 1) }), vim.inspect({ nil, #short }))

open_asm(att_file)
text = ask("11,13Uops ai")
use({ "/bin/sh", "-c", 'cat; printf %s "$1"', "sh", "<{prompt}>" })
check("ai prompt as an argument, nothing on stdin", ask("11,13Uops ai", ">$"), "<" .. text .. ">")
local limit, argument_limit = ai.limit, ai.argument_limit
ai.argument_limit = 500
has(
	"argument limit",
	ask("11,13Uops ai", "limit"),
	"bytes, the limit is 500: without `{prompt}` it goes to standard input"
)
use({ "cat" })
ai.limit = 1000
check(
	"ai limit",
	(ask("11,13Uops ai", "limit"):gsub("%d+", "N", 1)),
	"uops: the prompt is N bytes, the limit is 1000: select fewer lines"
)
ai.limit = 20
vim.cmd("silent only")
for _, range in ipairs({ "11,13", "%" }) do
	warned = {}
	vim.cmd(range .. "Uops ai")
	has("selection limit " .. range, table.concat(warned), "bytes, the limit is 20: select fewer lines")
end
check("ai opens nothing for it", #replies(), 0)
ai.limit, ai.argument_limit = limit, argument_limit

use(false)
warned = {}
vim.cmd("11,13Uops ai")
vim.wait(1000, function()
	return #warned > 0
end)
check("ai clipboard", clipboard, "+" .. text)
check(
	"ai clipboard message",
	table.concat(warned),
	("uops: copied the prompt to the clipboard (%d bytes)"):format(#text)
)
check("ai clipboard opens nothing", #replies(), 0)
provider = 0
warned, clipboard = {}, nil
vim.cmd("11,13Uops ai")
vim.wait(1000, function()
	return #warned > 0
end)
check("ai without a clipboard", table.concat(warned), "uops: Neovim has no clipboard provider, see :help clipboard")
check("ai without a clipboard copies nothing", clipboard, nil)

use({ "cat" })
-- Which lines the prompt names, with a boundary at each end of the snippet.
local edges = write("edges.s", "a:\n\tnop\nb:\n\tnop\nc:\n\tjmp\ta\n\tjmp\tb\n\tjmp\tc\n\tjmp\td\nd:\n\tnop\ne:\n\tnop")
open_asm(edges)
text = ask("3,10Uops ai")
for name, want in pairs({
	a = "line 1, outside",
	b = "line 3, inside",
	c = "line 5, inside",
	d = "line 10, inside",
}) do
	has("reference " .. name, text, ("- `%s`: %s the snippet"):format(name, want))
end
has("first line of the snippet excluded", ask("4,9Uops ai"), "- `b`: line 3, outside the snippet")
has("last line of the snippet excluded", reply(), "- `d`: line 10, outside the snippet")

local function references(buf_lines, range)
	open_asm(write("names.s", table.concat(buf_lines, "\n")))
	return ask((range or "%") .. "Uops ai"):match("snippet names%.\n\n(.-)\n*$") or ""
end
check(
	"ai lists every label of a name",
	references({ "\tcallq\ta::show", "\tcallq\tb", "a::show:", "\tnop", "a::show:", "\tnop", "b:", "a::show:" }, "1,2"),
	"- `a::show`: ambiguous, defined on lines 3, 5, 8: the name does not show which one is meant\n"
		.. "- `b`: line 7, outside the snippet"
)
check(
	"ai names a label only where it stands alone",
	references({
		"\tcallq\tcore::ptr::drop_in_place<main>",
		"\tcallq\tcore::{main}::f",
		"\tleaq\tx::f<main>(%rip), %rax",
		"\tjmpq\t*main_2(,%rax,8)",
		"\tjmpq\t*x.main(,%rax,8)",
		"\tjmpq\t*x::g<u8>(,%rax,8)",
		"\tleaq\tenviron(%rip), %rdi",
		"\tmovl\t%eax, counter+4(%rip)",
		"\tmovq\t%xmm0, <a, b>::c(%rip)",
		"\tmovq\tstdout@GOTPCREL(%rip), %rdi",
		"\tmov\trax, qword ptr [rip + tick@GOTPCREL]",
		"\tjmpq\t*core::<a>::g(,%rax,8)",
		"\tmovq\t%rax, %rcx # noted",
		"\tjmp\tshort main",
		"main:",
		"x::g:",
		"<a>::g:",
		"noted:",
	}),
	table.concat({
		"- `core::ptr::drop_in_place<main>`: not defined in this file",
		"- `core::{main}::f`: not defined in this file",
		"- `x::f<main>`: not defined in this file",
		"- `environ`: not defined in this file",
		"- `counter`: not defined in this file",
		"- `<a, b>::c`: not defined in this file",
		"- `stdout`: not defined in this file",
		"- `tick`: not defined in this file",
		"- `main`: line 15, inside the snippet",
	}, "\n")
)
check(
	"ai names what GCC refers to",
	references({
		'\tmov\trax, QWORD PTR "stdout"@GOTPCREL[rip]',
		"\tlea\trax, environ[rip]",
		"\tmovl\tcounter@GOT(%ebx), %eax",
		'\tcall\t[QWORD PTR "puts"@GOTPCREL[rip]]',
		"\tcall\tf(int, char)@PLT",
	}),
	table.concat({
		'- `"stdout"`: not defined in this file',
		"- `environ`: not defined in this file",
		"- `counter`: not defined in this file",
		'- `"puts"`: not defined in this file',
		"- `f(int, char)`: not defined in this file",
	}, "\n")
)
check(
	"ai finds a label in an operand",
	references({
		"\tjmpq\t*.LJTI0_0(,%rax,8)",
		"\tleaq\t<a::B as c::D<u8, u16>>::e(%rip), %rax",
		"\tleaq\tf(int, char)(%rip), %rax",
		".LJTI0_0:",
		"<a::B as c::D<u8, u16>>::e:",
		"f(int, char):",
	}),
	"- `.LJTI0_0`: line 4, inside the snippet\n- `<a::B as c::D<u8, u16>>::e`: line 5, inside the snippet\n"
		.. "- `f(int, char)`: line 6, inside the snippet"
)
check(
	"ai AArch64 references",
	references({
		"\ttbz\tw10, #31, .LBB0_18",
		"\tcbnz\tx10, .LBB0_19",
		"\tadd\tx0, x0, :lo12:table",
		"\tldr\tx0, [x1, :got_lo12:stdout]",
		".LBB0_18:",
		".LBB0_19:",
	}),
	"- `.LBB0_18`: line 5, inside the snippet\n- `.LBB0_19`: line 6, inside the snippet\n"
		.. "- `table`: not defined in this file\n- `stdout`: not defined in this file"
)

check("jump to an operator<", labels.target(buffer("\tcallq\toperator<(A const&)\noperator<(A const&):"), 1, 1), 2)
check(
	"ai demangled references",
	references({
		"\tcallq\tcore[ca6b92032f8209e6]::fmt::write",
		"\tleaq\tmods::split::<'<'>(%rip), %rax",
		"\tcallq\t<fn(u8) -> u8 as mods::Go<u8, u16>>::go",
		"\tcallq\tcore::ops::call_once{{vtable.shim}}",
		"\tcallq\t*dep::apply::<main>@GOTPCREL(%rip)",
		"\tcallq\toperator<(a::P const&, a::P const&)@PLT",
		"operator<(a::P const&, a::P const&):",
		"core:",
		"mods::split::<'<'>:",
		"<fn(u8) -> u8 as mods::Go<u8, u16>>::go:",
		"core::ops::call_once:",
		"main:",
		"mods::split::<'<'>:",
	}),
	table.concat({
		"- `core[ca6b92032f8209e6]::fmt::write`: not defined in this file",
		"- `mods::split::<'<'>`: ambiguous, defined on lines 9, 13: the name does not show which one is meant",
		"- `<fn(u8) -> u8 as mods::Go<u8, u16>>::go`: line 10, inside the snippet",
		"- `core::ops::call_once{{vtable.shim}}`: not defined in this file",
		"- `dep::apply::<main>`: not defined in this file",
		"- `operator<(a::P const&, a::P const&)`: line 7, inside the snippet",
	}, "\n")
)
has("demangled names as they are", reply(), "3: \tcallq\t<fn(u8) -> u8 as mods::Go<u8, u16>>::go\n")

-- The prompt and the jump say the same about every instruction, in compiler output, demangled names and disassemblies.
ai.send = function(_, _, _, _, facts)
	sent = facts.references
end
for _, fixture in ipairs({ vim.fn.bufnr(att_file), inner, linked, sections, unlinked, other }) do
	vim.cmd("silent only | hide buffer " .. fixture)
	vim.bo.filetype = "asm"
	for row, line in ipairs(vim.api.nvim_buf_get_lines(fixture, 0, -1, false)) do
		if asm.parse(line) and not labels.name(line) then
			sent = nil
			vim.cmd(row .. "Uops ai")
			vim.wait(1000, function()
				return sent ~= nil
			end, 1)
			local reference, target, unlinked_target = (sent or { {} })[1] or {}, labels.target(fixture, row, 1)
			check(
				("ai agrees with the jump on %q"):format(line),
				vim.inspect({ (reference.rows or {})[1], reference.unlinked }),
				vim.inspect({ target, unlinked_target })
			)
		end
	end
end
ai.send, sent = send, 0

local listing = write(
	"listing.s",
	[[

s:	file format elf64-x86-64

Disassembly of section .text:

0000000000015000 <core::fmt::write>:
   15000:      	pushq	%r15
   15002:      	retq

0000000000015010 <demo::main>:
   15010:      	pushq	%r15
   15012:      	lock decq	(%rax)
   15016:      	callq	0x15000 <core::fmt::write>
   1501b:      	leaq	0x2e4c(%rip), %rdi      # 0x17178 <writev+0x58f28>
   15022:      	movq	0x2e4c(%rip), %rdi      # 0x18000 <environ>
   15028:      	callq	0x1502d <demo::main+0x1d>
   1502d:      	je	0x15012 <demo::main+0x2>
   1502f:      	callq	0x15040 <demo::main>
   15034:      	jmp	0x15010 <demo::main>

0000000000015040 <demo::main>:
   15040:      	retq]]
)
open_asm(listing)
vim.cmd("normal! zM")
vim.api.nvim_win_set_cursor(0, { 13, 0 })
text = ask("Uops ai")
has("disassembly, function in a closed fold", text, "Lines 10 to 20, each after its line number. This is a disassembly")
vim.cmd("normal! zR")
vim.api.nvim_win_set_cursor(0, { 13, 0 })
check("ai disassembly, inside an open fold", ask("Uops ai"), text)
has("address column", text, "12:    15012:      \tlock decq\t(%rax)\n")
has("disassembly syntax", text, "AT&T syntax: source first")
has("form in a disassembly", text, "`pushq` → `PUSH (R64)` BASE\n")
check("ai lock once", select(2, text:gsub("`decq` →", "")) .. text:match("`decq` → `([%w_]+)"), "1DEC_LOCK")
check(
	"ai references by address",
	text:match("snippet names%.\n\n(.-)\n*$"),
	table.concat({
		"- `core::fmt::write`: line 6, outside the snippet",
		"- `environ`: not defined in this file",
		"- `demo::main+0x1d`: no static target: the address is this instruction or the next, as in an object file before linking",
		"- `demo::main+0x2`: line 12, inside the snippet",
		"- `demo::main`: line 21, outside the snippet",
		"- `demo::main`: line 10, inside the snippet",
	}, "\n")
)
open_asm(write(
	"riscv.s",
	[[
r:	file format elf64-littleriscv

Disassembly of section .text:

ffffffff80000000 <f>:
ffffffff80000000:      	addi	sp, sp, -0x10
ffffffff80000004:      	beqz	a0, 0xffffffff80000000 <f>]]
))
text = ask("%Uops ai")
has("RISC-V", text, "uops.info has no measurements for elf64-littleriscv, so there are no timings.")
has("RISC-V syntax", text, "Not x86, so neither AT&T nor Intel syntax.")
has("RISC-V without timings", text, "## Instructions used", false)
has("RISC-V reference", text, "- `f`: line 5, inside the snippet")
data.get = function(_, _, cb)
	cb(nil, "no network")
end
uops.setup({})
check("ai needs no tables for RISC-V", ask("%Uops ai"), text)
data.get = stub
uops.setup({})
open_asm(write(
	"page.s",
	[[
a.o:	file format elf64-littleaarch64

0000000000000000 <.text>:
       0:      	adrp	x8, 0x11000 <puts@plt>
       4:      	bl	0x4 <.text+0x4>]]
))
check(
	"ai no page of memory, a placeholder without a function name",
	ask("%Uops ai"):match("snippet names%.\n\n(.-)\n*$"),
	"- `.text+0x4`: no static target: the address is this instruction or the next, as in an object file before linking"
)
open_asm(write("kernel.s", "k:\tfile format elf64-x86-64\n\nffffffff81001300 <f>:\nffffffff81001300:      \tretq"))
has("no instruction in a header", ask("%Uops ai"), "`ffffffff81001300`", false)
check("syntax of a row with bytes", asm.syntax({ "    11b8:\t89 c8                \tmov    %ecx,%eax" }), "att")

for _, case in ipairs({
	{ "intel", "\tmov eax, 1", "\tjmp $" },
	{ "intel", "\tmov eax, 1", "len: equ $ - fmt" },
	{ "intel", "\tmov eax, 1", 'fmt: db "%d", 10, 0', 'msg: db "%al", "%cl"' },
	{ "att", "\tmovq\t%rax, foo", "\tpushq\t$1" },
	{ "intel", "\tmov eax, %1" },
	{ "att", "\tcallq\t*foo(%rip)" },
	{ "nil", "\tjne\t.L1", "\tretq", "\tpushq\t$1" },
}) do
	check("syntax of " .. table.concat(case, " | ", 2), tostring(asm.syntax(vim.list_slice(case, 2))), case[1])
end
open_asm(write("jne.s", "f:\n\tmovq\t%rax, %rcx\n.L1:\n\tjne\t.L1\n\tretq"))
has("AT&T from the rest of the file", ask("4,5Uops ai"), "AT&T syntax: source first")
open_asm(write("ret.s", "f:\n\tjne\tf\n\tretq"))
has("unknown syntax", ask("%Uops ai"), "The syntax, AT&T or Intel, could not be determined.")

-- These took 26 and 0.7 seconds with a search of every part of the line.
local wide = "a::Map<" .. ("alloc::vec::Vec<core::option::Option<demo::T>>, "):rep(70) .. "u8>::next"
local slow = { "f:", "\tnop", "tab: db " .. ("0x12, "):rep(3000) .. "0", "\tfoo " .. ("0x12 "):rep(3000) }
for i = 1, 8 do
	slow[#slow + 1] = ("\tleaq\t%s%d(%%rip), %%rax"):format(wide, i)
end
open_asm(
	write(
		"slow.s",
		table.concat(slow, "\n") .. "\n" .. wide .. "8:\n\tjmpq\t*" .. wide .. "9(,%rax,8)\n" .. wide .. "9:"
	)
)
started = vim.uv.hrtime()
vim.cmd("%Uops ai")
check("ai long lines", (vim.uv.hrtime() - started) / 1e9 < 0.4, true)
has("the long name", ask("echo"), "next8`: line 13, inside the snippet")
has("the long name in a table jump", reply(), "next9`: line 15, inside the snippet")

write("proj/other/main.c", "int wrong_file;")
-- Without a newline at the end.
vim.fn.writefile({ "int own_file;", "int second;", "int third;" }, write("proj/own/main.c", ""), "b")
write("proj/.env", "hidden_text")
write("proj/.git/config", "hidden_text")
local relative = write(
	"proj/own/main.s",
	([[
	.file	1 "main.c"
	.file	2 "only_here.c"
	.file	3 "TMP/proj/.env"
	.file	4 "TMP/proj/.git/config"
	.file	5 "TMP/proj/pipe"
f:
	.loc	1 1 1
	nop
	.loc	2 1 1
	nop
	.loc	3 1 1
	nop
	.loc	4 1 1
	nop
	.loc	5 1 1
	nop
	.loc	1 3 1
	nop
	.loc	1 99 1
	nop
	.loc	1 2 1
	nop]]):gsub("TMP", tmp)
)
write("proj/other/only_here.c", "int wrong_file;")
vim.system({ "mkfifo", vim.fs.joinpath(tmp, "proj/pipe") }):wait()
local cwd = vim.fn.getcwd()
vim.fn.chdir(vim.fs.joinpath(tmp, "proj/other"))
open_asm(relative)
check("hover source beside the assembly", source.describe(0, 8)[3], "int own_file;")
check("hover source in the current directory", source.describe(0, 10)[3], "int wrong_file;")
text = ask("%Uops ai")
vim.fn.chdir(cwd)
has("source beside the assembly", text, "main.c:1: int own_file;\n")
has("a later line of it", text, "main.c:3: int third;\n")
has("no source text from the current directory", text, "wrong_file", false)
has("no hidden files", text, "hidden_text", false)
has("names the hidden file", text, ".env:1\n")
has("a pipe is not read", text, "pipe:1\n")
has("a line the source does not have", text, "main.c:99\n")
source.limit = 20
text = ask("%Uops ai")
has("source within the read limit", text, "main.c:1: int own_file;\n")
has("source cut by the read limit", text, "main.c:2\n")
has("source beyond the read limit", text, "main.c:3\n")
source.limit = 2 ^ 24

-- The project is reached through a link, and its files are named by their real path.
vim.uv.fs_symlink(vim.fs.joinpath(tmp, "proj"), vim.fs.joinpath(tmp, "linked"))
open_asm(att_file)
vim.b.uops_source = vim.fs.joinpath(tmp, "linked/a.rs")
has("project behind a link", ask("8,13Uops ai"), "secret_sauce")
vim.b.uops_source = nil
vim.env.HOME = vim.fs.joinpath(tmp, "proj/target")
has("no text from a directory that holds the home directory", ask("8,13Uops ai"), "secret_sauce", false)
vim.env.HOME = home

local origins = source.origins
source.origins = function()
	error("broken\nin two lines")
end
has(
	"an error ends in the reply",
	ask("11Uops ai", "nothing sent"),
	"uops: nothing sent, collecting the context failed: "
)
has("an error is one line", reply(), "broken in two lines")
source.origins = origins
local late = {}
data.get = function(name, parse, cb)
	late[#late + 1] = function()
		stub(name, parse, cb)
	end
end
ai.timeout, sent = 50, 0
uops.setup({})
check(
	"ai does not collect forever",
	ask("11Uops ai", "nothing sent"),
	"uops: nothing sent, the context was not complete after 0.05 seconds"
)
vim.iter(late):each(function(answer)
	answer()
end)
check("ai sends nothing after it gave up", sent, 0)
data.get, ai.timeout = stub, 120000

local nothing = "uops: nothing sent, "
local command_error = nothing .. '`ai_command` must be false or a list of strings such as { "claude", "-p" }'
vim.cmd("silent only")
for _, bad in ipairs({ "cat", true, {}, { "cat", 1 }, { 1 }, { "" }, { "cat", x = 1 } }) do
	uops.setup({ ai_command = bad })
	warned = {}
	vim.cmd("11Uops ai")
	check("ai_command = " .. vim.inspect(bad), table.concat(warned), command_error)
end
use({ "cat" })
for _, bad in ipairs({ false, { "x" } }) do
	uops.setup({ ai_prompt = bad })
	warned = {}
	vim.cmd("11Uops ai")
	check("ai_prompt = " .. vim.inspect(bad), table.concat(warned), nothing .. "`ai_prompt` must be a string")
end
uops.setup({ ai_prompt = "Short." })
open_asm(write("none.s", "\t.text\n\n# note\nf:\nfmt: db 1\n\tnop"))
warned = {}
vim.cmd("1,5Uops ai")
check("ai without an instruction", table.concat(warned), nothing .. "there is no instruction in these lines")
check("ai then opens nothing", #replies(), 0)

-- The directory and the environment keep Claude Code from adding files and git details to the request.
open_asm(att_file)
use({ "/bin/sh", "-c", "pwd; ls -A; echo; env; echo end" })
vim.env.UOPS_TEST = "inherited"
text = ask("11Uops ai", "\nend")
check("ai runs in its own empty directory", vim.split(text, "\n\n")[1], vim.uv.fs_realpath(ai.dir))
has("no file mentions", text, "\nCLAUDE_CODE_DISABLE_ATTACHMENTS=1\n")
has("no git status", text, "\nCLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS=1\n")
has("inherits the environment", text, "\nUOPS_TEST=inherited\n")

vim.wo[replies()[1]].winfixbuf = true
use({ "cat" })
has("a window with a fixed buffer", ask("11Uops ai"), "Lines 11 to 11,")
check("ai keeps the buffer fixed", vim.wo[replies()[1]].winfixbuf, true)

local gate_file, pid_file = vim.fs.joinpath(tmp, "gate"), vim.fs.joinpath(tmp, "pid")
local function alive()
	return vim.uv.kill(tonumber(vim.fn.readfile(pid_file)[1]), 0) == 0
end
local function dies(within)
	return vim.wait(within or 1500, function()
		return not alive()
	end, 5)
end
shell(('printf "caf\\303"; while [ ! -e "%s" ]; do :; done; printf "\\251\\nend"'):format(gate_file))
ask("11Uops ai", "caf")
check("ai streams", reply():sub(1, 3), "caf")
write("gate", "")
check("ai joins the pieces", ask("echo", "end"), "café\nend")
vim.fs.rm(gate_file)

shell("echo partial; echo 'no\n credits' >&2; exit 3")
check(
	"ai failure",
	ask("11Uops ai", "uops:.*credits"),
	"partial\n\n\nuops: `/bin/sh` failed with exit code 3: no credits"
)
shell("kill -9 $$")
check("ai signal", ask("11Uops ai", "signal"), "uops: `/bin/sh` was stopped by signal 9")
shell("exit 0")
check("ai empty reply", ask("11Uops ai", "nothing"), "uops: `/bin/sh` printed nothing")
use({ "/missing/tool" })
check(
	"ai spawn failure",
	ask("11Uops ai", "ENOENT"):match("^uops: `/missing/tool` did not start: ENOENT[^\n]*$") ~= nil,
	true
)

-- The child ignores the first signal and is not the process that was started.
ai.timeout = 300
shell(("trap '' TERM; sleep 30 & echo $! > '%s'; echo partial; echo why >&2; wait"):format(pid_file))
check("ai timeout", ask("11Uops ai", "seconds"), "partial\n\n\nuops: `/bin/sh` did not finish within 0.3 seconds: why")
check("ai timeout kills the children", dies(5000), true)
ai.timeout = 120000
shell(("sleep 30 & echo $! > '%s'; echo partial; wait"):format(pid_file))
ask("11Uops ai", "partial")
check("ai is running", alive(), true)
use({ "cat" })
ask("11Uops ai")
check("a new ai request stops the last one", dies(), true)
shell(("sleep 30 & echo $! > '%s'; echo partial; wait"):format(pid_file))
ask("11Uops ai", "partial")
vim.api.nvim_win_close(replies()[1], true)
check("closing the ai window stops the command", dies(), true)

-- Neovim takes the command with it, also one that ignores SIGTERM. During an autocommand it leaves without VimLeavePre.
local leave = write(
	"leave.lua",
	([[
	vim.opt.rtp:prepend(%q)
	require("uops.data").dir = %q
	require("uops.ai").dir = %q
	local command = { "/bin/sh", "-c", "trap '' TERM HUP; sleep 30 & echo $! > '%s'; echo partial; wait" }
	require("uops").setup({ uarch = {}, ai_command = command })
	vim.cmd.edit(%q)
	vim.bo.filetype = "asm"
	require("uops.data").get = function(_, parse, cb) cb(parse("")) end
	vim.cmd("11Uops ai")
	vim.api.nvim_create_autocmd("VimEnter", { callback = function() vim.wait(30000) end })
	]]):format(vim.o.rtp:match("^[^,]+"), tmp, ai.dir, pid_file, att_file)
)
for _, how in ipairs({ "sighup", "sigterm", "qa!" }) do
	vim.fs.rm(pid_file, { force = true })
	local socket = vim.fs.joinpath(tmp, how .. ".sock")
	local child =
		vim.system({ vim.v.progpath, "-n", "--clean", "--headless", "--listen", socket, "-c", "luafile " .. leave })
	vim.wait(10000, function()
		return vim.fn.getfsize(pid_file) > 0
	end, 5)
	check("ai runs before " .. how, alive(), true)
	if how == "qa!" then
		vim.rpcnotify(vim.fn.sockconnect("pipe", socket, { rpc = true }), "nvim_command", how)
	else
		child:kill(how)
	end
	check("ai ends with Neovim on " .. how, dies(), true)
	child:kill("sigkill")
end

warned = {}
local reported = {}
for _, kind in ipairs({ "start", "ok", "warn", "info", "error" }) do
	vim.health[kind] = function(message)
		reported[#reported + 1] = kind .. " " .. message
	end
end
for command_name, want in pairs({
	cat = "ok cat found",
	["/missing/tool"] = "warn /missing/tool not found: `:Uops ai` cannot send anything",
}) do
	use({ command_name })
	reported = {}
	require("uops.health").check()
	has("health " .. command_name, table.concat(reported, "\n"), want)
end
for _, bad in ipairs({ "cat", {} }) do
	use(bad)
	reported = {}
	require("uops.health").check()
	has("health " .. vim.inspect(bad), table.concat(reported, "\n"), "error `ai_command` must be false or a list")
end
use(false)
vim.env.CXX = "/missing/c++ -O1"
require("uops.health").check()
vim.env.CXX = nil
has("health $CXX", table.concat(reported, "\n"), "warn /missing/c++ not found: `:Uops asm` cannot build C++ files")
has("health clipboard", table.concat(reported, "\n"), "info `ai_command` is false")
local search_path = vim.env.PATH
vim.env.PATH, reported = "/missing", {}
require("uops.health").check()
vim.env.PATH = search_path
has("health without c++filt", table.concat(reported, "\n"), "warn c++filt not found: C++ names stay mangled")
local executable = vim.fn.executable
vim.fn.executable = function(tool)
	return tool == "llvm-cxxfilt" and 1 or 0
end
reported = {}
require("uops.health").check()
vim.fn.executable = executable
has("health with llvm-cxxfilt alone", table.concat(reported, "\n"), "ok llvm-cxxfilt found")

vim.fs.rm(tmp, { recursive = true })

print(("%d/%d passed, %d skipped"):format(total - failed, total, skipped))
os.exit(failed == 0 and 0 or 1)
