#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Disable the list-repeat recording machinery (root cause of the stack smash).
KeepsListResults() is the single gate (pica_core.cpp:660 `followed`); returning
false keeps RepeatDrawKey / RepeatOnDraw / draw-keying dormant entirely."""
import io, sys

P = "/home/llj503/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/src/video_core/renderer_vulkan/vk_rasterizer.cpp"
old = """bool RasterizerVulkan::KeepsListResults() const {
    return (Common::TraceMarkers::Experiments4() & Common::TraceMarkers::LegacyListRepeat) == 0;
}"""
new = """bool RasterizerVulkan::KeepsListResults() const {
    // azahar-a527 harden: force the upstream \"LegacyListRepeat\" off-switch.
    // The list-repeat recording machinery (PicaCore::RepeatDrawKey / DrawArrays
    // draw keying) has a stack overflow that zeroes LoadVertices' geometry
    // pipeline pointer (SubmitVertex bad-this SIGSEGV) and trips stack-smash
    // aborts. Disabling the feature draws every list normally, which is safe.
    constexpr bool kListRepeatBroken = false;
    return kListRepeatBroken &&
           (Common::TraceMarkers::Experiments4() & Common::TraceMarkers::LegacyListRepeat) == 0;
}"""

with io.open(P, "r", encoding="utf-8") as f:
    t = f.read()
if "kListRepeatBroken" in t:
    print("[skip] already applied")
elif old not in t:
    print("[FAIL] pattern not found")
    sys.exit(1)
else:
    t = t.replace(old, new, 1)
    with io.open(P, "w", encoding="utf-8") as f:
        f.write(t)
    print("[ok] KeepsListResults -> disabled")