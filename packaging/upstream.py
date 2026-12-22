"""Stage a standalone core recipe and deterministic source asset outside this checkout."""
import gzip
import hashlib
import re
import shutil
import sys
import tarfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
pkg = root / "openwrt/doorman"
recipe = (pkg / "Makefile").read_text()
version = re.search(r"^PKG_VERSION:=(.+)$", recipe, re.M)[1]
out = Path(sys.argv[1]).resolve()
dest = out / "net/doorman"
out.mkdir(exist_ok=False)
(dest / "files").mkdir(parents=True)
base = f"doorman-{version}"
archive = out / f"{base}.tar.gz"
src = root / "router/doorman"
for filename in ["doorman.init", "90-doorman.hotplug"]:
    shutil.copyfile(src / filename, dest / "files" / filename)
shutil.copyfile(pkg / "files/doorman.uci-defaults", dest / "files/doorman.uci-defaults")
inputs = [root / "LICENSE", *sorted(src.glob("*.uc"))]
inputs += [src / x for x in ("doorman", "api", "portal.cgi", "ask.cgi", "setup.sh", "extras.sh",
                             "mesh.sh", "ts-zone.sh", "uninstall.sh", "web.sh")]
with archive.open("wb") as raw, gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as gz:
    with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for path in inputs:
            assert path.is_file() and not path.is_symlink()
            info = tarfile.TarInfo(f"{base}/{path.name}")
            info.size, info.mode = path.stat().st_size, 0o644
            with path.open("rb") as f:
                tar.addfile(info, f)
digest = hashlib.sha256(archive.read_bytes()).hexdigest()
recipe = recipe[recipe.index("include $(TOPDIR)"):]
recipe = recipe.split("# The web app (http")[0].rstrip() + "\n\n$(eval $(call BuildPackage,doorman))\n"
recipe = recipe[:recipe.index("# The router files")] + recipe[recipe.index("define Build/Compile"):]
recipe = re.sub(r"PKG_RELEASE:=\d+", """PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/darsaliq00/doorman/releases/download/v$(PKG_VERSION)/
PKG_HASH:=""" + digest + "\nPKG_LICENSE_FILES:=LICENSE", recipe)
recipe = recipe.replace("$(PKG_BUILD_DIR)/doorman.init", "./files/doorman.init")
recipe = recipe.replace("$(PKG_BUILD_DIR)/90-doorman.hotplug", "./files/90-doorman.hotplug")
assert "doorman-console" not in recipe and "CURDIR" not in recipe and "PKG_HASH:=" in recipe
(dest / "Makefile").write_text(recipe)
print(digest, archive.name)
