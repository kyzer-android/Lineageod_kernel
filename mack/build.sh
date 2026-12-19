#!/usr/bin/env bash
#
# Recompile le kernel de la ROM Mack (Galaxy S21 / o1s).
# Utilisable dans GitHub Actions comme en local (WSL2 Ubuntu 24.04).
#
# Usage : KERNEL_VARIANT=ksun bash mack/build.sh [all|toolchain|sources|rom|compile|check|package]
#
# Variantes (KERNEL_VARIANT) :
#   origine   kernel de la ROM sans modification
#   ksun        + KernelSU-Next (branche legacy, hooks manuels de mack/ksun-hooks.patch)
#   ksun-susfs  + KernelSU-Next + SUSFS v2.3.0 (fichiers et patchs de mack/susfs/)
#
# Résultat dans $WORK/dist :
#   boot.img            kernel recompilé + ramdisk d'origine de la ROM
#   boot-nouveau.tar    la même image, à flasher avec Odin (case AP)
#   boot-origine.tar    l'image d'origine, pour revenir en arrière avec Odin
#   *.zip               zip AnyKernel3 à flasher depuis le recovery (kernel seul)
#
set -euo pipefail

# ----------------------------------------------------------------- Réglages ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${WORK:-$PWD/work}"
JOBS="${JOBS:-$(nproc)}"

# Sources du kernel : tag et commit exacts utilisés par la ROM
KERNEL_REPO="https://github.com/Macktherealonereally/android_kernel_samsung_universal2100.git"
KERNEL_TAG="lineage-23.2-20261106"
KERNEL_COMMIT="bbd93b759d2a596bbc2827e424dfe7a904ff98ff"

# ROM de référence. Le kernel, le ramdisk de boot et les modules sont identiques
# dans les variantes NG, MTG et AMTG : on télécharge la plus petite (NG).
ROM_TAG="lineage-23.2-20261119"
ROM_URL="https://github.com/Macktherealonereally/Exynos-LineageOS-Mack-ROM/releases/download/${ROM_TAG}/${ROM_TAG}-UNOFFICIAL-o1s-NG.zip"
ROM_SHA256="3343ea503de5cafc7cca783887f675e9f70176edb89749b57a30843db7abe725"

# Compilateur : le même clang que la ROM, pris chez Google
CLANG_VERSION="r563880c"
CLANG_URL="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/android16-qpr2-release/clang-${CLANG_VERSION}.tar.gz"
# Pour imposer un autre clang : CLANG_BIN=/chemin/vers/bin
CLANG_BIN="${CLANG_BIN:-}"

# Outil officiel pour lire et créer les boot.img
MKBOOTIMG_REPO="https://github.com/LineageOS/android_system_tools_mkbootimg.git"
MKBOOTIMG_COMMIT="808ecd09666ffe0ff5800f02af693abce56eb395"

# AnyKernel3 d'osm0sis, pour le zip à flasher depuis le recovery
AK3_REPO="https://github.com/osm0sis/AnyKernel3.git"
AK3_COMMIT="41f04bdb4ee30a44e429c2c1131d5e8bb32b15f1"

# KernelSU-Next : branche legacy (kernels < 5.10), commit figé.
# e5f5ec99 parle l'interface (UAPI) 6, la même que le gestionnaire installé
# (v3.4.2-50-gb427a3f9, branche dev) : fichiers uapi/ identiques, valeurs comprises.
# Le gestionnaire exige la même UAPI que le kernel, sinon il bride ses fonctions.
KSU_REPO="https://github.com/KernelSU-Next/KernelSU-Next.git"
KSU_BRANCH="legacy"
KSU_COMMIT="e5f5ec998de88b9fc43c62cff8f7ae12d3f4800a"

# SUSFS v2.3.0 (simonpunk), repris du kernel Floppy (FlopKernel-Series/flop_exynos2100_kernel),
# qui l'intègre au même kernel Exynos 2100 :
#   - susfs/fs, susfs/include : fichiers SUSFS, identiques en bfd972290 et dc17ad08a
#   - susfs/susfs-kernel.patch : modifications SUSFS du kernel, prises en bfd972290
#     (dernier commit Floppy en 5.4.302, comme la ROM), sans le reste de Floppy
#   - susfs/ksu-susfs-glue.patch : ajouts SUSFS de Floppy à KernelSU-Next ; sa copie de
#     KernelSU-Next (dc17ad08a) est exactement e5f5ec99 plus ces ajouts

KERNEL_VARIANT="${KERNEL_VARIANT:-ksun}"
case "$KERNEL_VARIANT" in
    origine|ksun|ksun-susfs) ;;
    *) echo "KERNEL_VARIANT doit valoir origine, ksun ou ksun-susfs" >&2; exit 1 ;;
esac

# Étiquette du build, reprise dans le nom du zip et affichée au flash
KERNEL_LABEL="${KERNEL_LABEL:-$KERNEL_VARIANT}"

BOOT_PARTITION_SIZE=67108864   # taille de la partition boot (64 Mio)

# ----------------------------------------------------------------- Dossiers ---
KERNEL_DIR="$WORK/kernel"
OUT_DIR="$WORK/out"
CLANG_DIR="$WORK/clang-$CLANG_VERSION"
MKBOOTIMG_DIR="$WORK/mkbootimg"
AK3_DIR="$WORK/anykernel3"
KSU_DIR="$WORK/KernelSU-Next"
ROM_DIR="$WORK/rom"
DIST_DIR="$WORK/dist"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mATTENTION : %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mERREUR : %s\033[0m\n' "$*" >&2; exit 1; }

# ------------------------------------------------------------------- Outils ---
need() {
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null || die "commande manquante : $cmd"
    done
}

# Récupère un dépôt git sur un commit précis, sans l'historique.
fetch_commit() {
    local repo="$1" commit="$2" dir="$3"
    if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" = "$commit" ]; then
        return 0
    fi
    rm -rf "$dir"
    git init -q "$dir"
    git -C "$dir" remote add origin "$repo"
    git -C "$dir" fetch -q --depth 1 origin "$commit"
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

# Récupère une branche avec son historique (sans le contenu des anciens fichiers) :
# KernelSU-Next calcule sa version à partir du nombre de commits et du dernier tag.
fetch_history() {
    local repo="$1" branch="$2" commit="$3" dir="$4"
    if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)" = "$commit" ]; then
        return 0
    fi
    rm -rf "$dir"
    git clone -q --filter=blob:none --single-branch --branch "$branch" "$repo" "$dir"
    git -C "$dir" -c advice.detachedHead=false checkout -q "$commit"
}

use_clang() {
    if [ -n "$CLANG_BIN" ]; then
        warn "clang imposé : $CLANG_BIN (différent de celui de la ROM)"
    else
        CLANG_BIN="$CLANG_DIR/bin"
        "$CLANG_BIN/clang" --version | grep -q "$CLANG_VERSION" \
            || die "clang $CLANG_VERSION introuvable dans $CLANG_BIN"
    fi
    export PATH="$CLANG_BIN:$PATH"
}

kmake() {
    make -C "$KERNEL_DIR" O="$OUT_DIR" ARCH=arm64 LLVM=1 LLVM_IAS=1 \
        CROSS_COMPILE=aarch64-linux-gnu- "$@"
}

# ------------------------------------------------------------------- Étapes ---
step_toolchain() {
    log "Compilateur clang-$CLANG_VERSION"
    if [ -n "$CLANG_BIN" ] || [ -x "$CLANG_DIR/bin/clang" ]; then
        echo "Déjà présent"
        return 0
    fi
    need curl tar
    mkdir -p "$CLANG_DIR"
    curl -fsSL --retry 5 --retry-delay 10 -o "$WORK/clang.tar.gz" "$CLANG_URL"
    tar -xzf "$WORK/clang.tar.gz" -C "$CLANG_DIR"
    rm -f "$WORK/clang.tar.gz"
}

# Ajoute KernelSU-Next aux sources du kernel, comme son setup.sh, puis pose les hooks
integrate_ksun() {
    log "KernelSU-Next ($KSU_BRANCH, ${KSU_COMMIT:0:12})"
    fetch_history "$KSU_REPO" "$KSU_BRANCH" "$KSU_COMMIT" "$KSU_DIR"
    # Repart d'un KernelSU-Next propre (une compilation SUSFS précédente l'a modifié)
    git -C "$KSU_DIR" reset -q --hard
    git -C "$KSU_DIR" clean -q -fdx
    if [ "$KERNEL_VARIANT" = ksun-susfs ]; then
        log "Ajouts SUSFS à KernelSU-Next (mack/susfs/ksu-susfs-glue.patch)"
        git -C "$KSU_DIR" apply --verbose "$SCRIPT_DIR/susfs/ksu-susfs-glue.patch"
    fi

    ln -sfn "$KSU_DIR/kernel" "$KERNEL_DIR/drivers/kernelsu"
    # shellcheck disable=SC2016  # $(CONFIG_KSU) est pour make, pas pour le shell
    printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$KERNEL_DIR/drivers/Makefile"
    [ "$(tail -n 1 "$KERNEL_DIR/drivers/Kconfig")" = "endmenu" ] \
        || die "drivers/Kconfig : fin de fichier inattendue"
    sed -i '$d' "$KERNEL_DIR/drivers/Kconfig"
    printf 'source "drivers/kernelsu/Kconfig"\n\nendmenu\n' >> "$KERNEL_DIR/drivers/Kconfig"

    log "Hooks manuels (mack/ksun-hooks.patch)"
    git -C "$KERNEL_DIR" apply --verbose "$SCRIPT_DIR/ksun-hooks.patch"

    if [ "$KERNEL_VARIANT" = ksun-susfs ]; then
        log "SUSFS (mack/susfs/)"
        cp "$SCRIPT_DIR/susfs/fs/susfs.c" "$KERNEL_DIR/fs/"
        cp "$SCRIPT_DIR/susfs/include/linux/susfs.h" "$SCRIPT_DIR/susfs/include/linux/susfs_def.h" \
            "$KERNEL_DIR/include/linux/"
        git -C "$KERNEL_DIR" apply --verbose "$SCRIPT_DIR/susfs/susfs-kernel.patch"
    fi

    # Sans ce fichier, les sources modifiées ajouteraient « -dirty » à la version du
    # kernel. On garde exactement celle de la ROM.
    printf -- '-g%s\n' "${KERNEL_COMMIT:0:12}" > "$KERNEL_DIR/.scmversion"
}

step_sources() {
    need git
    log "Sources du kernel ($KERNEL_TAG)"
    fetch_commit "$KERNEL_REPO" "$KERNEL_COMMIT" "$KERNEL_DIR"
    # Repart de sources propres : KernelSU-Next modifie certains fichiers en compilant
    git -C "$KERNEL_DIR" reset -q --hard
    git -C "$KERNEL_DIR" clean -q -fdx
    case "$KERNEL_VARIANT" in
        ksun|ksun-susfs) integrate_ksun ;;
    esac
    log "mkbootimg"
    fetch_commit "$MKBOOTIMG_REPO" "$MKBOOTIMG_COMMIT" "$MKBOOTIMG_DIR"
    log "AnyKernel3"
    fetch_commit "$AK3_REPO" "$AK3_COMMIT" "$AK3_DIR"
}

step_rom() {
    need curl unzip sha256sum brotli cpio gzip fsck.erofs python3
    log "Images d'origine de la ROM ($ROM_TAG)"
    if [ -f "$ROM_DIR/.ok" ]; then
        echo "Déjà extraites"
        return 0
    fi
    rm -rf "$ROM_DIR"
    mkdir -p "$ROM_DIR/vendor_ramdisk"

    curl -fsSL --retry 5 --retry-delay 10 -o "$ROM_DIR/rom.zip" "$ROM_URL"
    echo "$ROM_SHA256  $ROM_DIR/rom.zip" | sha256sum -c -
    unzip -q "$ROM_DIR/rom.zip" boot.img vendor_boot.img vendor_dlkm.new.dat.br -d "$ROM_DIR"
    rm -f "$ROM_DIR/rom.zip"

    python3 "$MKBOOTIMG_DIR/unpack_bootimg.py" --boot_img "$ROM_DIR/boot.img" \
        --out "$ROM_DIR/boot" > "$ROM_DIR/boot.txt"
    python3 "$MKBOOTIMG_DIR/unpack_bootimg.py" --boot_img "$ROM_DIR/vendor_boot.img" \
        --out "$ROM_DIR/vendor_boot" > /dev/null

    # Les modules .ko sont à deux endroits : ramdisk de vendor_boot et vendor_dlkm
    gzip -dc "$ROM_DIR/vendor_boot/vendor_ramdisk" \
        | (cd "$ROM_DIR/vendor_ramdisk" && cpio -idm --quiet)
    brotli -d "$ROM_DIR/vendor_dlkm.new.dat.br" -o "$ROM_DIR/vendor_dlkm.img"
    fsck.erofs --extract="$ROM_DIR/vendor_dlkm" "$ROM_DIR/vendor_dlkm.img"

    touch "$ROM_DIR/.ok"
}

# La ROM embarque sa config : toute différence, hors version d'outil et KernelSU-Next,
# est bloquante
compare_with_rom() {
    log "Comparaison avec la config de la ROM"
    local ignore='^CONFIG_(CC_VERSION_TEXT|CLANG_VERSION|LLD_VERSION|AS_VERSION)=|CONFIG_KSU'
    if diff <(grep -Ev "$ignore" "$WORK/rom.config" | grep CONFIG_ | sort) \
            <(grep -Ev "$ignore" "$OUT_DIR/.config" | grep CONFIG_ | sort); then
        echo "Identique (hors KernelSU-Next)"
    else
        die "la config diffère de celle de la ROM (voir ci-dessus)"
    fi
}

step_compile() {
    need make flex bison bc python3 perl
    use_clang
    export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-mathieu}"
    export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-mack-kernel}"

    log "Configuration (les 3 fichiers utilisés par la ROM)"
    kmake gki_defconfig samsung/exynos2100.config samsung/o1s.config > "$WORK/config.log" 2>&1 \
        || { tail -n 40 "$WORK/config.log"; die "échec de la configuration"; }

    "$KERNEL_DIR/scripts/extract-ikconfig" "$ROM_DIR/boot/kernel" > "$WORK/rom.config"
    grep -q '^CONFIG_MODVERSIONS=y' "$WORK/rom.config" || die "config de la ROM illisible"
    compare_with_rom

    if [ "$KERNEL_VARIANT" != origine ]; then
        # Hooks manuels : la ROM a CONFIG_KPROBES=y, KernelSU-Next choisirait sinon les kprobes
        log "Options KernelSU-Next"
        "$KERNEL_DIR/scripts/config" --file "$OUT_DIR/.config" \
            -e KSU -e KSU_MANUAL_HOOK -d KSU_DEBUG
        if [ "$KERNEL_VARIANT" = ksun-susfs ]; then
            # Les options SUSFS restent à leur valeur par défaut, comme chez Floppy
            "$KERNEL_DIR/scripts/config" --file "$OUT_DIR/.config" -e KSU_SUSFS
        fi
        kmake olddefconfig > /dev/null
        grep -E '^CONFIG_KSU' "$OUT_DIR/.config"
        grep -q '^CONFIG_KSU=y' "$OUT_DIR/.config" || die "CONFIG_KSU absent"
        grep -q '^CONFIG_KSU_MANUAL_HOOK=y' "$OUT_DIR/.config" || die "CONFIG_KSU_MANUAL_HOOK absent"
        if [ "$KERNEL_VARIANT" = ksun-susfs ]; then
            grep -q '^CONFIG_KSU_SUSFS=y' "$OUT_DIR/.config" || die "CONFIG_KSU_SUSFS absent"
        fi
        compare_with_rom
    fi

    # Les modules sont compilés aussi : ils déterminent les symboles que le kernel exporte
    log "Compilation ($JOBS tâches)"
    kmake -j"$JOBS" Image modules
    ls -lh "$OUT_DIR/arch/arm64/boot/Image"

    if [ "$KERNEL_VARIANT" != origine ]; then
        grep -q ' ksu_handle_sys_reboot$' "$OUT_DIR/System.map" \
            || die "KernelSU-Next absent du kernel compilé"
        echo "KernelSU-Next présent dans le kernel"
    fi
    if [ "$KERNEL_VARIANT" = ksun-susfs ]; then
        grep -q ' susfs_init$' "$OUT_DIR/System.map" || die "SUSFS absent du kernel compilé"
        echo "SUSFS présent dans le kernel"
    fi
}

step_check() {
    log "Compatibilité du nouveau kernel avec les modules de la ROM"
    python3 "$SCRIPT_DIR/check_modules.py" \
        --symvers "$OUT_DIR/Module.symvers" \
        --system-map "$OUT_DIR/System.map" \
        --modules "$ROM_DIR/vendor_ramdisk/lib/modules" "$ROM_DIR/vendor_dlkm/lib/modules"
}

# Zip AnyKernel3 : moteur d'osm0sis + notre anykernel.sh + le kernel
make_zip() {
    local release zip_dir zip_name
    release="$(cat "$OUT_DIR/include/config/kernel.release")"
    zip_dir="$WORK/zip"
    zip_name="kernel-mack-o1s-${KERNEL_LABEL}-${release%%-*}-${KERNEL_COMMIT:0:12}.zip"

    log "Zip AnyKernel3 ($zip_name)"
    rm -rf "$zip_dir"
    mkdir -p "$zip_dir"
    cp -r "$AK3_DIR/META-INF" "$AK3_DIR/tools" "$AK3_DIR/LICENSE" "$zip_dir/"
    cp "$SCRIPT_DIR/anykernel.sh" "$zip_dir/anykernel.sh"
    cp "$OUT_DIR/arch/arm64/boot/Image" "$zip_dir/Image"

    # Texte affiché par le recovery pendant le flash (ASCII pour sa police)
    sed -i "s|^kernel.string=.*|kernel.string=Kernel Mack o1s - ${KERNEL_LABEL} - ${release}|" \
        "$zip_dir/anykernel.sh"
    grep -q "^kernel.string=.*${KERNEL_LABEL}" "$zip_dir/anykernel.sh" \
        || die "anykernel.sh : kernel.string non mis à jour"

    (cd "$zip_dir" && zip -q -r -9 -X "$DIST_DIR/$zip_name" .)
    unzip -l "$DIST_DIR/$zip_name"
}

step_package() {
    need python3 tar sha256sum zip
    log "Création des images"
    rm -rf "$DIST_DIR"
    mkdir -p "$DIST_DIR" "$WORK/tar/nouveau" "$WORK/tar/origine"

    # Seul le kernel change : ramdisk, version et niveau de patch restent ceux de la ROM
    local os_version patch_level cmdline
    os_version="$(sed -n 's/^os version: //p' "$ROM_DIR/boot.txt")"
    patch_level="$(sed -n 's/^os patch level: //p' "$ROM_DIR/boot.txt")"
    cmdline="$(sed -n 's/^command line args: //p' "$ROM_DIR/boot.txt")"
    python3 "$MKBOOTIMG_DIR/mkbootimg.py" --header_version 3 \
        --kernel "$OUT_DIR/arch/arm64/boot/Image" \
        --ramdisk "$ROM_DIR/boot/ramdisk" \
        --cmdline "$cmdline" \
        --os_version "$os_version" --os_patch_level "$patch_level" \
        --output "$DIST_DIR/boot.img"

    [ "$(stat -c %s "$DIST_DIR/boot.img")" -le "$BOOT_PARTITION_SIZE" ] \
        || die "boot.img dépasse la taille de la partition"

    # Odin reconnaît la partition au nom du fichier contenu dans le tar
    cp "$DIST_DIR/boot.img" "$WORK/tar/nouveau/boot.img"
    cp "$ROM_DIR/boot.img"  "$WORK/tar/origine/boot.img"
    tar --format=ustar --owner=0 --group=0 -C "$WORK/tar/nouveau" -cf "$DIST_DIR/boot-nouveau.tar" boot.img
    tar --format=ustar --owner=0 --group=0 -C "$WORK/tar/origine" -cf "$DIST_DIR/boot-origine.tar" boot.img
    cp "$OUT_DIR/.config" "$DIST_DIR/kernel.config"
    make_zip

    (cd "$DIST_DIR" && sha256sum -- * > SHA256SUMS)
    log "Terminé"
    strings -n 20 "$OUT_DIR/arch/arm64/boot/Image" | grep -m1 '^Linux version' || true
    ls -lh "$DIST_DIR"
}

# ---------------------------------------------------------------- Lancement ---
mkdir -p "$WORK"
case "${1:-all}" in
    all)
        step_toolchain; step_sources; step_rom; step_compile; step_check; step_package ;;
    toolchain|sources|rom|compile|check|package)
        "step_$1" ;;
    *)
        die "étape inconnue : $1" ;;
esac
