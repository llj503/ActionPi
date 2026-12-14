#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""JIT dest-index clamp + analysis passes force interpreter.
Root cause candidate: Compile_DestEnable emits stores at
ShaderUnit::TemporaryOffset(dest.GetIndex()) with GetIndex() up to 111
(dest value 0x10..0x7F) -> writes past ShaderUnit on the stack, smashing
surrounding frames (RepeatDrawKey canary trip / LoadVertices slot kill).
The interpreter already drops such writes (dummy dest); mirror that."""
import io, sys

ROOT = "/home/llj503/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/src/video_core/"
ok = True

def patch(path, old, new, tag):
    global ok
    with io.open(path, "r", encoding="utf-8") as f:
        t = f.read()
    if old not in t:
        print("[skip/FAIL?] %s: pattern not found" % tag)
        ok = False
        return
    t = t.replace(old, new, 1)
    with io.open(path, "w", encoding="utf-8") as f:
        f.write(t)
    print("[ok] %s" % tag)

# 1. JIT: drop writes to out-of-range destination registers (match interpreter)
jit = ROOT + "shader/shader_jit_a64_compiler.cpp"
patch(jit, """void JitShader::Compile_DestEnable(Instruction instr, QReg src) {
    DestRegister dest;
    u32 operand_desc_id;""",
"""void JitShader::Compile_DestEnable(Instruction instr, QReg src) {
    DestRegister dest;
    u32 operand_desc_id;
    // azahar-a527 harden: see below, applied after dest is decoded. """, "jit:marker")

# Now insert the real clamp right after dest is assigned (both branches done)
patch(jit, """        operand_desc_id = instr.common.operand_desc_id;
        dest = instr.common.dest.Value();
    }

    SwizzlePattern swiz = {(*swizzle_data)[operand_desc_id]};""",
"""        operand_desc_id = instr.common.operand_desc_id;
        dest = instr.common.dest.Value();
    }

    // azahar-a527 harden: dest values 0x20..0x7F map to temporary indices 16..111.
    // The interpreter drops such writes; the JIT must too, or it stores past
    // ShaderUnit::temporary and smashes the caller's stack frame.
    if (dest.GetIndex() >= 16) {
        return;
    }

    SwizzlePattern swiz = {(*swizzle_data)[operand_desc_id]};""", "jit:dest-clamp")

# 2. pica_core.cpp: the four SmallDraw* analysis helpers use the interpreter
pc = ROOT + "pica/pica_core.cpp"
with io.open(pc, "r", encoding="utf-8") as f:
    lines = f.readlines()
n = 0
for i, ln in enumerate(lines):
    if ln == "    ShaderEngine& engine = EngineForFewVertices();\n" and i < 5000:
        lines[i] = ("    // azahar-a527 harden: analysis passes run the bounds-checked\n"
                    "    // interpreter, never the JIT, against stack-allocated ShaderUnits.\n"
                    "    few_vertices_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);\n"
                    "    ShaderEngine& engine = *few_vertices_engine;\n")
        n += 1
with io.open(pc, "w", encoding="utf-8") as f:
    f.writelines(lines)
print("[ok] picacore: forced interpreter at %d analysis sites" % n)
if n != 4:
    print("[WARN] expected 4 sites, got %d" % n)

print("DONE ok=%s" % ok)
sys.exit(0 if ok else 1)