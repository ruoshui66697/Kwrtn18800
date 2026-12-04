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
	kmod-nls-base kmod-nls-cp437 kmod-nls-iso8859-1 \
	kmod-usb-net kmod-usb-net-cdc-ether kmod-usb-net-rndis \
	kmod-usb-net-asix kmod-usb-net-dm9601-ether \
	kmod-usb-net-sr9700 kmod-usb-net-mcs7830 \
	mtd nand-utils ubi-utils block-mount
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
# 本轮：SD 卡 boot(FAT) 分区从默认 20MiB 扩到 64MiB，才能装下 payload.bin
grep -q '^CONFIG_SUNXI_SD_BOOT_PARTSIZE=' .config || \
 echo 'CONFIG_SUNXI_SD_BOOT_PARTSIZE=64' >> .config
# ---------------------------------------------------------------
# 本轮：nand-utils / ubi-utils 真正进 rootfs
# 板上实测只有 /sbin/mtd，flash_erase / nandwrite / ubiattach /
# ubimkvol 全 MISSING，install-to-nand 会防呆退出。根因：这两个包带
# DEPENDS:=@NAND_SUPPORT，而 sunxi target FEATURES 不含 nand，包在
# defconfig 里不可见，DEVICE_PACKAGES 写了也被静默跳过。
# 修法：显式选中符号 + 去掉 Makefile 里的可见性限制，双保险。
# 只改编译期配置，不动内核 / dtb / 分区表 / 启动逻辑。
# ---------------------------------------------------------------
for sym in CONFIG_NAND_SUPPORT \
           CONFIG_PACKAGE_nand-utils \
           CONFIG_PACKAGE_ubi-utils \
           CONFIG_PACKAGE_mtd \
           CONFIG_PACKAGE_block-mount; do
  grep -q "^$sym=y" .config || echo "$sym=y" >> .config
done
for mk in package/utils/mtd-utils/Makefile package/system/mtd-utils/Makefile; do
  [ -f "$mk" ] || continue
  sed -i '/DEPENDS.*NAND_SUPPORT/s/@NAND_SUPPORT//g' "$mk"
done
echo "=== nand/ubi utils rootfs config ==="
grep -E '^CONFIG_(NAND_SUPPORT|PACKAGE_(nand-utils|ubi-utils|mtd|block-mount))=' .config

mkdir -p target/linux/sunxi/dts target/linux/sunxi/patches-6.12
cp -f devices/sunxi_cortexa7/dts/sun6i-a31s-sina31s.dts target/linux/sunxi/dts/
cp -f devices/sunxi_cortexa7/patches/999/999-stmmac-phylink-prepare-resume.patch target/linux/sunxi/patches-6.12/
# 刷新时间戳，保证 defconfig 重新扫描板型清单
touch "$IMG_MK" target/linux/sunxi/Makefile

# ---------------------------------------------------------------
# 本轮：把同批产出的 43MB initramfs-kernel.bin 作为 payload.bin 一起
# 塞进 sdcard.img.gz 的 FAT(sda1) 分区。只多一个文件，不改分区表结构、
# 不替换 uImage/boot.scr、不动启动逻辑。本板型是唯一选中的 profile，
# 改全局 image/Makefile 对其余板型无副作用。
# ---------------------------------------------------------------
python3 - <<'PY'
p = "target/linux/sunxi/image/Makefile"
s = open(p).read()
a = "\tmcopy -i $@.boot $(IMAGE_KERNEL) ::uImage\n"
b = a + \
    "\tls $(BIN_DIR)/*-infik_sina31s-initramfs-kernel.bin >/dev/null 2>&1 || { echo '!!! payload missing' >&2; exit 1; }\n" + \
    "\tmcopy -i $@.boot $$(ls $(BIN_DIR)/*-infik_sina31s-initramfs-kernel.bin | head -n1) ::payload.bin\n"
if "::payload.bin" not in s and a in s:
    open(p, "w").write(s.replace(a, b, 1))
    print("payload injection: OK")
else:
    print("payload injection: already present / anchor missing")
PY

# ---------------------------------------------------------------
# 整根持久层（B 方案）：旧 init.d 方案整个退役
#
# 旧版用 files/etc/init.d/ubi-overlay + 98-uci-defaults，在开机之后
# 只把 /etc/config 单独 bind 到 UBI 卷上：uci 配置能留，装包、root
# 密码、插件数据、网页文件全在内存里，冷启就没。
# 现在改由 files/lib/preinit/75_ubi_overlay 在 preinit_essential
# 阶段（procd 起服务之前）挂 UBI 卷，给 etc usr www root opt mnt
# 逐目录叠 overlay，upper/work 全落在 UBIFS 上。路径一个字不变，
# 装包、改密码、配置、插件数据冷启全留。
# 它不调 mount_root、不 pivot_root（initramfs 的 rootfs 不许换根，
# 且 INITRAMFS=1 时 80_mount_root 根本不注册 do_mount_root）；
# 任何一步挂不上就 return 0 退回内存根，照常进 shell，不会变砖。
# Live USB/SD 支 cmdline 带 root=/dev/sda2：内核会自动 attach NAND
# data 卷（日志 "UBI: auto-attach mtd2"），fstools 的 mount_root 在
# preinit_main 阶段发现名为 rootfs_data 的 ubifs 卷，会把整个根切到
# 那个 13.x GiB 卷上 —— 卡上 1.x GiB overlay 被丢弃、装包/改密码/
# 下载全写进 NAND、首次进系统读到旧 hostname、install-to-nand 删卷
# 必报 -16 EBUSY（卷就是脚下踩的根）。
# 本轮修复：75 在 preinit_essential（早于 80_mount_root）把自动 attach
# 的 UBI 设备 detach 掉，/sys/class/ubi 无卷，volume_find 回退到卡上
# f2fs，Live 恢复"只认自己盘、不碰 NAND"的隔离。/proc/mtd 三条仍
# 可见、磁盘管理里看得见那个卷，但默认不挂载、不写入；只有用户敲
# install-to-nand 才显式 attach data 卷并清空重建。
#
# 所以这里做三件事：
#   1) 不再生成 98-ubi-overlay，并清掉上版构建树里可能残留的副本
#   2) 把旧 init.d 脚本从 files/ 移除，不让它进固件、不再重复绑
#      /etc/config（否则会在已叠好的 /etc 上再套一层，把配置搞乱）
#   3) 补齐新脚本与安装脚本的执行位（workflow cp -rf 不保留权限，
#      板上已实证 /sbin/install-to-nand -> Permission denied）
# ---------------------------------------------------------------
mkdir -p files/etc/uci-defaults
rm -f files/etc/uci-defaults/98-ubi-overlay \
      files/etc/init.d/ubi-overlay

# 早验：新脚本没随仓库一起放进来就立刻失败，别等两小时编完才发现
# 固件里根本没有持久层。75 是被 /etc/preinit source 的，chmod 只是
# 保持注入目录权限一致。
[ -f files/lib/preinit/75_ubi_overlay ] || {
  echo "!!! files/lib/preinit/75_ubi_overlay missing, abort" >&2
  exit 1
}
# 防呆：本轮的核心是 75 的 Live 隔离分支。只覆盖脚本却漏掉 detach
# 逻辑的话，编译出来的固件依旧会抢 NAND 当根，两小时白等。
grep -q 'ubidetach' files/lib/preinit/75_ubi_overlay || {
  echo "!!! 75_ubi_overlay has no Live detach branch, abort" >&2
  exit 1
}
# 97-storage-display 是 /etc/uci-defaults 脚本，boot 按执行位跑；
# workflow cp -rf 不带权限，漏 chmod 就永远不执行（板上已实证）。
[ -f files/etc/uci-defaults/97-storage-display ] || {
  echo "!!! files/etc/uci-defaults/97-storage-display missing, abort" >&2
  exit 1
}
for f in files/sbin/install-to-nand \
         files/lib/preinit/75_ubi_overlay \
         files/etc/uci-defaults/97-storage-display; do
  if [ -f "$f" ]; then chmod 755 "$f"; fi
done

echo "=== persistent overlay preinit ==="
ls -l files/lib/preinit/75_ubi_overlay files/etc/uci-defaults/97-storage-display
[ -e files/etc/init.d/ubi-overlay ] && echo "!!! old init.d still present" || echo "old init.d: removed"
[ -e files/etc/uci-defaults/98-ubi-overlay ] && echo "!!! 98 still present" || echo "98-ubi-overlay: removed"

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
# 本轮：cmdline 分区识别 + UBI 持久化。独立逐项追加，不受上面 if 是否已命中影响
grep -q '^CONFIG_MTD_CMDLINE_PARTS=y' "$KCFG" || echo 'CONFIG_MTD_CMDLINE_PARTS=y' >> "$KCFG"
grep -q '^CONFIG_MTD_UBI=y' "$KCFG" || echo 'CONFIG_MTD_UBI=y' >> "$KCFG"
grep -q '^CONFIG_UBIFS_FS=y' "$KCFG" || echo 'CONFIG_UBIFS_FS=y' >> "$KCFG"
touch "$KCFG"

echo "=== sunxi NAND / cmdline / UBI kernel config ==="
grep -E '^CONFIG_MTD_(RAW_NAND|NAND_ECC|NAND_SUNXI|CMDLINE_PARTS|UBI)=|^CONFIG_UBIFS_FS=' "$KCFG"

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
      "$PDIR/996-a31s-sunxi-nand-bbm-derandomize.patch" \
      "$PDIR/995-a31s-ubi-mlc-allow.patch"

# ---------------------------------------------------------------
# 本轮：放宽 UBI 对 MLC NAND 的硬拒绝（drivers/mtd/ubi/build.c）
# 板上实测：ubi: refuse attaching mtd2 - MLC NAND is not supported / error 22。
# 该芯片是 Intel 29F16B08CCMF2（MLC），驱动未声明 MTD_SLC_ON_MLC_EMULATION，
# v6.12 build.c 命中即 return -EINVAL，没有 Kconfig 开关可绕；
# UBIFS 侧已核无同类硬拒绝。data 卷只存 /etc/config 文本、写入量极小，
# 放行同时保留 pr_warn 留痕。走 target/linux/sunxi/patches-6.12/，
# 与 996/998/999 同一条 Kernel/Prepare 自动打补丁路径。
# ---------------------------------------------------------------
mkdir -p "$PDIR"
cat > "$PDIR/995-a31s-ubi-mlc-allow.patch" <<'PATCH_EOF'
--- a/drivers/mtd/ubi/build.c
+++ b/drivers/mtd/ubi/build.c
@@ -897,9 +897,9 @@
 	 */
 	if (mtd->type == MTD_MLCNANDFLASH &&
 	    !(mtd->flags & MTD_SLC_ON_MLC_EMULATION)) {
-		pr_err("ubi: refuse attaching mtd%d - MLC NAND is not supported\n",
+		pr_warn("ubi: attaching MLC NAND mtd%d without SLC emulation - "
+			"use with care (small config-only volume)\n",
 			mtd->index);
-		return -EINVAL;
 	}
 
 	/* UBI cannot work on flashes with zero erasesize. */
PATCH_EOF

echo "=== UBI MLC allow patch ==="
grep -c 'attaching MLC NAND' "$PDIR/995-a31s-ubi-mlc-allow.patch" || true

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
#   - v2（已废）：在 read_oob 出口额外发一次 raw 列读，NFC 状态机在
#     read_page() 返回后已拆除，该命令把控制器挂死 → fit8 卡在
#     "Starting kernel ..." 无任何输出，必须断电回退
#   - v3：全链路零新增 NAND 命令。PIO/DMA 的 erased 分支直接把
#     oob_poi 前 2 字节写成 0xff（擦除页介质上本来就是 plain），
#     ECC-error 的 raw 重读分支补一次 sunxi_nfc_randomize_bbm()，
#     正常分支原有的 get_prot_oob_bytes() 不动；read_oob 出口只留
#     纯内存自适应 XOR 兜底（幂等、不发命令）
#   - 不跳过 BBT 扫描、不改 badblock_pattern、不改 998 表项、不写 NAND
#   - 验收：重出镜像后 dmesg | grep -c 'Bad eraseblock' 大幅下降；
#     /proc/mtd 与 sysfs 744/40@1K 不变
#   - 注意：U-Boot 侧 nand bad / nand write 的跳块判定是另一套源码，
#     不在本文件里，需 U-Boot 侧同款补反加扰，写分区才不跳错块
# ---------------------------------------------------------------
KPATCH996="$PDIR/996-a31s-sunxi-nand-bbm-derandomize.patch"
cat > "$KPATCH996" <<'PATCH_EOF'
--- a/drivers/mtd/nand/raw/sunxi_nand.c
+++ b/drivers/mtd/nand/raw/sunxi_nand.c
@@ -831,8 +831,19 @@
 	ret = sunxi_nfc_hw_ecc_correct(nand, data, oob_required ? oob : NULL, 0,
 				       readl(nfc->regs + NFC_REG_ECC_ST),
 				       &erased);
-	if (erased)
+	if (erased) {
+		/*
+		 * Erased pages carry a plain 0xff BBM on the medium. This
+		 * branch never reads the OOB back, so oob_poi may still hold
+		 * the scrambled marker of a previously read page and the BBT
+		 * scanner would flag a good block as bad. Restore the plain
+		 * marker in memory; do not issue another column read here.
+		 */
+		if (oob_required && bbm)
+			oob[0] = oob[1] = 0xff;
+
 		return 1;
+	}
 
 	if (ret < 0) {
 		/*
@@ -849,6 +860,10 @@
 		nand_change_read_column_op(nand, oob_off, oob, ecc->bytes + 4,
 					   false);
 
+		/* Raw column reads bypass the randomizer: de-scramble BBM. */
+		if (bbm && (nand->options & NAND_NEED_SCRAMBLING))
+			sunxi_nfc_randomize_bbm(nand, page, oob);
+
 		ret = nand_check_erased_ecc_chunk(data,	ecc->size,
 						  oob, ecc->bytes + 4,
 						  NULL, 0, ecc->strength);
@@ -977,8 +992,13 @@
 							    !i, page);
 		}
 
-		if (erased)
+		if (erased) {
+			/* Same as PIO: OOB was not read back on this branch. */
+			if (oob_required && !i)
+				oob[0] = oob[1] = 0xff;
+
 			raw_mode = 1;
+		}
 
 		sunxi_nfc_hw_ecc_update_stats(nand, &max_bitflips, ret);
 	}
@@ -1008,6 +1028,10 @@
 						   mtd->writesize + oob_off,
 						   oob, ecc->bytes + 4, false);
 
+			/* Raw column reads bypass the randomizer. */
+			if (!i && randomized)
+				sunxi_nfc_randomize_bbm(nand, page, oob);
+
 			ret = nand_check_erased_ecc_chunk(data,	ecc->size,
 							  oob, ecc->bytes + 4,
 							  NULL, 0,
@@ -1346,8 +1370,30 @@
 static int sunxi_nfc_hw_ecc_read_oob(struct nand_chip *nand, int page)
 {
 	u8 *buf = nand_get_data_buf(nand);
-
-	return nand->ecc.read_page(nand, buf, 1, page);
+	int ret;
+
+	ret = nand->ecc.read_page(nand, buf, 1, page);
+
+	/*
+	 * Last-resort, memory-only normalization: every branch above now
+	 * restores a plain BBM, but keep this idempotent guard for paths
+	 * that still hand us a scrambled marker. Never issue a NAND command
+	 * here: read_page() has already torn down the NFC state machine and
+	 * a column read at this point can stall the controller forever.
+	 */
+	if (nand->options & NAND_NEED_SCRAMBLING) {
+		u8 *bbm = nand->oob_poi;
+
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
 }
 
 static int sunxi_nfc_hw_ecc_write_oob(struct nand_chip *nand, int page)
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
#   - bootargs / 根形态选择不动：UBI/UBIFS 只作为内核能力 + 开机脚本
#     挂 data 卷到 /overlay，不替换 squashfs 根、不改 U-Boot 传参
#   - 997 已撤（448/744 结案，不再需要 hex）；996 只补扫描路径 BBM
#     反加扰，不碰 998 表项 / DTS / bootargs / 板测
#   - 995（放行 UBI MLC 检查）+ 退役旧 init.d、preinit 75 逐目录
#     overlay 已落地；本轮 75 补 Live 分支（detach NAND UBI 卷恢复
#     SD/USB 隔离），install-to-nand 配套改成显式挂卷 + 清卷；
#     DTS/dtb 仍不动，U-Boot / ENV / bootargs 一字不改
# ---------------------------------------------------------------
