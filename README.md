# zns-deployment

Reproducible build of the ZNS SEV-SNP guest: the kernel, initramfs, and launch parameters whose bytes the TEE measures.

`zns-mint`, `zns-keygen`, `zns-canon`, and `zns-migrate` are one workspace in [zns-mint](https://github.com/zcashme/zns-mint). `versions.toml` pins the zns-mint and Zebra commits this image builds, the kernel and edk2 sources, and the StageX release whose images compile them. Chain data, the seed capsule, and logs stay on the host.

## What the TEE measures

The digest covers the vCPU count, CPU family, model and stepping, guest features, OVMF, kernel, initrd, and kernel command line. Guest policy is reported next to the digest.

Memory size, the state disks, host port forwards, and 9p mounts are launch settings.

## Rebuilding a release

`image/Containerfile` builds everything the TEE measures from source, in [StageX](https://stagex.tools) images pinned by digest. Any machine with Docker and buildx gets the same bytes, so anyone can check a release:

```bash
git checkout <tag>
./image/build-image.sh mainnet
./launch/install-snp-measure.sh
./launch/measure-guest.sh
cat build/snp-measurement.txt
```

The output must equal the release's `zns-mainnet-snp-measurement.txt`. The measurement covers the kernel, OVMF and the initrd with every program in it, so this one value checks them all. For testnet, build `testnet`. `.github/workflows/reproduce.yml` builds on two runners and compares the bytes on every change to the build.

## Layout

| Path | Role |
| --- | --- |
| `versions.toml` | Networks, commits, StageX release, kernel and edk2 sources, expected kernel and OVMF hashes |
| `image/Containerfile` | Build the six programs, the kernel, OVMF and the initrd from source in StageX images pinned by digest |
| `image/build-image.sh` | Run `image/Containerfile` with the `versions.toml` pins; write `build/` |
| `image/configs/zebrad.toml` | Zebra config baked into the initrd; the build fills in the network and ports |
| `image/initramfs/scripts/init-premount/zns` | PID 1 |
| `image/initramfs/scripts/udhcpc` | DHCP hook: sets the address and route, writes `/run/net-<interface>.conf` |
| `launch/guest-config.sh` | Settings shared by the measurement and the launch |
| `launch/measure-guest.sh` | Expected measurement |
| `launch/print-guest-config.sh` | Settings for the manifest and the upgrade packer |
| `launch/launch-guest.sh` | QEMU command |
| `launch/launch-genesis` | Fetch the release and boot the first guest, upgrade and transport directories mounted |
| `launch/fetch-release` | Download and verify one tag's files for this host's network, including its kernel and OVMF |
| `launch/fetch-zebra-snapshot` | Download a Zebra snapshot this build can open |
| `launch/install-zebra-snapshot` | Put that snapshot on a new target Zebra disk |
| `launch/sign-release` | Have the live guest sign a release's ID block, for `move-target` or `upgrade` to launch it with |
| `launch/move-target` | Boot the new guest of a move on empty disks; record its tag after `receipt.bin` |
| `launch/move-source` | Give the live guest the upgrade document that starts a move |
| `launch/upgrade` | Restart the live guest on another release, on the same disks |
| `launch/prepare-host` | Install QEMU, tmux and gh |
| `.github/workflows/release.yml` | Build, measure, and attest each network; publish one release |
| `.github/workflows/reproduce.yml` | Build the mainnet image on two runners and fail unless the bytes match |

Each network has its own directory under the hops directory, `zns-hops/mainnet` and `zns-hops/testnet`. `current` in that directory is the tag of the live guest for that network. `move-target` advances it once the new guest of a move writes `receipt.bin`, and `upgrade` once the new release starts. Either may name an older tag. The same directory holds that network's images, logs, snapshots, and upgrade and transport directories.

## Networks

`versions.toml` lists `networks`. The same pins build one image per network: `zns-mint` and `zns-keygen` choose the network at compile time, and the image's Zebra config names it. Each network's image has its own measurement.

A tag push builds every network and publishes one release. Each network's files are named `zns-<network>-*`, for example `zns-testnet-initrd.img`. Running the workflow on a tag with a source guest's values and its network adds `zns-<network>-upgrade.bin` and `zns-<network>-upgrade.toml`. That run does not build: it packs the document against the initrd and measurement the tag already published.

Every launch command takes `ZNS_NETWORK=mainnet` or `ZNS_NETWORK=testnet`. That selects the directory. A `current` file still sitting directly in `zns-hops` belongs to one network. Stop that guest, then move `network`, `current`, `images`, `logs`, `snapshots`, `upgrade-from-*`, and `transport-from-*` into `zns-hops/mainnet` or `zns-hops/testnet` before the next command for that network.

## Console

`launch-genesis` starts the guest in tmux session `zns-<network>-source`. That session is the guest serial console, and it is also appended to `logs/<tag>.console` in that network's directory. Attach with `tmux attach -t zns-mainnet-source` or `tmux attach -t zns-testnet-source`. Every 10 minutes the guest repeats the release it is running, whether Zebra is healthy and ready, the latest Zcash block, whether mint is up, memory available, and free space on the ZNS and Zebra disks.

`Ctrl-a c` switches to the QEMU monitor. `quit` stops the VM, and `Ctrl-a c` returns to the guest. `Ctrl-a x` stops it directly. This is the host powering the VM off. The guest policy keeps that monitor from reading guest memory.

Each network has two pairs of host ports. The guest itself listens on 9465 and 9998. Mainnet's pairs are mint `9465` with Zebra `9999`, and mint `19465` with Zebra `19999`. Testnet's pairs are mint `10465` with Zebra `10999`, and mint `20465` with Zebra `20999`. `launch-genesis` takes the low pair. `move-target` takes the pair that the live guest on this host does not use, since both guests run during a move, or the low pair when no guest of that network runs here. The launch command prints the pair, and appends a line to `logs/<tag>.ports` in that network's directory. The line is the role, `genesis` or `target`, then the mint port, the Zebra port, and the reason, which names the network. A later start of that tag adds another line. Set `ZNS_MINT_FWD` and `ZNS_ZEBRA_FWD` together to choose a pair by hand. A target guest starts in tmux session `zns-<network>-target`. Its console is also written to a log file.

## Moving a guest

Run this on the host, from a checkout of the release you are moving to or launching: `git checkout <tag>`. Signing in and out of GitHub is covered separately. The hops directory on this host is `/home/ubuntu/zns-hops/<network>`. The file `current` in that directory is the release that is live for that network.

`fetch-release` downloads a release's kernel and OVMF with its initrd, and `launch-genesis`, `move-target` and `upgrade` boot them. A release from before the StageX build has neither; its guest boots `build/vmlinuz` and `build/OVMF.amdsev.fd`, which the `prepare-host` of that release's checkout downloads. Either way `launch-guest.sh` refuses a kernel or OVMF that does not match this checkout's `versions.toml`.

The first guest is started once. Point it at the two disk images already on the host. This command does not create or replace them. It downloads and verifies the release's initrd for this network, starts the guest in tmux session `zns-<network>-source`, and writes the console to `logs/<tag>.console` in that network's directory.

```bash
sudo ZNS_NETWORK=testnet \
  ZNS_STATE_IMG=/home/ubuntu/zns-v0.1.x-state.img \
  ZEBRA_STATE_IMG=/home/ubuntu/zebra-state.img \
  ./launch/launch-genesis v0.1.x
tmux attach -t zns-testnet-source
```

Detach from tmux with `Ctrl-b d` if you need the shell back; the guest keeps running. The console prints the Treasury address to fund. Wait until it prints `ceremony complete`. The guest does not print the access-code public key. A new seed needs it for its access codes, so add it to the mint's boot log before a new genesis.

A move hands the seed from the live guest to a new guest on empty disks, on this host or on another machine. Upgrades on one chip do not move the seed; see "Upgrading the live guest". Before a move, the release workflow must have run on the tag with the live guest's values.

To launch the new guest under the seed's ID key, run `sudo ZNS_NETWORK=testnet ./launch/sign-release v0.1.x` on the live guest's host first. The live guest signs the release's ID block into `images/v0.1.x/`. When the new guest goes on another machine, copy `id-block.bin` and `id-auth.bin` into `images/v0.1.x/` there.

A live guest on v3.1.0 or earlier cannot sign an ID block, so it takes two moves to reach the ID key. The first moves it to a release that can sign, launched without an ID block. The second moves it from there to a release launched with the ID block that the first one signs. From then on, an upgrade is a restart.

On the new guest's host:

```bash
sudo ZNS_NETWORK=testnet ./launch/move-target v0.1.x
```

It boots the new guest in tmux session `zns-<network>-target` on an empty ZNS disk in `images/v0.1.x/`, and a Zebra disk filled from the newest chain snapshot on [snapshots.zfnd.org](https://snapshots.zfnd.org/) that this Zebra can open, unless that disk already exists. It refuses a ZNS disk that already exists, and a channel that is not empty. The new guest's channel is `incoming/transport/` in the network's directory. The command then waits, and sets `current` once the new guest writes `receipt.bin`. Ctrl-C stops only the wait; run it again to keep waiting.

On the live guest's host:

```bash
sudo ZNS_NETWORK=testnet ./launch/move-source v0.1.x
```

It puts the release's upgrade document in `upgrade-from-<live-tag>/`. From then on the live guest's mint is stopped for good. The live guest's channel is `transport-from-<live-tag>/`.

Carry these files between the two channels, in this order. Each file appears in its channel once the guest that writes it is ready.

| Step | From | To | Files |
| --- | --- | --- | --- |
| 1 | live guest | new guest | `source.ready` |
| 2 | new guest | live guest | `offer.bin`, `attestation.bin` |
| 3 | live guest | new guest | `encrypted_seed.bin`, `source_attestation.bin`, `zns_custody_manifest.toml` |
| 4 | new guest | live guest | `receipt.bin`, `receipt_attestation.bin` |
| 5 | live guest | new guest | `source.paused` |

Copy each file into the other channel as `.<name>.tmp`, then rename it to `<name>` in that channel. A guest reads a file as soon as its name appears, so it must never see a partial copy. Every file is encrypted to the other guest or covered by a report its chip signed, so how a file travels does not matter. When both guests run on one machine, both channels are in the network's directory there.

The new guest takes the seed at step 3 and writes its receipt. Its mint starts after step 5, once its Zebra is ready and its wallet is scanned. A live guest on v3.1.0 or earlier keeps its mint serving until step 4. A live guest on a later release stops it before step 1. The old guest's console logs `this mint is stopped for good` when it writes `source.paused`. If the new guest restarts before step 5, for example after a host reboot, it no longer reads `incoming/transport/`: carry `source.paused` into `transport-from-<tag>/` on its host instead.

Once the new guest mints, stop the old one: attach to its session, then `Ctrl-a c`, then `quit`. Its disks keep its copy of the seed. Never start another move from those disks while the guest that took the seed is running.

To start over after a failed move, stop the new guest, then delete its `images/<tag>/zns-state.img`, `incoming/`, `upgrade-from-<tag>/` and `transport-from-<tag>/` on its host. On the live guest's host, delete the files in `upgrade-from-<live-tag>/` and `transport-from-<live-tag>/`. Do not delete or recreate the live guest's disk images.

The console of each guest is also `logs/<tag>.console` in the network's directory. The last line of `logs/<tag>.ports` is the role, the two host ports, and the reason.

## Upgrading the live guest

Once the live guest was launched with an ID block, its capsule is sealed under the seed's ID key, and any release it signs an ID block for opens that capsule on this chip. An upgrade on this host is then a restart on the same disks:

```bash
sudo ZNS_NETWORK=testnet ./launch/upgrade v0.1.x
```

The live guest signs the release's ID block from its upgrade document, so the release workflow must have run on that tag with the live guest's values. Then its QEMU stops, and the release starts on the same disks and host ports in `zns-<network>-source`. The seed does not move, and Zebra keeps its chain. The mint is down from the stop until its wallet scan ends. If the release does not start, the previous release starts again and `current` stays on it. A live guest launched without an ID block is refused: move it once to a release launched with an ID block. Stop any other guest of that network on this host first, such as the old guest of a move.

## Preparing a host

On a new machine, from a checkout of this release:

```bash
sudo ./launch/prepare-host
```

That installs QEMU, tmux, gh, and the tools that format a disk and unpack a Zebra snapshot. Each release's kernel and OVMF come with it through `fetch-release`. Signing in to GitHub is covered separately.
