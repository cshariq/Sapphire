import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor as Pool
W = sys.argv[1]; D = W + '/deps'; env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=W + '/cache')
pinned = open(W + '/src/build.zig.zon.json').read(); urls = []
for u in filter(None, map(str.strip, open(W + '/src/build.zig.zon.txt'))):
    if u.startswith('git+'):
        base, ref = u[4:].split('#'); u = base.split('?')[0].removesuffix('.git') + f'/archive/{ref}.tar.gz'
    urls.append(u)
def one(job):
    i, u = job; d = f'{D}/{i:02d}'; os.makedirs(d + '/x', exist_ok=True); f = d + '/archive.tar.gz'
    if not os.path.exists(f) and subprocess.run(['curl', '-sfL', '--retry', '3', '--max-time', '200', '-o', f, u]).returncode: return u, 'DOWNLOAD FAILED'
    if subprocess.run(['tar', 'xf', f, '-C', d + '/x']).returncode: return u, 'UNPACK FAILED'
    top = os.listdir(d + '/x'); root = d + '/x/' + top[0] if len(top) == 1 and os.path.isdir(d + '/x/' + top[0]) else d + '/x'
    for source in (root, f) if root == d + '/x' else (root,):
        r = subprocess.run([W + '/zig/zig', 'fetch', source], capture_output=True, text=True, env=env, cwd=W); h = r.stdout.strip()
        if h and h in pinned: break
    return u, None if h and h in pinned else 'HASH NOT PINNED ' + (h or r.stderr.strip()[:200])
res = list(Pool(6).map(one, enumerate(urls))); bad = [r for r in res if r[1]]
print(len(res) - len(bad), 'of', len(res), 'libraries match the hashes Ghostty pins')
for b in bad: print(*b)
sys.exit(1 if bad else 0)
