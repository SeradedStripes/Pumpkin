#!/usr/bin/env bash
# compile-xbox360.sh — cross-compile Pumpkin for Xbox 360 Linux (Debian sid ppc64)
#
# Target: a modded Xbox 360 (BadUpdate) booting Debian sid `ppc64` via XeLL
# Reloaded from a USB HDD (Free60 patched 6.16 kernel). 
# This is a Linux ELF, NOT an XEX: there is no Rust target/toolchain that emits XEX
#
# What makes this build different from stock Pumpkin (applied in a scratch copy, the repo itself is never modified):
#   * pumpkin-wasm-host dropped  -> no Wasmtime/Cranelift (unsupported on PPC64 Linux here)
#   * Bedrock NetherNet stubbed  -> no WebRTC/ring (Bedrock disabled in demo config)
#   * Java Edition only, offline mode in the bundled pumpkin.toml
#
# Verified 2026-12-14 under QEMU ppc64 emulation: check+release build pass,
# server reaches "Started server", answers a Minecraft status ping correctly
# (26.4 / protocol 778).
# Verified on real hardware 2026-12-14: BadUpdate Xbox 360, Debian forky/sid
# ppc64 (kernel 6.16.9-xenon) booted via XeLL; server starts in ~1.3 s, a PC
# Java 26.4 client joins, chats, explores, and chunk saves succeed.
#
# Usage:  ./compile-xbox360.sh
# Overrides: SRC_DIR SCRATCH TARGET_DIR OUTPUT_DIR TOOLCHAIN_DIR
set -euo pipefail

SRC_DIR="${SRC_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
SCRATCH="${SCRATCH:-./pumpkin-ppc64-scratch}"
TARGET_DIR="${TARGET_DIR:-./ppc64-build/target}"   # ~5 GB; /tmp tmpfs quota is too small
OUTPUT_DIR="${OUTPUT_DIR:-$SRC_DIR/360-demo}"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-./ppc64tc}"
TC_SUBDIR="powerpc64-e6500--glibc--stable-2025.08-1"
TC_URL="https://toolchains.bootlin.com/downloads/releases/toolchains/powerpc64-e6500/tarballs/${TC_SUBDIR}.tar.xz"
TARGET="powerpc64-unknown-linux-gnu"

export CARGO_TARGET_DIR="$TARGET_DIR"
export CARGO_TARGET_POWERPC64_UNKNOWN_LINUX_GNU_LINKER=powerpc64-linux-gnu-gcc
export CARGO_PROFILE_RELEASE_LTO=false
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16

log() { printf '\n=== %s ===\n' "$*"; }

# --- 1. Rust: nightly toolchain + ppc64 std ---------------------------------
log "Rust nightly + target $TARGET"
command -v rustup >/dev/null || { echo "rustup not found; install from https://rustup.rs" >&2; exit 1; }
rustup target add --toolchain nightly "$TARGET"
NIGHTLY_BIN="$(ls -d "$HOME"/.rustup/toolchains/nightly-*-unknown-linux-gnu/bin 2>/dev/null | head -1 || true)"
[ -n "$NIGHTLY_BIN" ] && export PATH="$NIGHTLY_BIN:$PATH"
cargo --version

# --- 2. Cross gcc: system one if present, else user-space Bootlin tarball --
log "PowerPC64 cross compiler"
if command -v powerpc64-linux-gnu-gcc >/dev/null && powerpc64-linux-gnu-gcc --version >/dev/null 2>&1; then
    TC_BIN="$(dirname "$(command -v powerpc64-linux-gnu-gcc)")"
    log "using system $TC_BIN/powerpc64-linux-gnu-gcc"
else
    TC_BIN="$TOOLCHAIN_DIR/$TC_SUBDIR/bin"
    if [ ! -x "$TC_BIN/powerpc64-linux-gnu-gcc" ]; then
        mkdir -p "$TOOLCHAIN_DIR"
        TARBALL="$TOOLCHAIN_DIR/$TC_SUBDIR.tar.xz"
        [ -f "$TARBALL" ] || curl -fL -o "$TARBALL" "$TC_URL"
        tar -xf "$TARBALL" -C "$TOOLCHAIN_DIR"
        # cc-rs/rustc look for powerpc64-linux-gnu-* names; Bootlin ships
        # powerpc64-buildroot-linux-gnu-* plus a toolchain-wrapper for gcc/g++.
        for t in gcc g++; do
            ln -sf toolchain-wrapper "$TC_BIN/powerpc64-linux-gnu-$t"
            ln -sf "powerpc64-buildroot-linux-gnu-$t.br_real" "$TC_BIN/powerpc64-linux-gnu-$t.br_real"
        done
        for t in ar ld as nm strip objcopy ranlib; do
            ln -sf "powerpc64-buildroot-linux-gnu-$t" "$TC_BIN/powerpc64-linux-gnu-$t"
        done
    fi
    export PATH="$TC_BIN:$PATH"
fi
printf 'int main(void){return 0;}\n' > /tmp/.ppc64test.c
powerpc64-linux-gnu-gcc -o /tmp/.ppc64test /tmp/.ppc64test.c
file /tmp/.ppc64test | grep -q 'ELF 64-bit MSB' || { echo "cross gcc produced wrong-arch binary" >&2; exit 1; }
log "cross gcc OK: $(powerpc64-linux-gnu-gcc -dumpmachine)"

# --- 3. Scratch copy of the source (repo stays clean) ------------------------
log "Scratch copy -> $SCRATCH"
if [ -f "$SCRATCH/crates/pumpkin-core/src/net/bedrock/nethernet.rs" ] \
   && grep -q 'ppc64 demo build' "$SCRATCH/crates/pumpkin-core/src/net/bedrock/nethernet.rs"; then
    log "reusing already-patched scratch copy"
else
    rm -rf "$SCRATCH"; mkdir -p "$SCRATCH"
    if git -C "$SRC_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        git -C "$SRC_DIR" archive HEAD | tar -x -C "$SCRATCH"
    else
        cp -a "$SRC_DIR"/. "$SCRATCH"/
    fi
fi

# --- 4. Stub NetherNet (no WebRTC; only rewritten when content changes) -----
STUB_TMP="$(mktemp)"
trap 'rm -f "$STUB_TMP" /tmp/.ppc64test.c /tmp/.ppc64test' EXIT
cat > "$STUB_TMP" <<'EOF_STUB'
// SCRATCH DEMO STUB (ppc64): NetherNet/WebRTC disabled for Xbox 360 Linux demo build.
use std::{
    io,
    net::SocketAddr,
    path::Path,
    sync::Arc,
    time::Duration,
};

use bytes::Bytes;
use pumpkin_auth::{
    jwt::Jwks,
    p384::{PublicKey, ecdsa::SigningKey},
};
use tokio::{net::UdpSocket, sync::Mutex};

use crate::server::Server;

pub const MAX_FRAME_SIZE: usize = 10_000 * 256;

pub struct IceSocket {
    socket: Arc<UdpSocket>,
}

impl IceSocket {
    pub async fn bind(address: SocketAddr) -> Result<Self, io::Error> {
        Ok(Self {
            socket: Arc::new(UdpSocket::bind(address).await?),
        })
    }
    pub fn local_addr(&self) -> Result<SocketAddr, io::Error> {
        self.socket.local_addr()
    }
    pub async fn recv_from(&self, buffer: &mut [u8]) -> Result<(usize, SocketAddr), io::Error> {
        self.socket.recv_from(buffer).await
    }
    pub async fn send_to(&self, buffer: &[u8], target: SocketAddr) -> Result<usize, io::Error> {
        self.socket.send_to(buffer, target).await
    }
}

pub fn load_or_create_identity_key(_path: &Path) -> io::Result<Arc<SigningKey>> {
    Err(io::Error::new(io::ErrorKind::Unsupported, "NetherNet disabled in ppc64 demo build"))
}

pub struct NetherNetSession {
    closed: tokio_util::sync::CancellationToken,
}

impl NetherNetSession {
    pub async fn send(&self, _data: Bytes) -> Result<(), String> {
        Err("NetherNet disabled in ppc64 demo build".to_string())
    }
    pub async fn recv(&self) -> Option<Bytes> {
        None
    }
    pub async fn send_unreliable(&self, _data: Bytes) -> Result<(), String> {
        Err("NetherNet disabled in ppc64 demo build".to_string())
    }
    pub async fn flush_reliable(&self, _timeout: Duration) -> Result<(), String> {
        Err("NetherNet disabled in ppc64 demo build".to_string())
    }
    pub const fn client_public_key(&self) -> Option<&PublicKey> {
        None
    }
    pub fn is_closed(&self) -> bool {
        true
    }
    pub async fn close(&self) {
        self.closed.cancel();
    }
}

pub struct NetherNetListener {
    incoming: Mutex<tokio::sync::mpsc::Receiver<(Arc<NetherNetSession>, SocketAddr)>>,
}

impl NetherNetListener {
    pub async fn bind(
        _server: &Arc<Server>,
        _identity_key: Arc<SigningKey>,
        _oidc_verifier: Option<Arc<tokio::sync::OnceCell<(String, Jwks)>>>,
        _ice_socket: IceSocket,
    ) -> io::Result<Self> {
        Ok(Self {
            incoming: Mutex::new(tokio::sync::mpsc::channel(1).1),
        })
    }

    pub async fn accept(&self) -> Option<(Arc<NetherNetSession>, SocketAddr)> {
        self.incoming.lock().await.recv().await
    }
}
EOF_STUB
STUB_DEST="$SCRATCH/crates/pumpkin-core/src/net/bedrock/nethernet.rs"
if cmp -s "$STUB_TMP" "$STUB_DEST"; then
    log "NetherNet stub unchanged"
else
    cp "$STUB_TMP" "$STUB_DEST"
fi
rm -f "$STUB_TMP"; trap - EXIT

# --- 5. Patch out wasm-host / webrtc / rustls-bin (idempotent) ---------------
log "Applying demo-build patches in scratch copy"
python3 - "$SCRATCH" <<'PYEOF'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
def sub(rel, pairs):
    p = root / rel; s = p.read_text(); orig = s
    for old, new in pairs:
        s = s.replace(old, new)
    if s != orig:
        p.write_text(s); print("patched", rel)
sub("crates/pumpkin/Cargo.toml", [
    ("pumpkin-wasm-host.workspace = true\n", ""),
    ("rustls.workspace = true\n", ""),
])
sub("crates/pumpkin/src/main.rs", [
    ("    // reqwest uses `rustls-no-provider`, so install AWS-LC before creating clients.\n"
     "    let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();\n", ""),
])
sub("crates/pumpkin/src/dedicated_server.rs", [
    ("use pumpkin_wasm_host::WasmPluginLoader;\n", ""),
    ("""    let wasm_loader = Arc::new(WasmPluginLoader::new(
        config.advanced.plugins.verify_signatures,
    ));
    let native_wit_loader = Arc::new(wasm_loader.native_wit_loader());
    let plugin_loaders: Vec<Arc<dyn PluginLoader>> = vec![wasm_loader, native_wit_loader];""",
     "    let plugin_loaders: Vec<Arc<dyn PluginLoader>> = Vec::new();"),
])
sub("crates/pumpkin-core/Cargo.toml", [
    ("webrtc.workspace = true\n", ""),
])
sub("Cargo.toml", [
    ('pumpkin-wasm-host = { path = "crates/pumpkin-wasm-host", default-features = false }\n', ""),
    ('webrtc = { version = "0.21.3" }\n', ""),
])
PYEOF

# --- 6. Check + build ----------------------------------------------------------
log "cargo check -p pumpkin --target $TARGET"
cargo check --manifest-path "$SCRATCH/Cargo.toml" -p pumpkin --target "$TARGET"

log "cargo build --release -p pumpkin --target $TARGET (LTO off)"
cargo build --release --manifest-path "$SCRATCH/Cargo.toml" -p pumpkin --target "$TARGET"

BIN="$TARGET_DIR/$TARGET/release/pumpkin"
[ -x "$BIN" ] || { echo "binary not found at $BIN" >&2; exit 1; }

# --- 7. Package: stripped binary + demo config --------------------------------
log "Packaging -> $OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
cp "$BIN" "$OUTPUT_DIR/pumpkin"
STRIP=""
for c in "$TC_BIN/powerpc64-buildroot-linux-gnu-strip" "$TC_BIN/powerpc64-linux-gnu-strip"; do
    [ -x "$c" ] && STRIP="$c" && break
done
[ -n "$STRIP" ] && "$STRIP" "$OUTPUT_DIR/pumpkin" || strip "$OUTPUT_DIR/pumpkin" || true

cat > "$OUTPUT_DIR/pumpkin.toml" <<'EOF_TOML'
seed = "1798920161982136015"
default_difficulty = "Normal"
op_permission_level = 4
allow_nether = false
allow_end = false
hardcore = false
tps = 20.0
default_gamemode = "Creative"
force_gamemode = false
scrub_ips = true
use_favicon = true
default_level_name = "world"
allow_chat_reports = false
white_list = false
enforce_whitelist = false
accepts_transfers = true
allow_flight = false
spawn_protection = 0
status_contact_details = ""
initial_enabled_packs = ["vanilla"]
initial_disabled_packs = []

[logging]
enabled = true
level = "info"
threads = false
thread_ids = false
target = false
color = true
timestamp = true
timestamp_format = "[hour]:[minute]:[second]"
file = "latest.log"

[resource_pack.java]
enabled = false
url = ""
sha1 = ""
prompt_message = ""
force = false

[resource_pack.bedrock]
enabled = false
force = false
packs = []

[world]
lighting = "default"
autosave_ticks = 6000
chunk_io_threads = 0

[world.chunk]
type = "pump"

[world.entity_islands]
unaudited_reach = 16.0
knockback_reach = 4.0

[networking.query]
enabled = false
address = "0.0.0.0:25565"

[networking.management]
enabled = false
address = "127.0.0.1:25585"
secret = ""
allowed_origins = []
status_heartbeat_interval = 0

[networking.proxy]
enabled = false

[networking.proxy.haproxy]
enabled = false

[networking.proxy.velocity]
enabled = false
secret = ""

[networking.proxy.bungeecord]
enabled = false
secret = ""

[networking.proxy.vine]
enabled = false
public_key = ""
secret = ""

[networking.lan_broadcast]
enabled = false

[networking.java]
enabled = true
address = "0.0.0.0:25565"
encryption = false
online_mode = false
max_players = 2
view_distance = 4
simulation_distance = 4
keep_alive_time = 15
motd = "A blazingly fast Pumpkin server!"

[networking.java.compression]
enabled = true
threshold = 256
level = 4

[networking.java.authentication]
enabled = false
fallbacks = []
profile_by_name_fallbacks = []
profile_by_uuid_fallbacks = []
connect_timeout = 5000
read_timeout = 5000
prevent_proxy_connections = false

[networking.java.authentication.player_profile]
allow_banned_players = false
allowed_actions = ["FORCED_NAME_CHANGE", "USING_BANNED_SKIN"]

[networking.java.authentication.textures]
enabled = true
allowed_url_schemes = ["http", "https"]
allowed_url_domains = [".minecraft.net", ".mojang.com"]

[networking.java.authentication.textures.types]
skin = true
cape = true
elytra = true

[networking.java.packet_limiter]
enabled = true
max_packet_rate = 500.0
burst_capacity = 500.0
kick_message = "Kicked for spamming packets"

[networking.java.book_size]
enabled = true
page_max = 2560
total_multiplier = 0.98

[networking.bedrock]
enabled = false
online_mode = true
max_players = 1000
view_distance = 16
simulation_distance = 16
motd = "A blazingly fast Pumpkin server!"
username_prefix = ""
replace_username_spaces = true
chunk_caching = true

[networking.bedrock.compression]
enabled = true
threshold = 256
level = 4

[networking.bedrock.authentication]
enabled = true
connect_timeout = 5000
read_timeout = 5000

[networking.bedrock.nethernet]
enabled = true
address = "0.0.0.0:19132"
external_ip = ""
identity_key = "nethernet-key.der"
stun_servers = []

[networking.bedrock.packet_limiter]
enabled = true
max_packet_rate = 500.0
burst_capacity = 500.0
kick_message = "Kicked for spamming packets"

[commands]
use_console = true
use_tty = true
log_console = true
broadcast_console_to_ops = true
default_op_level = 0

[commands.overrides]

[chat]
format = "<{DISPLAYNAME}> {MESSAGE}"

[chat.anti_spam]
enabled = true
spam_threshold = 200
message_cost = 20
decay_per_tick = 1
ops_bypass = true

[pvp]
enabled = true
hurt_animation = true
protect_creative = true
knockback = true
swing = true

[server_links]
enabled = true
bug_report = "https://github.com/Pumpkin-MC/Pumpkin/issues"
support = ""
status = ""
feedback = ""
community = ""
website = ""
forums = ""
news = ""
announcements = ""

[server_links.custom]

[player_data]
save_player_data = true
save_player_cron_interval = 300

[fun]
april_fools = true

[recipe]
send_recipes = true

[plugins]
enabled = false
hot_reload = false
ask_permission_confirmation = true
allow_unsigned = true
allowed_permissions = []
blocked_permissions = []
inherit_env = false
loopback_only = false
verify_signatures = true

[plugins.overrides]

[advancement]
enabled = true
save_advancements = true

[update_checker]
enabled = false
notify_ops_on_join = false
connect_timeout = 5000
read_timeout = 5000

[telemetry]
enabled = false
endpoint = "https://telemetry.pumpkinmc.org/v1/heartbeat"
interval_secs = 300
public = false
EOF_TOML

# --- 8. Report -------------------------------------------------------------------
file "$OUTPUT_DIR/pumpkin"
ls -lh "$OUTPUT_DIR/pumpkin"
OBJDUMP="$(command -v powerpc64-linux-gnu-objdump || command -v powerpc64-linux-objdump || true)"
if [ -n "$OBJDUMP" ]; then
    echo "max GLIBC version needed: $("$OBJDUMP" -p "$OUTPUT_DIR/pumpkin" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1)"
fi
cat <<'NEXT'

Next steps on the console (Debian sid ppc64 via XeLL, e.g. BadUpdate -> FreeMyXe -> "Launch XeLL instead"):
  Transfer either via scp -r 360-demo root@<360-ip>:/root/
  or copy 360-demo/ straight onto the FAT32 BadUpdate USB stick
  # on the 360, from a tty with swap on:
  cd /root/360-demo && ./pumpkin
Then join from a PC with Minecraft Java 26.4 at <360-ip>:25565 (any username, offline mode).
world/ is created on first run (seed is fixed in pumpkin.toml).
NEXT
log "DONE"
