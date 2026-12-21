# Doorman for OpenWrt 25.12

This branch adds a third-party package repository for the router. The existing Android and iOS builds are unchanged. The router and optional browser console are architecture-independent. The workflow uses the MediaTek Filogic SDK for 25.12.7 and pins the console checkout at 3e8630300a23b3ea94196e4d1b06e546e79fa3fe. Review the console pin and bump the package release for dashboard-only changes.

## First build

Push the branch and check **Actions → Doorman OpenWrt feed**. The branch build signs with a temporary key and uploads a test artifact. Never add a test key to a production router. Only the named branch triggers a push build. A pull request changing package inputs also runs the checks.

For a local SDK build on a clean Ubuntu 24.04 checkout, use the apt dependencies in the workflow, then run

```sh
git clone https://github.com/darsaliq00/doorman-console.git console
git -C console checkout --detach 3e8630300a23b3ea94196e4d1b06e546e79fa3fe
bash packaging/sdk.sh
bash packaging/build-feed.sh sdk console/www
bash packaging/test-feed.sh sdk/staging_dir/host/bin/apk console/www
bash packaging/sign-feed.sh sdk/staging_dir/host/bin/apk test
```

Build in a fresh workspace. Do not commit sdk/, site/ or console/. No signing key is supplied. Test fixtures exercise installation paths and signatures only. Deploy only the SDK-built packages. The workflow validates the downloaded SDK against the SHA256 manifest from the same HTTPS server. For stronger provenance, independently verify OpenWrt's release signature before production use.

## Enable publishing

1. Review the workflow and protect main and release tags. Restrict who can edit Actions workflows and issue releases. A repository signing secret is accessible to trusted workflows with access to repository secrets. Anyone controlling it could sign router software.
2. On a trusted, persistent machine with OpenSSL and GitHub CLI logged into the repository owner, run `bash packaging/configure-key.sh`. It creates a key under ~/.config/doorman-feed/, sets the DOORMAN_APK_KEY Actions secret and writes the public key to packaging/doorman.pem. Back up the private key securely. Do not paste it into chat or commit it.
3. Review and commit only packaging/doorman.pem for key setup. Publish its SHA256 fingerprint separately through a trusted channel. Merge the tested branch when ready.
4. Under Settings → Pages choose GitHub Actions only if the repository has no existing Pages site to preserve. Deployment replaces the entire Pages site. Require approval for the github-pages environment if available.
5. Run **Doorman OpenWrt feed** manually from main with **Publish** checked. Check the deployment and the URLs below. Production signing fails if the private key and committed public key disagree. Optionally set the repository variable DOORMAN_AUTO_PUBLISH to true for future stable releases tagged vX.Y.Z matching PKG_VERSION. Unrelated and prerelease tags must never be used for publishing. Each deployment serves the current version only.
6. Validate on a spare router before announcing support. Back up config, check DHCP and SSH access, run the install, verify `doorman doctor`, existing device list, pairing, web UI, reboot and removal. Setup changes firewall and web server configuration. Keep port 8099 private. Do not expose it to the WAN.

## Router setup after publication

Get packaging/add-feed.sh from the reviewed branch and copy it to /tmp on the router. Obtain the 64-character SHA256 fingerprint of packaging/doorman.pem from the maintainer independently. Adding the key trusts its owner to sign packages. The script checks the fingerprint, configures https://darsaliq00.github.io/doorman/25.12/packages.adb and previews installation. Use a trusted router connection.

```sh
sh /tmp/add-feed.sh YOUR_VERIFIED_PUBLIC_KEY_SHA256
apk add doorman
# Optional browser dashboard, pulls in doorman automatically
apk add doorman-web
```

For updates run `apk update` and `apk add --upgrade doorman` (include doorman-web if installed). To uninstall, remove the dashboard first, then the router package. Remove /etc/apk/repositories.d/doorman.list and /etc/apk/keys/doorman.pem only when retiring the feed. The official firmware builder may still omit third-party packages. Save the feed details and config before upgrading.

## Upstream OpenWrt package

Run `python3 packaging/upstream.py /tmp/doorman-export` with a new destination. It creates an independent net/doorman recipe, OpenWrt integration files and a deterministic GPL source archive. The recipe targets the matching release asset. Publish the exact archive before testing a clean download. The release asset does not exist yet. If a release is immutable, use a new version. Do not commit the archive into openwrt/packages.

Review the core first. The dashboard needs separate licensing and a reproducible source build before upstream submission. Replace the maintainer field with your preferred public name and email. Review the automatic extras.sh package installation, selfcheck --fix, migration of legacy files, service restarts, HTTP listener, firewall changes and uninstall behavior with maintainers. Make changes opt-in as needed before submission. The draft retains existing router behavior.

Copy net/doorman into a fork of openwrt/packages on master. In a clean matching SDK with that fork configured as the packages feed, run

```sh
./scripts/feeds update -a
./scripts/feeds install -p packages doorman
make defconfig
make package/doorman/clean
make package/doorman/compile V=s
```

Test from a clean router and an existing installation. Record exact firmware, target, package revision, test results and behavior on removal. Follow https://github.com/openwrt/packages/blob/master/CONTRIBUTING.md and its AI policy. Disclose AI assistance and sign off personally after review. Upstream acceptance and release availability are separate from this feed.
