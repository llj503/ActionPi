#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Redo of patches 1/2/5a with correct on-disk patterns."""
import io, sys

GP = "/home/llj503/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/src/video_core/pica/geometry_pipeline.cpp"
ok = True

def patch(path, old, new, tag):
    global ok
    with io.open(path, "r", encoding="utf-8") as f:
        t = f.read()
    if old not in t:
        if "azahar-a527" in new and new.strip().split("\n")[1].strip() in t:
            print("[skip] %s (already applied)" % tag)
            return
        print("[FAIL] %s: pattern not found" % tag)
        ok = False
        return
    t = t.replace(old, new, 1)
    with io.open(path, "w", encoding="utf-8") as f:
        f.write(t)
    print("[ok] %s" % tag)

# 1. bad-this guard
patch(GP, """void GeometryPipeline::SubmitVertex(const AttributeBuffer& input) {
    if (!backend) {""",
"""void GeometryPipeline::SubmitVertex(const AttributeBuffer& input) {
    // azahar-a527 harden: a corrupted caller frame once passed garbage `this`
    // (x0=0/8 at SubmitVertex+8). Never dereference it; skip the vertex instead.
    if (reinterpret_cast<std::uintptr_t>(this) < 0x100000) {
        LOG_ERROR(HW_GPU, "SubmitVertex skipped: corrupt this={}",
                  static_cast<const void*>(this));
        return;
    }
    if (!backend) {""", "1:bad-this-guard")

# 2. Point backend clamp
patch(GP, """    bool SubmitVertex(const AttributeBuffer& input) override {
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);
        if (buffer_cur == buffer_end) {
            buffer_cur = attribute_buffer.data();
            unit.LoadInput(regs.gs, attribute_buffer);""",
"""    bool SubmitVertex(const AttributeBuffer& input) override {
        // azahar-a527 harden: a wild cursor must never make std::copy write
        // vertex data outside attribute_buffer (suspected stack-slot writer).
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
                buffer_end = end;
            }
        }
        buffer_cur = std::copy(input.data(), input.data() + vs_output_num, buffer_cur);
        if (buffer_cur == buffer_end) {
            buffer_cur = attribute_buffer.data();
            unit.LoadInput(regs.gs, attribute_buffer);""", "2:point-clamp")

# 5a. Point load clamp
patch(GP, """        u32 buffer_idx, buffer_size;
        ar >> buffer_idx;
        ar >> buffer_size;
        buffer_cur = attribute_buffer.data() + buffer_idx;
        buffer_end = attribute_buffer.data() + buffer_size;
    }""",
"""        u32 buffer_idx, buffer_size;
        ar >> buffer_idx;
        ar >> buffer_size;
        // azahar-a527 harden: never resurrect a cursor outside attribute_buffer.
        if (buffer_size > attribute_buffer.size() || buffer_idx > buffer_size) {
            LOG_ERROR(HW_GPU, "Point load: bad state idx={} size={}, reset", buffer_idx,
                      buffer_size);
            buffer_idx = 0;
            buffer_size = 0;
        }
        buffer_cur = attribute_buffer.data() + buffer_idx;
        buffer_end = attribute_buffer.data() + buffer_size;
    }""", "5a:point-load-clamp")

print("DONE ok=%s" % ok)
sys.exit(0 if ok else 1)