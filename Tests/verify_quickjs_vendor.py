from pathlib import Path
import hashlib, json
root = Path('Vendor/QuickJS')
manifest = json.loads((root / 'provenance.json').read_text(encoding='utf-8'))
assert manifest['commit'] == '1cbb32a0b5d235b04cfffb55889958b4ea147fed'
for name, hashes in manifest['files'].items():
    data = (root / name).read_bytes().replace(b'\r\n', b'\n')
    assert hashlib.sha256(data).hexdigest() == hashes['vendoredSHA256'], name
assert (Path('Sources/Resources/QuickJS-LICENSE.txt').read_bytes().replace(b'\r\n',b'\n') == (root / 'LICENSE').read_bytes().replace(b'\r\n',b'\n'))
print('QuickJS source pin, patch hashes and bundled MIT notice verified.')
