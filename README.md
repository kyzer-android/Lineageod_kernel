# Kernel de la ROM Mack pour Galaxy S21 (o1s)

Recompile le kernel de la ROM LineageOS 23.2 de Macktherealonereally, puis y
ajoute KernelSU-Next (hooks manuels) et SUSFS, étape par étape.

| Étape | Contenu | État |
|---|---|---|
| 1 | Kernel d'origine, sans modification (variante `origine`) | ✅ Démarre sur le S21 |
| 2 | + KernelSU-Next (branche `legacy`, hooks manuels, variante `ksun`) | ✅ Root fonctionnel |
| 3 | + SUSFS v2.3.0 (variante `ksun-susfs`) | En test |

## Lancer un build

Onglet **Actions** > **Kernel Mack o1s** > **Run workflow**, choisir la variante
(`ksun` par défaut). Compter environ 30 min.

GitHub emballe le résultat dans un zip (`kernel-mack-o1s-<variante>.zip`) : le
dézipper d'abord. Il contient :

- `kernel-mack-o1s-<variante>-*.zip` : zip AnyKernel3 à flasher depuis le recovery
  (sideload ou fichier). Il ne remplace que le kernel : le ramdisk du téléphone est conservé
- `boot-nouveau.tar` : kernel recompilé, à flasher avec Odin dans **AP**
- `boot-origine.tar` : boot d'origine de la ROM, pour revenir en arrière
- `boot.img`, `kernel.config`, `SHA256SUMS`

Seule la partition `boot` change. Le build s'arrête avant de créer les images si
un module `.ko` de la ROM n'accepte pas le nouveau kernel (`mack/check_modules.py`).

⚠️ Le téléphone doit avoir le `vendor_boot` et le `dtbo` de la ROM Mack. Après un
kernel qui les remplace (Floppy par exemple), reflasher d'abord la ROM Mack.

## KernelSU-Next (variante `ksun`)

- Sources : branche `legacy`, commit figé dans `mack/build.sh`
- Hooks manuels : `mack/ksun-hooks.patch` (exec, faccessat, stat, newfstat, read,
  input, reboot). Le setuid passe par le hook LSM de KernelSU-Next.
- La version du kernel reste celle de la ROM (`.scmversion`), sans suffixe `-dirty`
- Gestionnaire : KernelSU-Next `v3.4.2-50-gb427a3f9` (UAPI 6). Le kernel est figé
  sur le commit `e5f5ec99` de `legacy` (UAPI 6, version 33327). Le gestionnaire exige
  la même UAPI que le kernel : la 3.4.2 officielle (UAPI 5) irait avec `465490a2`

## SUSFS (variante `ksun-susfs`)

SUSFS v2.3.0 (simonpunk), repris du kernel Floppy (`FlopKernel-Series/flop_exynos2100_kernel`),
qui l'intègre déjà au même kernel Exynos 2100 :

- `mack/susfs/fs/susfs.c`, `mack/susfs/include/linux/susfs*.h` : fichiers SUSFS
  (identiques dans les commits Floppy `bfd972290` et `dc17ad08a`)
- `mack/susfs/susfs-kernel.patch` : modifications SUSFS du kernel, prises dans
  `bfd972290` (dernier commit Floppy en 5.4.302, comme la ROM). Le reste de Floppy
  (fake uname, spoof BPF, masquage « lineage » dans maps, etc.) est écarté
- `mack/susfs/ksu-susfs-glue.patch` : ajouts SUSFS de Floppy à KernelSU-Next. La copie de
  KernelSU-Next de Floppy (`dc17ad08a`) est exactement `e5f5ec99` plus ces ajouts, donc
  même version (33327) et même UAPI (6) que la variante `ksun`
- Hooks KernelSU-Next : les mêmes que `ksun` (`mack/ksun-hooks.patch`)
- Options SUSFS : toutes à leur valeur par défaut (activées), comme chez Floppy
- Côté téléphone : module `susfs4ksu` (outil `ksu_susfs`) pour configurer SUSFS

## Build local (WSL2 Ubuntu 24.04)

```bash
sudo apt-get install -y bc binutils binutils-aarch64-linux-gnu bison brotli cpio \
  erofs-utils flex kmod libelf-dev libssl-dev python3 unzip zip
KERNEL_VARIANT=ksun bash mack/build.sh   # tout
KERNEL_VARIANT=ksun bash mack/build.sh compile   # ou une seule étape
```

## Références

- Kernel : `Macktherealonereally/android_kernel_samsung_universal2100`, tag
  `lineage-23.2-20261106`, commit `bbd93b759d2a`
- ROM : `Macktherealonereally/Exynos-LineageOS-Mack-ROM`, releases du 6 et du 19 novembre 2026
  (même commit de kernel)
- Compilateur : clang `r563880c` d'AOSP, celui de la ROM
- Zip : [AnyKernel3](https://github.com/osm0sis/AnyKernel3) d'osm0sis, commit `41f04bdb4ee3`
