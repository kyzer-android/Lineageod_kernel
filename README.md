# Kernel de la ROM Mack pour Galaxy S21 (o1s)

Recompile le kernel de la ROM LineageOS 23.2 de Macktherealonereally, puis y
ajoute KernelSU-Next (hooks manuels) et SUSFS, étape par étape.

| Étape | Contenu | État |
|---|---|---|
| 1 | Kernel d'origine, sans modification | En test |
| 2 | + KernelSU-Next (branche `legacy`, hooks manuels) | À faire |
| 3 | + SUSFS | À faire |

## Lancer un build

Onglet **Actions** > **Kernel Mack o1s** > **Run workflow**. Compter environ 1 h.

Le résultat (artefact `kernel-mack-o1s-origine`) contient :

- `kernel-mack-o1s-origine-*.zip` : zip AnyKernel3 à flasher depuis le recovery
  (sideload ou fichier). Il ne remplace que le kernel : le ramdisk du téléphone est conservé
- `boot-nouveau.tar` : kernel recompilé, à flasher avec Odin dans **AP**
- `boot-origine.tar` : boot d'origine de la ROM, pour revenir en arrière
- `boot.img`, `kernel.config`, `SHA256SUMS`

Seule la partition `boot` change. Le build s'arrête avant de créer les images si
un module `.ko` de la ROM n'accepte pas le nouveau kernel (`mack/check_modules.py`).

## Build local (WSL2 Ubuntu 24.04)

```bash
sudo apt-get install -y bc binutils binutils-aarch64-linux-gnu bison brotli cpio \
  erofs-utils flex kmod libelf-dev libssl-dev python3 unzip zip
bash mack/build.sh            # tout
bash mack/build.sh compile    # ou une seule étape
```

## Références

- Kernel : `Macktherealonereally/android_kernel_samsung_universal2100`, tag
  `lineage-23.2-20261106`, commit `bbd93b759d2a`
- ROM : `Macktherealonereally/Exynos-LineageOS-Mack-ROM`, releases du 6 et du 19 novembre 2026
  (même commit de kernel)
- Compilateur : clang `r563880c` d'AOSP, celui de la ROM
- Zip : [AnyKernel3](https://github.com/osm0sis/AnyKernel3) d'osm0sis, commit `41f04bdb4ee3`
