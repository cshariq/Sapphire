import base64, hashlib, json, subprocess, sys
dl, tools = sys.argv[1], sys.argv[2]
KEY = 'RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV'
sig = open(dl + '/ghostty-1.4.0.tar.gz.minisig').read().split('\n')[1]
assert base64.b64decode(sig)[:2] == b'ED'
digest = hashlib.blake2b(open(dl + '/ghostty-1.4.0.tar.gz', 'rb').read(), digest_size=64).digest()
subprocess.run(['swift', tools + '/verify.swift', KEY, sig, base64.b64encode(digest).decode()], check=True)
want = json.load(open(dl + '/zig.json'))['0.17.1']['aarch64-macos']['shasum']
have = hashlib.sha256(open(dl + '/zig-aarch64-macos-0.17.1.tar.xz', 'rb').read()).hexdigest()
sys.exit(0 if want == have and not print('zig checksum ok') else 'ZIG CHECKSUM MISMATCH')
