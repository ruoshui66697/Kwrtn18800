#!/bin/bash

shopt -s extglob

SHELL_FOLDER=$(dirname $(readlink -f "$0"))

#bash $SHELL_FOLDER/../common/kernel_6.1.sh

sed -i 's/DEFAULT_PACKAGES +=/DEFAULT_PACKAGES += fdisk lsblk kmod-usb-net-asix-ax88179 kmod-usb-net-rtl8152 kmod-rtl8189es luci-app-diskman automount/' target/linux/sunxi/Makefile

# 英菲克 i9（A31s）：往 sunxi 板型清单追加一个 Device
# 两种 sunxi 目录命名都兼容
IMG_MK=target/linux/sunxi/image/cortex-a7.mk
[ -f "$IMG_MK" ] || IMG_MK=target/linux/sunxi/image/cortexa7.mk

# 设备名最后一段必须是 sina31s：OpenWrt 用「SoC 名 + 设备名最后一段」
# 拼出 DTS 文件名，正好得到 sun6i-a31s-sina31s.dtb，无需另放 DTS 文件
#
# ★拆件轮（2026-12-01）：额外导出独立 kernel.bin / rootfs.bin 散件。
#   - 写法照抄 OpenWrt 主线 ath79 的 IMAGES += kernel.bin rootfs.bin
#     + IMAGE/kernel.bin := append-kernel + IMAGE/rootfs.bin := append-rootfs，
#     经 include/image.mk 的 Device/Build/image 与 include/image-commands.mk
#     的 append-kernel / append-rootfs 实证可用。
#   - 默认 Device/Default 是 IMAGES := sdcard.img.gz，用 += 追加不覆盖原镜像。
#   - 产物名带 -infik_sina31s-，落在 CI 上传规则 *infik_sina31s* 内。
#   - 这一版只「导出当前默认 squashfs rootfs」，不改任何 config、不改
#     bootargs、不提前定根形态（UBI/UBIFS 二选一留到挂根轮）。
#   - 「可写层」是运行时 overlay，不是编译期产物，本轮不产。
#   - 独立 dtb 沿用 U 盘那张 24471 字节 sun6i-a31s-sina31s.dtb，
#     本轮 DTS 功能行未动、dtb 不重产、U 盘不插拔。
if ! grep -q 'define Device/infik_sina31s' "$IMG_MK"; then
cat >> "$IMG_MK" <<'EOF'

define Device/infik_sina31s
  DEVICE_VENDOR := Infik
  DEVICE_MODEL := i9
  DEVICE_VARIANT := A31s-USB
  SOC := sun6i-a31s
  DEVICE_PACKAGES := \
	kmod-usb-core kmod-usb-ohci kmod-usb-ehci kmod-usb-storage \
	kmod-scsi-core kmod-fs-ext4 kmod-fs-vfat \
	kmod-nls-base kmod-nls-cp437 kmod-nls-iso8859-1
  # 拆件轮：独立 kernel / rootfs 散件（不写 NAND、不改根形态）
  IMAGES += kernel.bin rootfs.bin
  IMAGE/kernel.bin := append-kernel
  IMAGE/rootfs.bin := append-rootfs
endef
TARGET_DEVICES += infik_sina31s
EOF
fi

# 给这个设备绑一份 U-Boot：让打包脚本能拿到
# $(DEVICE_NAME)-u-boot-with-spl.bin 和 $(DEVICE_NAME)-boot.scr
# 复用主线 Sinlinx_SinA31s_defconfig，bin 不再需要从本机上传
python3 - <<'PY'
p = "package/boot/uboot-sunxi/Makefile"
s = open(p).read()
block = """define U-Boot/Sinlinx_SinA31s
  BUILD_SUBTARGET:=cortexa7
  NAME:=Infik i9 (A31s)
  BUILD_DEVICES:=infik_sina31s
endef

UBOOT_TARGETS += Sinlinx_SinA31s

"""
anchor = "$(eval $(call BuildPackage/U-Boot))"
if "U-Boot/Sinlinx_SinA31s" not in s and anchor in s:
    open(p, "w").write(s.replace(anchor, block + anchor))
PY

# 在 .config 里选中新板型（此脚本跑在 make defconfig 之前）
if ! grep -q 'CONFIG_TARGET_DEVICE_sunxi_cortexa7_DEVICE_infik_sina31s' .config; then
  echo "CONFIG_TARGET_DEVICE_sunxi_cortexa7_DEVICE_infik_sina31s=y" >> .config
fi
mkdir -p target/linux/sunxi/dts target/linux/sunxi/patches-6.12
cp -f devices/sunxi_cortexa7/dts/sun6i-a31s-sina31s.dts target/linux/sunxi/dts/
cp -f devices/sunxi_cortexa7/patches/999/999-stmmac-phylink-prepare-resume.patch target/linux/sunxi/patches-6.12/
# 刷新时间戳，保证 defconfig 重新扫描板型清单
touch "$IMG_MK" target/linux/sunxi/Makefile

# ---------------------------------------------------------------
# 把 sunxi NAND 控制器驱动编进内核（=y，不是模块）——认盘轮已验，保留
#
# 为什么写在这里，而不是 devices/sunxi_cortexa7/.config：
#   顶层 .config 只认 CONFIG_PACKAGE_* / CONFIG_TARGET_* 这类 OpenWrt 符号；
#   CONFIG_MTD_NAND_SUNXI 是 Linux Kconfig 符号，顶层没有声明，
#   写进 .config 会被 make defconfig 当未知符号清掉。
#   OpenWrt 25.12 也没有 kmod-mtd-nand-sunxi 这个包可选。
#   target/linux/sunxi/config-6.12 是 sunxi 的内核配置片段，生成内核
#   .config 时会覆盖 generic/config-6.12 里的 is not set；
#   CONFIG_ARCH_SUNXI=y 已在该片段里，驱动依赖齐。
# ---------------------------------------------------------------
KCFG=target/linux/sunxi/config-6.12
if [ ! -f "$KCFG" ]; then
  echo "!!! $KCFG not found, abort" >&2
  exit 1
fi
if ! grep -q '^CONFIG_MTD_NAND_SUNXI=y' "$KCFG"; then
  cat >> "$KCFG" <<'EOF'
CONFIG_MTD_RAW_NAND=y
CONFIG_MTD_NAND_ECC=y
CONFIG_MTD_NAND_SUNXI=y
EOF
fi
touch "$KCFG"

echo "=== sunxi NAND kernel config ==="
grep -E '^CONFIG_MTD_(RAW_NAND|NAND_ECC|NAND_SUNXI)=' "$KCFG"

# ---------------------------------------------------------------
# 按板上实测 ID 补 Intel/IMFT 20nm full-ID 表项 —— 保留，几何一字不动
#
# 板上实测链路（fit4/fit5）：
#   READID = 89 88 24 4b a9 84（len=6）；ONFI 参数页读得到但 CRC 不被
#   内核采信；物理 OOB 真值已由对方窗口 A 级交叉验证结案：
#   744/40@1K（744−182 = 562 = 528 parity + 32 user + 2 marker），
#   448/744 之争关闭，997 调试补丁已撤。
#   主板拆盖丝印 = 29F16B08CCMF2（16 GB / 2 CE / 2 die，每 die 8 GiB）。
#   DTS 只声明 CS0 一个片选，内核只认到 8192 MiB，与日志一致。
#
# 本版唯一改动：表项显示名从我们当初写进去的 JS29F64G08ACMF3 改成
#   板上丝印 29F16B08CCMF2，并同步改补丁文件名。几何（SZ_8K / SZ_2M /
#   NAND_NEED_SCRAMBLING / id_len 6 / OOB 744 / ECC 40@1K）一字未动——
#   改的只是内核打印的那行字符串，不影响驱动行为、不影响容量计算。
#   显示名保留 "8G" 是因为表项 chipsize 字段就是 8 GiB（CS0 一颗 die），
#   与 dmesg 的 8192 MiB 对齐；整颗 16G 由第二片选负责，本轮不补。
#
# 为什么写进内核补丁目录：diy.sh 跑在 OpenWrt 源码树里时，内核源码
# 还没解压；target/linux/sunxi/patches-6.12/ 下的 .patch 会在 make
# 的 Kernel/Prepare 阶段自动打到内核源码（999-stmmac 那个 patch
# 走的就是同一条路）。
# ---------------------------------------------------------------
PDIR=target/linux/sunxi/patches-6.12
# 清掉所有历史补丁名，避免 CI 复用缓存时 quilt 重复/打到旧表项
rm -f "$PDIR/998-hynix-h27ubg8t2btr-nand-ids.patch" \
      "$PDIR/998-intel-js29f64g08acmf3-nand-ids.patch" \
      "$PDIR/997-a31s-nand-detect-dbg.patch" \
      "$PDIR/997-a31s-onfi-raw-dump.patch" \
      "$PDIR/996-a31s-sunxi-nand-bbm-derandomize.patch"

KPATCH="$PDIR/998-intel-29f16b08ccmf2-nand-ids.patch"
mkdir -p "$PDIR"
cat > "$KPATCH" <<'PATCH_EOF'
diff --git a/drivers/mtd/nand/raw/nand_ids.c b/drivers/mtd/nand/raw/nand_ids.c
--- a/drivers/mtd/nand/raw/nand_ids.c
+++ b/drivers/mtd/nand/raw/nand_ids.c
@@ -21,6 +21,12 @@
  * extended chip ID.
  */
 struct nand_flash_dev nand_flash_ids[] = {
+	/* A31s board: Intel 20nm MLC, READID 89 88 24 4b a9 84 */
+	{"Intel 29F16B08CCMF2 8G 3.3V 8-bit",
+		{ .id = {0x89, 0x88, 0x24, 0x4b, 0xa9, 0x84} },
+		  SZ_8K, SZ_8K, SZ_2M, NAND_NEED_SCRAMBLING, 6, 744,
+		  NAND_ECC_INFO(40, SZ_1K), },
+
 	/*
 	 * Some incompatible NAND chips share device ID's and so must be
 	 * listed by full ID. We list them first so that we can easily identify
PATCH_EOF

# ---------------------------------------------------------------
# ★改动20（误标收敛轮）：扫描路径补 BBM 反加扰
#   - 对方窗口 A 级结论：数据通路（sunxi NFC 硬件 ECC 读页）已有
#     sunxi_nfc_randomize_bbm() 去扰，但 ECC 纠错失败回退到 raw 重读时
#     （sunxi_nfc_hw_ecc_read_chunk 的 raw_mode 分支）只做
#     nand_change_read_column_op 读 OOB，没补反加扰 → 加扰态 BBM
#     0a/fe 被 nand_bbt.c 的 scan_ff_pattern 判成非 FF → 误标坏块，
#     启动刷出连片 Bad eraseblock，dmesg 缓冲被冲爆
#   - v2 改位：BBT 扫描实际走 ecc.read_oob =
#     sunxi_nfc_hw_ecc_read_oob() -> read_page()。v1 只补了 PIO 的
#     read_chunk ECC-failure 分支，擦除页（if (erased) return 1）与
#     DMA 的 erased / ECC-error 分支根本不读 OOB，oob_poi 残留上一页
#     的加扰 BBM → 连片误标（fit7 实测 2047 条，等于没收敛）
#   - v2 在 read_oob 出口先用 raw 列读取当前页前 2 字节保证真值，
#     再自适应 XOR page seed 归一：已是 0xff/0x00 就保持不动（避免
#     正常分支的双重 XOR），否则只在结果落回 plain marker 时采纳；
#     覆盖 PIO/DMA 全部分支，不动数据读路径
#   - 不跳过 BBT 扫描、不改 badblock_pattern、不改 998 表项、不写 NAND
#   - 验收：重出镜像后 dmesg | grep -c 'Bad eraseblock' 大幅下降；
#     /proc/mtd 与 sysfs 744/40@1K 不变
#   - 注意：U-Boot 侧 nand bad / nand write 的跳块判定是另一套源码，
#     不在本文件里，需 U-Boot 侧同款补反加扰，写分区才不跳错块
# ---------------------------------------------------------------
KPATCH996="$PDIR/996-a31s-sunxi-nand-bbm-derandomize.patch"
cat > "$KPATCH996" <<'PATCH_EOF'
diff --git a/drivers/mtd/nand/raw/sunxi_nand.c b/drivers/mtd/nand/raw/sunxi_nand.c
--- a/drivers/mtd/nand/raw/sunxi_nand.c
+++ b/drivers/mtd/nand/raw/sunxi_nand.c
@@ -1343,12 +1343,39 @@
 	return sunxi_nfc_hw_ecc_write_page(nand, buf, oob_required, page);
 }
 
-static int sunxi_nfc_hw_ecc_read_oob(struct nand_chip *nand, int page)
-{
-	u8 *buf = nand_get_data_buf(nand);
-
-	return nand->ecc.read_page(nand, buf, 1, page);
-}
+static int sunxi_nfc_hw_ecc_read_oob(struct nand_chip *nand, int page)
+{
+	struct mtd_info *mtd = nand_to_mtd(nand);
+	u8 *buf = nand_get_data_buf(nand);
+	int ret;
+
+	ret = nand->ecc.read_page(nand, buf, 1, page);
+
+	/*
+	 * BBT scanning goes through ecc.read_oob() -> read_page(). Several
+	 * read_page branches (erased pages, ECC-error fallback, both in PIO
+	 * and DMA mode) never fill the first OOB bytes, so oob_poi keeps a
+	 * scrambled BBM (0x0a/0xfe) from an earlier page and the generic
+	 * scan_ff_pattern() reports the block as factory bad.
+	 * Re-read the two BBM bytes in raw mode, then XOR the page seed back
+	 * only when the result is a plain 0xff/0x00 marker. Idempotent: the
+	 * normal branch already de-randomizes those bytes.
+	 */
+	if (nand->options & NAND_NEED_SCRAMBLING) {
+		u8 *bbm = nand->oob_poi;
+
+		nand_change_read_column_op(nand, mtd->writesize, bbm, 2, false);
+		if (bbm[0] != 0xff && bbm[0] != 0x00) {
+			u8 save[2] = { bbm[0], bbm[1] };
+
+			sunxi_nfc_randomize_bbm(nand, page, bbm);
+			if (bbm[0] != 0xff && bbm[0] != 0x00)
+				memcpy(bbm, save, 2);
+		}
+	}
+
+	return ret;
+}
 
 static int sunxi_nfc_hw_ecc_write_oob(struct nand_chip *nand, int page)
 {
PATCH_EOF

echo "=== sunxi NAND ids patch (丝印料号) ==="
ls -l "$KPATCH"
grep -c '0x89, 0x88, 0x24' "$KPATCH" || true

echo "=== sunxi NAND BBM de-randomize patch ===="
ls -l "$KPATCH996"
grep -c 'sunxi_nfc_randomize_bbm' "$KPATCH996" || true
for p in 997-a31s-nand-detect-dbg.patch \
          997-a31s-onfi-raw-dump.patch \
          998-intel-js29f64g08acmf3-nand-ids.patch \
          998-hynix-h27ubg8t2btr-nand-ids.patch; do
  [ ! -e "$PDIR/$p" ] && echo "removed: $p"
done

# ---------------------------------------------------------------
# 拆件轮早验：确认散件规则进了板型定义，不用等两小时才发现没生效
# ---------------------------------------------------------------
echo "=== split artifacts rule ==="
grep -A2 'IMAGES += kernel.bin rootfs.bin' "$IMG_MK" || true

# ---------------------------------------------------------------
# 本版「不做」清单（避免一次动多个变量）：
#   - 不写 NAND、不 saveenv、不改 bootcmd、不加 nand-on-flash-bbt
#   - DTS 功能行不动：仍是 nand@0 / CS0 / 0x2000000 起 6MiB nand-recce
#     → U 盘 dtb 不重产、不拔盘
#   - 不补第二片选 nand@1（16G 视图留到挂根/刷写轮，先定双视图交集区）
#   - 不加 UBI/UBIFS/squashfs+overlay 任何根形态 config，不改 bootargs
#   - 997 已撤（448/744 结案，不再需要 hex）；996 只补扫描路径 BBM
#     反加扰，不碰 998 表项 / DTS / bootargs / 板测
# ---------------------------------------------------------------
