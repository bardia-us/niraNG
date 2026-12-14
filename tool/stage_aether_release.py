"""Stage the pinned Android release archives from build/aether-250 after validation."""
from pathlib import Path
import hashlib
import json
import tarfile

root = Path(__file__).resolve().parents[1]
main = root / "android/app/src/main"
lock = json.loads((root / "tool/aether-artifacts.lock.json").read_text())
manifest = {k: lock[k] for k in ("source", "version", "psiphonSource", "psiphonCommit",
                                 "serverEntriesSha256", "serverEntriesCount")}
manifest.update(commit=lock["aetherCommit"], abis={})


def sha(data):
    return hashlib.sha256(data).hexdigest()


entries = main / "assets/aether-psiphon-server-entries.dat"
if sha(entries.read_bytes()) != lock["serverEntriesSha256"]:
    raise ValueError("Unexpected server entries")
for abi, info in lock["abis"].items():
    archive = root / "build/aether-250" / info["archiveUrl"].split("/")[-1]
    if sha(archive.read_bytes()) != info["archiveSha256"]:
        raise ValueError(f"Unexpected archive for {abi}")
    with tarfile.open(archive, "r:gz") as tar:
        core = tar.extractfile("aether").read()
        helper = tar.extractfile("pt/psiphon-tunnel-core").read()
        if ("vcs.revision=" + lock["psiphonCommit"]).encode() not in helper or b"vcs.modified=true" in helper:
            raise ValueError("Unexpected helper source")
        dest = main / "jniLibs" / abi
        dest.mkdir(exist_ok=True, parents=True)
        for name, data in (("aether", core), ("psiphon", helper)):
            if data[:4] != bytes.fromhex("7f454c46") or int.from_bytes(data[18:20], "little") != {
                    "arm64-v8a": 183, "armeabi-v7a": 40, "x86_64": 62}[abi]:
                raise ValueError(f"Unexpected ELF for {abi}")
            (dest / f"lib{name}_nira.so").write_bytes(data)
        notices = main / "assets/licenses/aether" / abi
        notices.mkdir(exist_ok=True, parents=True)
        for item in tar:
            if item.isfile() and item.name.startswith("LICENSES/") and item.name.endswith(".txt"):
                (notices / Path(item.name).name).write_bytes(tar.extractfile(item).read())
        manifest["abis"][abi] = dict(aetherSha256=sha(core), psiphonSha256=sha(helper))
(main / "assets/aether-runtime.json").write_text(json.dumps(manifest, indent=2) + chr(10), encoding="utf-8")
