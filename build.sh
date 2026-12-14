#!/bin/bash

# Compiling Setting
export DEVICE=$1
export MODE=$2
export ANDROID_BUILD_TOP=$(pwd)
export AIK_DIR=${ANDROID_BUILD_TOP}/prebuilts/AIK
export OUT_DIR=${ANDROID_BUILD_TOP}/out

# Import KernelSU-Next driver
if [ "${MODE}" == 'ksun' ]; then
    curl -LSs "https://raw.githubusercontent.com/KOWX712/KernelSU/refs/heads/master/kernel/setup.sh" | bash -s master

    # KernelSU master targets newer kernels than this Linux 4.14 tree.
    patch -p1 -d "${ANDROID_BUILD_TOP}" < "${ANDROID_BUILD_TOP}/kernelsu-4.14-compat.patch" || exit 1

    # Kernel 4.14 is arm64; KernelSU master's shared header does not currently
    # define syscall_fn_t for this architecture.
    sed -i '/typedef sys_call_ptr_t syscall_fn_t;/a#elif defined(__aarch64__)\
typedef long (*syscall_fn_t)(const struct pt_regs *);' \
        "${ANDROID_BUILD_TOP}/drivers/kernelsu/hook/syscall_hook.h"

    # MODULE_IMPORT_NS is only available in kernels 6.13 and newer.
    # Remove calls and no-op compatibility macros from KernelSU's C sources
    # and headers before compilation on this 4.14 kernel.
    find -L "${ANDROID_BUILD_TOP}/drivers/kernelsu" -type f \
        \( -name '*.c' -o -name '*.h' \) -exec \
        sed -i -E '/^[[:space:]]*MODULE_IMPORT_NS[[:space:]]*\(/d' {} +

    # linux/pgtable.h is a newer-kernel split header. Kernel 4.14 provides
    # the page-table declarations through its existing asm/mmu.h headers.
    find -L "${ANDROID_BUILD_TOP}/drivers/kernelsu" -type f \
        \( -name '*.c' -o -name '*.h' \) -exec \
        sed -i -E '/^[[:space:]#]*include[[:space:]]*[<"]linux\/pgtable\.h[>"]?[[:space:]]*$/d' {} +

    if grep -R -n -E '^[[:space:]#]*include[[:space:]]*[<"]linux\/pgtable\.h[>"]?' \
        "${ANDROID_BUILD_TOP}/drivers/kernelsu" --include='*.c' --include='*.h'; then
        echo "ERROR: linux/pgtable.h compatibility patch was incomplete" >&2
        exit 1
    fi

    # Linux 4.14 + clang does not accept ratelimited printk macros in these
    # block scopes. Keep the diagnostics as ordinary printk calls.
    find -L "${ANDROID_BUILD_TOP}/drivers/kernelsu" -type f \
        \( -name '*.c' -o -name '*.h' \) -exec \
        sed -i -e 's/pr_info_ratelimited/pr_info/g' \
               -e 's/pr_warn_ratelimited/pr_warn/g' {} +

    if grep -R -n -E 'pr_(info|warn)_ratelimited' \
        "${ANDROID_BUILD_TOP}/drivers/kernelsu" --include='*.c' --include='*.h'; then
        echo "ERROR: KernelSU ratelimited printk compatibility patch was incomplete" >&2
        exit 1
    fi

    if grep -R -n -E '^[[:space:]]*MODULE_IMPORT_NS[[:space:]]*\(' \
        "${ANDROID_BUILD_TOP}/drivers/kernelsu" --include='*.c' --include='*.h'; then
        echo "ERROR: MODULE_IMPORT_NS compatibility patch was incomplete" >&2
        exit 1
    fi

fi

# Define specific variables
case ${DEVICE} in
beyond0lte)
    BOARD=SRPRI28A016KU
    SOC=exynos9820
    TZDEV=new
;;
beyond0lteks)
    BOARD=SRPRI28C007KU
    SOC=exynos9820
    TZDEV=new
;;
beyond1lte)
    BOARD=SRPRI28B016KU
    SOC=exynos9820
    TZDEV=new
;;
beyond1lteks)
    BOARD=SRPRI28D007KU
    SOC=exynos9820
    TZDEV=new
;;
beyond2lte)
    BOARD=SRPRI17C016KU
    SOC=exynos9820
    TZDEV=new
;;
beyond2lteks)
    BOARD=SRPRI28C007KU
    SOC=exynos9820
    TZDEV=new
;;
beyondx)
    BOARD=SRPSC04B014KU
    SOC=exynos9820
    TZDEV=new
;;
beyondxks)
    BOARD=SRPRK21D014KU
    SOC=exynos9820
    TZDEV=new
;;
d1)
    BOARD=SRPSD26A012KU
    SOC=exynos9825
    TZDEV=old
;;
d1xks)
    BOARD=SRPSD23A002KU
    SOC=exynos9825
    TZDEV=new
;;
d2s)
    BOARD=SRPSC14B009KU
    SOC=exynos9825
    TZDEV=old
;;
d2x)
    BOARD=SRPSC14C009KU
    SOC=exynos9825
    TZDEV=old
;;
d2xks)
    BOARD=SRPSD23C002KU
    SOC=exynos9825
    TZDEV=new
;;
*)
    exit
;;
esac
echo -n "${BOARD}" > "${AIK_DIR}/split_img/boot.img-board"

# Add Specific Device DEFCONFIG
echo -e "\nCONFIG_MODEL_${DEVICE^^}=y" >> "${ANDROID_BUILD_TOP}/arch/arm64/configs/${SOC}.config"

# Setting tzdev drvier
rm -rf ${ANDROID_BUILD_TOP}/drivers/misc/tzdev
cp -ar ${ANDROID_BUILD_TOP}/prebuilts/tzdev/tzdev_${TZDEV} ${ANDROID_BUILD_TOP}/drivers/misc/tzdev

# OEM Setting
export ARCH=arm64
export PLATFORM_VERSION=12
export ANDROID_MAJOR_VERSION=s

# Setting toolchain
TOOLCHAIN_URL="https://github.com/GoRhanHee/exynos9820_toolchain/releases/download/toolchain/toolchain.tar.xz"
TOOLCHAIN_FILE=$(basename "$TOOLCHAIN_URL")
if [ ! -f "$TOOLCHAIN_FILE" ]; then
    wget -q --show-progress -O "$TOOLCHAIN_FILE" "$TOOLCHAIN_URL"
fi
tar -xf "$TOOLCHAIN_FILE" && rm "$TOOLCHAIN_FILE"

# Cooking Kernel Source
MAKE_ARGS="
ARCH=arm64 \
-j16 \
O=out
"

DEFCONFIG="exynos9820-${DEVICE}_defconfig ${SOC}.config"

if [ "${MODE}" == "ksun" ]; then
    CONFIGS="${DEFCONFIG} kernelsu.config"
else
    CONFIGS="${DEFCONFIG}"
fi

make ${MAKE_ARGS} ${CONFIGS} || exit 1
make ${MAKE_ARGS} || exit 1

# Cooking Ramdisk
cp ${ANDROID_BUILD_TOP}/prebuilts/ramdisk_prop/${DEVICE}.prop ${AIK_DIR}/ramdisk/system/etc/ramdisk/build.prop
cd ${AIK_DIR}/ramdisk
find . | cpio -o -H newc | gzip > ../split_img/boot.img-ramdisk.cpio.gz

cd ${ANDROID_BUILD_TOP}

# Cooking boot.img
cp ${OUT_DIR}/arch/arm64/boot/Image ${AIK_DIR}/split_img/boot.img-kernel
cd ${AIK_DIR} && ./repackimg.sh
cd ${ANDROID_BUILD_TOP}
mv ${AIK_DIR}/image-new.img ${ANDROID_BUILD_TOP}/prebuilts/boot.img

# Cooking dt.img
./prebuilts/mkdtimg cfg_create prebuilts/dt.img prebuilts/dtconfigs/${SOC}.cfg -d ${OUT_DIR}/arch/arm64/boot/dts/exynos

# Cooking dtbo.img
./prebuilts/mkdtimg cfg_create prebuilts/dtbo.img prebuilts/dtconfigs/${DEVICE}.cfg -d ${OUT_DIR}/arch/arm64/boot/dts/samsung

# Copying patched vbmeta.img
cp ${ANDROID_BUILD_TOP}/prebuilts/vbmeta/${DEVICE}.img ${ANDROID_BUILD_TOP}/prebuilts/vbmeta.img

# Cooking flashable tar file
cd ${ANDROID_BUILD_TOP}/prebuilts
zip -r GoRhanHee_Kernel_for_${DEVICE}_${MODE}.zip META-INF boot.img dt.img dtbo.img
