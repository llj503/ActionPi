# SDL2 KMSDRM 旋转补丁（全志 G2D 硬件旋转）

- 基线：SDL **2.32.11**（`release-2.32.x`，`/home/llj503/sdl2-src`）
- 补丁：`sdl2-kmsdrm-g2d-rotate.patch`（`git diff HEAD -- src/video/kmsdrm`，1078 行，5 文件）：
  `SDL_kmsdrmvideo.c` / `SDL_kmsdrmvideo.h` / `SDL_kmsdrmsym.h` / `SDL_kmsdrmopengles.c` + 新增 `sunxi-g2d.h`（uapi 副本）
- 用法：`SDL_VIDEODRIVER=kmsdrm SDL_KMSDRM_ROTATE=90|180|270`（缺省 0 = 原行为）

## 实现

1. **逻辑尺寸**：90/270 时 display modes / desktop_mode / current_mode / 窗口事件宽高对调（720×960 → 960×720），窗口逻辑尺寸 960×720
2. **KMSDRM_CreateSurfaces**：GBM surface 按逻辑尺寸建（960×720），另建**双** 720×960 **linear scanout GBM BO**（2 块轮换，`GBM_BO_USE_SCANOUT|RENDERING|LINEAR`，dmabuf 导出 + `KMSDRM_FBFromBO` 建 FB → fb=145/146）
3. **KMSDRM_GLES_SwapWindow**（旋转分支）：
   `eglSwapBuffers` → `gbm_surface_lock_front_buffer` → `gbm_bo_get_fd`
   → `ioctl(/dev/g2d, G2D_CMD_BITBLT_H, g2d_blt_h{flag_h=G2D_ROT_90|180|270, src/dst fd+ARGB8888})` 写入**未在显示的那块** scanout BO
   → `gbm_surface_release_buffer` → 首帧 `drmModeSetCrtc`；之后 `drmModePageFlip(DRM_MODE_PAGE_FLIP_EVENT)` + `KMSDRM_WaitPageflip`（等 vblank，失败回退 SetCrtc）

## 关键注意（踩过的坑）

- **`g2d_blt_h` 必须填全**：`src/dst_image_h` 的 `bbuff=1`、`mode=G2D_PIXEL_ALPHA`、`alpha=0xff`、`format=G2D_FORMAT_ARGB8888`、`width/height`、`clip_rect={0,0,w,h}`、`use_phy_addr=0`、`fd`。全 0 时 vendor `g2d_sunxi` 驱动报
  `Operation not permitted` + kernel `L2 PageTable Invalid / Bug is in G2D module`。
- `G2D_ROT_90` = **顺时针 90°**（实测：960×720 四象限 → 720×960 输出）。
- 源 BO = `gbm_surface` front BO 的 dmabuf 可直接喂 G2D（mali libgbm 的 `gbm_bo_get_fd`）；目标 BO 需 linear（`gbm_bo_create` + LINEAR flags）且能 `KMSDRM_FBFromBO` 建 FB。
- 依赖：`modprobe g2d_sunxi`（`/dev/g2d`，major 239）、mali `kbase r32p1`（`/dev/mali0`）+ libmali **KMS 版** blob（EGL/GLES/GBM stub）——即本仓库 `kernel-patches/a527-bsp-sdk` 配套的私 blob 路线。
- 未采用 CPU 旋转实现（另有实验版，crash，不在此）。

## 更新记录（2026-12-16）：双缓冲 + PageFlip 消撕裂

- 面板实测 mode：**720×960 @ 60.000 Hz**（clk=48467 kHz，htotal=799，vtotal=1011）。
- v1（单 scanout BO）：每帧 G2D 原地写同一块 BO + `drmModeSetCrtc` → 扫屏同时写同一 buffer，画面切换/转场会有**撕裂（横向断线）**。
- v2（当前）：双 scanout BO（fb=145/146）轮换；G2D 只写「不在显示中」的后缓冲，写完后 `drmModePageFlip(EVENT)` + `KMSDRM_WaitPageflip` 等 vblank 落地；首帧仍 `SetCrtc`（PageFlip 失败自动回退 SetCrtc）。
  实测 `test_sdl_swap`：`scanout BOx2 720x960 fd=16/18 fb=145/146 (G2D, double-buffered)`，无 `drmModePageFlip failed`，30 帧 517.4ms（17.25ms/帧，vblank 节拍）。

## 构建（交叉，WSL Ubuntu-24.04）

```bash
./configure --host=aarch64-linux-gnu --prefix=/usr --enable-shared --disable-static \
  --enable-video-kmsdrm --disable-video-x11 --disable-video-wayland \
  --disable-video-vivante --disable-video-rpi --disable-video-directfb --disable-video-vulkan \
  --enable-video-opengles --disable-video-opengl \
  --disable-pulseaudio --disable-esd --disable-pipewire --disable-jack \
  --disable-sndio --disable-libsamplerate --disable-dbus --disable-ime --disable-ibus --disable-fcitx
make -j16   # → build/.libs/libSDL2-2.0.so.0.3200.11
```
（configure 后若改过 `SDL_kmsdrmsym.h`，要 `touch src/video/kmsdrm/SDL_kmsdrmdyn.c` 才会重生成符号。）

## 实测（a527 `t5241_rg_t41`，720×960 竖装 DSI 面板）

- `test_sdl_swap`：`desktop: 960x720@60`；30 帧 **517.4 ms（17.25 ms/帧 ≈ 58 fps，vblank 节奏）**
- Batocera ES v2.9.0rp-dev（自编 GLES）在 KMSDRM+G2D 上：横屏**正向**；重启自启验证 OK（日志 `KMSDRM rotation: scanout BOx2 720x960 fd=19/21 fb=145/146 (G2D, double-buffered)`）
