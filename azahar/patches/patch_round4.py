#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Round 4 hardening:
1) LoadVertices: re-materialize &geometry_pipeline into a volatile local right
   before every SubmitVertex/SubmitIndex call (self-heal against the unidentified
   8-byte writer that zeroes the compiled stack copy of the pointer).
2) Force the bounds-checked interpreter in ALL remaining analysis passes that
   shade small draws against stack ShaderUnits (only LoadVertices keeps the JIT).
3) Interpreter: skip EMIT/SETEMIT when emitter_ptr is null (release-safe).
4) GeometryEmitter::Emit: clamp vertex_id < buffer.size(); zero-init members."""
import io, sys

ROOT = "/home/llj503/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/src/video_core/"
ok = True

def patch(path, old, new, tag, count=1):
    global ok
    with io.open(path, "r", encoding="utf-8") as f:
        t = f.read()
    if old not in t:
        print("[skip/FAIL] %s: pattern not found" % tag)
        ok = False
        return
    t = t.replace(old, new, count)
    with io.open(path, "w", encoding="utf-8") as f:
        f.write(t)
    print("[ok] %s" % tag)

pc = ROOT + "pica/pica_core.cpp"

# 1. self-healing SubmitVertex call
patch(pc, """        // Send to geometry pipeline
        geometry_pipeline.SubmitVertex(vs_output);""",
"""        // Send to geometry pipeline
        // azahar-a527 harden: an unidentified writer once zeroed the compiled
        // stack copy of &geometry_pipeline (bad-this SIGSEGV). Re-materialize it
        // through a volatile local immediately before the call so a stale slot
        // can never be used; a hit inside the tiny window is caught by the
        // bad-this guard in GeometryPipeline::SubmitVertex.
        {
            GeometryPipeline* volatile gp = &geometry_pipeline;
            gp->SubmitVertex(vs_output);
        }""", "1a:selfheal-submitvertex")

# self-healing SubmitIndex call
patch(pc, """                geometry_pipeline.SubmitIndex(vertex);""",
"""                {
                    GeometryPipeline* volatile gp = &geometry_pipeline;
                    gp->SubmitIndex(vertex);
                }""", "1b:selfheal-submitindex")

# 2. force interpreter at every remaining EngineForFewVertices site except LoadVertices
with io.open(pc, "r", encoding="utf-8") as f:
    lines = f.readlines()
n = 0
for i, ln in enumerate(lines):
    if i > 6700:  # LoadVertices keeps the JIT (real render path)
        continue
    if ln == "    ShaderEngine& engine = EngineForFewVertices();\n":
        lines[i] = ("    // azahar-a527 harden: analysis passes use the bounds-checked interpreter\n"
                    "    few_vertices_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);\n"
                    "    ShaderEngine& engine = *few_vertices_engine;\n")
        n += 1
    elif ln == "    ShaderEngine& engine = mesh ? *shader_engine : EngineForFewVertices();\n":
        lines[i] = ("    // azahar-a527 harden: analysis pass, interpreter only\n"
                    "    (void)mesh;\n"
                    "    few_vertices_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);\n"
                    "    ShaderEngine& engine = *few_vertices_engine;\n")
        n += 1
with io.open(pc, "w", encoding="utf-8") as f:
    f.writelines(lines)
print("[ok] 2: interpreter forced at %d more analysis sites" % n)

# 3. interpreter EMIT/SETEMIT guards
si = ROOT + "shader/shader_interpreter.cpp"
patch(si, """            case OpCode::Id::EMIT: {
                auto* emitter = state.emitter_ptr;
                ASSERT_MSG(emitter, \"execute EMIT on VS\");""",
"""            case OpCode::Id::EMIT: {
                auto* emitter = state.emitter_ptr;
                // azahar-a527 harden: a VS-side unit has no emitter; never write
                // through a null/absent one (release builds compile ASSERT out).
                if (emitter == nullptr) {
                    LOG_ERROR(HW_GPU, \"EMIT with no emitter, ignored\");
                    break;
                }""", "3a:emit-guard")

patch(si, """            case OpCode::Id::SETEMIT: {
                auto* emitter = state.emitter_ptr;
                ASSERT_MSG(emitter, \"execute SETEMIT on VS\");""",
"""            case OpCode::Id::SETEMIT: {
                auto* emitter = state.emitter_ptr;
                // azahar-a527 harden: same as EMIT
                if (emitter == nullptr) {
                    LOG_ERROR(HW_GPU, \"SETEMIT with no emitter, ignored\");
                    break;
                }""", "3b:setemit-guard")

# 4. GeometryEmitter::Emit clamp + member init
patch(ROOT + "pica/shader_unit.cpp",
"""void GeometryEmitter::Emit(std::span<Common::Vec4<f24>, 16> output_regs) {
    ASSERT(emit_state.vertex_id < 3);""",
"""void GeometryEmitter::Emit(std::span<Common::Vec4<f24>, 16> output_regs) {
    // azahar-a527 harden: vertex_id is 2 bits (0..3) but buffer holds 3 entries
    if (emit_state.vertex_id >= buffer.size()) {
        LOG_ERROR(HW_GPU, \"Emit with vertex_id={}, clamped\", (unsigned)emit_state.vertex_id);
        emit_state.vertex_id = 0;
    }""", "4a:emit-clamp")

patch(ROOT + "pica/shader_unit.h",
"""    } emit_state;
    static_assert(sizeof(emit_state) == 1);

    u32 output_mask;
    std::array<AttributeBuffer, 3> buffer;
    Handlers* handlers;""",
"""    } emit_state = {};
    static_assert(sizeof(emit_state) == 1);

    u32 output_mask = 0;
    std::array<AttributeBuffer, 3> buffer = {};
    Handlers* handlers = nullptr;""", "4b:emitter-init")

print("DONE ok=%s" % ok)
sys.exit(0 if ok else 1)