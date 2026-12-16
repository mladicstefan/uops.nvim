vim.opt.rtp:prepend(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))

local asm = require("uops.asm")
local cpu = require("uops.cpu")
local data = require("uops.data")
local forms = require("uops.forms")
local labels = require("uops.labels")
local source = require("uops.source")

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

local failed, total = 0, 0
local function check(label, got, want)
	total = total + 1
	if got ~= want then
		failed = failed + 1
		print(("FAIL %s\n  want %s\n  got  %s"):format(vim.inspect(label), want, got))
	end
end

for id, want in pairs(cpus) do
	check(id, table.concat(cpu.resolve(unpack(id)) or {}, " "), want)
end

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

print(("%d/%d passed"):format(total - failed, total))
os.exit(failed == 0 and 0 or 1)
