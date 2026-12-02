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
#   内核采信；早期 997 只 dump 解析后的 geom 字段（page 8192 / spare 744
#   / 256 pages per block / 4096 blocks per LUN / 1 LUN per CE / MLC），
#   属 B 级线索，不足以裁物理 OOB 真值。本轮把 997 恢复成完整 256×3
#   原始 hex dump（A31S_ONFI_RAW），交离线脚本按 CRC 裁 448/744。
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
      "$PDIR/997-a31s-nand-detect-dbg.patch"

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
# ★改动19b（997 改位轮）：把 ONFI 参数页 3 份完整原始 hex 打进 dmesg
#   - 板上实测：998 的 full-ID 表项命中后 nand_detect() 直接 goto
#     ident_done，nand_onfi_detect() 根本不被调用 → 旧 997 挂在
#     nand_onfi.c 里一行都不打（两条 kmsg 捕获均 count=0）
#   - 本轮把 dump 移到 nand_base.c 的 ident_done: 之后，无条件执行；
#     不依赖 ONFI 探测是否被调用，998 表项 / DTS / bootargs 全不动
#   - 补丁内嵌在此，CI 的 Kernel/Prepare 阶段由 quilt 自动打到内核
#   - 只多一次 READ PARAMETER PAGE + 2 次列/数据读（全只读），额外约
#     51 行 dmesg；不改 nand_ids.c 表项、不改 ECC、不写 NAND、不动探测判定
#     （私有 buffer 重读，pbuf / CRC / bit-wise majority 一字未动）
#   - 验收：架 /dev/kmsg 捕获后 unbind→bind，grep A31S_ONFI_RAW 取整段
#     51 行贴离线脚本按 CRC 裁 448/744
# ---------------------------------------------------------------
KPATCH997="$PDIR/997-a31s-onfi-raw-dump.patch"
cat > "$KPATCH997" <<'PATCH_EOF'
diff --git a/drivers/mtd/nand/raw/nand_base.c b/drivers/mtd/nand/raw/nand_base.c
--- a/drivers/mtd/nand/raw/nand_base.c
+++ b/drivers/mtd/nand/raw/nand_base.c
@@ -42,4 +42,5 @@
 #include <linux/io.h>
 #include <linux/mtd/partitions.h>
+#include <linux/printk.h>
 #include <linux/of.h>
 #include <linux/gpio/consumer.h>
@@ -5368,3 +5369,37 @@
 ident_done:
+	/* A31s debug: dump all 3 raw ONFI parameter page copies (256 x 3).
+	 * Must live here: a full-ID table entry (998: 29F16B08CCMF2) makes
+	 * nand_detect() goto ident_done before nand_onfi_detect() is ever
+	 * called, so a dump inside nand_onfi.c would never execute.
+	 * Purely diagnostic: private buffer, own READ PARAMETER PAGE, leaves
+	 * pbuf / CRC / majority / memorg / table detection untouched.
+	 */
+	{
+		u8 raw[3 * 256] = { 0 };
+		int k, r;
+		bool use_datain = !nand_has_exec_op(chip) ||
+				  chip->controller->supported_op.data_only_read;
+
+		r = nand_read_param_page_op(chip, 0, raw, 256);
+		if (!r) {
+			for (k = 1; k < 3; k++) {
+				if (use_datain)
+					r = nand_read_data_op(chip, raw + k * 256,
+							      256, true, false);
+				else
+					r = nand_change_read_column_op(chip, 256 * k,
+							      raw + k * 256, 256, true);
+				if (r)
+					break;
+			}
+		}
+		for (k = 0; k < 3; k++) {
+			pr_info("A31S_ONFI_RAW page %d/%d\\n", k, 3);
+			print_hex_dump(KERN_INFO, "A31S_ONFI_RAW ",
+				       DUMP_PREFIX_OFFSET, 16, 1,
+				       raw + k * 256, 256, false);
+		}
+	}
+
 	if (!mtd->name)
 		mtd->name = chip->parameters.model;
PATCH_EOF

echo "=== sunxi NAND ids patch (丝印料号) ==="
ls -l "$KPATCH"
grep -c '0x89, 0x88, 0x24' "$KPATCH" || true

echo "=== sunxi NAND debug patch (full ONFI raw dump) ==="
ls -l "$KPATCH997"
grep -c 'A31S_ONFI_RAW' "$KPATCH997" || true
for p in 997-a31s-nand-detect-dbg.patch \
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
#   - 997 只加 dmesg 打印（挂在 nand_detect 的 ident_done 之后），不碰
#     998 表项 / DTS / bootargs / 板测；物理 OOB 448/744 由离线脚本按
#     原始 hex 的 CRC 裁决后再定下一步
# ---------------------------------------------------------------
