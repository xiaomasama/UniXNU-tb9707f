#!/bin/bash
set -euo pipefail

DEVICE_DIR=$(cd "$(dirname "$0")/.." && pwd)
CORE_DIR=${UNIXNU_CORE_DIR:-$(cd "$DEVICE_DIR/../UniXNU" && pwd)}

if [ "$(uname -s)" != Darwin ]; then
  echo "This script builds the legacy AdrenoMetal GPU addon and must run on macOS with Xcode." >&2
  exit 1
fi

export PATH="$(brew --prefix bison)/bin:$(brew --prefix llvm)/bin:$(brew --prefix rustup)/bin:$HOME/.cargo/bin:$PATH"
export HOMEBREW_NO_AUTO_UPDATE=1

cd "$CORE_DIR"
mkdir -p .cache build

echo "== preparing Mesa source"
python3 - "$CORE_DIR" <<'PY'
import json
import shutil
import subprocess
import sys
from pathlib import Path

core = Path(sys.argv[1])
pins = json.loads((core / 'scripts/data/adreno-compiler-inputs.json').read_text())
src = core / '.cache/mesa-work'
if src.exists():
    shutil.rmtree(src)
src.mkdir(parents=True)
subprocess.run(['git', 'init', '-q'], cwd=src, check=True)
subprocess.run(['git', 'remote', 'add', 'origin', 'https://chromium.googlesource.com/external/gitlab.freedesktop.org/mesa/mesa'], cwd=src, check=True)
subprocess.run(['git', 'sparse-checkout', 'init', '--cone'], cwd=src, check=True)
subprocess.run(['git', 'sparse-checkout', 'set', *pins['mesa']['sparse_directories']], cwd=src, check=True)
subprocess.run(['git', 'fetch', '-q', '--depth', '1', '--filter=blob:none', 'origin', pins['mesa']['commit']], cwd=src, check=True)
subprocess.run(['git', 'checkout', '-q', 'FETCH_HEAD'], cwd=src, check=True)
for patch in pins['patches']:
    subprocess.run(['git', 'apply', str(core / patch)], cwd=src, check=True)
head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=src, text=True).strip()
if head != pins['mesa']['commit']:
    raise SystemExit(f'Mesa checkout {head} differs from pin {pins["mesa"]["commit"]}')
print('Mesa', head, 'and', len(pins['patches']), 'patches ready')
PY

echo "== preparing metal2vulkan source"
python3 - "$CORE_DIR" <<'PY'
import json
import shutil
import subprocess
import sys
from pathlib import Path

core = Path(sys.argv[1])
pin = json.loads((core / 'scripts/data/gpu-metal-vulkan-inputs.json').read_text())['translator']['commit']
src = core / '.cache/gpu-reference/metal2vulkan'
if src.exists():
    shutil.rmtree(src)
src.mkdir(parents=True)
subprocess.run(['git', 'init', '-q'], cwd=src, check=True)
subprocess.run(['git', 'remote', 'add', 'origin', 'https://github.com/UniXNU/metal2vulkan.git'], cwd=src, check=True)
subprocess.run(['git', 'fetch', '-q', '--depth', '1', 'origin', pin], cwd=src, check=True)
subprocess.run(['git', 'checkout', '-q', 'FETCH_HEAD'], cwd=src, check=True)
head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=src, text=True).strip()
if head != pin:
    raise SystemExit(f'metal2vulkan checkout {head} differs from pin {pin}')
print('metal2vulkan', head)
PY

echo "== building Turnip (iOS)"
python3 - "$CORE_DIR" <<'PY'
import sys
from pathlib import Path

core = Path(sys.argv[1])
script = core / 'scripts/build-turnip-darwin.py'
text = script.read_text()
old = "''.join('%s = %r\\n' % (k, flags) for k in ('c_args', 'cpp_args', 'objc_args', 'c_link_args', 'cpp_link_args',\n                                                    'objc_link_args')))"
new = "''.join('%s = %r\\n' % (k, flags if not k.endswith('link_args') else flags + ['-Wl,-fixup_chains']) for k in ('c_args', 'cpp_args', 'objc_args', 'c_link_args', 'cpp_link_args', 'objc_link_args')))"
if old in text:
    script.write_text(text.replace(old, new, 1))
elif "-Wl,-fixup_chains" not in text:
    raise SystemExit('Unable to enable chained fixups for the Turnip link')
PY
python3 scripts/build-turnip-darwin.py --target ios

echo "== building native Metal bridge (iOS)"
python3 scripts/build-adreno-metal-bridge.py --target ios

echo "== building NativeAdrenoMetal plugin and daemon (iOS)"
python3 scripts/build-adreno-metal-plugin.py --target ios --no-replay

ADDON="$CORE_DIR/build/tb9707f-gpu-addon.bin"
rm -f "$ADDON"
echo "== packing GPU addon"
python3 scripts/make-gpu-addon.py --publish "$ADDON"

TRUST_JSON="$CORE_DIR/build/adreno-metal-plugin/trust.json"
if [ -f "$TRUST_JSON" ]; then
  cp "$TRUST_JSON" "$CORE_DIR/build/tb9707f-gpu-addon.trust.json"
fi

shasum -a 256 "$ADDON"
ls -lh "$ADDON" "$CORE_DIR/build/tb9707f-gpu-addon.trust.json" 2>/dev/null || true
