### AnyKernel3 : kernel de la ROM Mack pour Galaxy S21 (o1s)
## Remplace uniquement le kernel de la partition boot. Le ramdisk et la ligne
## de commande déjà présents sur le téléphone sont conservés.
## kernel.string est complété par mack/build.sh au moment du build.

### AnyKernel setup
# global properties
properties() { '
kernel.string=Kernel Mack o1s
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=o1s
device.name2=o1sxxx
device.name3=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties


### AnyKernel install
# boot shell variables
BLOCK=/dev/block/platform/13100000.ufs/by-name/boot;
IS_SLOT_DEVICE=0;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

# boot install
split_boot; # extrait le boot actuel, sans décompresser le ramdisk
flash_boot; # remet le nouveau kernel avec le ramdisk d'origine, puis écrit boot
## end boot install
