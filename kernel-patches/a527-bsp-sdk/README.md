# a527-bsp-sdk 内核配置改动（mali-g57 + 用户态私有 blob）

- 基线：`AveyondFly/a527-bsp-sdk` `main` @ `5aca0243f`（Linux 5.15.147）
- Fork：<https://github.com/llj503/a527-bsp-sdk> 分支 **`a527-mali-g57`**
- 提交：`d27e6dde8`（新增 `kernel/.config` —— 该文件原本被 `.gitignore` 忽略）
- 补丁：`a527-mali-g57.patch`（`git format-patch -1 d27e6dde8`）

## 相对厂商真机 config（/proc/config.gz）的改动

- `CONFIG_AW_GPU_TYPE="mali-g57"`（原 `"NONE"`）→ 构建 mali-valhall out-of-tree kbase
- `# CONFIG_AW_DRM_PANFROST is not set`（原 `=y`）→ 不内置 panfrost
- 为 SDK 树 + GCC 13.3 能编过而禁用：`AW_G2D` / `G2D_LEGACY` / `G2D_SYNCFENCE`、`RTL8723DS`、`AW_NNA_VIP`、`JOYSTICK_RGP`、AIC8800 等
- `CONFIG_AW_DRM_BOOT_COLORBAR=0`

## 本次构建产物

| 产物 | 大小 | 备注 |
|---|---|---|
| Image | 22,505,480 B | md5 `b6ff4f56b5ee6d9e9f0950b8437ed56d`；5.15.147 #2 SMP PREEMPT（Ubuntu gcc 13.3.0）|
| mali_kbase_r32p1.ko | 25,365,640 B | DDK r32p1-01bet0，配 libmali r32p0-01eac1（wayland/kms 两形态）|
| mali_kbase_r42p0.ko | 28,302,968 B | DDK r42p0-01eac0（备选）|

vermagic：`5.15.147 SMP preempt mod_unload aarch64`

## 状态

- 自编内核（写入 p3）实测未到用户态（上白下黑 / 不上线）——该路线已停用，源码 & config 保留在此。
- 用户态私有 blob 现走「厂商内核 5.15.147 #64 + `mali_kbase_r32p1.ko` + libmali KMS 版 blob（r32p0）+ SDL2 KMSDRM + Batocera ES(GL构建)」，已跑通（dock 见 ActionPi 后续文档 / `a527-port`）。
