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
| `launch/launch-target` | Boot the target guest against the live hop |
| `launch/sign-release` | Have the live guest sign a release's ID block, for `launch-target` to launch it with |
| `launch/migrate` | Fetch the release, boot the target, publish the upgrade, record the tag after `receipt.bin` |
| `launch/prepare-host` | Install QEMU, tmux and gh |
| `.github/workflows/release.yml` | Build, measure, and attest each network; publish one release |
| `.github/workflows/reproduce.yml` | Build the mainnet image on two runners and fail unless the bytes match |

Each network has its own directory under the hops directory, `zns-hops/mainnet` and `zns-hops/testnet`. `current` in that directory is the tag of the live guest for that network. It advances when a migration writes `receipt.bin`. A later `migrate` may name an older tag. The same directory holds that network's images, logs, snapshots, and upgrade and transport directories.

## Networks

`versions.toml` lists `networks`. The same pins build one image per network: `zns-mint` and `zns-keygen` choose the network at compile time, and the image's Zebra config names it. Each network's image has its own measurement.

A tag push builds every network and publishes one release. Each network's files are named `zns-<network>-*`, for example `zns-testnet-initrd.img`. Running the workflow on a tag with a source guest's values and its network adds `zns-<network>-upgrade.bin` and `zns-<network>-upgrade.toml`. That run does not build: it packs the document against the initrd and measurement the tag already published.

Every launch command takes `ZNS_NETWORK=mainnet` or `ZNS_NETWORK=testnet`. That selects the directory. A `current` file still sitting directly in `zns-hops` belongs to one network. Stop that guest, then move `network`, `current`, `images`, `logs`, `snapshots`, `upgrade-from-*`, and `transport-from-*` into `zns-hops/mainnet` or `zns-hops/testnet` before the next command for that network.

## Console

`launch-genesis` starts the guest in tmux session `zns-<network>-source`. That session is the guest serial console, and it is also appended to `logs/<tag>.console` in that network's directory. Attach with `tmux attach -t zns-mainnet-source` or `tmux attach -t zns-testnet-source`. Every 10 minutes the guest repeats the release it is running, whether Zebra is healthy and ready, the latest Zcash block, whether mint is up, memory available, and free space on the ZNS and Zebra disks.

`Ctrl-a c` switches to the QEMU monitor. `quit` stops the VM, and `Ctrl-a c` returns to the guest. `Ctrl-a x` stops it directly. This is the host powering the VM off. The guest policy keeps that monitor from reading guest memory.

Each network has two pairs of host ports. The guest itself listens on 9465 and 9998. Mainnet's pairs are mint `9465` with Zebra `9999`, and mint `19465` with Zebra `19999`. Testnet's pairs are mint `10465` with Zebra `10999`, and mint `20465` with Zebra `20999`. `launch-genesis` takes the low pair. Each migrate takes the other pair of that same network: the live guest keeps the forwards it was started with when its tmux session is renamed, so the next guest has to use the pair that is free. The launch command prints the pair, and appends a line to `logs/<tag>.ports` in that network's directory. The line is the role, `genesis` or `target`, then the mint port, the Zebra port, and the reason, which names the network. A later start of that tag adds another line. Set `ZNS_MINT_FWD` and `ZNS_ZEBRA_FWD` together to choose a pair by hand. A target guest starts in tmux session `zns-<network>-target`. Its console is also written to a log file.

## Moving a guest

Run this on the host, from a checkout of the release you are moving to or launching: `git checkout <tag>`. Signing in and out of GitHub is covered separately. The hops directory on this host is `/home/ubuntu/zns-hops/<network>`. The file `current` in that directory is the release that is live for that network.

`fetch-release` downloads a release's kernel and OVMF with its initrd, and `launch-genesis` and `launch-target` boot them. A release from before the StageX build has neither; its guest boots `build/vmlinuz` and `build/OVMF.amdsev.fd`, which the `prepare-host` of that release's checkout downloads. Either way `launch-guest.sh` refuses a kernel or OVMF that does not match this checkout's `versions.toml`.

The first guest is started once. Point it at the two disk images already on the host. This command does not create or replace them. It downloads and verifies the release's initrd for this network, starts the guest in tmux session `zns-<network>-source`, and writes the console to `logs/<tag>.console` in that network's directory.

```bash
sudo ZNS_NETWORK=testnet \
  ZNS_STATE_IMG=/home/ubuntu/zns-v0.1.x-state.img \
  ZEBRA_STATE_IMG=/home/ubuntu/zebra-state.img \
  ./launch/launch-genesis v0.1.x
tmux attach -t zns-testnet-source
```

Detach from tmux with `Ctrl-b d` if you need the shell back; the guest keeps running. The console prints the Treasury address to fund. Wait until it prints `ceremony complete`. The guest does not print the access-code public key. A new seed needs it for its access codes, so add it to the mint's boot log before a new genesis.

To move that guest to another release, open a second terminal and run the command below. It stops immediately if that user is not logged in to GitHub.

```bash
sudo ZNS_NETWORK=testnet ./launch/migrate v0.1.x
```

To launch that release under the seed's ID key, run `sudo ZNS_NETWORK=testnet ./launch/sign-release v0.1.x` first: the live guest signs its ID block from the same upgrade document, and `launch-target` passes it to QEMU. A tag whose ZNS disk already exists gets none.

Replace `v0.1.x` with the release you are moving to. An older tag is a rollback, and the command allows it. Run the command as shown. The disk variables from the first command belong only there; if they are still set, `migrate` exits before it starts. The new ZNS disk is an empty file under `/home/ubuntu/zns-hops/<network>/images/<new-tag>/`. The new Zebra disk is filled from the newest chain snapshot on [snapshots.zfnd.org](https://snapshots.zfnd.org/) that this Zebra can open, when that file does not already exist. If none can, the command stops before creating the disk. The live guest's disks are not copied. A file already in that directory is left unchanged. The download stays in `/home/ubuntu/zns-hops/<network>/snapshots/`. After the new guest's Zebra is syncing, that download can be deleted. The Zebra disk image stays.

Wait until the command prints `current is now v0.1.x`. That is the point at which the move has landed. The new guest's tmux session is then `zns-<network>-source`, and its console says so, including the host ports that guest keeps. The guest you started from is `zns-<network>-previous`, and its console names the host ports it keeps. A source on v3.1.0 or earlier keeps its mint serving until the new guest's receipt. A source on a later release stops its mint before the seed leaves. Either way, the old console then logs `this mint is stopped for good`, and the new mint starts and scans its wallet.

Pressing Ctrl-C while that command is still waiting stops only the wait. The new guest keeps running, in `zns-<network>-target`, and `current` stays on the old release. Run the same command again and it continues waiting. If it says `zns-<network>-previous` already exists, stop that guest, close the session, and run the same command again. If it says `zns-<network>-target` is missing, `current` stays on the old release unless the new guest is already the `zns-<network>-source` session.

Leave both guests running until the old console logs `this mint is stopped for good`. Until then the new guest's mint is paused, and quitting the old guest leaves no mint running. Do not restart the new guest before that line either: a restart without this hop's transport directory skips the pause, and both mints would serve. Then attach to the old one with `tmux attach -t zns-<network>-previous`, then `Ctrl-a c`, then `quit`, when you are ready to stop it. Detach with `Ctrl-b d`. The next move is another `migrate` from a second terminal. Do not restart the live guest for that.

Attach to the live guest with `tmux attach -t zns-<network>-source`. Its console is also `/home/ubuntu/zns-hops/<network>/logs/v0.1.x.console`. The host ports are the ones that launch printed. The last line of `logs/<tag>.ports` is the role, those two ports, and the reason. The next migrate uses the other pair for that network.

If `migrate` says the transport directory already has files, delete the files in `/home/ubuntu/zns-hops/<network>/transport-from-<old-tag>` and run `migrate` again. `current` stays on the old release until the move lands. Do not delete or recreate the live guest's disk images.

## Upgrading the live guest

Once the live guest was launched with an ID block, its capsule is sealed under the seed's ID key, and any release it signs an ID block for opens that capsule on this chip. An upgrade on this host is then a restart on the same disks:

```bash
sudo ZNS_NETWORK=testnet ./launch/upgrade v0.1.x
```

The live guest signs the release's ID block from its upgrade document, so the release workflow must have run on that tag with the live guest's values. Then its QEMU stops, and the release starts on the same disks and host ports in `zns-<network>-source`. The seed does not move, and Zebra keeps its chain. The mint is down from the stop until its wallet scan ends. If the release does not start, the previous release starts again and `current` stays on it. A live guest launched without an ID block is refused: migrate it once to a release launched with an ID block.

## Preparing a host

On a new machine, from a checkout of this release:

```bash
sudo ./launch/prepare-host
```

That installs QEMU, tmux, gh, and the tools that format a disk and unpack a Zebra snapshot. Each release's kernel and OVMF come with it through `fetch-release`. Signing in to GitHub is covered separately.
