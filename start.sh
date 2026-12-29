#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$PROJECT_DIR"
PROJECT_DIR="$(pwd -P)"
PORT="${PORT:-3000}"
DIST_DIR="$PROJECT_DIR/dist"
DEPLOYMENT_FILE="${OPENCODE_WEB_DIR:-/home/runner/work/_temp/omgithub-web}/deployment-output.json"
export PROJECT_DIR PORT

run() { /usr/bin/time -p "$@"; }
run mkdir -p "$DIST_DIR" "$(dirname "$DEPLOYMENT_FILE")"

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
    run npm ci --no-audit --no-fund
  elif [[ -f "$PROJECT_DIR/pnpm-lock.yaml" ]] && command -v pnpm >/dev/null 2>&1; then
    run pnpm install --frozen-lockfile
  elif [[ -f "$PROJECT_DIR/yarn.lock" ]] && command -v yarn >/dev/null 2>&1; then
    run yarn install --frozen-lockfile
  else
    run npm install --no-audit --no-fund
  fi

  has_build="$(run node -e 'const p=require(process.argv[1]); process.stdout.write(p.scripts?.build ? "yes" : "no")' "$PROJECT_DIR/package.json")"
  if [[ "$has_build" == yes ]]; then
    run npm run build
  fi

  if [[ ! -f "$DIST_DIR/index.html" ]]; then
    for candidate in "$PROJECT_DIR/build" "$PROJECT_DIR/out" "$PROJECT_DIR"; do
      if [[ -f "$candidate/index.html" ]]; then
        if [[ "$candidate" != "$DIST_DIR" && "$candidate" != "$PROJECT_DIR" ]]; then
          run cp -a "$candidate/." "$DIST_DIR/"
        elif [[ "$candidate" == "$PROJECT_DIR" ]]; then
          run bash -c 'tar --exclude=./dist --exclude=./node_modules --exclude=./.git --exclude=./.agents --exclude=./.omgithub -cf - . | tar -xf - -C "$1"' _ "$DIST_DIR"
        fi
        break
      fi
    done
  fi
elif [[ -f "$PROJECT_DIR/index.html" ]]; then
  run bash -c 'tar --exclude=./dist --exclude=./node_modules --exclude=./.git --exclude=./.agents --exclude=./.omgithub -cf - . | tar -xf - -C "$1"' _ "$DIST_DIR"
fi

if [[ ! -f "$DIST_DIR/index.html" ]]; then
  echo "No package build or static index.html was found under $PROJECT_DIR; refusing to publish an empty preview." >&2
  exit 1
fi

run node -e 'const fs=require("node:fs"); const p=process.env; fs.writeFileSync(process.argv[1], JSON.stringify({project:p.PROJECT_DIR,directory:process.argv[2]}))' "$DEPLOYMENT_FILE" "$DIST_DIR"

run node --input-type=module <<'NODE'
import { createServer } from 'node:http'
import { readFileSync, statSync } from 'node:fs'
import { extname, resolve, sep } from 'node:path'

const root = resolve(process.env.PROJECT_DIR, 'dist')
const types = { '.html':'text/html; charset=utf-8', '.js':'text/javascript; charset=utf-8', '.mjs':'text/javascript; charset=utf-8', '.css':'text/css; charset=utf-8', '.json':'application/json; charset=utf-8', '.svg':'image/svg+xml', '.png':'image/png', '.jpg':'image/jpeg', '.webp':'image/webp', '.ico':'image/x-icon', '.woff':'font/woff', '.woff2':'font/woff2' }
const server = createServer((req, res) => {
  try {
    const pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname)
    let file = resolve(root, `.${pathname}`)
    if (file !== root && !file.startsWith(root + sep)) { res.writeHead(403); res.end('Forbidden'); return }
    if (statSync(file).isDirectory()) file = resolve(file, 'index.html')
    const body = readFileSync(file)
    res.writeHead(200, { 'Content-Type': types[extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-cache' })
    if (req.method === 'HEAD') res.end(); else res.end(body)
  } catch {
    res.writeHead(404, { 'Content-Type':'text/plain; charset=utf-8' })
    res.end('Not found')
  }
})
server.listen(Number(process.env.PORT || 3000), '0.0.0.0', () => console.log(`Serving ${root} on port ${process.env.PORT || 3000}`))
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => server.close(() => process.exit(0)))
NODE
