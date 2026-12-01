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
# 认盘轮：把 sunxi NAND 控制器驱动编进内核（=y，不是模块）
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

# CI 日志早验：这一步几秒就跑完，不用等两小时才发现没生效
echo "=== sunxi NAND kernel config ==="
grep -E '^CONFIG_MTD_(RAW_NAND|NAND_ECC|NAND_SUNXI)=' "$KCFG"

# ---------------------------------------------------------------
# 认盘轮第二步：给内核补 H27UBG8T2BTR-BC 的 full-ID 表项
#
# 板上实测：sunxi_nand 已 probe，但 nand_detect() 走 ONFI/JEDEC
# 参数页 CRC 全挂 -> "No NAND device found" -> /proc/mtd 空表。
# 这颗 Hynix 老 MLC 不是 ONFI/JEDEC 芯片，历史上就会「偶然回 ONFI
# 字样但参数页 CRC 不过」（2012 linux-mtd / 2016 LKML 同一颗芯片、
# 同一个 1c03000.nand 控制器）。主线 6.12 的 nand_ids.c 只有
# H27UCG8T2ATR / ETR，没有 UBG8T2B 系列。
# 补 full-ID 表项后 nand_detect() 直接 goto ident_done，绕开参数页。
#
# 为什么写进内核补丁目录：diy.sh 跑在 OpenWrt 源码树里时，内核源码
# 还没解压；target/linux/sunxi/patches-6.12/ 下的 .patch 会在 make
# 的 Kernel/Prepare 阶段自动打到内核源码（上面 999-stmmac 那个
# patch 走的就是同一条路，devices/common/diy.sh 往 pending-6.12
# 下 wget 补丁也是同一套机制）。
# ---------------------------------------------------------------
OLDKPATCH=target/linux/sunxi/patches-6.12/998-hynix-h27ubg8t2btr-nand-ids.patch
rm -f "$OLDKPATCH"
KPATCH=target/linux/sunxi/patches-6.12/998-intel-js29f64g08acmf3-nand-ids.patch
mkdir -p "$(dirname "$KPATCH")"
cat > "$KPATCH" <<'PATCH_EOF'
diff --git a/drivers/mtd/nand/raw/nand_ids.c b/drivers/mtd/nand/raw/nand_ids.c
--- a/drivers/mtd/nand/raw/nand_ids.c
+++ b/drivers/mtd/nand/raw/nand_ids.c
@@ -21,6 +21,12 @@
  * extended chip ID.
  */
 struct nand_flash_dev nand_flash_ids[] = {
+	/* A31s board: Intel 20nm 64Gb MLC, READID 89 88 24 4b a9 84 */
+	{"Intel JS29F64G08ACMF3 8G 3.3V 8-bit",
+		{ .id = {0x89, 0x88, 0x24, 0x4b, 0xa9, 0x84} },
+		  SZ_8K, SZ_8K, SZ_2M, NAND_NEED_SCRAMBLING, 6, 744,
+		  NAND_ECC_INFO(40, SZ_1K), },
+
 	/*
 	 * Some incompatible NAND chips share device ID's and so must be
 	 * listed by full ID. We list them first so that we can easily identify
PATCH_EOF

echo "=== sunxi NAND ids patch ==="
ls -l "$KPATCH"
grep -c '0x89, 0x88, 0x24' "$KPATCH" || true

KPATCH2=target/linux/sunxi/patches-6.12/997-a31s-nand-detect-dbg.patch
mkdir -p "$(dirname "$KPATCH2")"
cat > "$KPATCH2" <<'PATCH2_EOF'
diff --git a/drivers/mtd/nand/raw/nand_base.c b/drivers/mtd/nand/raw/nand_base.c
--- a/drivers/mtd/nand/raw/nand_base.c
+++ b/drivers/mtd/nand/raw/nand_base.c
@@ -5307,6 +5307,16 @@
 	}
 
 	chip->id.len = nand_id_len(id_data, ARRAY_SIZE(chip->id.data));
+	pr_info("A31S_NAND_DBG: full ID = %*ph (len=%d)\n",
+		(int)ARRAY_SIZE(chip->id.data), id_data, chip->id.len);
+	{
+		u8 onfi[256] = { 0 };
+		int dbg_ret;
+
+		dbg_ret = nand_read_param_page_op(chip, 0, onfi, sizeof(onfi));
+		pr_info("A31S_ONFI_RAW: ret=%d head=%*ph\n", dbg_ret, 16, onfi);
+		pr_info("A31S_ONFI_RAW: geom=%*ph\n", 36, onfi + 80);
+	}
 
 	/* Try to identify manufacturer */
 	manufacturer_desc = nand_get_manufacturer_desc(maf_id);
PATCH2_EOF


echo "=== sunxi NAND detect dbg patch ==="
ls -l "$KPATCH2"
grep -c 'A31S_ONFI_RAW' "$KPATCH2" || true
