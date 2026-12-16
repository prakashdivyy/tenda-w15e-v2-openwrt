#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
IMAGE_NAME="openwrt-tenda-builder"
USER_ID="$(id -u)"
GROUP_ID="$(id -g)"
CACHE_VOLUME="openwrt-tenda-snapshot-cache"

echo "=========================================================="
echo " Building Docker Build Container"
echo "=========================================================="

mkdir -p "${PORT_DIR}/bin"

docker build \
    --build-arg USER_ID="${USER_ID}" \
    --build-arg GROUP_ID="${GROUP_ID}" \
    -t "${IMAGE_NAME}" \
    -f "${PORT_DIR}/Dockerfile" \
    "${PORT_DIR}"

echo ""
echo "=========================================================="
echo " Launching OpenWrt SNAPSHOT (r27123-6bd48701 / Kernel 6.18.64)"
echo " Compilation Inside Container"
echo "=========================================================="

docker run --rm -i \
    --dns 1.1.1.1 --dns 8.8.8.8 \
    -v "${PORT_DIR}:/work:ro" \
    -v "${PORT_DIR}/bin:/output" \
    -v "${CACHE_VOLUME}:/home/builduser" \
    "${IMAGE_NAME}" bash -c '
set -euo pipefail
BRANCH="main"
OPENWRT_COMMIT="6bd48701eff9ac65bb626b6c903f5f2155bbfa6e"
NPROC=$(nproc)

if [ ! -d "openwrt/.git" ]; then
    echo "[1/6] Cloning OpenWrt ${BRANCH}..."
    git clone -b "${BRANCH}" https://github.com/openwrt/openwrt.git openwrt
elif ! git -C openwrt cat-file -e "${OPENWRT_COMMIT}^{commit}" 2>/dev/null; then
    echo "[1/6] Updating existing OpenWrt repository..."
    git -C openwrt fetch origin "${BRANCH}"
else
    echo "[1/6] Using cached OpenWrt commit ${OPENWRT_COMMIT}..."
fi

cd openwrt
git checkout -- target/linux/ath79/image/generic.mk 2>/dev/null || true
git checkout "${OPENWRT_COMMIT}"

echo "[2/6] Updating and installing feeds..."
if [ ! -d "feeds/packages" ]; then
    ./scripts/feeds update -a
fi
./scripts/feeds install -a

echo "[3/6] Installing Tenda W15E v2.0 Device Tree and profile..."
cp -v /work/dts/qca9531_tenda_w15e-v2.dts target/linux/ath79/dts/

git checkout target/linux/ath79/image/generic.mk 2>/dev/null || true
if git apply --check /work/patches/01-add-tenda-w15e-v2.patch >/dev/null 2>&1; then
    git apply /work/patches/01-add-tenda-w15e-v2.patch
    echo "       Applied /work/patches/01-add-tenda-w15e-v2.patch cleanly."
else
    cat << "EOF" >> target/linux/ath79/image/generic.mk

define Device/tenda_w15e-v2
  SOC := qca9531
  DEVICE_VENDOR := Tenda
  DEVICE_MODEL := W15E
  DEVICE_VARIANT := v2
  DEVICE_PACKAGES := kmod-ath10k ath10k-firmware-qca9888
  IMAGE_SIZE := 16000k
  LOADER_TYPE := bin
  LZMA_TEXT_START := 0x82800000
  KERNEL := kernel-bin | append-dtb | lzma | loader-kernel | uImage none
  KERNEL_INITRAMFS := kernel-bin | append-dtb | lzma | loader-kernel | uImage none
  SUPPORTED_DEVICES += tenda,w15e-v2
endef
TARGET_DEVICES += tenda_w15e-v2
EOF
    echo "       Registered Device/tenda_w15e-v2 in generic.mk (fallback append)"
fi

echo "[4/6] Creating build configuration..."
rm -f .config
cat << EOF > .config
CONFIG_TARGET_ath79=y
CONFIG_TARGET_ath79_generic=y
CONFIG_TARGET_ath79_generic_DEVICE_tenda_w15e-v2=y
CONFIG_TARGET_ROOTFS_INITRAMFS=y
CONFIG_PACKAGE_luci=y
# CONFIG_PACKAGE_wpad-basic-mbedtls is not set
CONFIG_PACKAGE_wpad-mesh-mbedtls=y
CONFIG_PACKAGE_luci-app-sqm=y
CONFIG_PACKAGE_kmod-batman-adv=y
CONFIG_PACKAGE_batctl-default=y
CONFIG_PACKAGE_luci-proto-batman-adv=y
CONFIG_PACKAGE_usteer=y
CONFIG_PACKAGE_luci-app-usteer=y
# CONFIG_PACKAGE_kmod-ath10k-ct is not set
# CONFIG_PACKAGE_ath10k-firmware-qca9888-ct is not set
CONFIG_PACKAGE_kmod-ath10k=y
CONFIG_PACKAGE_ath10k-firmware-qca9888=y
CONFIG_PACKAGE_kmod-ath9k=y
EOF

# Clean any conflicting packages in rootfs staging dir from previous runs
rm -rf build_dir/target-mips_24kc_musl/root-ath79 staging_dir/target-mips_24kc_musl/root-ath79

make defconfig

echo "[5/6] Downloading sources and starting compilation with ${NPROC} parallel jobs..."
make download -j4 || make download -j1 V=s
make -j"${NPROC}" || make -j1 V=s

echo "[6/6] Copying compiled firmware binaries to output directory..."
cp -v bin/targets/ath79/generic/*tenda_w15e-v2* /output/ || cp -v bin/targets/ath79/generic/*.bin /output/

if [ -f /output/openwrt-ath79-generic-tenda_w15e-v2-initramfs-kernel.bin ]; then
    echo "Creating Stage 1 Transition Image..."
    python3 /work/scripts/wrap_tenda_firmware.py \
      /output/openwrt-ath79-generic-tenda_w15e-v2-initramfs-kernel.bin \
      /output/openwrt-tenda_w15e-v2-transition.bin
fi

if [ -f /output/openwrt-ath79-generic-tenda_w15e-v2-squashfs-sysupgrade.bin ]; then
    echo "Creating Webupgrade Sysupgrade Image..."
    python3 /work/scripts/wrap_tenda_firmware.py \
      /output/openwrt-ath79-generic-tenda_w15e-v2-squashfs-sysupgrade.bin \
      /output/openwrt-tenda_w15e-v2-webupgrade.bin
fi

echo ""
echo "=========================================================="
echo " Build Succeeded! Output firmware binaries:"
ls -lh /output
echo "=========================================================="
'
