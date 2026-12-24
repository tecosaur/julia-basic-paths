#!/bin/bash
# Run the FUSE tests against a real kernel, from somewhere that has no /dev/fuse: `test/fusevm.sh [julia]`
#
# This boots the running kernel under QEMU with a small initramfs, shares the whole filesystem into it read-only
# over 9p, and runs `test/fuse.jl` there as root. It needs `qemu-system-x86_64`, the kernel's image and modules
# under /usr/lib/modules, and `zstd` and `cpio`. Without KVM it takes a few minutes.
set -euo pipefail

project=$(cd "$(dirname "$0")/.." && pwd)
julia=$(readlink -f "$(command -v "${1:-julia}")")
kernel=$(uname -r)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$work"/root/{bin,lib64,modules,dev,proc,sys,host}
ln -s lib64 "$work/root/lib"
for program in bash mount chroot kmod; do
    binary=$(readlink -f "$(command -v $program)")
    cp "$binary" "$work/root/bin/$program"
    ldd "$binary" | awk '/=> \//{print $1, $3} /^\t\//{print $1, $1}' | while read -r name library; do
        cp -Lf "$library" "$work/root/lib64/$(basename "$name")"
    done
done
mv "$work/root/bin/kmod" "$work/root/bin/insmod"
for module in fs/netfs/netfs net/9p/9pnet fs/9p/9p net/9p/9pnet_virtio; do
    zstd -dqc "/usr/lib/modules/$kernel/kernel/$module.ko.zst" > "$work/root/modules/$(basename $module).ko"
done

cat > "$work/root/init" <<INIT
#!/bin/bash
export PATH=/bin
mount -t devtmpfs dev /dev
exec > /dev/console 2>&1 < /dev/console
mount -t proc proc /proc
echo 1 > /proc/sys/kernel/sysrq
for module in netfs 9pnet 9p 9pnet_virtio; do insmod /modules/\$module.ko; done
mount -t 9p -o trans=virtio,version=9p2000.L,ro,msize=1048576,cache=loose hostroot /host || echo o > /proc/sysrq-trigger
mount -t proc proc /host/proc; mount -t sysfs sys /host/sys; mount -t devtmpfs dev /host/dev; mount -t tmpfs tmpfs /host/run
exec chroot /host /bin/bash "$work/guest.sh"
INIT
chmod +x "$work/root/init"

cat > "$work/guest.sh" <<GUEST
export HOME=/run/home TMPDIR=/run/tmp JULIA_DEPOT_PATH=/run/depot:$HOME/.julia PATH=/run/bin:/usr/bin:/bin:/usr/sbin:/sbin
mkdir -p \$HOME \$TMPDIR /run/depot /run/bin
modprobe fuse
# Shared in from an unprivileged user, the helper would be set-uid to nobody: a plain copy runs as root
cp /usr/bin/fusermount3 /run/bin/fusermount3
cd "$project"
"$julia" --project=. -e 'using Test, Paths; const P = PosixPath; include("test/fuse.jl")'
echo "fusevm: Julia exited with \$?"
sleep 1 # or what the kernel says of powering off can land within that line
echo o > /proc/sysrq-trigger
read -t 30
GUEST

(cd "$work/root" && find . | cpio -o -H newc -R 0:0 2> /dev/null | gzip -1 > "$work/initrd.img")
qemu-system-x86_64 -machine q35 -accel kvm -accel tcg,thread=multi -cpu max -smp 4 -m 6G -display none -no-reboot \
    -kernel "/usr/lib/modules/$kernel/vmlinuz" -initrd "$work/initrd.img" -append "console=ttyS0 rdinit=/init panic=-1 loglevel=3" \
    -serial "file:$work/console.log" -virtfs local,path=/,mount_tag=hostroot,security_model=none,readonly=on,multidevs=remap
sed 's/\x1b\[[0-9;]*m//g' "$work/console.log"
grep -q "fusevm: Julia exited with 0" "$work/console.log"
