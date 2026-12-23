#!/bin/sh
# Installateur de DevPulse pour Linux. N'utilise pas sudo : tout va dans ton dossier personnel.
# Usage : sh devpulse-install.sh [--yes]
set -eu

NODE_MAJOR=24
NODE_MIRROR=${NODE_MIRROR:-https://nodejs.org/dist}
SHARE=${XDG_DATA_HOME:-$HOME/.local/share}
ROOT="$SHARE/devpulse"
BIN="$HOME/.local/bin"
COMMAND="$BIN/devpulse"
YES=0
TMP=

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  E=$(printf '\033'); GREEN="${E}[32m"; RED="${E}[31m"; BOLD="${E}[1m"; DIM="${E}[2m"; OFF="${E}[0m"
else
  GREEN=; RED=; BOLD=; DIM=; OFF=
fi

say() { printf '  %s\n' "$*"; }
fail() { printf '\n  %s✘ %s%s\n\n' "$RED" "$1" "$OFF" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
cleanup() { if [ -n "$TMP" ]; then rm -rf "$TMP"; fi; }
trap cleanup EXIT
trap 'exit 130' INT TERM

ask() {
  [ "$YES" = 0 ] || return 0
  printf '\n  %s [O/n] ' "$1"
  read -r answer || return 1
  case $answer in ''|o|O|oui|Oui|OUI|y|Y) return 0 ;; *) return 1 ;; esac
}

fetch() {
  if has curl; then curl -fsSL "$1" -o "$2"
  elif has wget; then wget -qO "$2" "$1"
  else fail "Il faut curl ou wget pour télécharger Node.js. Installe l'un des deux, puis recommence."
  fi
}

node_works() {
  [ -x "$1" ] && "$1" -e '
    const [major, minor] = process.versions.node.split(".").map(Number);
    process.exit(major > 22 || (major === 22 && minor >= 13) ? 0 : 1)' >/dev/null 2>&1
}

install_node() {
  case $(uname -m) in
    x86_64) arch=x64 ;;
    aarch64|arm64) arch=arm64 ;;
    ppc64le) arch=ppc64le ;;
    s390x) arch=s390x ;;
    *) fail "Installe Node.js $NODE_MAJOR avec l'outil de ton système, puis recommence." ;;
  esac
  if ldd --version 2>&1 | grep -qi musl; then
    fail "Sur ce système, installe d'abord Node.js 22.13 ou plus (Alpine : apk add nodejs), puis recommence."
  fi
  url=$NODE_MIRROR/latest-v$NODE_MAJOR.x
  fetch "$url/SHASUMS256.txt" "$TMP/sums" || fail "Téléchargement impossible. Vérifie ta connexion, puis recommence."
  file=$(awk -v s="-linux-$arch.tar.gz" 'substr($2, length($2) - length(s) + 1) == s { print $2; exit }' "$TMP/sums")
  [ -n "$file" ] || fail "Node.js est introuvable pour cet ordinateur."
  say "Téléchargement de Node.js..."
  fetch "$url/$file" "$TMP/$file" || fail "Téléchargement interrompu. Recommence."
  awk -v f="$file" '$2 == f' "$TMP/sums" > "$TMP/sum"
  (cd "$TMP" && sha256sum -c sum >/dev/null 2>&1) || fail "Le fichier téléchargé est abîmé ou modifié. Rien n'a été installé."
  mkdir "$TMP/runtime"
  tar -xzf "$TMP/$file" -C "$TMP/runtime" --strip-components=1
  node_works "$TMP/runtime/bin/node" ||
    fail "Node.js ne fonctionne pas sur ce système. Installe-le avec ton outil habituel, puis recommence."
  rm -rf "$ROOT/runtime"
  mv "$TMP/runtime" "$ROOT/runtime"
}

for arg in "$@"; do
  case $arg in
    --yes|-y) YES=1 ;;
    *) printf 'Usage : sh %s [--yes]\n' "${0##*/}"; exit 0 ;;
  esac
done

[ "$(uname -s)" = Linux ] || fail "Cet installateur est prévu pour Linux."
[ "$(id -u)" != 0 ] || [ -n "${DEVPULSE_ROOT_OK:-}" ] || fail "Lance cette commande sans sudo, avec ton compte habituel."
if [ -e "$COMMAND" ] && ! grep -q 'Commande DevPulse' "$COMMAND"; then
  fail "$COMMAND existe déjà et n'appartient pas à DevPulse."
fi

NODE=
for candidate in "$ROOT/runtime/bin/node" "$(command -v node || true)"; do
  if [ -n "$candidate" ] && node_works "$candidate"; then NODE=$candidate; break; fi
done

printf '\n  %sInstallation de DevPulse%s\n\n' "$BOLD" "$OFF"
say "• Copier DevPulse dans $ROOT"
[ -n "$NODE" ] || say "• Télécharger Node.js $NODE_MAJOR, seulement pour DevPulse"
say "• Ajouter la commande devpulse et l'icône dans ton menu d'applications"
ask "On y va ?" || { say "D'accord, rien n'a été modifié."; exit 0; }
printf '\n'

TMP=$(mktemp -d)
mkdir -p "$ROOT" "$BIN" "$SHARE/applications" "$TMP/app/public"
if [ -z "$NODE" ]; then install_node; NODE="$ROOT/runtime/bin/node"; fi

cat > "$TMP/app/cli.mjs" <<'DEVPULSE_FICHIER'
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { spawn } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';

const HOME = os.homedir();
const ROOT = path.dirname(import.meta.dirname);
const DATA = process.env.DEVPULSE_DATA || path.join(ROOT, 'data');
const RUN = path.join(DATA, 'run.json');
const LOCK = path.join(DATA, 'start.lock');
const LOG = path.join(DATA, 'devpulse.log');
const color = process.stdout.isTTY && !process.env.NO_COLOR;
const paint = (code, text) => (color ? `\x1b[${code}m${text}\x1b[0m` : text);
const say = (text = '') => console.log(text ? `  ${text}` : '');

async function running() {
  try {
    const { pid, port, token } = JSON.parse(fs.readFileSync(RUN, 'utf8'));
    const response = await fetch(`http://127.0.0.1:${port}/api/ping`, { signal: AbortSignal.timeout(2000) });
    const answer = await response.json();
    return answer.app === 'devpulse' && answer.pid === pid ? { pid, port, token } : null;
  } catch {
    return null;
  }
}

async function waitFor(test, tries = 50) {
  for (let i = 0; i < tries; i += 1) {
    const value = await test();
    if (value) return value;
    await sleep(200);
  }
  return null;
}

async function start() {
  fs.mkdirSync(DATA, { recursive: true, mode: 0o700 });
  try {
    if (Date.now() - fs.statSync(LOCK).mtimeMs > 15_000) fs.rmSync(LOCK, { force: true });
  } catch { /* aucun démarrage en cours */ }
  try {
    fs.closeSync(fs.openSync(LOCK, 'wx'));
  } catch {
    return waitFor(running);
  }
  try {
    if (fs.existsSync(LOG) && fs.statSync(LOG).size > 5_000_000) fs.renameSync(LOG, `${LOG}.1`);
    const out = fs.openSync(LOG, 'a', 0o600);
    spawn(process.execPath, ['--disable-warning=ExperimentalWarning', path.join(import.meta.dirname, 'server.mjs')], {
      detached: true, cwd: DATA, stdio: ['ignore', out, out], env: { ...process.env, DEVPULSE_DATA: DATA },
    }).unref();
    return await waitFor(running);
  } finally {
    fs.rmSync(LOCK, { force: true });
  }
}

function openBrowser(url) {
  if (!process.env.DISPLAY && !process.env.WAYLAND_DISPLAY) return Promise.resolve(false);
  return new Promise((resolve) => {
    const child = spawn('xdg-open', [url], { detached: true, stdio: 'ignore' });
    child.once('error', () => resolve(false));
    child.once('spawn', () => { child.unref(); resolve(true); });
  });
}

async function request(server, address, method = 'GET') {
  const response = await fetch(`http://127.0.0.1:${server.port}${address}`, { method, headers: { 'x-devpulse-token': server.token ?? '' } });
  if (!response.ok) throw new Error(`réponse ${response.status}`);
  return response.json();
}

async function open() {
  const already = await running();
  const server = already ?? await start();
  if (!server) {
    say(paint(31, "✘ DevPulse n'a pas réussi à démarrer."));
    say(`Le détail est dans : ${LOG}`);
    process.exitCode = 1;
    return;
  }
  const url = `http://127.0.0.1:${server.port}`;
  const { code } = await request(server, '/api/login', 'POST');
  const link = `${url}/entrer?code=${code}`;
  const opened = await openBrowser(link);
  say();
  say(paint(32, already ? '✔ DevPulse est déjà lancé' : '✔ DevPulse est lancé'));
  say(opened ? `Il s'ouvre dans ton navigateur : ${url}` : `Ouvre cette adresse dans ton navigateur (valable 10 minutes, une seule fois) : ${link}`);
  say(paint(2, 'Il continue à surveiller tes sites même si tu fermes cette fenêtre.'));
  say(paint(2, 'Pour l\'arrêter : devpulse stop'));
  say();
}

async function stop(quiet = false) {
  const server = await running();
  if (!server) { if (!quiet) say('DevPulse est déjà arrêté.'); return true; }
  process.kill(server.pid, 'SIGTERM');
  const stopped = await waitFor(async () => !(await running()));
  if (!stopped) { say(paint(31, "✘ DevPulse ne s'est pas arrêté.")); process.exitCode = 1; return false; }
  if (!quiet) say('✔ DevPulse est arrêté. Tes sites ne sont plus surveillés.');
  return true;
}

async function status() {
  const server = await running();
  if (!server) { say('DevPulse est arrêté. Pour le lancer : devpulse'); return; }
  const { monitors } = await request(server, '/api/state');
  const down = monitors.filter((m) => m.state === 'down');
  say(paint(32, `✔ DevPulse est lancé : http://127.0.0.1:${server.port}`));
  say(`Sites surveillés : ${monitors.length}, en panne : ${down.length}`);
  for (const m of down) say(paint(31, `✘ ${m.name} : ${m.cause}`));
}

async function uninstall() {
  if (path.basename(ROOT) !== 'devpulse' || !fs.existsSync(path.join(ROOT, '.installed'))) {
    say('Cette copie de DevPulse n\'a pas été posée par l\'installateur.');
    process.exitCode = 1;
    return;
  }
  const terminal = readline.createInterface({ input: process.stdin, terminal: false });
  const lines = terminal[Symbol.asyncIterator]();
  const yes = async (question) => {
    process.stdout.write(`  ${question} [o/N] `);
    return /^(o|oui|y|yes)$/i.test(((await lines.next()).value ?? '').trim());
  };
  try {
    if (!(await yes('Désinstaller DevPulse ?'))) { say("D'accord, rien n'a changé."); return; }
    const erase = await yes('Effacer aussi tes sites et leur historique ? C\'est définitif.');
    if (!(await stop(true))) return;
    const share = path.dirname(ROOT);
    const targets = [path.join(HOME, '.local/bin/devpulse'), path.join(share, 'applications/devpulse.desktop'),
      path.join(ROOT, 'app'), path.join(ROOT, 'runtime'), path.join(ROOT, '.installed')];
    if (erase) targets.push(DATA);
    for (const target of targets) fs.rmSync(target, { recursive: true, force: true });
    say('✔ DevPulse est désinstallé.');
    if (!erase) say(`Tes données sont gardées dans : ${DATA}`);
  } finally {
    terminal.close();
  }
}

function help() {
  say();
  say('devpulse              lance DevPulse et ouvre le tableau de bord');
  say('devpulse status       dit si DevPulse tourne et si un site est en panne');
  say('devpulse stop         arrête la surveillance');
  say('devpulse uninstall    désinstalle DevPulse');
  say();
}

const commands = { status, stop: () => stop(), uninstall, help, '--help': help, '-h': help };
const [name] = process.argv.slice(2);
if (!name) await open();
else if (Object.hasOwn(commands, name)) await commands[name]();
else { say(`Commande inconnue : ${name}`); help(); process.exitCode = 2; }
DEVPULSE_FICHIER

cat > "$TMP/app/monitor.mjs" <<'DEVPULSE_FICHIER'
import net from 'node:net';
import { setTimeout as sleep } from 'node:timers/promises';

const PARALLEL = 100;
const MAX_REDIRECTS = 10;
const MAX_PAGE = 2_000_000;
const REDIRECTS = new Set([301, 302, 303, 307, 308]);
const PROTECTED = new Set([401, 403, 429]);

const CAUSES = {
  ENOTFOUND: 'Adresse introuvable (DNS)',
  EAI_AGAIN: 'Adresse introuvable (DNS)',
  ECONNREFUSED: 'Le serveur refuse la connexion',
  ECONNRESET: 'Connexion coupée',
  UND_ERR_SOCKET: 'Connexion coupée',
  EHOSTUNREACH: 'Serveur injoignable',
  ENETUNREACH: 'Serveur injoignable',
  ETIMEDOUT: 'Le serveur ne répond pas à temps',
  UND_ERR_CONNECT_TIMEOUT: 'Le serveur ne répond pas à temps',
  UND_ERR_HEADERS_TIMEOUT: 'Le serveur ne répond pas à temps',
};

export function isLocal(hostname) {
  const host = hostname.replace(/^\[|\]$/g, '');
  if (host === 'localhost' || /\.(localhost|local|lan|home|internal)$/.test(host) || !/[.:]/.test(host)) return true;
  if (net.isIPv4(host)) return /^(0|10|127|169\.254|192\.168|172\.(1[6-9]|2\d|3[01]))\./.test(host);
  return net.isIPv6(host) && /^(::1?$|f[cd]|fe80)/i.test(host);
}

function explain(error) {
  if (error.name === 'TimeoutError') return { code: 'ETIMEDOUT', cause: CAUSES.ETIMEDOUT };
  const inner = error.cause?.errors?.[0] ?? error.cause ?? error;
  const code = inner.code ?? '';
  if (/CERT|SELF_SIGNED|TLS|SSL|UNABLE_TO/.test(code)) return { code, cause: 'Certificat de sécurité invalide' };
  return { code, cause: CAUSES[code] ?? 'Connexion impossible' };
}

const same = (a, b) => a.origin === b.origin;

function withKey(url, headers, { auth_type: type, auth_name: name, auth_secret: secret }) {
  if (!secret) return url;
  if (type === 'bearer') headers.authorization = `Bearer ${secret}`;
  if (type === 'header') headers[name.toLowerCase()] = secret;
  if (type !== 'query') return url;
  const signed = new URL(url);
  signed.searchParams.set(name, secret);
  return signed;
}

async function contains(response, text) {
  const decoder = new TextDecoder();
  let page = '';
  for await (const chunk of response.body ?? []) {
    page += decoder.decode(chunk, { stream: true });
    if (page.includes(text)) return true;
    if (page.length > MAX_PAGE) return false;
  }
  return false;
}

function judge(code, { auth_secret: secret, expect_status: expected }) {
  if (expected) return code === expected ? null : `Code ${code} reçu au lieu de ${expected}`;
  if (secret && (code === 401 || code === 403)) return `Clé API refusée (${code})`;
  if (code < 400 || PROTECTED.has(code)) return null;
  if (code === 404) return 'Page introuvable (404)';
  return code >= 500 ? `Erreur du serveur (${code})` : `Réponse inattendue (${code})`;
}

// Les redirections sont suivies à la main : la clé n'est jamais envoyée à un autre site.
export async function probe(address, options = {}) {
  const start = performance.now();
  const first = new URL(address);
  const signal = AbortSignal.timeout((options.timeout ?? 10) * 1000);
  try {
    let url = first;
    for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
      const headers = { 'user-agent': 'DevPulse/0.3 (surveillance)', 'cache-control': 'no-cache' };
      const target = hop === 0 ? withKey(url, headers, options)
        : same(url, first) && options.auth_type !== 'query' ? withKey(url, headers, options) : url;
      const response = await fetch(target, { redirect: 'manual', signal, headers });
      const code = response.status;
      const location = REDIRECTS.has(code) && code !== options.expect_status && response.headers.get('location');
      if (location) {
        response.body?.cancel().catch(() => {});
        url = new URL(location, url);
        if (!/^https?:$/.test(url.protocol)) return { ok: false, code, cause: 'Redirection vers une adresse invalide' };
        continue;
      }
      const ms = Math.max(1, Math.round(performance.now() - start));
      const cause = judge(code, options)
        ?? (options.expect_text && !(await contains(response, options.expect_text)) ? 'Le texte attendu est absent de la réponse' : null);
      response.body?.cancel().catch(() => {});
      return cause ? { ok: false, code, cause } : { ok: true, ms, code };
    }
    return { ok: false, code: 310, cause: 'Trop de redirections' };
  } catch (error) {
    const { code, cause } = explain(error);
    return { ok: false, errorCode: code, cause };
  }
}

function reach(host) {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port: 443, timeout: 3000 });
    const done = (value) => { socket.destroy(); resolve(value); };
    socket.once('connect', () => done(true));
    socket.once('timeout', () => done(false));
    socket.once('error', () => done(false));
  });
}

export async function hasInternet() {
  const answers = await Promise.all(['1.1.1.1', '8.8.8.8', '9.9.9.9'].map(reach));
  return answers.includes(true);
}

export function createMonitor({ store, notify, log, interval, retryDelay = 5000, attempts = 3, online = hasInternet }) {
  const next = new Map();
  const running = new Set();
  const unreachable = new Set();
  let timer;

  async function check(monitor) {
    const startedAt = Date.now();
    let result;
    for (let attempt = 1; attempt <= attempts; attempt += 1) {
      result = await probe(monitor.url, monitor);
      if (result.ok || attempt === attempts) break;
      await sleep(retryDelay);
    }
    if (!isLocal(new URL(monitor.url).hostname)) {
      if (!result.code && !(await online())) {
        unreachable.add(monitor.id);
        return;
      }
      unreachable.clear();
    }
    const current = store.monitor(monitor.id);
    if (!current || current.url !== monitor.url) return;
    const event = store.record(monitor.id, { ...result, at: Date.now(), startedAt });
    if (event) {
      log(event.type === 'down' ? 'panne' : 'retour', { site: event.name, cause: event.cause });
      notify(event);
    }
  }

  function launch(monitor) {
    running.add(monitor.id);
    next.set(monitor.id, performance.now() + (interval ?? monitor.every * 1000));
    check(monitor)
      .catch((error) => log('erreur', { site: monitor.name, message: error.message }))
      .finally(() => running.delete(monitor.id));
  }

  function tick() {
    const now = performance.now();
    // Le plus en retard passe d'abord : des sites bloqués ne peuvent pas retarder les autres.
    const due = (monitor) => next.get(monitor.id) ?? 0;
    store.monitors()
      .filter((monitor) => !monitor.paused && !running.has(monitor.id) && due(monitor) <= now)
      .sort((a, b) => due(a) - due(b))
      .slice(0, PARALLEL - running.size)
      .forEach(launch);
  }

  return {
    start() { tick(); timer = setInterval(tick, 1000); },
    stop() { clearInterval(timer); },
    checkNow(id) { next.delete(id); tick(); },
    isChecking: (id) => running.has(id),
    isOffline: () => store.monitors().some((monitor) => unreachable.has(monitor.id) && !monitor.paused),
  };
}
DEVPULSE_FICHIER

cat > "$TMP/app/server.mjs" <<'DEVPULSE_FICHIER'
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { openStore } from './store.mjs';
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { createTraffic } from './traffic.mjs';
import { createMonitor, hasInternet, isLocal, probe } from './monitor.mjs';

const APP = import.meta.dirname;
const DATA = process.env.DEVPULSE_DATA;
const FIRST_PORT = Number(process.env.DEVPULSE_PORT) || 4321;
const MAX_SITES = 200;
const RANGES = { day: 86_400_000, week: 7 * 86_400_000, month: 30 * 86_400_000 };
const FILES = {
  '/': ['index.html', 'text/html; charset=utf-8'],
  '/app.js': ['app.js', 'text/javascript; charset=utf-8'],
  '/style.css': ['style.css', 'text/css; charset=utf-8'],
  '/devpulse-compteur.mjs': ['devpulse-compteur.mjs', 'text/javascript; charset=utf-8'],
  '/icon.svg': ['icon.svg', 'image/svg+xml'],
  ...Object.fromEntries([400, 500, 600, 700].map((w) => [`/inter-${w}.woff`, [`inter-${w}.woff`, 'font/woff']])),
};

if (!DATA) {
  console.error('Lance DevPulse avec la commande : devpulse');
  process.exit(1);
}
process.umask(0o077);
fs.mkdirSync(DATA, { recursive: true, mode: 0o700 });

const log = (event, details = {}) => console.log(JSON.stringify({ at: new Date().toISOString(), event, ...details }));
const store = openStore(path.join(DATA, 'devpulse.db'));
for (const suffix of ['', '-wal', '-shm']) {
  if (fs.existsSync(path.join(DATA, `devpulse.db${suffix}`))) fs.chmodSync(path.join(DATA, `devpulse.db${suffix}`), 0o600);
}
store.settleAfterStop();
store.prune();

function notify(event) {
  const title = event.type === 'down' ? `${event.name} est en panne` : `${event.name} fonctionne à nouveau`;
  const child = spawn('notify-send', ['--app-name=DevPulse', `--icon=${path.join(APP, 'public', 'icon.svg')}`,
    `--urgency=${event.type === 'down' ? 'critical' : 'normal'}`, '--', title, event.cause ?? 'Le site répond correctement.'],
  { stdio: 'ignore' });
  child.on('error', () => {});
}

const monitor = createMonitor({
  store, notify, log,
  interval: Number(process.env.DEVPULSE_INTERVAL) || undefined,
  retryDelay: Number(process.env.DEVPULSE_RETRY) || undefined,
});

const traffic = createTraffic({ store, log });

// Seul le compte qui a lancé DevPulse peut lire ces secrets, dans des fichiers privés.
// `devpulse` échange le jeton contre un code à usage unique, et le navigateur l'échange contre un cookie.
const token = randomBytes(32).toString('base64url');
const sessionFile = path.join(DATA, 'session');
if (!fs.existsSync(sessionFile)) fs.writeFileSync(sessionFile, randomBytes(32).toString('base64url'), { mode: 0o600 });
const session = fs.readFileSync(sessionFile, 'utf8');
const codes = new Map();

const digest = (text) => createHash('sha256').update(text).digest();
const matches = (given, expected) => timingSafeEqual(digest(given ?? ''), digest(expected));

function createCode() {
  const now = Date.now();
  for (const [code, end] of codes) if (end < now) codes.delete(code);
  const code = randomBytes(24).toString('base64url');
  codes.set(code, now + 10 * 60_000);
  return code;
}

function useCode(code) {
  const end = codes.get(code);
  codes.delete(code);
  return end !== undefined && end >= Date.now();
}

function isOwner({ headers }) {
  if (headers['x-devpulse-token']) return matches(headers['x-devpulse-token'], token);
  const cookie = (headers.cookie ?? '').split(';').map((part) => part.trim()).find((part) => part.startsWith('devpulse='));
  return cookie !== undefined && matches(cookie.slice('devpulse='.length), session);
}

class Refusal extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

function parseAddress(input) {
  const text = String(input ?? '').trim();
  const hasScheme = /^[a-z][a-z\d+.-]*:\/\//i.test(text);
  const incomplete = new Refusal(400, 'Cette adresse semble incomplète. Exemple : monsite.fr');
  if (!text || text.length > 2000 || /^\d+$/.test(text) || /\s/.test(text)) throw incomplete;
  let url;
  try { url = new URL(hasScheme ? text : `https://${text}`); } catch { throw incomplete; }
  if (!['http:', 'https:'].includes(url.protocol)) throw new Refusal(400, 'Seules les adresses http et https fonctionnent.');
  if (url.username || url.password) throw new Refusal(400, "Retire l'identifiant et le mot de passe de l'adresse.");
  const local = isLocal(url.hostname);
  if (!url.hostname.includes('.') && !url.hostname.includes(':') && url.hostname !== 'localhost') throw incomplete;
  url.hash = '';
  if (!hasScheme && local) url.protocol = 'http:';
  return { url, hasScheme, local };
}

async function addSite(input) {
  const { url, hasScheme, local } = parseAddress(input);
  if (store.monitors().length >= MAX_SITES) throw new Refusal(400, `Tu as atteint la limite de ${MAX_SITES} sites.`);
  const already = () => {
    if (store.findByUrl(url.href)) throw new Refusal(409, 'Ce site est déjà surveillé.');
  };
  already();
  if (!local) {
    const result = await probe(url.href, { timeout: 6 });
    if (result.errorCode === 'ENOTFOUND' && await hasInternet()) {
      throw new Refusal(400, "Cette adresse n'existe pas. Vérifie qu'il n'y a pas de faute.");
    }
    if (!hasScheme && result.errorCode) {
      const plain = new URL(url.href.replace(/^https:/, 'http:'));
      if ((await probe(plain.href, { timeout: 6 })).ok) url.protocol = 'http:';
    }
  }
  already();
  const place = url.pathname === '/' ? '' : url.pathname;
  const id = store.add((url.host.replace(/^www\./, '') + place).slice(0, 60), url.href);
  log('ajout', { site: url.host });
  monitor.checkNow(id);
  return { id };
}

function counterAddress(input) {
  const { url, local } = parseAddress(input);
  if (url.protocol === 'http:' && !local) throw new Refusal(400, "Cette adresse n'est pas sécurisée (http). Utilise https pour protéger la clé.");
  return url.href;
}

const AUTH = new Set(['none', 'bearer', 'header', 'query']);
const EVERY = new Set([30, 60, 300, 900, 3600]);
const FORBIDDEN = new Set(['host', 'connection', 'content-length', 'transfer-encoding', 'keep-alive', 'upgrade', 'te', 'trailer', 'expect']);

function whole(value, min, max, text) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) throw new Refusal(400, text);
  return number;
}

function readOptions(site, body) {
  const next = { ...site };
  if (body.name !== undefined) {
    next.name = String(body.name).trim().slice(0, 60);
    if (!next.name) throw new Refusal(400, 'Donne un nom au site.');
  }
  if (body.every !== undefined) {
    next.every = Number(body.every);
    if (!EVERY.has(next.every)) throw new Refusal(400, 'Choisis une fréquence dans la liste.');
  }
  if (body.timeout !== undefined) next.timeout = whole(body.timeout, 1, 30, 'Le délai doit être entre 1 et 30 secondes.');
  if (body.expectStatus !== undefined) {
    next.expect_status = body.expectStatus === null || body.expectStatus === '' ? null
      : whole(body.expectStatus, 200, 599, 'Le code attendu doit être entre 200 et 599.');
  }
  if (body.expectText !== undefined) next.expect_text = String(body.expectText ?? '').trim().slice(0, 500) || null;
  if (body.authType !== undefined) {
    if (!AUTH.has(body.authType)) throw new Refusal(400, 'Type de clé inconnu.');
    if (body.authType === 'none') return { ...next, auth_type: 'none', auth_name: null, auth_secret: null };
    next.auth_type = body.authType;
    next.auth_name = body.authType === 'bearer' ? null : String(body.authName ?? '').trim();
    if (body.authType === 'header' && (!/^[\w!#$%&'*+.^`|~-]{1,100}$/.test(next.auth_name) || FORBIDDEN.has(next.auth_name.toLowerCase()))) {
      throw new Refusal(400, "Le nom de l'en-tête n'est pas valide. Exemple : X-API-Key");
    }
    if (body.authType === 'query' && !/^[\w.[\]-]{1,100}$/.test(next.auth_name)) {
      throw new Refusal(400, "Le nom du paramètre n'est pas valide. Exemple : api_key");
    }
    const secret = String(body.secret ?? '').trim().replace(body.authType === 'bearer' ? /^bearer\s+/i : /^$/, '');
    if (secret) next.auth_secret = secret;
    if (!next.auth_secret) throw new Refusal(400, 'Colle ta clé API.');
    if (!/^[\x20-\x7e]{1,4000}$/.test(next.auth_secret)) throw new Refusal(400, 'Cette clé contient des caractères non valides. Copie-la à nouveau.');
    const url = new URL(site.url);
    if (url.protocol === 'http:' && !isLocal(url.hostname)) {
      throw new Refusal(400, "Cette adresse n'est pas sécurisée (http) : ta clé pourrait être lue en route. Ajoute le site en https.");
    }
  }
  return next;
}

async function readJson(request) {
  if (!/^application\/json\b/.test(request.headers['content-type'] ?? '')) throw new Refusal(415, 'Format refusé.');
  let body = '';
  for await (const chunk of request) {
    body += chunk;
    if (body.length > 10_000) throw new Refusal(413, 'Demande trop longue.');
  }
  try { return JSON.parse(body) ?? {}; } catch { throw new Refusal(400, 'Demande illisible.'); }
}

async function api(request, url) {
  const { method } = request;
  if (method === 'GET' && url.pathname === '/api/ping') return { app: 'devpulse', pid: process.pid };
  if (!isOwner(request)) throw new Refusal(401, 'Pour ouvrir ta session, écris devpulse dans ton terminal.');
  if (method === 'POST' && url.pathname === '/api/login') return { code: createCode() };
  if (method === 'GET' && url.pathname === '/api/state') {
    const state = store.snapshot();
    for (const m of state.monitors) m.checking = monitor.isChecking(m.id);
    return { ...state, offline: monitor.isOffline() };
  }
  if (method === 'GET' && url.pathname === '/api/latency') {
    const range = RANGES[url.searchParams.get('range')];
    if (!range) throw new Refusal(400, 'Période inconnue.');
    return store.latency(range);
  }
  if (method === 'GET' && url.pathname === '/api/traffic') {
    const range = url.searchParams.get('range');
    if (!RANGES[range]) throw new Refusal(400, 'Période inconnue.');
    return store.trafficStats(range);
  }
  if (method === 'POST' && url.pathname === '/api/sites') return addSite((await readJson(request)).address);

  const match = /^\/api\/sites\/(\d+)(\/check|\/test|\/counter|\/counter\/read)?$/.exec(url.pathname);
  if (!match) throw new Refusal(404, 'Page introuvable.');
  const id = Number(match[1]);
  if (!store.monitor(id)) throw new Refusal(404, "Ce site n'est plus surveillé.");
  if (match[2] === '/test' && method === 'POST') {
    const result = await probe(store.monitor(id).url, readOptions(store.monitor(id), await readJson(request)));
    return { ok: result.ok, ms: result.ms ?? null, code: result.code ?? null, cause: result.cause ?? null };
  }
  if (match[2] === '/counter' && method === 'POST') {
    const address = counterAddress((await readJson(request)).address);
    const key = randomBytes(24).toString('base64url');
    store.setCounter(id, address, key);
    return { key, address };
  }
  if (match[2] === '/counter' && method === 'DELETE') {
    await readJson(request);
    store.setCounter(id, null, null);
    store.flush();
    return { ok: true };
  }
  if (match[2] === '/counter/read' && method === 'POST') {
    await readJson(request);
    if (!store.monitor(id).counter_url) throw new Refusal(400, "Le compteur n'est pas activé.");
    await traffic.read(id);
    return { error: store.monitor(id)?.counter_error ?? null };
  }
  if (match[2] === '/check' && method === 'POST') { await readJson(request); monitor.checkNow(id); return { ok: true }; }
  if (!match[2] && method === 'PATCH') {
    const body = await readJson(request);
    store.configure(id, readOptions(store.monitor(id), body));
    if (body.authType !== undefined) store.flush();
    if (typeof body.paused === 'boolean') {
      store.setPaused(id, body.paused);
    }
    if (!store.monitor(id).paused) monitor.checkNow(id);
    return { ok: true };
  }
  if (!match[2] && method === 'DELETE') { await readJson(request); store.remove(id); store.flush(); return { ok: true }; }
  throw new Refusal(405, 'Action refusée.');
}

let port = FIRST_PORT;
const server = http.createServer(async (request, response) => {
  const send = (status, type, body, extra = {}) => {
    response.writeHead(status, {
      ...extra, 'cross-origin-resource-policy': 'same-origin',
      'content-type': type, 'cache-control': 'no-store', 'x-content-type-options': 'nosniff', 'referrer-policy': 'no-referrer',
      'content-security-policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; font-src 'self'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
    });
    response.end(body);
  };
  const json = (status, value) => send(status, 'application/json; charset=utf-8', JSON.stringify(value));
  try {
    // Refuse les autres sites web ouverts dans le navigateur (CSRF et DNS rebinding).
    const allowed = [`127.0.0.1:${port}`, `localhost:${port}`];
    const { host, origin } = request.headers;
    if (!allowed.includes(host) || (origin && origin !== `http://${host}`)) throw new Refusal(403, 'Accès refusé.');
    if (!URL.canParse(request.url, `http://${host}`)) throw new Refusal(400, 'Adresse illisible.');
    const url = new URL(request.url, `http://${host}`);
    if (url.pathname.startsWith('/api/')) return json(200, await api(request, url));
    if (request.method === 'GET' && host.startsWith('localhost')) {
      return send(302, 'text/plain', '', { location: `http://127.0.0.1:${port}${url.pathname}${url.search}` });
    }
    if (request.method === 'GET' && url.pathname === '/entrer') {
      const cookie = useCode(url.searchParams.get('code'))
        ? { 'set-cookie': `devpulse=${session}; HttpOnly; SameSite=Strict; Path=/; Max-Age=31536000` } : {};
      return send(303, 'text/plain', '', { location: '/', ...cookie });
    }
    const file = request.method === 'GET' && Object.hasOwn(FILES, url.pathname) && FILES[url.pathname];
    if (!file) throw new Refusal(404, 'Page introuvable.');
    send(200, file[1], fs.readFileSync(path.join(APP, 'public', file[0])));
  } catch (error) {
    if (!(error instanceof Refusal)) log('erreur', { message: error.message });
    json(error.status ?? 500, { error: error instanceof Refusal ? error.message : 'Une erreur est survenue.' });
  }
});

const runFile = path.join(DATA, 'run.json');
server.on('error', (error) => {
  if (error.code === 'EADDRINUSE' && port < FIRST_PORT + 20) { port += 1; server.listen(port, '127.0.0.1'); return; }
  log('arrêt', { message: error.message });
  process.exit(1);
});
server.on('listening', () => {
  fs.writeFileSync(runFile, JSON.stringify({ pid: process.pid, port, token }), { mode: 0o600 });
  monitor.start();
  traffic.start();
  log('démarrage', { port });
});
server.listen(port, '127.0.0.1');
setInterval(() => store.prune(), 6 * 3_600_000);

function stop() {
  monitor.stop();
  traffic.stop();
  fs.rmSync(runFile, { force: true });
  store.close();
  log('arrêt');
  process.exit(0);
}
process.on('SIGTERM', stop);
process.on('SIGINT', stop);
process.on('SIGHUP', () => {});
DEVPULSE_FICHIER

cat > "$TMP/app/store.mjs" <<'DEVPULSE_FICHIER'
import { DatabaseSync } from 'node:sqlite';

const DAY = 86_400_000;
const HOUR = 3_600_000;
const RETENTION_DAYS = 90;
const SMALL_OUTAGE = 10 * 60_000;

export function dayKey(ms) {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

function lastDays(now, count) {
  const today = new Date(now);
  return Array.from({ length: count }, (_, i) => {
    const offset = count - 1 - i;
    const start = new Date(today.getFullYear(), today.getMonth(), today.getDate() - offset).getTime();
    const end = new Date(today.getFullYear(), today.getMonth(), today.getDate() - offset + 1).getTime();
    return { key: dayKey(start), start, end };
  });
}

export function openStore(file) {
  const db = new DatabaseSync(file);
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA foreign_keys = ON;
    PRAGMA secure_delete = ON;
    CREATE TABLE IF NOT EXISTS monitors (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      url TEXT NOT NULL UNIQUE,
      paused INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL DEFAULT 'new',
      created_at INTEGER NOT NULL,
      last_at INTEGER,
      last_ms INTEGER,
      last_code INTEGER
    );
    CREATE TABLE IF NOT EXISTS checks (
      monitor_id INTEGER NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
      at INTEGER NOT NULL,
      ok INTEGER NOT NULL,
      ms INTEGER
    );
    CREATE INDEX IF NOT EXISTS checks_at ON checks(at);
    CREATE INDEX IF NOT EXISTS checks_monitor ON checks(monitor_id);
    CREATE TABLE IF NOT EXISTS days (
      monitor_id INTEGER NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
      day TEXT NOT NULL,
      total INTEGER NOT NULL,
      ok INTEGER NOT NULL,
      PRIMARY KEY (monitor_id, day)
    );
    CREATE TABLE IF NOT EXISTS incidents (
      id INTEGER PRIMARY KEY,
      monitor_id INTEGER NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
      started_at INTEGER NOT NULL,
      ended_at INTEGER,
      cause TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS traffic (
      monitor_id INTEGER NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
      source TEXT NOT NULL,
      hour INTEGER NOT NULL,
      count INTEGER NOT NULL,
      PRIMARY KEY (monitor_id, hour, source)
    ) WITHOUT ROWID;
    CREATE UNIQUE INDEX IF NOT EXISTS one_open_incident ON incidents(monitor_id) WHERE ended_at IS NULL;
  `);

  const known = new Set(db.prepare('PRAGMA table_info(monitors)').all().map((c) => c.name));
  const options = {
    auth_type: "TEXT NOT NULL DEFAULT 'none'", auth_name: 'TEXT', auth_secret: 'TEXT',
    expect_status: 'INTEGER', expect_text: 'TEXT',
    every: 'INTEGER NOT NULL DEFAULT 60', timeout: 'INTEGER NOT NULL DEFAULT 10',
    counter_url: 'TEXT', counter_key: 'TEXT', counter_error: 'TEXT', counter_at: 'INTEGER',
  };
  for (const [name, type] of Object.entries(options)) {
    if (!known.has(name)) db.exec(`ALTER TABLE monitors ADD COLUMN ${name} ${type}`);
  }

  const sql = {
    all: db.prepare('SELECT * FROM monitors ORDER BY id'),
    one: db.prepare('SELECT * FROM monitors WHERE id = ?'),
    byUrl: db.prepare('SELECT * FROM monitors WHERE url = ?'),
    add: db.prepare('INSERT INTO monitors (name, url, created_at) VALUES (?, ?, ?)'),
    configure: db.prepare(`UPDATE monitors SET name = ?, auth_type = ?, auth_name = ?, auth_secret = ?,
      expect_status = ?, expect_text = ?, every = ?, timeout = ? WHERE id = ?`),
    slowest: db.prepare('SELECT MAX(every) AS every FROM monitors WHERE paused = 0'),
    pause: db.prepare("UPDATE monitors SET paused = ?, state = 'new' WHERE id = ?"),
    remove: db.prepare('DELETE FROM monitors WHERE id = ?'),
    result: db.prepare('UPDATE monitors SET state = ?, last_at = ?, last_ms = ?, last_code = ? WHERE id = ?'),
    check: db.prepare('INSERT INTO checks (monitor_id, at, ok, ms) VALUES (?, ?, ?, ?)'),
    day: db.prepare(`INSERT INTO days (monitor_id, day, total, ok) VALUES (?, ?, 1, ?)
      ON CONFLICT (monitor_id, day) DO UPDATE SET total = total + 1, ok = ok + excluded.ok`),
    openIncident: db.prepare('INSERT OR IGNORE INTO incidents (monitor_id, started_at, cause) VALUES (?, ?, ?)'),
    closeIncident: db.prepare('UPDATE incidents SET ended_at = ? WHERE monitor_id = ? AND ended_at IS NULL'),
    counter: db.prepare('UPDATE monitors SET counter_url = ?, counter_key = ?, counter_error = NULL, counter_at = NULL WHERE id = ?'),
    counterState: db.prepare('UPDATE monitors SET counter_error = ?, counter_at = COALESCE(?, counter_at) WHERE id = ?'),
    // Chaque démarrage du compteur est une source : relire une heure la remplace, sans jamais compter deux fois.
    traffic: db.prepare(`INSERT INTO traffic (monitor_id, source, hour, count) VALUES (?, ?, ?, ?)
      ON CONFLICT (monitor_id, hour, source) DO UPDATE SET count = MAX(count, excluded.count)`),
    trafficSince: db.prepare('SELECT monitor_id, hour, SUM(count) AS count FROM traffic WHERE hour >= ? GROUP BY monitor_id, hour'),
    daysSince: db.prepare('SELECT * FROM days WHERE day >= ?'),
    incidentsSince: db.prepare('SELECT * FROM incidents WHERE ended_at IS NULL OR ended_at >= ?'),
    recent: db.prepare(`SELECT i.*, m.name FROM incidents i JOIN monitors m ON m.id = i.monitor_id
      ORDER BY i.ended_at IS NULL DESC, i.started_at DESC LIMIT 5`),
    average: db.prepare('SELECT AVG(ms) AS ms FROM checks WHERE at >= ? AND ok = 1'),
    first: db.prepare('SELECT MIN(at) AS at FROM checks WHERE at >= ? AND ok = 1'),
    buckets: db.prepare(`SELECT CAST((at - ?) / ? AS INTEGER) AS slot, AVG(ms) AS ms
      FROM checks WHERE at >= ? AND ok = 1 GROUP BY slot ORDER BY slot`),
  };

  function transaction(work) {
    db.exec('BEGIN IMMEDIATE');
    try {
      const value = work();
      db.exec('COMMIT');
      return value;
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
  }

  return {
    monitors: () => sql.all.all(),
    monitor: (id) => sql.one.get(id),
    findByUrl: (url) => sql.byUrl.get(url),
    add: (name, url) => Number(sql.add.run(name, url, Date.now()).lastInsertRowid),
    configure: (id, o) => sql.configure.run(o.name, o.auth_type, o.auth_name, o.auth_secret,
      o.expect_status, o.expect_text, o.every, o.timeout, id),
    remove: (id) => sql.remove.run(id),

    setPaused(id, paused) {
      transaction(() => {
        sql.pause.run(paused ? 1 : 0, id);
        if (paused) sql.closeIncident.run(Date.now(), id);
      });
    },

    record(id, { ok, ms, code, cause, at, startedAt }) {
      return transaction(() => {
        const before = sql.one.get(id);
        if (!before || before.paused) return null;
        const state = ok ? 'up' : 'down';
        sql.result.run(state, at, ok ? ms : null, code ?? null, id);
        sql.check.run(id, at, ok ? 1 : 0, ok ? ms : null);
        sql.day.run(id, dayKey(at), ok ? 1 : 0);
        if (ok) return sql.closeIncident.run(at, id).changes ? { type: 'up', name: before.name } : null;
        return sql.openIncident.run(id, startedAt, cause).changes ? { type: 'down', name: before.name, cause } : null;
      });
    },

    setCounter: (id, url, key) => sql.counter.run(url, key, id),

    // On relit depuis l'heure de la dernière lecture réussie, pour rattraper le temps où DevPulse était éteint.
    lastTrafficHour(id) {
      const at = sql.one.get(id)?.counter_at;
      return at ? Math.floor(at / HOUR) - 1 : 0;
    },

    saveTraffic(id, { error, id: source, hours }, now = Date.now()) {
      transaction(() => {
        if (!error) for (const [hour, count] of hours) sql.traffic.run(id, source, hour, count);
        sql.counterState.run(error ?? null, error ? null : now, id);
      });
    },

    trafficStats(range, now = Date.now()) {
      const current = Math.floor(now / HOUR);
      const slots = range === 'day'
        ? Array.from({ length: 24 }, (_, i) => ({ key: current - 23 + i, at: (current - 23 + i) * HOUR }))
        : lastDays(now, range === 'week' ? 7 : 30).map(({ key, start }) => ({ key, at: start }));
      const position = new Map(slots.map((slot, i) => [slot.key, i]));
      const sites = sql.all.all().map((m) => ({
        id: m.id, name: m.name, url: m.url, counter: m.counter_url, error: m.counter_error, readAt: m.counter_at,
        total: 0, counts: slots.map(() => 0),
      }));
      const byId = new Map(sites.map((s) => [s.id, s]));
      for (const row of sql.trafficSince.all(Math.floor(slots[0].at / HOUR))) {
        const i = position.get(range === 'day' ? row.hour : dayKey(row.hour * HOUR));
        if (i === undefined) continue;
        byId.get(row.monitor_id).counts[i] += row.count;
        byId.get(row.monitor_id).total += row.count;
      }
      return { slots: slots.map((s) => s.at), sites };
    },

    // Au démarrage : une panne restée ouverte s'arrête à la dernière vérification connue,
    // car rien n'a été observé pendant que DevPulse était éteint.
    settleAfterStop() {
      db.exec(`UPDATE incidents SET ended_at = MAX(started_at, COALESCE(
        (SELECT last_at FROM monitors WHERE id = monitor_id), started_at)) WHERE ended_at IS NULL`);
      db.exec("UPDATE monitors SET state = 'new'");
    },

    prune(now = Date.now()) {
      const limit = now - RETENTION_DAYS * DAY;
      db.prepare('DELETE FROM checks WHERE at < ?').run(limit);
      db.prepare('DELETE FROM traffic WHERE hour < ?').run(Math.floor(limit / HOUR));
      db.prepare('DELETE FROM days WHERE day < ?').run(dayKey(limit));
      db.prepare('DELETE FROM incidents WHERE ended_at < ?').run(limit);
    },

    snapshot(now = Date.now()) {
      const days = lastDays(now, 30);
      const stats = new Map();
      for (const row of sql.daysSince.all(days[0].key)) {
        if (!stats.has(row.monitor_id)) stats.set(row.monitor_id, new Map());
        stats.get(row.monitor_id).set(row.day, row);
      }
      const outages = Map.groupBy(sql.incidentsSince.all(days[0].start), (i) => i.monitor_id);
      let total = 0;
      let okTotal = 0;

      const monitors = sql.all.all().map((m) => {
        const byDay = stats.get(m.id) ?? new Map();
        const incidents = outages.get(m.id) ?? [];
        let count = 0;
        let ok = 0;
        for (const row of byDay.values()) { count += row.total; ok += row.ok; }
        total += count;
        okTotal += ok;
        const open = incidents.find((i) => i.ended_at === null);
        return {
          id: m.id, name: m.name, url: m.url, state: m.paused ? 'paused' : m.state,
          ms: m.last_ms, code: m.last_code, lastAt: m.last_at,
          // La clé elle-même ne quitte jamais le serveur local.
          options: {
            authType: m.auth_type, authName: m.auth_name, hasKey: m.auth_secret !== null,
            expectStatus: m.expect_status, expectText: m.expect_text, every: m.every, timeout: m.timeout,
          },
          downSince: open?.started_at ?? null, cause: open?.cause ?? null,
          uptime: count ? (ok / count) * 100 : null,
          days: days.map(({ key, start, end }) => {
            const down = incidents.reduce((sum, i) =>
              sum + Math.max(0, Math.min(i.ended_at ?? now, end) - Math.max(i.started_at, start)), 0);
            if (down > 0) return down < SMALL_OUTAGE ? 'warn' : 'bad';
            return byDay.has(key) ? 'ok' : 'none';
          }),
        };
      });

      return {
        now, monitors,
        uptime: total ? (okTotal / total) * 100 : null,
        average: sql.average.get(now - DAY).ms,
        incidents: sql.recent.all().map((i) => ({
          id: i.id, name: i.name, startedAt: i.started_at, endedAt: i.ended_at, cause: i.cause,
        })),
      };
    },

    latency(range, now = Date.now()) {
      const since = now - range;
      const first = sql.first.get(since).at;
      if (first === null) return { from: null, points: [], average: null };
      const size = Math.max(60_000, Math.ceil((now - first + 1) / 60));
      const points = sql.buckets.all(first, size, first).map((b) => ({ at: first + b.slot * size, ms: Math.round(b.ms) }));
      return { from: first, pace: Math.max(size, (sql.slowest.get().every ?? 60) * 1000), points, average: sql.average.get(since).ms };
    },

    // Recopie puis vide le journal SQLite : une clé retirée ne reste pas sur le disque.
    flush: () => db.exec('PRAGMA wal_checkpoint(TRUNCATE)'),

    close: () => db.close(),
  };
}
DEVPULSE_FICHIER

cat > "$TMP/app/traffic.mjs" <<'DEVPULSE_FICHIER'
const HOUR = 3_600_000;
const EVERY = 60_000;
const MAX_SIZE = 200_000;

const REFUSED = {
  401: 'Clé du compteur refusée. Vérifie DEVPULSE_KEY sur ton serveur.',
  404: "Compteur introuvable à cette adresse. Est-il bien lancé avec ton serveur ?",
  503: 'DEVPULSE_KEY manque sur ton serveur.',
};

function clean(answer, since, now) {
  if (!answer || typeof answer.id !== 'string' || !/^[\w-]{8,64}$/.test(answer.id) || typeof answer.hours !== 'object') return null;
  const latest = Math.floor(now / HOUR) + 1;
  const hours = Object.entries(answer.hours ?? {}).map(([hour, count]) => [Number(hour), count]);
  const valid = ([hour, count]) => Number.isInteger(hour) && hour <= latest && hour > latest - 24 * 35
    && Number.isSafeInteger(count) && count >= 0;
  return hours.every(valid) ? { id: answer.id, hours: hours.filter(([hour]) => hour >= since) } : null;
}

export async function readCounter({ counter_url: address, counter_key: key }, since = 0, now = Date.now()) {
  const url = new URL(address);
  url.searchParams.set('since', since);
  let response;
  try {
    response = await fetch(url, {
      redirect: 'manual', signal: AbortSignal.timeout(10_000),
      headers: { authorization: `Bearer ${key}`, 'user-agent': 'DevPulse/0.3 (compteur)' },
    });
    if (response.status !== 200) {
      response.body?.cancel().catch(() => {});
      if (response.status >= 300 && response.status < 400) return { error: 'Cette adresse redirige ailleurs. Mets la bonne adresse du compteur.' };
      return { error: REFUSED[response.status] ?? `Le compteur a répondu avec le code ${response.status}.` };
    }
    const decoder = new TextDecoder();
    let text = '';
    for await (const chunk of response.body) {
      text += decoder.decode(chunk, { stream: true });
      if (text.length > MAX_SIZE) return { error: 'La réponse du compteur est trop longue.' };
    }
    return clean(JSON.parse(text), since, now) ?? { error: "Cette adresse ne répond pas comme un compteur DevPulse." };
  } catch (error) {
    if (error instanceof SyntaxError) return { error: "Cette adresse ne répond pas comme un compteur DevPulse." };
    return { error: 'Le compteur est injoignable pour le moment.' };
  }
}

export function createTraffic({ store, log }) {
  const busy = new Set();
  let timer;

  async function read(id) {
    const site = store.monitor(id);
    if (!site?.counter_url || busy.has(id)) return null;
    busy.add(id);
    try {
      const result = await readCounter(site, store.lastTrafficHour(id));
      const current = store.monitor(id);
      if (current?.counter_url !== site.counter_url || current.counter_key !== site.counter_key) return null;
      store.saveTraffic(id, result);
      return result;
    } finally {
      busy.delete(id);
    }
  }

  function round() {
    for (const site of store.monitors()) {
      if (site.counter_url && !site.paused) read(site.id).catch((error) => log('erreur', { site: site.name, message: error.message }));
    }
  }

  return {
    read,
    start() { round(); timer = setInterval(round, EVERY); },
    stop() { clearInterval(timer); },
  };
}
DEVPULSE_FICHIER

cat > "$TMP/app/public/index.html" <<'DEVPULSE_FICHIER'
<!doctype html>
<html lang="fr" data-theme="dark">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>DevPulse</title>
<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="/style.css">
<script src="/app.js" type="module"></script>
</head>
<body id="accueil">
<aside>
  <div class="brand"><svg aria-hidden="true" width="24" height="24" viewBox="0 0 24 24"><path d="M2 13h4l3-8 5 14 3-6h5"></path></svg><span>DevPulse</span></div>
  <nav aria-label="Menu principal">
    <a href="#accueil" aria-current="page"><svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24"><path d="M3 11l9-8 9 8v10h-6v-6H9v6H3z"></path></svg><span>Accueil</span></a>
    <a href="#sites"><svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"></circle><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"></path></svg><span>Mes sites</span></a>
    <a href="#requetes"><svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24"><path d="M5 20v-7M12 20V4M19 20v-11"></path></svg><span>Requêtes</span></a>
    <a href="#pannes"><svg aria-hidden="true" width="18" height="18" viewBox="0 0 24 24"><path d="M12 3l10 18H2zM12 10v5M12 18v.01"></path></svg><span>Pannes</span></a>
  </nav>
  <button type="button" id="theme" class="outline">Passer en mode clair</button>
</aside>

<main>
  <section id="banner" class="banner" aria-live="polite">
    <div><h1 id="headline">Chargement…</h1><p id="detail"></p></div>
    <a id="see" class="outline" href="#pannes" hidden>Voir la panne</a>
  </section>

  <section class="numbers" aria-label="Résumé">
    <div class="card"><div class="soft">En ligne</div><div id="up" class="figure">–</div></div>
    <div class="card"><div class="soft">En panne</div><div id="down" class="figure">–</div></div>
    <div class="card"><div class="soft">Disponibilité, 30 jours</div><div id="uptime" class="figure">–</div></div>
    <div class="card"><div class="soft">Temps de réponse moyen</div><div id="average" class="figure">–</div></div>
  </section>

  <section id="sites" class="panel">
    <div class="tools">
      <div class="stack">
        <h2>Mes sites</h2>
        <div id="filters" class="choices" role="group" aria-label="Filtrer les sites">
          <button type="button" data-filter="all" aria-pressed="true"></button>
          <button type="button" data-filter="up" aria-pressed="false"></button>
          <button type="button" data-filter="down" aria-pressed="false"></button>
        </div>
      </div>
      <form id="add">
        <label for="address">Surveiller un nouveau site</label>
        <div class="field">
          <input id="address" type="text" inputmode="url" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="monsite.fr" aria-describedby="help">
          <button type="submit" class="primary">Ajouter</button>
        </div>
        <div id="help" class="hint" aria-live="polite">Colle juste l'adresse. Pour une clé API, ouvre ensuite ses options.</div>
      </form>
    </div>
    <div class="scroll">
      <table>
        <thead><tr>
          <th scope="col" class="c-site">Site</th><th scope="col" class="c-state">État</th><th scope="col" class="c-days">30 derniers jours</th>
          <th scope="col" class="c-uptime right">Disponibilité</th><th scope="col" class="c-ms right">Réponse</th><th scope="col" class="c-menu"><span class="hidden">Options</span></th>
        </tr></thead>
        <tbody id="rows"></tbody>
      </table>
      <p id="empty" class="empty" hidden></p>
    </div>
    <div class="legend">
      <span><i class="ok"></i>Aucun problème</span><span><i class="warn"></i>Coupure de moins de 10 min</span>
      <span><i class="bad"></i>Panne plus longue</span><span><i class="none"></i>Pas de données</span>
    </div>
  </section>

  <section id="requetes" class="panel pad">
    <div class="head">
      <div><h2>Requêtes reçues</h2><div id="traffic-reading" class="soft" aria-live="polite">–</div></div>
      <div id="traffic-ranges" class="choices" role="group" aria-label="Période des requêtes">
        <button type="button" data-range="day" aria-pressed="true">24 h</button>
        <button type="button" data-range="week" aria-pressed="false">7 jours</button>
        <button type="button" data-range="month" aria-pressed="false">30 jours</button>
      </div>
    </div>
    <div id="traffic-chart" class="chart" hidden>
      <div class="scale" aria-hidden="true"><span id="traffic-top"></span><span id="traffic-middle"></span><span>0</span></div>
      <div class="plot">
        <div id="bars" class="bars" role="img"></div>
        <div class="times"><span id="traffic-from"></span><span id="traffic-to"></span></div>
      </div>
    </div>
    <p id="traffic-empty" class="empty" hidden></p>
    <div id="traffic-sites" class="traffic-sites"></div>
  </section>

  <div class="columns">
    <section class="panel pad latency">
      <div class="head">
        <div><h2>Temps de réponse</h2><div id="reading" class="soft">–</div></div>
        <div id="ranges" class="choices" role="group" aria-label="Période">
          <button type="button" data-range="day" aria-pressed="true">24 h</button>
          <button type="button" data-range="week" aria-pressed="false">7 jours</button>
          <button type="button" data-range="month" aria-pressed="false">30 jours</button>
        </div>
      </div>
      <div id="chart" class="chart" hidden>
        <div class="scale" aria-hidden="true"><span id="top"></span><span id="middle"></span><span>0 ms</span></div>
        <div class="plot">
          <svg id="graph" role="img" viewBox="0 0 600 170" preserveAspectRatio="none">
            <path class="grid" d="M0 6H600M0 85H600M0 164H600"></path><path id="line" class="line"></path><path id="cursor" class="cursor"></path>
          </svg>
          <div class="times"><span id="from"></span><span>Maintenant</span></div>
        </div>
      </div>
      <p id="nochart" class="empty">Le graphique apparaîtra après quelques minutes.</p>
    </section>
    <section id="pannes" class="panel pad outages"><h2>Dernières pannes</h2><div id="incidents"></div></section>
  </div>
</main>

<dialog id="manage" aria-labelledby="manage-title">
  <form id="options">
    <div><h2 id="manage-title">Options</h2><p id="manage-url" class="soft"></p></div>
    <label>Nom<input id="name" type="text" maxlength="60" autocomplete="off"></label>

    <fieldset>
      <legend>Clé API</legend>
      <p class="hint">Pour surveiller une API ou une page protégée. La clé reste sur ton ordinateur et n'est envoyée qu'à ce site.</p>
      <label>Comment envoyer la clé
        <select id="auth-type">
          <option value="none">Pas de clé</option>
          <option value="bearer">Jeton Bearer (le plus courant)</option>
          <option value="header">En-tête personnalisé, comme X-API-Key</option>
          <option value="query">Dans l'adresse, comme ?api_key=…</option>
        </select>
      </label>
      <label id="auth-name-field"><span id="auth-name-label"></span><input id="auth-name" type="text" maxlength="100" autocomplete="off" autocapitalize="none" spellcheck="false"></label>
      <label id="secret-field">Clé<input id="secret" type="password" maxlength="4000" autocomplete="new-password" spellcheck="false"></label>
    </fieldset>

    <fieldset>
      <legend>Contrôles précis</legend>
      <div class="pair">
        <label>Vérifier
          <select id="every">
            <option value="30">Toutes les 30 secondes</option>
            <option value="60">Toutes les minutes</option>
            <option value="300">Toutes les 5 minutes</option>
            <option value="900">Toutes les 15 minutes</option>
            <option value="3600">Toutes les heures</option>
          </select>
        </label>
        <label>Attente maximum (secondes)<input id="timeout" type="number" min="1" max="30" step="1" required></label>
      </div>
      <div class="pair">
        <label>Code HTTP attendu<input id="expect-status" type="number" min="200" max="599" step="1" placeholder="Automatique"></label>
        <label>Texte qui doit apparaître<input id="expect-text" type="text" maxlength="500" autocomplete="off" placeholder="Facultatif"></label>
      </div>
    </fieldset>

    <div id="manage-note" class="hint note" aria-live="polite"></div>
    <div class="actions">
      <button type="submit" class="primary">Enregistrer</button>
      <button type="button" id="test" class="outline">Tester</button>
      <button type="button" id="close" class="outline">Fermer</button>
    </div>
  </form>
  <div class="actions more">
    <button type="button" id="check" class="outline">Vérifier maintenant</button>
    <button type="button" id="pause" class="outline">Mettre en pause</button>
    <button type="button" id="remove" class="outline danger">Supprimer</button>
  </div>
</dialog>

<dialog id="counter" aria-labelledby="counter-title">
  <form id="counter-form">
    <div><h2 id="counter-title">Compter les requêtes</h2>
      <p class="hint">Un petit fichier à côté de ton serveur compte les requêtes reçues, et DevPulse vient lire le total. Il ne garde ni adresse IP, ni contenu.</p></div>
    <label>Adresse du compteur<input id="counter-address" type="text" inputmode="url" autocomplete="off" autocapitalize="none" spellcheck="false" required></label>
    <div id="counter-guide" class="guide" hidden>
      <p><strong>1. Télécharge</strong> <a class="link" href="/devpulse-compteur.mjs" download>devpulse-compteur.mjs</a> et mets-le dans le dossier de ton serveur.</p>
      <div><p><strong>2. Ajoute cette ligne</strong> au fichier <code>.env</code> de ton serveur. Copie-la maintenant, elle ne sera plus affichée.</p>
        <div class="field"><input id="counter-key" type="text" readonly aria-label="Ligne à copier"><button type="button" id="counter-copy" class="outline">Copier</button></div></div>
      <div><p><strong>3. Relance ton serveur</strong> avec le compteur :</p>
        <select id="counter-kind" aria-label="Type de serveur">
          <option value="next">Next.js</option><option value="bun">Bun ou Elysia</option><option value="node">Node.js (Express, NestJS…)</option>
        </select><code id="counter-command" class="command"></code></div>
      <p class="hint">Ne marche pas sur un hébergement sans serveur permanent, comme Vercel ou Netlify.</p>
    </div>
    <div id="counter-note" class="hint note" aria-live="polite"></div>
    <div class="actions">
      <button type="submit" id="counter-create" class="primary">Créer le compteur</button>
      <button type="button" id="counter-test" class="primary" hidden>Tester</button>
      <button type="button" id="counter-renew" class="outline" hidden>Nouvelle clé</button>
      <button type="button" id="counter-off" class="outline danger" hidden>Désactiver</button>
      <button type="button" id="counter-close" class="outline">Fermer</button>
    </div>
  </form>
</dialog>
</body>
</html>
DEVPULSE_FICHIER

cat > "$TMP/app/public/style.css" <<'DEVPULSE_FICHIER'
@font-face { font-family: Inter; font-weight: 400; src: url(/inter-400.woff) format("woff"); }
@font-face { font-family: Inter; font-weight: 500; src: url(/inter-500.woff) format("woff"); }
@font-face { font-family: Inter; font-weight: 600; src: url(/inter-600.woff) format("woff"); }
@font-face { font-family: Inter; font-weight: 700; src: url(/inter-700.woff) format("woff"); }

:root {
  color-scheme: dark;
  --bg: #111318; --card: #191D24; --line: #292F39; --text: #F5F7FA; --soft: #969EAA; --hover: #20252E;
  --ok: #35C98A; --bad: #EF5B64; --badtext: #FF8A91; --warn: #E9AA52; --none: #353C48;
  --badbg: #2A1A1F; --badline: #5A2A32;
}
[data-theme="light"] {
  color-scheme: light;
  --bg: #F5F6F8; --card: #FFFFFF; --line: #DDE1E7; --text: #161A20; --soft: #59616D; --hover: #EEF0F3;
  --ok: #14804F; --bad: #C9303B; --badtext: #B3232E; --warn: #A66300; --none: #D0D5DD;
  --badbg: #FDEEEF; --badline: #F2C4C8;
}

* { box-sizing: border-box; }
[hidden] { display: none !important; }
html { scroll-behavior: smooth; }
body {
  margin: 0; min-height: 100vh; display: flex; flex-wrap: wrap;
  background: var(--bg); color: var(--text); font: 400 15px/1.5 Inter, system-ui, sans-serif;
}
h1, h2, p { margin: 0; }
h1 { font-size: 28px; line-height: 1.25; letter-spacing: -0.02em; overflow-wrap: anywhere; }
h2 { font-size: 18px; }
a { color: var(--text); text-decoration: none; }
button, input, select { font: inherit; color: var(--text); }
button { cursor: pointer; }
button:disabled { cursor: progress; opacity: 0.6; }
:focus-visible { outline: 2px solid var(--ok); outline-offset: 2px; }
svg path, svg circle { fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }
label { font-weight: 600; }
.soft { color: var(--soft); }
.right { text-align: right; }
.hidden { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }

aside { flex: 1 1 220px; padding: 24px 16px; border-right: 1px solid var(--line); display: flex; flex-direction: column; gap: 28px; }
.brand { display: flex; align-items: center; gap: 10px; padding: 0 12px; font-size: 18px; font-weight: 700; }
.brand path { stroke: var(--ok); stroke-width: 2.4; }
nav { display: flex; flex-direction: column; gap: 4px; }
nav a { display: flex; align-items: center; gap: 12px; min-height: 44px; padding: 0 12px; border-radius: 8px; }
nav a:hover { background: var(--hover); }
nav a[aria-current] { background: var(--card); font-weight: 600; }
#theme { margin-top: auto; text-align: left; }

.outline {
  display: inline-flex; align-items: center; min-height: 44px; padding: 0 14px;
  border: 1px solid var(--line); border-radius: 8px; background: transparent;
}
.outline:hover { background: var(--hover); }
.primary { min-height: 44px; padding: 0 18px; border: 0; border-radius: 8px; background: #35C98A; color: #0B1A13; font-weight: 600; }
.primary:hover { background: #4AD79B; }
.danger { color: var(--badtext); border-color: var(--badline); }

main { flex: 999 1 560px; min-width: 0; padding: 32px; display: flex; flex-direction: column; gap: 24px; }
.banner {
  display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 20px;
  padding: 24px; border: 1px solid var(--line); border-radius: 12px; background: var(--card);
}
.banner > div { flex: 1 1 320px; }
.banner p { margin-top: 6px; font-size: 16px; }
.banner.alert { background: var(--badbg); border-color: var(--badline); }
.banner .outline { padding: 0 18px; font-weight: 600; background: var(--bg); border-color: var(--badline); }

.numbers { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 16px; }
.card, .panel { border: 1px solid var(--line); border-radius: 12px; background: var(--card); }
.card { padding: 18px 20px; }
.figure { margin-top: 4px; font-size: 26px; font-weight: 600; font-variant-numeric: tabular-nums; }
.figure.alert { color: var(--badtext); }
.panel { min-width: 0; scroll-margin-top: 16px; }
.pad { padding: 20px; }

.tools { display: flex; flex-wrap: wrap; align-items: flex-start; justify-content: space-between; gap: 16px; padding: 20px; }
.stack { display: flex; flex-direction: column; gap: 12px; }
#add { flex: 0 1 460px; display: flex; flex-direction: column; gap: 6px; }
.choices { display: flex; flex-wrap: wrap; gap: 8px; }
.choices button { min-height: 44px; padding: 0 14px; border: 1px solid var(--line); border-radius: 8px; background: transparent; }
.choices button:hover, .choices [aria-pressed="true"] { background: var(--hover); }
.choices [aria-pressed="true"] { border-color: var(--soft); }
.field { display: flex; flex-wrap: wrap; gap: 8px; }
.field input, dialog input, dialog select {
  min-width: 0; min-height: 44px; padding: 0 14px;
  border: 1px solid var(--soft); border-radius: 8px; background: var(--bg);
}
.field input { flex: 1 1 180px; }
.field input::placeholder, dialog input::placeholder { color: var(--soft); opacity: 1; }
.hint { font-size: 13px; color: var(--soft); }
.hint.error { color: var(--badtext); }

.scroll { position: relative; overflow-x: auto; border-top: 1px solid var(--line); }
table { width: 100%; min-width: 840px; table-layout: fixed; border-collapse: separate; border-spacing: 0; text-align: left; }
th, td { padding: 11px 12px; border-bottom: 1px solid var(--line); font-variant-numeric: tabular-nums; }
th:first-child { padding-left: 20px; }
thead th { font-size: 13px; font-weight: 500; color: var(--soft); }
tbody th { font-weight: 600; }
tbody tr:last-child > * { border-bottom: 0; }
tbody th div { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
tbody th .address { font-size: 13px; font-weight: 400; color: var(--soft); }
.c-site { width: 26%; } .c-state { width: 17%; } .c-days { width: 25%; } .c-uptime { width: 13%; } .c-ms { width: 11%; } .c-menu { width: 104px; }
.state { display: flex; align-items: center; gap: 8px; font-weight: 500; }
.state::before { content: ""; flex: none; width: 9px; height: 9px; border-radius: 50%; background: var(--soft); }
.state.up::before { background: var(--ok); }
.state.down { color: var(--badtext); }
.state.down::before { background: var(--bad); }
.state.new, .state.paused { color: var(--soft); }
.days { display: flex; gap: 3px; height: 26px; }
.days i { flex: 1 1 0; border-radius: 2px; }
.ok { background: var(--ok); } .warn { background: var(--warn); } .bad { background: var(--bad); } .none { background: var(--none); }
.menu { min-height: 40px; padding: 0 12px; border: 1px solid var(--line); border-radius: 8px; background: transparent; }
.menu:hover { background: var(--hover); }
td.manage { padding: 0 20px 0 0; text-align: right; }
.empty { padding: 28px 20px; color: var(--soft); text-align: center; }
.legend { display: flex; flex-wrap: wrap; gap: 8px 20px; padding: 14px 20px; border-top: 1px solid var(--line); font-size: 13px; color: var(--soft); }
.legend span { display: flex; align-items: center; gap: 8px; }
.legend i { width: 10px; height: 10px; border-radius: 2px; }

.columns { display: flex; flex-wrap: wrap; gap: 24px; }
.latency { flex: 3 1 420px; }
.outages { flex: 2 1 300px; }
.head { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; }
.chart { display: flex; gap: 12px; margin-top: 20px; }
.scale { flex: none; display: flex; flex-direction: column; justify-content: space-between; height: 170px; font-size: 13px; line-height: 1; color: var(--soft); text-align: right; }
.plot { flex: 1 1 0; min-width: 0; }
.plot svg { display: block; width: 100%; height: 170px; }
.plot path { vector-effect: non-scaling-stroke; }
.plot .grid { stroke: var(--line); stroke-width: 1; }
.plot .line { stroke: var(--ok); }
.plot .cursor { stroke: var(--soft); stroke-width: 1; }
.times { display: flex; justify-content: space-between; margin-top: 8px; font-size: 13px; color: var(--soft); }
.incident { padding: 12px 0; border-bottom: 1px solid var(--line); }
.incident:last-child { border-bottom: 0; padding-bottom: 0; }
.incident > div:first-child { display: flex; justify-content: space-between; gap: 12px; }
.incident strong { font-weight: 600; overflow-wrap: anywhere; }
.incident span { flex: none; }
.incident .now { color: var(--badtext); font-weight: 500; }
.incident .soft { font-size: 14px; }

dialog { width: min(560px, calc(100vw - 32px)); max-height: calc(100vh - 32px); overflow-y: auto; padding: 24px; border: 1px solid var(--line); border-radius: 12px; background: var(--card); color: var(--text); }
dialog::backdrop { background: rgb(0 0 0 / 0.6); }
dialog form { display: flex; flex-direction: column; gap: 18px; }
dialog p { overflow-wrap: anywhere; }
dialog label { display: flex; flex-direction: column; gap: 6px; min-width: 0; font-weight: 500; }
.pair label { flex: 1 1 200px; }
dialog input, dialog select { width: 100%; font-weight: 400; color: var(--text); }
fieldset { min-width: 0; margin: 0; padding: 18px 0 0; border: 0; border-top: 1px solid var(--line); display: flex; flex-direction: column; gap: 14px; }
legend { float: left; width: 100%; padding: 0; font-weight: 600; }
.pair { display: flex; flex-wrap: wrap; gap: 14px; align-items: flex-end; }
.note { font-size: 15px; }
.note:empty { display: none; }
.note.success { color: var(--ok); }
.actions { display: flex; flex-wrap: wrap; gap: 8px; }
.more { margin-top: 18px; padding-top: 18px; border-top: 1px solid var(--line); }

.bars { display: flex; align-items: stretch; height: 170px; border-bottom: 1px solid var(--line); background: linear-gradient(var(--line), var(--line)) 0 0 / 100% 1px no-repeat, linear-gradient(var(--line), var(--line)) 0 50% / 100% 1px no-repeat; }
.bars span { flex: 1 1 0; display: flex; align-items: flex-end; padding: 0 1.5px; }
.bars i { flex: 1; border-radius: 3px 3px 0 0; background: var(--ok); }
.bars span:hover { background: var(--hover); }
.traffic-sites { margin-top: 20px; }
.traffic-row { display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 4px 12px; align-items: center; padding: 6px 0; border-top: 1px solid var(--line); }
.traffic-row .hint { grid-column: 1 / -1; padding: 0 10px 6px; }
.traffic-row .menu { min-width: 80px; }
.pick { display: grid; grid-template-columns: minmax(0, 12rem) minmax(0, 1fr) 6rem; gap: 16px; align-items: center; min-height: 44px; padding: 0 10px; border: 0; border-radius: 8px; background: transparent; text-align: left; }
.pick:hover, .pick[aria-pressed="true"] { background: var(--hover); }
.who { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-weight: 600; }
.share { height: 8px; border-radius: 4px; background: var(--none); overflow: hidden; }
.share i { display: block; height: 100%; background: var(--ok); }
.count { text-align: right; font-variant-numeric: tabular-nums; }
.guide { display: flex; flex-direction: column; gap: 16px; }
.guide .field, .guide select { margin-top: 8px; }
.guide .field input { flex: 1 1 200px; width: auto; }
.link { color: var(--ok); text-decoration: underline; }
code { font-family: ui-monospace, monospace; font-size: 14px; }
.command { display: block; margin-top: 8px; padding: 12px 14px; border: 1px solid var(--line); border-radius: 8px; background: var(--bg); overflow-wrap: anywhere; user-select: all; }

@media (max-width: 779px) {
  .pick { grid-template-columns: minmax(0, 1fr) 5rem; }
  .share { display: none; }
  aside { border-right: 0; border-bottom: 1px solid var(--line); gap: 16px; }
  main { padding: 20px 16px; }
}
@media (prefers-reduced-motion: reduce) { html { scroll-behavior: auto; } }
DEVPULSE_FICHIER

cat > "$TMP/app/public/app.js" <<'DEVPULSE_FICHIER'
const $ = (id) => document.getElementById(id);
const root = document.documentElement;
const STATES = { up: 'En ligne', down: 'En panne', new: 'Vérification…', paused: 'En pause' };
const ui = { state: null, filter: 'all', range: 'day', managed: null, confirming: false, chart: null, table: '', traffic: null, trafficRange: 'day', trafficSite: null, trafficKey: '', counterFor: null };

function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

async function call(path, method = 'GET', body) {
  const response = await fetch(path, {
    method,
    headers: body ? { 'content-type': 'application/json' } : {},
    body: body && JSON.stringify(body),
  });
  const answer = await response.json();
  if (!response.ok) throw Object.assign(new Error(answer.error), { status: response.status });
  return answer;
}

const message = (error) => (error instanceof TypeError ? 'DevPulse ne répond plus. Tape devpulse dans ton terminal.' : error.message);
const milliseconds = (value) => (value === null ? '–' : `${Math.round(value).toLocaleString('fr-FR')} ms`);
const percent = (value) => (value === null ? '–'
  : `${(Math.floor(value * 100) / 100).toLocaleString('fr-FR', { maximumFractionDigits: 2 })} %`);
const plural = (count, word) => `${count} ${word}${count > 1 ? 's' : ''}`;

function duration(ms) {
  const minutes = Math.floor(ms / 60_000);
  if (minutes < 1) return "moins d'une minute";
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} h${minutes % 60 ? ` ${String(minutes % 60).padStart(2, '0')}` : ''}`;
  return `${plural(Math.floor(hours / 24), 'jour')}${hours % 24 ? ` ${hours % 24} h` : ''}`;
}

function moment(at) {
  const date = new Date(at);
  const time = date.toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' });
  const midnight = new Date().setHours(0, 0, 0, 0);
  if (at >= midnight) return `Aujourd'hui à ${time}`;
  if (at >= new Date(midnight).setDate(new Date(midnight).getDate() - 1)) return `Hier à ${time}`;
  return `${date.toLocaleDateString('fr-FR', { day: 'numeric', month: 'short' })} à ${time}`;
}

function banner(title, detail, { alert = false, see = false } = {}) {
  if ($('headline').textContent !== title) $('headline').textContent = title;
  if ($('detail').textContent !== detail) $('detail').textContent = detail;
  $('banner').classList.toggle('alert', alert);
  $('see').hidden = !see;
}

function renderBanner({ monitors, offline, now }) {
  const down = monitors.filter((m) => m.state === 'down');
  const active = monitors.filter((m) => m.state !== 'paused');
  document.title = down.length ? `(${down.length}) En panne · DevPulse` : 'DevPulse';
  if (!monitors.length) banner('Ajoute ton premier site', 'Colle son adresse plus bas. DevPulse le vérifiera toutes les minutes.');
  else if (offline) banner("Ton ordinateur n'a plus internet", 'La surveillance reprendra toute seule dès que la connexion reviendra.', { alert: true });
  else if (down.length === 1) {
    const others = active.length > 1 ? ' Tes autres sites fonctionnent.' : '';
    const pending = active.some((m) => m.state === 'new');
    banner(`${down[0].name} est en panne`, `${down[0].cause}, depuis ${duration(now - down[0].downSince)}.${pending ? '' : others}`, { alert: true, see: true });
  } else if (down.length) banner(`${down.length} sites sont en panne`, down.map((m) => m.name).join(', '), { alert: true, see: true });
  else if (!active.length) banner('La surveillance est en pause', 'Réactive un site pour recommencer à le vérifier.');
  else if (active.some((m) => m.state === 'new')) banner('Vérification en cours', 'Le résultat arrive dans quelques secondes.');
  else banner('Tout fonctionne', active.length > 1 ? `Tes ${active.length} sites répondent correctement.` : 'Ton site répond correctement.');
}

function row(m) {
  const bad = m.days.filter((d) => d === 'warn' || d === 'bad').length;
  const known = m.days.filter((d) => d !== 'none').length;
  const history = !known ? 'Pas encore de données' : bad ? `${plural(bad, 'jour')} avec une coupure sur ${known}` : `Aucune coupure sur ${plural(known, 'jour')}`;
  const days = el('div', { className: 'days', title: history }, ...m.days.map((d) => el('i', { className: d })));
  days.setAttribute('role', 'img');
  days.setAttribute('aria-label', history);
  const menu = el('button', { type: 'button', className: 'menu', onclick: () => manage(m.id) }, 'Options');
  menu.setAttribute('aria-label', `Options de ${m.name}`);
  menu.dataset.id = m.id;
  const address = m.url.replace(/^https?:\/\//, '').replace(/\/$/, '');
  const name = el('th', { scope: 'row' }, el('div', { title: m.name }, m.name), el('div', { className: 'address', title: m.url }, address));
  const state = el('div', { className: `state ${m.state}`, title: m.cause ?? '' }, STATES[m.state]);
  const cell = el('td', {}, state);
  if (m.state === 'up' && !m.options.hasKey && !m.options.expectStatus && (m.code === 401 || m.code === 403)) {
    cell.append(el('div', { className: 'hint' }, 'Demande une clé'));
  }
  return el('tr', {}, name, cell, el('td', {}, days), el('td', { className: 'right' }, percent(m.uptime)),
    el('td', { className: 'right' }, m.state === 'down' ? 'Aucune' : m.state === 'up' ? milliseconds(m.ms) : '–'), el('td', { className: 'manage' }, menu));
}

function renderTable({ monitors }) {
  const count = (state) => monitors.filter((m) => m.state === state).length;
  const labels = { all: `Tous (${monitors.length})`, up: `En ligne (${count('up')})`, down: `En panne (${count('down')})` };
  for (const button of $('filters').children) {
    button.textContent = labels[button.dataset.filter];
    button.setAttribute('aria-pressed', button.dataset.filter === ui.filter);
  }
  const order = { down: 0, new: 1, up: 1, paused: 2 };
  const visible = monitors.filter((m) => ui.filter === 'all' || m.state === ui.filter).sort((a, b) => order[a.state] - order[b.state] || a.id - b.id);
  const signature = JSON.stringify(visible.map(({ lastAt, checking, ...rest }) => rest));
  if (signature !== ui.table) {
    ui.table = signature;
    const focused = document.activeElement?.dataset?.id;
    $('rows').replaceChildren(...visible.map(row));
    if (focused) $('rows').querySelector(`[data-id="${focused}"]`)?.focus();
  }
  $('empty').hidden = visible.length > 0;
  $('empty').textContent = !monitors.length ? "Aucun site pour l'instant." : ui.filter === 'down' ? 'Aucun site en panne.' : 'Aucun site en ligne.';
}

function renderIncidents({ incidents, now }) {
  $('incidents').replaceChildren(...(incidents.length ? incidents.map((i) => {
    const open = i.endedAt === null;
    const length = duration((i.endedAt ?? now) - i.startedAt);
    return el('div', { className: 'incident' },
      el('div', {}, el('strong', {}, i.name), el('span', { className: open ? 'now' : '' }, open ? `En cours, ${length}` : length)),
      el('div', { className: 'soft' }, `${moment(i.startedAt)}, ${i.cause[0].toLowerCase()}${i.cause.slice(1)}`));
  }) : [el('p', { className: 'empty' }, 'Aucune panne. Tout va bien.')]));
}

function render() {
  const { state } = ui;
  if (!state) return;
  const active = state.monitors.filter((m) => m.state !== 'paused');
  const down = active.filter((m) => m.state === 'down').length;
  renderBanner(state);
  $('up').textContent = `${active.filter((m) => m.state === 'up').length} sur ${active.length}`;
  $('down').textContent = down;
  $('down').classList.toggle('alert', down > 0);
  $('uptime').textContent = percent(state.uptime);
  $('average').textContent = milliseconds(state.average);
  renderTable(state);
  renderIncidents(state);
}

const RANGE_TEXT = { day: 'les dernières 24 h', week: 'les 7 derniers jours', month: 'les 30 derniers jours' };

function renderChart() {
  const { chart } = ui;
  const ready = chart && chart.points.length > 1;
  $('chart').hidden = !ready;
  $('nochart').hidden = ready;
  $('reading').textContent = chart?.average == null ? '–' : `${milliseconds(chart.average)} en moyenne`;
  $('cursor').setAttribute('d', '');
  if (!ready) return;
  const peak = Math.max(...chart.points.map((p) => p.ms));
  const unit = 10 ** Math.floor(Math.log10(Math.max(peak, 10)));
  const top = [1, 2, 4, 6, 10].map((n) => n * unit).find((n) => n >= peak);
  const first = chart.points[0].at;
  const width = chart.points.at(-1).at - first;
  chart.place = chart.points.map((p) => ({ ...p, x: ((p.at - first) / width) * 600, y: 164 - (p.ms / top) * 158 }));
  $('line').setAttribute('d', chart.place.map((p, i) => {
    const gap = i && p.at - chart.place[i - 1].at > chart.pace * 2.5;
    return `${!i || gap ? 'M' : 'L'}${p.x.toFixed(1)} ${p.y.toFixed(1)}`;
  }).join(''));
  $('top').textContent = milliseconds(top);
  $('middle').textContent = milliseconds(top / 2);
  $('from').textContent = moment(first);
  $('graph').setAttribute('aria-label', `Temps de réponse sur ${RANGE_TEXT[ui.range]}, ${milliseconds(chart.average)} en moyenne`);
}

async function refresh() {
  try {
    ui.state = await call('/api/state');
    render();
  } catch (error) {
    if (error.status === 401) banner('Ouvre ta session', 'Écris devpulse dans ton terminal : la page s\'ouvrira avec tes sites.');
    else banner("DevPulse est arrêté", 'Tape devpulse dans ton terminal pour le relancer.', { alert: true });
  }
}

async function refreshChart() {
  const { range } = ui;
  try {
    const chart = await call(`/api/latency?range=${range}`);
    if (range !== ui.range) return;
    ui.chart = chart;
    renderChart();
  } catch { /* le bandeau signale déjà que DevPulse est arrêté */ }
}

const number = (value) => value.toLocaleString('fr-FR');
const requests = (count) => `${number(count)} requête${count > 1 ? 's' : ''}`;
const TRAFFIC_TEXT = { day: 'sur 24 h', week: 'sur 7 jours', month: 'sur 30 jours' };
const COMMANDS = {
  next: 'NODE_OPTIONS="--import ./devpulse-compteur.mjs" npx next start',
  bun: 'bun --preload ./devpulse-compteur.mjs src/index.ts',
  node: 'node --env-file=.env --import ./devpulse-compteur.mjs serveur.js',
};

function slotName(at) {
  const date = new Date(at);
  if (ui.trafficRange !== 'day') return date.toLocaleDateString('fr-FR', { weekday: 'short', day: 'numeric', month: 'short' });
  return moment(at);
}

function trafficText(site) {
  const chosen = ui.traffic.sites.find((s) => s.id === site);
  const shown = chosen ? [chosen] : ui.traffic.sites;
  return `${requests(shown.reduce((sum, s) => sum + s.total, 0))} ${TRAFFIC_TEXT[ui.trafficRange]}${chosen ? `, ${chosen.name}` : ''}`;
}

function trafficRow({ id, name, total, counter, error, readAt }, most) {
  const on = ui.trafficSite === id;
  const pick = el('button', { type: 'button', className: 'pick', onclick: () => { ui.trafficSite = on ? null : id; renderTraffic(true); } });
  pick.setAttribute('aria-pressed', on);
  pick.dataset.pick = id;
  const known = readAt || total;
  const fill = el('i');
  fill.style.width = `${most ? (total / most) * 100 : 0}%`;
  pick.append(el('span', { className: 'who' }, name), el('span', { className: 'share' }, fill),
    el('span', { className: 'count' }, known ? number(total) : '–'));
  const set = el('button', { type: 'button', className: 'menu', onclick: () => openCounter(id) }, counter ? 'Régler' : 'Activer');
  set.setAttribute('aria-label', `${counter ? 'Régler' : 'Activer'} le compteur de ${name}`);
  set.dataset.set = id;
  const line = el('div', { className: 'traffic-row' }, pick, set);
  if (counter && error) line.append(el('div', { className: 'hint error' }, error));
  else if (counter && !readAt) line.append(el('div', { className: 'hint' }, 'En attente de la première lecture.'));
  return line;
}

function renderTraffic(force = false) {
  const { traffic } = ui;
  if (!traffic) return;
  const signature = JSON.stringify([traffic.slots[0], traffic.sites.map(({ readAt, ...rest }) => [rest, Boolean(readAt)]), ui.trafficRange]);
  if (!force && signature === ui.trafficKey) return;
  ui.trafficKey = signature;
  if (!traffic.sites.some((s) => s.id === ui.trafficSite)) ui.trafficSite = null;
  const shown = ui.trafficSite === null ? traffic.sites : traffic.sites.filter((s) => s.id === ui.trafficSite);
  const counts = traffic.slots.map((_, i) => shown.reduce((sum, s) => sum + s.counts[i], 0));
  const known = shown.some((s) => s.readAt || s.total);
  $('traffic-chart').hidden = !known;
  $('traffic-empty').hidden = known;
  $('traffic-empty').textContent = !traffic.sites.length ? "Ajoute d'abord un site."
    : shown.some((s) => s.counter) ? 'Les chiffres apparaîtront après la première lecture du compteur.'
      : 'Active le compteur d\'un site pour voir combien de requêtes il reçoit.';
  $('traffic-reading').textContent = known ? trafficText(ui.trafficSite) : '–';

  const peak = Math.max(4, ...counts);
  const unit = 10 ** Math.floor(Math.log10(peak));
  const top = [1, 2, 4, 6, 8, 10].map((n) => n * unit).find((n) => n >= peak);
  $('traffic-top').textContent = number(top);
  $('traffic-middle').textContent = number(top / 2);
  $('bars').replaceChildren(...counts.map((count, i) => {
    const bar = el('i');
    bar.style.height = `${count ? Math.max(1.5, (count / top) * 100) : 0}%`;
    return el('span', {
      onpointerenter: () => { $('traffic-reading').textContent = `${requests(count)}, ${slotName(traffic.slots[i]).toLowerCase()}`; },
      onpointerleave: () => { $('traffic-reading').textContent = trafficText(ui.trafficSite); },
    }, bar);
  }));
  $('bars').setAttribute('aria-label', `${trafficText(ui.trafficSite)}, au plus ${number(Math.max(...counts))} par ${ui.trafficRange === 'day' ? 'heure' : 'jour'}`);
  $('traffic-from').textContent = slotName(traffic.slots[0]);
  $('traffic-to').textContent = ui.trafficRange === 'day' ? 'Cette heure-ci' : "Aujourd'hui";

  const focused = document.activeElement?.dataset;
  const selector = focused?.pick ? `[data-pick="${focused.pick}"]` : focused?.set ? `[data-set="${focused.set}"]` : null;
  const most = Math.max(...traffic.sites.map((s) => s.total));
  $('traffic-sites').replaceChildren(...[...traffic.sites].sort((a, b) => b.total - a.total || a.id - b.id).map((s) => trafficRow(s, most)));
  if (selector) $('traffic-sites').querySelector(selector)?.focus();
}

async function refreshTraffic() {
  const range = ui.trafficRange;
  try {
    const traffic = await call(`/api/traffic?range=${range}`);
    if (range !== ui.trafficRange) return;
    ui.traffic = traffic;
    renderTraffic();
  } catch { /* le bandeau signale déjà que DevPulse est arrêté */ }
}

function counterNote(text, kind = '') {
  $('counter-note').textContent = text;
  $('counter-note').className = `hint note ${kind}`;
}

function counterView(active, key = '') {
  $('counter-guide').hidden = !key;
  $('counter-key').value = key ? `DEVPULSE_KEY=${key}` : '';
  $('counter-address').readOnly = active;
  $('counter-create').hidden = active;
  for (const id of ['counter-test', 'counter-renew', 'counter-off']) $(id).hidden = !active;
  $('counter-command').textContent = COMMANDS[$('counter-kind').value];
}

function openCounter(id) {
  const site = ui.traffic.sites.find((s) => s.id === id);
  if (!site) return;
  ui.counterFor = id;
  $('counter-title').textContent = `Compter les requêtes de ${site.name}`;
  $('counter-address').value = site.counter ?? `${new URL(site.url).origin}/devpulse-stats`;
  counterView(Boolean(site.counter));
  counterNote(site.counter && site.error ? site.error : '', 'error');
  $('counter').showModal();
}

async function createCounter() {
  try {
    const { key, address } = await call(`/api/sites/${ui.counterFor}/counter`, 'POST', { address: $('counter-address').value });
    $('counter-address').value = address;
    counterView(true, key);
    counterNote('');
    refreshTraffic();
  } catch (error) {
    counterNote(message(error), 'error');
  }
}

function setTheme(theme) {
  root.dataset.theme = theme;
  $('theme').textContent = theme === 'dark' ? 'Passer en mode clair' : 'Passer en mode sombre';
  try { localStorage.setItem('theme', theme); } catch { /* préférence non gardée */ }
}

function hint(text, error = false) {
  $('help').textContent = text;
  $('help').classList.toggle('error', error);
}

function note(text, kind = '') {
  $('manage-note').textContent = text;
  $('manage-note').className = `hint note ${kind}`;
}

function showAuth() {
  const type = $('auth-type').value;
  const site = ui.state.monitors.find((m) => m.id === ui.managed);
  const named = type === 'header' || type === 'query';
  $('auth-name-field').hidden = !named;
  $('secret-field').hidden = type === 'none';
  $('auth-name-label').textContent = type === 'query' ? 'Nom du paramètre' : "Nom de l'en-tête";
  $('auth-name').placeholder = type === 'query' ? 'api_key' : 'X-API-Key';
  $('secret').placeholder = site?.options.hasKey ? 'Déjà enregistrée, inchangée si vide' : 'Colle ta clé ici';
}

function manage(id) {
  const site = ui.state.monitors.find((m) => m.id === id);
  if (!site) return;
  const { options } = site;
  ui.managed = id;
  ui.confirming = false;
  $('manage-title').textContent = `Options de ${site.name}`;
  $('manage-url').textContent = site.url;
  $('name').value = site.name;
  $('auth-type').value = options.authType;
  $('auth-name').value = options.authName ?? '';
  $('secret').value = '';
  $('every').value = options.every;
  $('timeout').value = options.timeout;
  $('expect-status').value = options.expectStatus ?? '';
  $('expect-text').value = options.expectText ?? '';
  showAuth();
  note('');
  $('pause').textContent = site.state === 'paused' ? 'Reprendre' : 'Mettre en pause';
  $('check').hidden = site.state === 'paused';
  $('remove').textContent = 'Supprimer';
  $('manage').showModal();
}

function readForm() {
  return {
    name: $('name').value, authType: $('auth-type').value, authName: $('auth-name').value, secret: $('secret').value,
    every: Number($('every').value), timeout: Number($('timeout').value),
    expectStatus: $('expect-status').value === '' ? null : Number($('expect-status').value), expectText: $('expect-text').value,
  };
}

async function act(method, body, suffix = '') {
  try {
    await call(`/api/sites/${ui.managed}${suffix}`, method, body);
    $('manage').close();
    refreshTraffic();
    await refresh();
  } catch (error) {
    note(message(error), 'error');
  }
}

async function tryOptions() {
  if (!$('options').reportValidity()) return;
  const id = ui.managed;
  $('test').disabled = true;
  note('Test en cours…');
  try {
    const result = await call(`/api/sites/${id}/test`, 'POST', readForm());
    if (id !== ui.managed) return;
    const code = result.code ? ` (code ${result.code})` : '';
    if (result.ok && [401, 403].includes(result.code) && !$('expect-status').value) note(`Le site répond, mais il demande une clé${code}.`);
    else if (result.ok) note(`Ça marche : réponse en ${milliseconds(result.ms)}${code}. Pense à enregistrer.`, 'success');
    else note(`Le test a échoué : ${result.cause}.`, 'error');
  } catch (error) {
    note(message(error), 'error');
  } finally {
    $('test').disabled = false;
  }
}

let saved = 'dark';
try { saved = localStorage.getItem('theme') === 'light' ? 'light' : 'dark'; } catch { /* mode sombre par défaut */ }
setTheme(saved);

$('theme').onclick = () => setTheme(root.dataset.theme === 'dark' ? 'light' : 'dark');
$('filters').onclick = ({ target }) => {
  if (!target.dataset.filter) return;
  ui.filter = target.dataset.filter;
  render();
};
$('ranges').onclick = ({ target }) => {
  if (!target.dataset.range) return;
  ui.range = target.dataset.range;
  for (const button of $('ranges').children) button.setAttribute('aria-pressed', button === target);
  refreshChart();
};
$('graph').onpointermove = (event) => {
  const box = $('graph').getBoundingClientRect();
  const x = ((event.clientX - box.left) / box.width) * 600;
  const near = ui.chart.place.reduce((a, b) => (Math.abs(b.x - x) < Math.abs(a.x - x) ? b : a));
  $('cursor').setAttribute('d', `M${near.x.toFixed(1)} 6V164`);
  $('reading').textContent = `${milliseconds(near.ms)}, ${moment(near.at).toLowerCase()}`;
};
$('graph').onpointerleave = renderChart;
$('address').oninput = () => hint("Colle juste l'adresse. Pour une clé API, ouvre ensuite ses options.");
$('add').onsubmit = async (event) => {
  event.preventDefault();
  const button = $('add').querySelector('button');
  button.disabled = true;
  hint('Vérification de l\'adresse…');
  try {
    await call('/api/sites', 'POST', { address: $('address').value });
    $('address').value = '';
    ui.filter = 'all';
    hint('Site ajouté. Il sera vérifié toutes les minutes.');
    refreshTraffic();
    await refresh();
  } catch (error) {
    hint(message(error), true);
  } finally {
    button.disabled = false;
    $('address').focus();
  }
};
$('options').onsubmit = (event) => { event.preventDefault(); act('PATCH', readForm()); };
$('auth-type').onchange = showAuth;
$('test').onclick = tryOptions;
$('manage').onclose = () => { $('secret').value = ''; };
$('check').onclick = () => act('POST', {}, '/check');
$('pause').onclick = () => act('PATCH', { paused: ui.state.monitors.find((m) => m.id === ui.managed)?.state !== 'paused' });
$('remove').onclick = () => {
  if (ui.confirming) { act('DELETE', {}); return; }
  ui.confirming = true;
  $('remove').textContent = 'Confirmer la suppression';
  note('Son historique et sa clé seront effacés définitivement.', 'error');
};
$('traffic-ranges').onclick = ({ target }) => {
  if (!target.dataset.range) return;
  ui.trafficRange = target.dataset.range;
  for (const button of $('traffic-ranges').children) button.setAttribute('aria-pressed', button === target);
  refreshTraffic();
};
$('counter-form').onsubmit = (event) => { event.preventDefault(); if (!$('counter-create').hidden) createCounter(); };
$('counter-renew').onclick = createCounter;
$('counter-kind').onchange = () => { $('counter-command').textContent = COMMANDS[$('counter-kind').value]; };
$('counter-copy').onclick = async () => {
  $('counter-key').select();
  try { await navigator.clipboard.writeText($('counter-key').value); counterNote('Ligne copiée.', 'success'); } catch { counterNote('Sélectionnée : appuie sur Ctrl+C pour la copier.'); }
};
$('counter-test').onclick = async () => {
  $('counter-test').disabled = true;
  counterNote('Lecture du compteur…');
  try {
    const { error } = await call(`/api/sites/${ui.counterFor}/counter/read`, 'POST', {});
    if (error) counterNote(error, 'error'); else counterNote('Ça marche. Les requêtes sont comptées.', 'success');
    refreshTraffic();
  } catch (error) {
    counterNote(message(error), 'error');
  } finally {
    $('counter-test').disabled = false;
  }
};
$('counter-off').onclick = async () => {
  try {
    await call(`/api/sites/${ui.counterFor}/counter`, 'DELETE', {});
    $('counter').close();
    refreshTraffic();
  } catch (error) { counterNote(message(error), 'error'); }
};
$('counter-close').onclick = () => $('counter').close();
$('counter').onclose = () => { $('counter-key').value = ''; };
$('close').onclick = () => $('manage').close();

refresh();
refreshChart();
refreshTraffic();
setInterval(refresh, 3000);
setInterval(() => { if (!$('bars').matches(':hover')) refreshTraffic(); }, 10_000);
setInterval(() => { if (!$('graph').matches(':hover')) refreshChart(); }, 30_000);
DEVPULSE_FICHIER

cat > "$TMP/app/public/devpulse-compteur.mjs" <<'DEVPULSE_FICHIER'
// Compteur de requêtes DevPulse, pour Node.js (Next.js, Express, NestJS...) et Bun (Elysia...).
// Il garde seulement un nombre de requêtes par heure : ni adresse IP, ni contenu, ni page visitée.
//
//   node --import ./devpulse-compteur.mjs serveur.js
//   bun --preload ./devpulse-compteur.mjs src/index.ts
//
// DEVPULSE_KEY    clé donnée par DevPulse (obligatoire)
// DEVPULSE_PATHS  facultatif, compte seulement ces chemins, par exemple : /api,/v1
import http from 'node:http';
import https from 'node:https';
import { createHash, randomUUID, timingSafeEqual } from 'node:crypto';

const HOUR = 3_600_000;
const KEEP = 31 * 24;
const id = randomUUID();
const hours = new Map();

const digest = (text) => createHash('sha256').update(text).digest();
const route = () => process.env.DEVPULSE_ROUTE || '/devpulse-stats';

function count(path, agent) {
  if (agent?.startsWith('DevPulse/')) return;
  const only = (process.env.DEVPULSE_PATHS ?? '').split(',').map((p) => p.trim()).filter(Boolean);
  if (only.length && !only.some((p) => path === p || path.startsWith(p.endsWith('/') ? p : `${p}/`))) return;
  const hour = Math.floor(Date.now() / HOUR);
  if (!hours.has(hour)) for (const old of hours.keys()) if (old < hour - KEEP) hours.delete(old);
  hours.set(hour, (hours.get(hour) ?? 0) + 1);
}

function answer(authorization, query) {
  const key = process.env.DEVPULSE_KEY;
  if (!key) return { status: 503, body: { error: 'DEVPULSE_KEY manque' } };
  if (!timingSafeEqual(digest(authorization ?? ''), digest(`Bearer ${key}`))) return { status: 401, body: { error: 'Clé refusée' } };
  const since = Number(new URLSearchParams(query).get('since')) || 0;
  return { status: 200, body: { id, hours: Object.fromEntries([...hours].filter(([hour]) => hour >= since)) } };
}

const HEADERS = { 'content-type': 'application/json', 'cache-control': 'no-store' };

for (const { Server } of globalThis.Bun ? [] : [http, https]) {
  const emit = Server.prototype.emit;
  Server.prototype.emit = function (event, request, response) {
    if (event !== 'request') return Reflect.apply(emit, this, arguments);
    const [path, query] = request.url.split('?');
    if (path === route()) {
      const { status, body } = answer(request.headers.authorization, query);
      response.writeHead(status, HEADERS).end(JSON.stringify(body));
      return true;
    }
    count(path, request.headers['user-agent']);
    return Reflect.apply(emit, this, arguments);
  };
}

if (globalThis.Bun) {
  const serve = Bun.serve;
  const track = (handler) => function (request, ...rest) {
    const url = new URL(request.url);
    if (url.pathname === route()) {
      const { status, body } = answer(request.headers.get('authorization'), url.search);
      return new Response(JSON.stringify(body), { status, headers: HEADERS });
    }
    count(url.pathname, request.headers.get('user-agent'));
    return Reflect.apply(handler, this, [request, ...rest]);
  };
  const wrap = (value) => {
    if (typeof value === 'function') return track(value);
    if (value instanceof Response) return track(() => value.clone());
    if (value && Object.getPrototypeOf(value) === Object.prototype) {
      return Object.fromEntries(Object.entries(value).map(([method, handler]) => [method, wrap(handler)]));
    }
    return value;
  };
  const prepare = (options) => ({
    ...options,
    fetch: track(options.fetch ?? (() => new Response('Not Found', { status: 404 }))),
    ...(options.routes && { routes: Object.fromEntries(Object.entries(options.routes).map(([path, value]) => [path, wrap(value)])) }),
  });
  Bun.serve = (options) => {
    const server = serve(prepare(options));
    const reload = server.reload.bind(server);
    server.reload = (next) => reload(prepare(next));
    return server;
  };
}
DEVPULSE_FICHIER

cat > "$TMP/app/public/icon.svg" <<'DEVPULSE_FICHIER'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="14" fill="#111318"/><path d="M9 34h10l7-19 12 34 7-15h10" fill="none" stroke="#35C98A" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/></svg>
DEVPULSE_FICHIER

# Police Inter (licence SIL OFL 1.1), réduite aux caractères latins
base64 -d > "$TMP/app/public/inter-400.woff" <<'DEVPULSE_FICHIER'
d09GRk9UVE8AAFDoAAwAAAAA3HgABAAAAAAAAAAAAAAAAAAAAAAAAAAAAABDRkYgAAABJAAAN8wAAJ4rkIs4c0dERUYAAD+kAAAA
UAAAAGoOig8TR1BPUwAAP/QAAA+9AAAvshpHc/RHU1VCAABPtAAAATEAAAH63YzcU09TLzIAADw0AAAAWQAAAGBxKRR6Y21hcAAA
PUwAAAJEAAADEOFmwB9oZWFkAAA48AAAADYAAAA2MNvydmhoZWEAADwQAAAAIQAAACQWhQxtaG10eAAAOSgAAALnAAAF+MUWs6Nt
YXhwAAABHAAAAAYAAAAGAX5QAG5hbWUAADyQAAAAuQAAAXgcGzU1cG9zdAAAP5AAAAATAAAAIP6nAIwAAFAAAX4AAHic3X0JeI1X
8/i5N3fi2K6lXutFSCIiJCRBEEsSJLGvsS+R3CxEQhax1VqlxtbW0tbWfbNr+32KlmrRolVrF7qoli6Kaj/z3js3+f7PeW9axBaE
z+//8OS973nPmZmzzZmZM2eOSVjMwmQyWWPTs+2ZjXrZk3PS4jNVSnt9r9A/NumflBH6PrO+34MvlvEgrzKWWjEz5i1ELHiUKWFz
Vsmrb6v0pk1+A7YSi8strCnEKr+KtlJNK4hNZmESUliFJmqIeqKxaCbCRZSIFb3FQDFcjBJjxSQxQ8wXT4oXxGtivXhbbBO7xefi
C/GN+FH8Ki4KEnkmYSphKmuqbvIy+ZkamUJMbUwdTV1NfUwDTcNNyabRpkzTVNPjpidNK0wvmtaaNpveNe007TEdMp0wnTKdNf1u
+svkNFvMpc0VzJXNdcx+5ibmMHO4OdrczzzEnGgeaR5rzjJPMc8yP2FeaF5qXmFebX7FvNa82fyueYf5gPmw+Svzd+afzBfNuvm/
Hh4epTzKe1TxqOnh4xHg0cSjmUeURyePvh7DPZI8xnhke0zymO4x22Ohx1KPlR4veazxeMtjq8cuj/0eRzy+8/jNQ7dYLBUstS2B
luaWNpYYSw9LP8swy0hLlmWqZZ5lmWW15Q3LRsv7lv2WE5azlgsWAhNIKAcaVIEaUBsCoDl0gK4wEJJhJCyG7fAJfBYxOj4hMyM9
YkSmfZw9IiM5I90+Kio+ISfbHpWQmpmQMzopzT4+KjEjOz4hwZ6eHZUQn5mR3t7428FdtINRtMM/WTq4gXQw8kRfARJt5Iv+J19O
emrjJsHBMVdyxIyIz4xNTLVn2rNSswITM3JGpNljs1PTEu2xblSxBohYN4LYfyB1ugLCABrSrItRA/dLZBeDkm5XkkKbdnNXID25
uxtwdwNw95Sc9OT4zJzRafE52b2u5G/arJeRv7eR1PsKtt4J9sTUtLR4lSu4SZj7EdHHyNzXILyvG35fA37fzNT05L5XI+nrrkq/
KyAHXPk50EA38J9qxhtA4t0Q490lE4w8CVcKJfyTPcEgIzEhMyM+O9H4bXcXtRtw7P9ktLtB2Y08aRnpyVnJV+AlG5mTC/VaSMqI
+MyUK7lSC/VaqlH5VDe+VANEqhtL6siRhXureVpiRnbaVT0WleYmNz05/apOa5ZupGa4gWYYQDOubszMq3qseaaROctIyrqCMeua
HmuRPSI+0yjQLCTbKOBOj8wx6FcvjSOb5rgx5hgYc1Qf5lyNNsddsdwrSCZc+TnRIGDilcmRk5kx0Z6ZEZidlJFuD8xOys5Vv7NT
Mu3qLSkjJ1M9Usept6zU8eqvfZw9PTA7yZ6anJIdmJ2UnmoUTMgYPTo+MDtpjD0zNSPRSEjLSDfyj079+/eY+Ex7epo9Kfvv35kF
QEZkxifYCz4Yv6/+MMqefdWnUfbsvz+mTBiTYtCSZs/KCsxOSs60x2fbFcX2sTnxaQpJWo76MDo13f3MSctOHZM2ITA7KTF1XGqi
vSDL39/jsxJS3WPFeMm2Z6ZmjVJ1GBOfoJKMHoho7P4V3LhJ0+zM1Pj05DT7iJy0NHv22JyMbLvqlcwse6Lxkjgi7e/37NwMNa7s
8Yl2NZgCs3LGZKnWNp5Ge6tfBRgM8MEd2xuzJbZTl8SM7D4j4jNHJWfa7elp8emJqQkZ6fZ/4I2zZ2anJsSnjYjPTByR5m6WYcPc
T2Noxo/KSU+0Z2YlZGQqmkIDGxuLpFffWK/49EQv90tqlle8V3ZmfKJ9dHzmKK+MJK/MrNFZgVEZYyYYLe4V3LhJM68+KfaC/D0y
M0baE7K9InKyUzIys9yJBcuu8SKESdQVYp0QG4VYL8Qak9ggTLPNYq4Q3iaxSZjmeghfYVogRD0h3hFis9m00CL8TKbFHsJfmJ4x
iQZCbBGm54R4V4h/mUzLLSJAmJ4XoqEwvSBEI2F60SzmCRFoEluF6RUP0ViI94TYIcR8Id4XYpvJ9IZZLBCiidm01ixChWmDWewU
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
J+3rHLRHeSr4mmJwgGJ4G0PhL6zIMablGMfdvGm3VS7IXbwru8Azh0CXaNez7AnmSN0Eqf/XuAKJ37f93gTyG/d49v38yv+9Kpew
AHicY2BkYGA/8E+IgUG05JfE9wyRVQyMDCiAsQ4Ai8QGEQAAAHicLcmxDYAgFADRA/8P1kyAruAG9jbQO4sDWJjY2bgKC9A4iCMY
Q/SaVxyindlQ0EEKcHzawmpPsGhDRRZwwMhfTFMiE3rv8uPBZXMDe30y6wUE2heErw4cAAAAeJyNzkFKw2AUReEvNio6cAEd/Ruo
NNUUJCNxJCiEVhw4KxKSiDSSpgP35TpckxCCREGQNzm8d7j34diTiSg+Qc7AkVP5wAfOvp2JO9XAsamPgQ8tfQ58ZBrFbjTevGvV
SpVOsDCXWAoeVArBra1OoRXkWo0XhefevrbXqTRau5G5UijtvdpoXTo37ydTqnVmNlILiQuJ1JVUZmXt3lo2Spr9yhp/8/Py2G93
ao2t8M/WP5u+ANuONG4AAAB4nE3JZXAQBABH8d9/w9k6EWfrHDBAYjB6dMNoSenuGNKN3d3N2YHYhZ3YehhnA3a337zDO+/0fF/e
3XsoQCHqKJR/XKvgL5QoVqhIhfbW2ZS+WV9aXlpRuqms9q5dKNVclY02p7q0+H99q//Y2WNH9fauogSVtthWUFRQ8+9NTeqmc5r5
LXNSlk5pkIYZl6HplVbpnebpl+oMypAMTv00FfvY14EOcrRS9TXUUmttddRJD4MMNsRwY4w3y2xzzVOTRmmZYzM2ozPPEuud6HRn
ucRlrnadO2yy2QMe9JgXbfWS17ztfV/40te+8UMap0WaZGQWpZ7f/ZkKf6QyUzM/EzIpAzIq47MgEzMi0zMjc32UKemfhZmWyRmY
WZmZ2SlXy26KFCqwu73tp8TBDnGoxppoqlEW66yPvvrppWeG6W2CiSaZbL5fbLPSUsuttcIa65zkHOc6z9ludJObbfSrhzzlac94
wuMZ7kkf+8SnPvCdDb61h1X2tMxeVtvfyYqd4gCnqu00dZyZJc5wmPMd7gJHuNCRLnKUix3jcmWuUNeV6rlKuWs1cI1mblDhFs3d
qoXbVLo+S92ulTu1cVdWaOde7d2nyv1Z5h4d3K2LR3T1qG626O5h1Z7V33MGeN5ALxjqZcd5xTCvGuF1I71hlDeN9pax3jXOe1nu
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
AVwOIPySXzLW3s0s5zf8lkq66WYU/8Z/UMxrHKaIIxyhgt/zNjX8gT9wrr2/WcExPqCKj/gI4WM+ZjSf8AnCZ3zGBfyZP7OAz/mc
KXzBF1xIDz1ciqJMsXc8L5BJMom5cp6cxyVyvpxPvdRJHQ0yWSZTL1NkCg0yVaZSL9NkGg32HmhQZsks5ku91DNMGqSBEXKxXEK1
hCXMTJkn85gul8p8ZskCWcBMWSgLmS6XySKm2hujdXKVfIfz7b3REbJElnCRLJWlXCxXy9WMlIg0M0KukWuoluWynBFyrVzLSGmR
FkbIddLKZGmTdmbLKllFWKISJSjXy/XMltVyA5PlJrmJGXKz3MxCe/80KFtlK8Nlm2zjdAKsQ6hgmEWhWBQGGcN4xCIvaG/bisVf
6s6tWBSOYTZzEIvFc5nLIoTLWUrQ4k+y8CcWfyMt/kIWf2UWf6db/I21+Btt8Tfc4u8MtrCdEu4ghvDX3E3AYq7WYk4s5gIWc2Ix
V2kxV20xV2kxV20xV2kxV81j7KWSx9nHaTzB0wjP0EURLi8R4AAHKLLIC1jkFVnkVVjkSRbySi3yyi3yzrHIO8sir9wi70x7f1gs
/gIWfyMt/gIWfxM5wQlmWhReaFF4vkXhVL7iKyZaLNZbLM61KJxiUTjb4m+yRd5ki7nJWZi7wN5AFou807OQV2WRN8kib4JF3nkW
eZMs8iZY5NVY5I2zyDs7C3nTLPKmW+SNykJeVRbyRkmLrPCRN94ir84ib04W8uos8sbLGlnDDIu/WRZ/F1n8NVj8hSz+iv4HWz2I
HgAAAHicbY/PSgJhFMV/55txsqlMR7Oy0nFTFK5CsFUQlfRHE0Js46Jwa1ZgPUurqBeIlr1Fq6A3aWnMp4lBm3MP59577rkI8Lnk
CXNQrTVJdK/6PQJyQBZnf68ZEtYbtZDSeaMesgODAQZwLXMATXAzwR1cYp3O9S1h96bTZd1iyeJ2v3d/HbkRJYhw6GQsyqLHFEl2
2aXFI+98Rd6IOCKPwSdjb29h2LTsBcOzddm09Xfaw9gLF3zwiTfWfQwB63ajwuvwE4xOERW7H/ujvVrNncgRjKrL22gmmvqnr4dx
vzJOZjiiKMnIkauYPE0prmn5mldSaWWUUqAFzWhWc0ooq0UtaVk5rWhVa8qroFBFDHG+remGSvgqq0xSh6qS0rFOSOtMLRbUVpu8
bnVH4Qfq6C9wAAAA
DEVPULSE_FICHIER
base64 -d > "$TMP/app/public/inter-500.woff" <<'DEVPULSE_FICHIER'
d09GRk9UVE8AAFakAAwAAAAA3XwABAAAAAAAAAAAAAAAAAAAAAAAAAAAAABDRkYgAAABJAAAPGsAAJ2gDo/VM0dERUYAAERIAAAA
UAAAAGoOig8TR1BPUwAARJgAABDXAAAxUmtDctNHU1VCAABVcAAAATEAAAH63YzcU09TLzIAAEDcAAAAWQAAAGBxjRWSY21hcAAA
QfAAAAJEAAADEOFmwB9oZWFkAAA9kAAAADYAAAA2MLryoGhoZWEAAEC4AAAAIQAAACQWZAvzaG10eAAAPcgAAALwAAAF+NwiqFVt
YXhwAAABHAAAAAYAAAAGAX5QAG5hbWUAAEE4AAAAtQAAAWgZ2DPHcG9zdAAARDQAAAATAAAAIP6vAJ0AAFAAAX4AAHic3b0HeFRF
9zg8u8kJQ1vqpS4QSGgBAoQOCaGl0SGEXhKSTYGQQAoBUekIHBBEwQLYCx1BRUEQRMBCVxQRUPQNKF3wlXN3zya/75m7gTRK0ODr
/3uePLl7586cc2bu3NNnxiTczcJkMpUNS0qzpTTrY4tJSJ+gCkL0z4X+hUn/sozQvzLrB930qu78Wxk3alnGvXborEVLEHMuZUpY
7beyWlgrr7PKc2AtsbzcklpCrF5V0VqqbQWxxSxMQgqL0ERN0UC0EG2Fv+guwkS4GC4ixXgxSUwTs8Ri8Yx4TbwjNon3xcdivzgm
ToqzIlNcEr8LElkmYSphKmuqYfI0NTQ1M7UydTYFm/qYBpmGmyJNcaYJphTTdNM80zOmVabXTRtMW03bTXtMB0zHTadNP5t+NV01
/dfkMLubS5srmKuY65obmlua25v9zSHmIeZR5hjzOPMkc6r5SfNc8wLzEvMK8yrzK+a3zBvMW83bzbvNh8xfm0+ZfzKfN/9u1s3/
5+bmVsqtvFtVt1pu3m5N3Fq6tXXr7tbTLcIt0i3WbaJbmts0t5luT7ktcVvhttrtDbf1bu+57XDb63bQ7Ru3n9wuu+nu7u4V3Ou4
+7q3c+/sHure332I+xj3ce6p7tPdF7k/7/6K+1r3d90/cT/oftr9V/fr7gQmkFAONKgKNaEONIF2EAR9YDjEwTh4DnbCF3C464So
6JTkpK5jU2yTbV2T45KTbOO7R0Wnp9m6RyekRKdPiE20Tekek5wWFR1tS0rrHh2VkpzUw/gf5GoaZDQNulMlyAUkyKgTkgskxKgX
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
j3MP32Up+9jHeh7nCTbwI55mE4dpZgstvMaXOcpR4vyBP/DPvMtxbuMErfyLBSC53UbZKO6wMTaGO22KTeGrNt2mc5eVWCkJK7fZ
7DDP5nKfzbN5JG2hLeQBq7IlPGhLbTW7bJ2tY59tsS3st0/bdh4jYpVqtm2Kk2cVStlcLbLlSpFn85S0SjXYMiWIWal22FVK2tVK
2jztsCrtsEXaYUu0w5bqQVumHVajpNUqaSuVpNBKlcho0WhL5duy1mNWK9/V6Gul2ptRY69Vaa8t0l5bor22VN+zZdqbrj2A9Uqx
QSk2KsUmpRz9mUrZbKVy8qlRymqVspVuNKOUCsdXzgC2y+ez8rlVCR5XgieU4Hkl+IV8XtBUXlXKtZimhJuReaqzStXZcsUZnbP1
c2rieTXxCzXxgpr4pZr4lZp4UU38r5r4tZr4jZr4rZp4SU28olsDLryu/byh/byp/byl/WmupeFazFPKca5SyhYpZUuUsqVK2TKl
XG/OOqWx9Jaq2XIlKHS0n1DSRilhU5SyefKtUvW2TI22XHVuXhMhtXqiIWbitlQHHG76sl07+Iz+kc9qMw/oP3hScRulxmAdbJ4S
VqmptlhJVzsSUgqkXbXqqVE9taq3bapnPjE8zsRjMB5n4XE2HufgMQSPc/E4D4+P4DEUj2F4DMdjBB5j8RiHxwV4jMdjEh6T8ZiO
x0V4zMDjYjwuweNSPMrwuAyPcjxm4nE5HlfgMQuP2XhcicccPCrxuAaPKjwW4bEYj2o8avCoxePzeDTicSceX8fjbqr4Bh734HEv
HvdRxU487qeKJB4P4PEgVXyTKr5FFQ/hsQuP3VSxhyqa8Pg2Hg/j4ePxHTz24vFveHwXj8N4HMWz6Xi2DQ/jQTwiAT1brpeIOi5B
3rfw2INHf+6hinup4j48dlLF/XgkqeIBqsK+tNV+iCp2UcXusGXfdMudrvcdLbJrt/W8uFe197g+Bz2Iuv7cn8E/YsuJ2VaXqgz2
t1JErFwNNksNmFXqIAUOK+VK2CyHKz9Ec8q2EqOPK+2cG6XWYTEoSTlED8fkE5FPnnyi8ukjn3z5FMinUD5F8imWT1/5lMinVD7V
ilOjOLWKs1YJbpLPp+SzWT5b5FuJElauuM1S3K4UNkeYp6lWoak2V1Od/C1MI2OnW4V2RHhpJBSYp0NWoUM2V4esRiesVidshY7Z
Sp0g365U0uYoaZ6+bxX6vs3V9225kuRzQq8bet1GKWkXKm6VqrDlrSm3z5MM7dT/Rurls04+61XPBtWzUfVsUj0vK8XvlKJZKVqU
chLsiFK8ppSVqNHKVWGXK2VXKGWzVGHXyrdq+bZCh22VfLtOvhtrjGo1UKMGatXAWqVYrwY2qIGNamCTGqxEKSt3VFK2TQ0Molo+
NfKplc9a3U29bmWdbuVlJWhRgleV4IgSvKaElehuK9cum+nmfJfNdmMO9JyPBfKHfF5wcq3BLhRWqXJbqqQtD9aaE2ox9KaN1nG7
qvVVu7r1VbtJr+UsibuSvlSrjhrVUas61srnRiVZrwQblGCjEmxyvQpGX8cITM1E1EyemomqmT5qJl/NFKiZQjVTpGaK1UxfNXei
XE+96lmnem5UnPWqYIMq2KgKNqmCm9TIp9TIZjWyRY20qt5K3K4ot1kqd9yjmavtViNCjXZTq92uLEGNEtQqYduU4DYnd/vJp798
BsjnDPkMlM8g+aclj0fK53z5jJLPaPmMkf8Xk9FXyedq+XjyqZDPXPn8nXw+Kp+PyWeefObLZ4F8J88Xyu8q0zP2xgr51MlnpXxW
yec6+ayWzyfkc718bpDPGvl80mG0LocO8EIdUMa9lLGTMpKU8QBlPEgZD1HGLsrYzQ/Yww9OKvMfweNRPPbhsR+Px/D4Hh4H8DiI
x4/weAqP/8Lj6VBHvKw6WlTHq6rjiOp4TXWB3uBdJTmu0bynJO8rzgkl+bOSSElDSZsi3+mWEtVZuXybJd9q1GC1arA6Z6U12Gol
A0TZ9kCWB1YHEWd7LHdSOljxdkk+l6iVq9FmOhneaLNdjWD/RTtbegzFApQGNqriRBWnj+LkK05BIDcVp0hxihWnr+KUKEapYh/I
xgu0zCJbpgYiw44Hvtfw1SP/wBwuIzMMD+P+9Cbc1W1JLGeu1zVLKWCwSz0PWqVZ6ZKDYfyvoBf1U/f+WrpNED8DatSL4VdLJ6ro
1ZMNQL8Gbda1XfITudPg+pHU2zlo+e791sl4ttFUHLS3N3WBYe3UT0I11en70ayvJzu+9e0w3p9R/hbom5mcOtPLonYsjDtqH3Uc
h+tZ9/WcGnRcC7WGIqX0x7ZZDChqQ7pFg77g4nr3fk9TofWY6kCLXU5j0EIp7dB33PemsOHoMI7o9ZDSD50vCxP1plJqBv0izeUN
BgV9C8OojDR6KjivyJ7bTBx9iKH7vdLroOdOuUUw33Wn1CJ+qjw6haoP0Haknuc8tx6j9W5bTtij87L2ysgQmyOBgUCZQ0qd82RH
9nKvPBEmCgO5E2CRkXonXZpyM+f3QGugdjuejWmZmU0/R7uOudUC+XpUa0DVodxo4HzQ01oLKu9MIRifi4P9OTr3vlSDKtrr5ZJD
WqW4ntRCTVVgawWSM9h3AdftaYnZLlmTulMpR+2Am4mYKjLLO3i2HsuSlXUd7+6C6tv2e1ZeMiPd3odX0jkJvd8ttW7kbXZP9clg
XsP0vjC+270Pu/eezj3RXU5yZNN8OZ36cRj/Z1Z5eiYccpJt65hZooaOvnWsVbrWB917vaHQSQd37UUvuPyx25IjObNXnDqPDJod
s57BV093qffLD5HniznyetCGH0ZwmNnfwSu9/8/TpXo9e3+GtYK1e/gkVDN352+7lB7ulNGnHUP6+umNwuE+0Ytaz6aT0U4luXd0
DtvxLx5mfJDGgf3aZmdlyP02Wb9PR0J7KNkDgaD8Mff+eUf7LK3wdnZpOv9Q1teT7dKqY247rfsHnls31pBmIOM0y8nPlenyVIb1
lpbt7fLR2cKLAg3TeixdI9Doi9vmRzW96kNX1OV/gCF1xyV7B6Y6VjCtOXphfZw+x3RuT77DyWRCj5JMT7XV0T79Ksz5mfvvLr9D
5upnWbt2FPATt4oValQO7mrMaQ89k045eeuQ05rOyylFOs1/fWj3nc44fxomxkjpvDsJd0cvpP2Y0+DpLEx9AkL7tqPkkR7b+dD6
Yoc9cSpBX1NKbwWelm7P7qPu0YkM/d8nzA3mfVrb7tTo3PaBUhky7bUcqcBn3x94evpKmNO+O+5otzkcIkLbOeTysOM5JLR/f9Mr
nneHicDvKHOptRmNDoS/tjDDyZqHM3KwSDrZk+fSbk0c6KFOe49Oyd/6cEIu1PVs2Z1M8/xthMDfyfpOdc7psfXmQJZpfrs+1Pww
TqRTL3TY8nRY5l38k17yO812J6HaRb+H+c92lZEZPlMvrdVwxIlgv2t0l9KKjHQWntxOzU2xoRtO+wL9EVDUs84e6Ol0KaPM2cWx
7qj2HNSoZxRvbWGI4k7eDGn3A/XFXN5Se45GundbutNOUbkWtZ8tOo0VWCp+aw6P4a8XwvOxDP3Qcf7VY7urAtS2dvYC2soac6Uz
fNo2nZ0h7br30rPourO91pxWUm+8Uf2ujcKphNa21cqpP3NIwqzTa31aN7v4Cd0cpPTFtu+ctG52uPpyVt4T3dXuNsT0Rjcn6Nlh
2ilT/ouH0/GST+cM4kMII7P6kO53m8+Vw/54KuuEp0f9eeontd3QyaXX/zvrq6nNKtexrjW7UlDirzHXGXOZcif6aS3S7gWosV0D
ZFp16VqLcs1vum0ibNnDKUMubZGly6o79/fU5sX5u8cCj7b9P6Yg7ji5yPX/UEbrTTlzez5x8XL66VVd7NbOdbxONTyXs5U+ZEr9
Nvt2VOdTMyXcbI/urXcbrvyBQHO2+yvBf2yZJ2q6pdNcjwe91IXSjzvndAl9stPh2cr/jyzJEdrG/TcUIgzE+BJwC/v4Eo/xFo/y
e97hDd7lfY7SanDMxtoUjts0m24W3MO0PCuzOdYnuIdpA+yjtsAG2TW21M6xa221DbfrbY2ND25g2iTbZtttMhE2uNulfehLXwqI
EWMg/RjEOZzJYKKcxXAK3K3TKYxkDOcxgYkMYQrTGEIJpRQyg4s5i0so5yNcxXyiLGABBVRSySgWspAo17CYM1nCtcFtGmrpxwo+
SSFrWcsY6lnHaG7kRs5lPZuIcRNbGM5WPkuEz/E5xvF5vohxC7dwOf/E7Zi72zqCO7mTEr7KDobydb5BhHu4lyLu4z7GspOdFHE/
9zOWJA9SxDf5FmN5iD0U0cS3OZtH2EeExzhAhBQHMX7IDxnq7sgWc4if0J/DHGYgz/I/5PMcL5HHy7xMX35HMyN5hVc4392j7cvr
vMVgfs/vMd7mbQbxDu9gvMu7XMKf+BOzeY/3mMT7vM+ltNLKFQgxyd21vcTG2lgutnE2jnK7wC6g1MbbeGbYBJtAqU20icywSTaJ
Uptsk5nh7uNGbZpNY5aVWAl9rNRKGWBldhnDrNzKmWYzbSYX2uV2BdNtls1ims222VxoV9ocJrubuxPso/YxLnD3dwfYfJtPmS2w
BVxm19g1nGFVtogBttgWM8yW2BIG2Mft45xhS20pA+xaq2ai1VgtF9kKW8FMq7M6orbSVnKRrbLrmGjX2/VMtRvsBq60NbYGh0Wi
ts220c+223bODhHZlz4Oi+awGOXM4N6Sw1/U3X02h8K2G9DmsHgm07kIc4g8nxnMwbiKBUQdCi0DheZQeIZDYcyhsMih8GyHwqEO
hYMcCvs5FJ7DVj5HAZ+nEeMfuJ2IQ94ohzxzyIs45JlDXn+HvGEOef0d8oY55PV3yBvGQ+yiP7vZw1k08V2MRzhAHil+QISDHCTP
4S/i8Jfn8NfX4c8y8Ffo8Ffs8PcRh79zHf6KHf6GuNvc5lAYcSg8w6Ew4lA4huMcZ5rD4qUOixc4LE7mz/yZMQ6RpQ6RFzssTnJY
vMhhcYLD4kSHxQkOixMdFic4LE7MwOIl7oa4OUSenYHIwQ6RYx0iRztEjnOIHOsQOdohcqRD5HCHyPMyEDnFIfJCh8iBGYgcnIHI
gbbUloWIHOEQOd4hsiQDkeMdIkfYalvNVIfL6Q6XZQ6RMxwiYw6Ref8HsY8KqgB4nG2Pz0oCYRTFf+ebcbKpTEezstJxUxSuQrBV
EJX0RxNCbOOicGtWYD1Lq6gXiJa9RaugN2lpzKeJQZtzD+fee+65CPC55AlzUK01SXSv+j0CckAWZ3+vGRLWG7WQ0nmjHrIDgwEG
cC1zAE1wM8EdXGKdzvUtYfem02XdYsnidr93fx25ESWIcOhkLMqixxRJdtmlxSPvfEXeiDgij8EnY29vYdi07AXDs3XZtPV32sPY
Cxd88Ik31n0MAet2o8Lr8BOMThEVux/7o71azZ3IEYyqy9toJpr6p6+Hcb8yTmY4oijJyJGrmDxNKa5p+ZpXUmlllFKgBc1oVnNK
KKtFLWlZOa1oVWvKq6BQRQxxvq3phkr4KqtMUoeqktKxTkjrTC0W1FabvG51R+EH6ugvcAAAAA==
DEVPULSE_FICHIER
base64 -d > "$TMP/app/public/inter-600.woff" <<'DEVPULSE_FICHIER'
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
FfvY14EOcrRS9TXUUmttddRJD4MMNsRwY4w3y2xzzVOTRmmZYzM2ozPPEuud6HRnucRlrnadO2yy2QMe9JgXbfWS17ztfV/40te+
8UMap0WaZGQWpZ7f/ZkKf6QyUzM/EzIpAzIq47MgEzMi0zMjc32UKemfhZmWyRmYWZmZ2SlXy26KFCqwu73tp8TBDnGoxppoqlEW
66yPvvrppWeG6W2CiSaZbL5fbLPSUsuttcIa65zkHOc6z9ludJObbfSrhzzlac94wuMZ7kkf+8SnPvCdDb61h1X2tMxeVtvfyYqd
4gCnqu00dZyZJc5wmPMd7gJHuNCRLnKUix3jcmWuUNeV6rlKuWs1cI1mblDhFs3dqoXbVLo+S92ulTu1cVdWaOde7d2nyv1Z5h4d
3K2LR3T1qG626O5h1Z7V33MGeN5ALxjqZcd5xTCvGuF1I71hlDeN9pax3jXOe1nuHVN8aKrtptlhup1m+MxMn5vjKwt8b6FFfnSC
nyz2s0uzOmvSJq3TNu2yKmvTIR3TPT3SJV3TLT1zfMakfaqyMn3T52995aKHeJxjYGYAg39bGdYyYAEANsECZAB4nCXBMQqBAQCA
0fdhVAYuwb0ks8Eox1EuI5vcQTH8MUneE6b+RmZykKOTnF3k6iZ3D3l6yWCQt49+1LiJmrdQy1Zq3UZt26pde30BRGQPrHiczZoL
eJTVmcd/72TIdbjjBcsdglyCgAlaDcpFv7gWiAYpYBIiskoJcrFAFp4+2zbu02et7bTdbWs7tUTFkSpq/bpgqcvork93i90267Z0
61rt2lqtRtQqKitWzX+f78xkMjOZhAB2t+c8833nO+c973su//O+7zlzMKCUSZxL6NKaxcsYtOHabZsYRBhAIii3G67fsoniIOV+
YUooJkQpwzBCwJDke+DnMGt1dROhxp4x0pEdQ2sj7dkxvCW8JbQttC30UOhvQg+FniwI51B09IwFCyMdBVcWfDk8KqidJ+4I3xa+
LXxv+EAqdqTim5H2AeHC8wrnFh4uPFxYU3i4cKVLvVH41cLHXOpw4RsDtwzcEmkvChWFki0oXR/Eokgqnl40Lh0vdXFy6t0d6yP7
I/uL6lNxQ9GLxfWR9uLi4snF84vri1cXH4p0RNpLwqWrS2pLlgW0wbtkU8mmks+X3FXys9LVpatLa91zfelfRw5GDkYeiTwS2R/p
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
DEVPULSE_FICHIER
base64 -d > "$TMP/app/public/inter-700.woff" <<'DEVPULSE_FICHIER'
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
rTMJXyE+F2Kn2bQBRDOTaasQLUziC2HaJkSGEE8J0ycmsVsIfyG+FKbtQuwxm3aYxH6TmC9EgBBvCdFeiIPC9JmLCBSmDJMIEuKI
SRwymb60iA7CdECIYGE66CJChOkrk+goxPNCHBemYyZxQoijJtMJFxEqTGeE6CRMZ4XoLMQCYfraRXQxiZPC9J2L6CbEGSG+FmKh
EGeFOGUyXTSLRUI8bTZdNouewnTVLM4J009CvCBEmDD97CJ6CfGdMP1uEueF+MZkumERvU0muxB9TeKCEN8LU6YQ4cLEJnFRiFeF
eFcIECJCiCghhghTlhBlipqy3UQRIcxCDBbCTYjxQhQ1iVZCtBGivxADhaguhEWIWCFKCzFAiDeEaC2EVYgkYWopxExhriZEqjC7
CeEnhBRiqBAuQsQJMVqIUUKkCXN1kygpRCkhxgqzuxCVTSJZiGFCjBGiihDVhKgqRAkh3hHiPSFeF+IVIQYJsUSIdkKMMIm2QhQX
YrkQHwjxphAoxDwhUoSIEeaaZvGyEK8JsUwIVyEmCjFBiKlCPCPEdLUqzZ4m8ZIw1ylqmqR0OjU9h0w9TCvMLuYRLhaXcJejlhDL
q/AkTHLVXOcUqVTkDVlPpslLRSsWDS/6elG92PBiq4uXKR5VPKNE1RLBJbaU7FmSrLNKWUv5l3q1tEvpJ0uPKM1lapbpXAbLfFPW
tWyXsvPLflmuRLkx5baVL1feu3y/8s+VX1/+dy1G21whpMLqiuUrznmi1BPJT1Z8clOlPpUOVA6ofNAWYDtZZVCVA1WfqPp6Vao2
uNo+t45up6uPr9G4xh/u79fsWHNEzQO1nqwVVWunRzWPBZ7VPN+rDbWn1Hmyzkyv4l7+XtvqDqi7tu61ek3rLapfsn7v+uu93byf
b1C9wWcNpzVq1bhk49U+3ZuUaXKj6S7fhc1ks4nNzjVPav59i2EtrrVMbnn5qXGtTK2iWxdr/Uzrm23S2+ht57Qr2265X0O/dL+N
/k8HlAv4pv2LgWGBbwQVDZoQtCZoV4cKHV7ucC24VLBPcHzw/OBjIS1DNncs0jG848KO33S8EVondHDozNCPQk93errTy53dOy/q
/GuX0C5buz7ZdVO3Ht2uPd3v6b3du3bf3qNzj0M9p/W8GTYs7L0wvVdwr5W9vXt/1ie+r1vfPf0G9PshvGX46v6+/V8ZYBnw9IBv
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
MEBiMHp0w2hJ6e4Y0o3d3c3ZgdiFndh6GGcDdrffvMM77/R8X97deyhAIeoolH9cq+AvlChWqEiF9tbZlL5ZX1peWlG6qaz2rl0o
1VyVjTanurT4f32r/9jZY0f19q6iBJW22FZQVFDz701N6qZzmvktc1KWTmmQhhmXoemVVumd5umX6gzKkAxO/TQV+9jXgQ5ytFL1
NdRSa2111EkPgww2xHBjjDfLbHPNU5NGaZljMzajM88S653odGe5xGWudp07bLLZAx70mBdt9ZLXvO19X/jS177xQxqnRZpkZBal
nt/9mQp/pDJTMz8TMikDMirjsyATMyLTMyNzfZQp6Z+FmZbJGZhZmZnZKVfLbooUKrC7ve2nxMEOcajGmmiqURbrrI+++umlZ4bp
bYKJJplsvl9ss9JSy621whrrnOQc5zrP2W50k5tt9KuHPOVpz3jC4xnuSR/7xKc+8J0NvrWHVfa0zF5W29/Jip3iAKeq7TR1nJkl
znCY8x3uAke40JEucpSLHeNyZa5Q15XquUq5azVwjWZuUOEWzd2qhdtUuj5L3a6VO7VxV1Zo517t3afK/VnmHh3crYtHdPWobrbo
7mHVntXfcwZ43kAvGOplx3nFMK8a4XUjvWGUN432lrHeNc57We4dU3xoqu2m2WG6nWb4zEyfm+MrC3xvoUV+dIKfLPazS7M6a9Im
rdM27bIqa9MhHdM9PdIlXdMtPXN8xqR9qrIyfdPnb33lood4nGNgZgCDf3sZ9jFgAQA43gJ9AHicJcExCoEBAIDR92FUBi7BvSSz
wSjHUS4jm9xBMfwxSd4Tpv5GZnKQo5OcXeTqJncPeXrJYJC3j37UuImat1DLVmrdRm3bql17fQFEZA+seJzNmgt0VdWZx3/fzSXP
G17iq/KIQJCnPBK0GhRET2gFokEKSEJAqpYgDwtkYLrGNjOdNS32Tpk1ar3LWhSvtiAtp02FOlw71mmlzpRxVTpVW0enrVQBbcUH
o602/1ln59ybe5MbCNB2us/KPft8e3/ffv3399jZGFDKSKYQuap2znz6rrphwxr6EgWQCMrtlpvWraE4yLm/KCUUE6GUgRgRoH/H
u/zvMWt1vKlIY/cndij3idwc25/7RNdF10U2RDZEHon8XeSRyLMF0S41DnV/CmbGDhVcW/DF6OCAO8+zKXpP9J7o9uje8DkUPm/F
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
DEVPULSE_FICHIER

if [ -x "$COMMAND" ]; then "$COMMAND" stop >/dev/null 2>&1 || true; fi
rm -rf "$ROOT/app"
mv "$TMP/app" "$ROOT/app"
: > "$ROOT/.installed"

quote() { printf '%s' "$1" | sed "s/'/'\\\\''/g"; }
cat > "$TMP/devpulse" <<EOF
#!/bin/sh
# Commande DevPulse
root='$(quote "$ROOT")'
for node in "\$root/runtime/bin/node" '$(quote "$NODE")' "\$(command -v node)"; do
  if [ -x "\$node" ]; then exec "\$node" --disable-warning=ExperimentalWarning "\$root/app/cli.mjs" "\$@"; fi
done
echo "  Node.js est introuvable. Relance l'installateur de DevPulse." >&2
exit 1
EOF
chmod 755 "$TMP/devpulse"
mv "$TMP/devpulse" "$COMMAND"

cat > "$SHARE/applications/devpulse.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=DevPulse
Comment=Surveille tes sites web
Exec="$COMMAND"
Icon=$ROOT/app/public/icon.svg
Terminal=false
Categories=Network;Monitor;
EOF

NEW_TERMINAL=0
case ":$PATH:" in
  *":$BIN:"*) ;;
  *)
    NEW_TERMINAL=1
    # shellcheck disable=SC2016
    line='export PATH="$HOME/.local/bin:$PATH"'
    case ${SHELL:-} in
      */fish)
        rc="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/devpulse.fish"
        mkdir -p "$(dirname "$rc")"
        line='fish_add_path "$HOME/.local/bin"' ;;
      */zsh) rc="${ZDOTDIR:-$HOME}/.zshrc" ;;
      */bash) rc="$HOME/.bashrc" ;;
      *) rc="$HOME/.profile" ;;
    esac
    if ! grep -qsF "$line" "$rc"; then printf '\n# Ajouté par DevPulse\n%s\n' "$line" >> "$rc"; fi ;;
esac

printf '  %s✔ DevPulse est installé.%s\n\n' "$GREEN" "$OFF"
say "Pour le lancer, écris simplement :"
printf '\n      %sdevpulse%s\n\n' "$BOLD" "$OFF"
if [ "$NEW_TERMINAL" = 1 ]; then say "${DIM}Ouvre d'abord un nouveau terminal, pour qu'il connaisse la commande.${OFF}"; fi
if [ "$YES" = 0 ] && ask "Le lancer maintenant ?"; then "$COMMAND"; fi
