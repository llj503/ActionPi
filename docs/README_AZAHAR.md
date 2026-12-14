# Azahar（3DS 模拟器）A527 移植：部署、适配与崩溃修复记录

把 Azahar Qt 前端（darkos fork，含游戏内 OSD）交叉编译并跑在 A527 掌机（KNULLI/Batocera 44-dev，helegaly-action-pi，720×960 竖装 DSI 横握、Mali-G57、2GB RAM）上：**ES 按 A 启动 → Vulkan 渲染 → 实体手柄直连 → 游戏内 OSD（Select 呼出/即时存读档/布局/FPS）全链已通**。游戏内 55~85s 崩溃**已修复**（两轮输入注入压测共约 5 分钟零崩溃），真机目视验收中。

源码/构建仓库：`github.com/llj503/darkos_azahar`（tag 9399f27）。

## 目录

| 目录 | 内容 |
|---|---|
| `azahar/device/` | 设备侧脚本：启动器、手柄映射、开机钩子、压测注入、ES 包装器 |
| `azahar/patches/` | 源码加固补丁脚本（4 轮，幂等，打在 WSL 源码树后重编） |
| `azahar/diag/` | 崩溃取证 shim（libsigtrace）源码与构建脚本 |

## 设备侧部署布局

- `/userdata/system/azahar-qt/azahar-qt` —— 交叉编译产物（aarch64，GLIBC ≤ 2.38）
- `/userdata/system/azahar-qt-launch.sh` —— 启动器（weston + env + exit 42 重拉 + ini 纠偏 + 日志保护）
- `/userdata/system/azahar-input-profile.py` —— qt-config.ini 手柄 18 绑定
- `/userdata/system/emulatorlauncher-wrapper.sh` → `/usr/bin/emulatorlauncher` —— 启动前停 ES（释放 DRM master），退出后拉起
- `/userdata/system/custom.sh` —— S99userservices 开机钩子（configgen LANG 补丁每开机重打）
- `/userdata/system/mali-wayland/libsigtrace.so` / `libeglfix.so` —— LD_PRELOAD 诊断 / EGL 修复
- `/userdata/system/inject-play.py` —— 压测输入注入（evdev）
- ROM 侧：`/userdata/roms/3ds/azahar/{logs,share,config,cache}`

## ES 启动链

ES 按 A → `/usr/bin/emulatorlauncher`（wrapper：export LANG + 停 ES）→ configgend → azaharGenerator → `/usr/bin/azahar` → `azahar-qt-launch.sh` → weston + azahar-qt（退出码 42 = OSD 请求重开本游戏 → 进程级重建，规避 mali 栈热重启崩溃）

## 关键适配与修复

1. **Vulkan WSI**：Mali 需显式 WSI 层。双修：`VkLayer_window_system_integration.json` 修正 + 启动器 env 块 `ENABLE_WSI_LAYER=1` / `VK_ADD_IMPLICIT_LAYER_PATH`（Render.Vulkan 路径实测稳定）。
2. **configgen KeyError 'LANG'**：generators 读 `environ['LANG'][:5]`，无 LANG 时按 A 无反应。sed 13 处改 `environ.get('LANG', 'en_US.UTF-8')`；/usr/lib 是易失 overlay，`custom.sh` 每次开机重打并重启 configgend。
3. **手柄映射**：默认 profile 是键盘（engine:keyboard），手柄没反应。`azahar-input-profile.py` 写入 ActionPi profile（`api:joystick` 裸索引，不依赖 SDL_GAMECONTROLLERCONFIG）。**ini 陷阱**：每个键必须同时写 `key\default=false`，否则 config->Save() 后启动按编译默认值（键盘）走、手柄失效。
4. **graphics_api 陷阱**：同上，`graphics_api\default=true` 会让 OSD 里的渲染后端选择失效；启动器每次启动前把 default 压回 false（数值尊重 OSD），另有 `force-vulkan` / `force-opengl` 标记文件可强制。

## 游戏内崩溃（已修复）

**现象**：《新超级马里奥兄弟2 黄金版 汉化版》运行 55~85 秒（与手柄操作相关，纯待机 80s+ 不崩）画面冻结；旧版被 dynarmic SigHandler 的 `Unhandled SIGSEGV at pc …` 日志风暴刷屏锁死。

**取证**：

- `shim_segv.c`（libsigtrace，LD_PRELOAD）：接管 SIGSEGV/SIGBUS/SIGABRT 等，转储 aarch64 全寄存器 + 栈 + backtrace 后干净退出（默认断开 dynarmic handler 链防风暴）。
- 未 strip 二进制 + addr2line / xxd 手工反汇编（WSL gdb 不支持 aarch64 交叉）。
- 稳定复现：`nohup /usr/bin/azahar "<ROM>" … &` + `inject-play.py 110`（摇杆 ABS_X ±900 + BTN_SOUTH/BTN_EAST）。

**结论（栈破坏）**：

- `LoadVertices` 栈槽（`&geometry_pipeline` 的编译副本）被定点 8 字节写破坏成 0/8 → `GeometryPipeline::SubmitVertex` 入口 `ldr x2,[x0,#0x28]` bad-this SIGSEGV。
- glibc stack-protector 两次当场 abort（`RepeatDrawKey` / `DrawArrays` 帧 canary 被踩）—— 同一破坏的两种落点；LoadVertices 自身 canary 未报，像带野索引的定点写而非连续踩踏。
- **已排除**：① diag.txt / `debug.azahar.experiment4` 开关（LoadControlFile 仅 Android JNI 调用，Linux/Qt 下无效，改行为必须改代码）；② list-repeat 机制（`KeepsListResults()` 强制 false 后其日志计数为 0，但 71.7s 照旧 30× corrupt this + 同款 DrawArrays abort）。

**修复（4 轮补丁，见 `azahar/patches/`）**：

| 补丁 | 内容 |
|---|---|
| `patch_harden.py` / `patch_harden2.py` | bad-this 兜底跳过；geometry_pipeline 三个 backend 的 buffer_cur / 反序列化游标钳位；ShaderUnit LoadInput/WriteOutput、GeometryEmitter::Emit 索引钳位 |
| `patch_jit.py` | JIT `Compile_DestEnable` dest ≥ 16 不写（nihstro DestRegister value ≥ 0x10 → Temporary index = value-0x10 可达 111，越写最多 0x6F0 字节出 ShaderUnit）；4 个 SmallDraw 分析路径改走解释器 |
| `patch_listrepeat_off.py` | `KeepsListResults()` 强制 false，整套 list-repeat / RepeatDrawKey 机制休眠 |
| `patch_round4.py` | LoadVertices 提交前经 volatile 局部重取 `&geometry_pipeline`（对野写自愈）；**全部 9 个**分析路径（顶点色/深度、纹素边界、像素拷贝等——都在 DrawArrays 帧内对栈上 ShaderUnit 跑 JIT 的漏网点）强制解释器；EMIT/SETEMIT 空 emitter 守卫；Emit vertex_id < 3 钳位；emitter 成员零初始化 |

**结果**：加固后从“25~55s 必冻结”变为“两轮 110s 输入注入压测（总运行约 5 分钟）零崩溃、零 bad-this 告警、画面持续正常渲染”。真实渲染路径（LoadVertices）保留 JIT，性能不受影响。

## 交叉编译

WSL Ubuntu-24.04 + trixie chroot（aarch64 交叉，Qt6）：

```
cd ~/darkos-work/darkos_azahar && JOBS=8 ./scripts/build-azahar-rf-fwd.sh resume
# 产物：~/darkos-build/out/azahar-rf-fwd-arm64-9399f27（strip）
# 未 strip 调试版（symtab，addr2line 用）：
#   ~/darkos-build/trixie-amd64/build-src/azahar-rf-fwd/build-qt/bin/Release/azahar
```

补丁脚本可重复运行（幂等检测）：`python3 patch_harden.py && python3 patch_harden2.py && python3 patch_jit.py && python3 patch_listrepeat_off.py && python3 patch_round4.py`，再 `resume` 重编。

## 压测方法

```
killall -9 azahar-qt; rm -f $LOG
setsid nohup /usr/bin/azahar "/userdata/roms/3ds/新超级马里奥兄弟2 黄金版 汉化版.cci" > /userdata/system/logs/harden_test.log 2>&1 &
sleep 25 && setsid nohup python3 /userdata/system/inject-play.py 110 &
# 判据：~140s 后 pgrep -x azahar-qt 仍活 + azahar_log.txt 时间戳推进
#        + 无 "SubmitVertex skipped" / "stack smashing" / "corrupt this"
```

## 注意事项

- ROM 路径含中文与空格，脚本一律加引号；不要重复拷贝 ROM（约 200MB+，exFAT 拷贝慢）。
- `azahar_log.txt` 在 exFAT 上，启动器带 20MB 日志截断保护，防止崩溃风暴写爆卡。
- 画面验证以真机目视为准（weston 截图对 Vulkan 直连窗口不可靠，纯黑 ≠ 黑屏）。
- 崩溃根因的“写方”最终未指认到具体代码（自愈 + 全分析路径解释器化后不再触发）；若再复现，先抓 `/userdata/roms/3ds/azahar/logs/azahar-qt.log` 的 segvtrace 转储（寄存器 + 栈 + bt8）。
