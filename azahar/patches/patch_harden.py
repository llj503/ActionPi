#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Azahar crash-hardening patch set (2026-12-11):
1) GeometryPipeline::SubmitVertex: bad-this guard (kill crash-storm freeze)
2) GeometryPipeline_Point::SubmitVertex: buffer_cur bounds clamp before std::copy
3) GeometryPipeline_VariablePrimitive::SubmitVertex: clamp cursor+vs_output_num
4) GeometryPipeline_FixedPrimitive::SubmitVertex: clamp cursor vs buffer_end
5) Point/Variable load(): clamp deserialized buffer_idx (wild cursor source)
6) ShaderUnit::WriteOutput / LoadInput / GeometryEmitter::Emit: index clamps
"""
import io, sys

ROOT = "/home/llj503/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/src/video_core/pica/"
ok = True

def ensure_include(path, inc):
    global ok
    with io.open(path, "r", encoding="utf-8") as f:
        t = f.read()
    if inc in t:
        print("[skip] include %s in %s" % (inc, path.split("/")[-1]))
        return
    lines = t.split("\n")
    for i, ln in enumerate(lines):
        if ln.startswith("#include"):
            lines.insert(i + 1, inc)
            break
    else:
        lines.insert(0, inc)
    with io.open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("[ok] include %s in %s" % (inc, path.split("/")[-1]))

ensure_include(ROOT + "geometry_pipeline.cpp", "#include <cstdint>")
ensure_include(ROOT + "shader_unit.cpp", "#include \"common/logging/log.h\"")

def patch(path, old, new, tag):
    global ok
    with io.open(path, "r", encoding="utf-8") as f:
        t = f.read()
    if new.split("\n")[0] in t and old not in t:
        print("[skip] %s (already applied)" % tag)
        return
    if old not in t:
        print("[FAIL] %s: pattern not found in %s" % (tag, path))
        ok = False
        return
    t = t.replace(old, new, 1)
    with io.open(path, "w", encoding="utf-8") as f:
        f.write(t)
    print("[ok] %s" % tag)

gp = ROOT + "geometry_pipeline.cpp"
su = ROOT + "shader_unit.cpp"

# ---- 1. bad-this guard in GeometryPipeline::SubmitVertex ----
patch(gp, """void GeometryPipeline::SubmitVertex(const AttributeBuffer& input) {
    if (backend) {""",
"""void GeometryPipeline::SubmitVertex(const AttributeBuffer& input) {
    // azahar-a527 harden: a corrupted caller frame once passed garbage `this`
    // (pc=SubmitVertex+8, x0=0/8). Never dereference it; skip the vertex.
    if (reinterpret_cast<std::uintptr_t>(this) < 0x100000) {
        LOG_ERROR(HW_GPU, "SubmitVertex skipped: corrupt this={}",
                  static_cast<const void*>(this));
        return;
    }
    if (backend) {""", "1:bad-this-guard")

# ---- 2. Point backend clamp ----
patch(gp, """    bool SubmitVertex(const AttributeBuffer& input) override {
        DEBUG_ASSERT(!need_index);
        // Pass the vertex data to the shader
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);""",
"""    bool SubmitVertex(const AttributeBuffer& input) override {
        DEBUG_ASSERT(!need_index);
        // azahar-a527 harden: a deserialized/garbage cursor must never make
        // std::copy write vertex data outside attribute_buffer.
        {
            auto* base = attribute_buffer.data();
            auto* end = base + attribute_buffer.size();
            if (vs_output_num > static_cast<u32>(attribute_buffer.size())) {
                vs_output_num = static_cast<u32>(attribute_buffer.size());
            }
            if (buffer_cur < base || buffer_cur + vs_output_num > end) {
                LOG_ERROR(HW_GPU, "Point buffer_cur={} out of [{},{}), reset",
                          static_cast<const void*>(buffer_cur), static_cast<const void*>(base),
                          static_cast<const void*>(end));
                buffer_cur = base;
            }
        }
        // Pass the vertex data to the shader
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);""", "2:point-clamp")

# ---- 3. VariablePrimitive clamp ----
patch(gp, """    bool SubmitVertex(const AttributeBuffer& input) override {
        DEBUG_ASSERT(!need_index);
        if (main_vertex_num != 0) {""",
"""    bool SubmitVertex(const AttributeBuffer& input) override {
        DEBUG_ASSERT(!need_index);
        // azahar-a527 harden: keep the cursor inside the uniform block.
        {
            auto* ubase = setup.uniforms.f.data();
            auto* uend = ubase + setup.uniforms.f.size();
            if (vs_output_num > static_cast<u32>(input.size())) {
                vs_output_num = static_cast<u32>(input.size());
            }
            if (buffer_cur < ubase || buffer_cur + vs_output_num > uend) {
                LOG_ERROR(HW_GPU, "VarPrim buffer_cur out of range, reset");
                buffer_cur = ubase + 1;
            }
        }
        if (main_vertex_num != 0) {""", "3:varprim-clamp")

# ---- 4. FixedPrimitive clamp ----
patch(gp, """    bool SubmitVertex(const AttributeBuffer& input) override {
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);
        if (buffer_cur == buffer_end) {
            buffer_cur = buffer_begin;
            return true;
        }
        return false;
    }""",
"""    bool SubmitVertex(const AttributeBuffer& input) override {
        // azahar-a527 harden: clamp cursor against the configured window.
        {
            if (buffer_begin == nullptr || buffer_end == nullptr ||
                buffer_cur == nullptr || buffer_begin > buffer_end) {
                LOG_ERROR(HW_GPU, "FixedPrim invalid window, skip");
                return false;
            }
            if (vs_output_num > static_cast<u32>(input.size())) {
                vs_output_num = static_cast<u32>(input.size());
            }
            if (buffer_cur < buffer_begin || buffer_cur + vs_output_num > buffer_end) {
                LOG_ERROR(HW_GPU, "FixedPrim buffer_cur out of range, reset");
                buffer_cur = buffer_begin;
            }
        }
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);
        if (buffer_cur == buffer_end) {
            buffer_cur = buffer_begin;
            return true;
        }
        return false;
    }""", "4:fixedprim-clamp")

# ---- 5a. Point load() clamp ----
patch(gp, """        serialize_common(this, ar, version);
        u32 buffer_idx;
        ar >> buffer_idx;
        buffer_cur = attribute_buffer.data() + buffer_idx;
    }""",
"""        serialize_common(this, ar, version);
        u32 buffer_idx;
        ar >> buffer_idx;
        if (buffer_idx > attribute_buffer.size() || vs_output_num > attribute_buffer.size()) {
            LOG_ERROR(HW_GPU, "Point load: bad state idx={} n={}, reset", buffer_idx,
                      vs_output_num);
            buffer_idx = 0;
            vs_output_num = 1;
        }
        buffer_cur = attribute_buffer.data() + buffer_idx;
    }""", "5a:point-load-clamp")

# ---- 5b. Variable load() clamp ----
patch(gp, """        serialize_common(this, ar, version);
        u32 buffer_idx;
        ar >> buffer_idx;
        buffer_cur = setup.uniforms.f.data() + buffer_idx;
    }""",
"""        serialize_common(this, ar, version);
        u32 buffer_idx;
        ar >> buffer_idx;
        if (buffer_idx > setup.uniforms.f.size()) {
            LOG_ERROR(HW_GPU, "VarPrim load: bad idx={}, reset", buffer_idx);
            buffer_idx = 0;
        }
        buffer_cur = setup.uniforms.f.data() + buffer_idx;
    }""", "5b:varprim-load-clamp")

# ---- 6. shader_unit.cpp clamps ----
patch(su, """void ShaderUnit::LoadInput(const ShaderRegs& config, const AttributeBuffer& buffer) {
    const u32 max_attribute = config.max_input_attribute_index;
    for (u32 attr = 0; attr <= max_attribute; ++attr) {
        const u32 reg = config.GetRegisterForAttribute(attr);
        input[reg] = buffer[attr];
    }
}""",
"""void ShaderUnit::LoadInput(const ShaderRegs& config, const AttributeBuffer& buffer) {
    const u32 max_attribute = config.max_input_attribute_index;
    for (u32 attr = 0; attr <= max_attribute && attr < buffer.size(); ++attr) {
        const u32 reg = config.GetRegisterForAttribute(attr);
        if (reg >= input.size()) {
            continue;
        }
        input[reg] = buffer[attr];
    }
}""", "6a:loadinput-clamp")

patch(su, """void ShaderUnit::WriteOutput(const ShaderRegs& config, AttributeBuffer& buffer) {
    u32 output_index{};
    for (u32 reg : Common::BitSet<u32>(config.output_mask)) {
        buffer[output_index++] = output[output_bank][reg];
    }
}""",
"""void ShaderUnit::WriteOutput(const ShaderRegs& config, AttributeBuffer& buffer) {
    u32 output_index{};
    for (u32 reg : Common::BitSet<u32>(config.output_mask)) {
        if (output_index >= buffer.size() || reg >= output[output_bank].size()) {
            LOG_ERROR(HW_GPU, "WriteOutput clamp: index={} reg={} mask={:08x}",
                      output_index, reg, static_cast<u32>(config.output_mask));
            break;
        }
        buffer[output_index++] = output[output_bank][reg];
    }
}""", "6b:writeoutput-clamp")

patch(su, """    u32 output_index{};
    for (u32 reg : Common::BitSet<u32>(output_mask)) {
        buffer[emit_state.vertex_id][output_index++] = output_regs[reg];""",
"""    u32 output_index{};
    for (u32 reg : Common::BitSet<u32>(output_mask)) {
        if (output_index >= buffer[0].size() || reg >= output_regs.size()) {
            LOG_ERROR(HW_GPU, "Emitter clamp: index={} reg={} mask={:08x}",
                      output_index, reg, static_cast<u32>(output_mask));
            break;
        }
        buffer[emit_state.vertex_id][output_index++] = output_regs[reg];""", "6c:emitter-clamp")

print("ALL DONE ok=%s" % ok)
sys.exit(0 if ok else 1)