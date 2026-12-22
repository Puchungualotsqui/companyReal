#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

usage() {
	cat <<'EOF'
Usage: ./build.sh <release|demo> <-windows|-linux> [options]

  release            Full game build
  demo               Steam demo build (singleplayer only, era 2 content cap)

  -windows           Build companiaReal.exe / companiaReal_demo.exe (host must be Windows)
  -linux             Build companiaReal / companiaReal_demo (host must be Linux)

Options (--):
  --multiplayer          Include multiplayer (default: on for release, off for demo)
  --no-multiplayer       Exclude multiplayer
  --steam                Include Steam integration (default: on)
  --no-steam             Exclude Steam integration
  --profiler             Enable compile-time profiling (default: off; release only)
  --fast_comp            Use -o:minimal instead of -o:aggressive for faster compilation
  --ip_address <addr>    Default server host or http(s):// URL for multiplayer builds
  --models <dir>         Release policy folder (default: models/release)
  --demo_policies <dir>  Demo embedded policy folder (default: models/demo)
  --help                 Show this guide
EOF
}

fail() {
	echo "error: $*" >&2
	exit 1
}

warn() {
	echo "warning: $*" >&2
}

if [ $# -eq 0 ]; then
	usage
	exit 1
fi

MODE=""
PLATFORM=""
MULTIPLAYER_FLAG=""
STEAM_FLAG=""
PROFILER=0
FAST_COMP=0
IP_ADDRESS=""
MODELS_DIR=""
DEMO_POLICIES_DIR=""

args=("$@")
i=0
while [ $i -lt ${#args[@]} ]; do
	arg="${args[$i]}"
	case "$arg" in
		--help)
			usage
			exit 0
			;;
		release|demo)
			[ -z "$MODE" ] || fail "mode already set ($MODE)"
			MODE="$arg"
			;;
		-windows|-linux)
			plat="${arg#-}"
			if [ -n "$PLATFORM" ] && [ "$PLATFORM" != "$plat" ]; then
				fail "conflicting platform flags"
			fi
			PLATFORM="$plat"
			;;
		--multiplayer) MULTIPLAYER_FLAG=1 ;;
		--no-multiplayer) MULTIPLAYER_FLAG=0 ;;
		--steam) STEAM_FLAG=1 ;;
		--no-steam) STEAM_FLAG=0 ;;
		--profiler) PROFILER=1 ;;
		--fast_comp) FAST_COMP=1 ;;
		--ip_address)
			[ $((i+1)) -lt ${#args[@]} ] || fail "--ip_address needs a value"
			i=$((i+1))
			IP_ADDRESS="${args[$i]}"
			;;
		--ip_address=*) IP_ADDRESS="${arg#*=}" ;;
		--models)
			[ $((i+1)) -lt ${#args[@]} ] || fail "--models needs a value"
			i=$((i+1))
			MODELS_DIR="${args[$i]}"
			;;
		--models=*) MODELS_DIR="${arg#*=}" ;;
		--demo_policies)
			[ $((i+1)) -lt ${#args[@]} ] || fail "--demo_policies needs a value"
			i=$((i+1))
			DEMO_POLICIES_DIR="${args[$i]}"
			;;
		--demo_policies=*) DEMO_POLICIES_DIR="${arg#*=}" ;;
		*) fail "unknown argument '$arg' (run ./build.sh --help)" ;;
	esac
	i=$((i+1))
done

[ -n "$MODE" ] || { usage >&2; fail "missing mode: pass release or demo"; }
[ -n "$PLATFORM" ] || { usage >&2; fail "missing platform: pass -windows or -linux"; }

HOST_PLATFORM="unknown"
case "$(uname -s)" in
	Linux*) HOST_PLATFORM="linux" ;;
	MINGW*|MSYS*|CYGWIN*) HOST_PLATFORM="windows" ;;
esac

if [ "$PLATFORM" != "$HOST_PLATFORM" ]; then
	if [ "$PLATFORM" = "linux" ]; then
		fail "-linux builds must run with build.sh on Linux (Odin cannot cross-link from $HOST_PLATFORM)"
	elif [ "$HOST_PLATFORM" = "linux" ]; then
		fail "-windows builds must run with build.ps1 on Windows (Odin cannot cross-link from Linux)"
	else
		fail "this host cannot build for $PLATFORM; run the matching build script on $PLATFORM"
	fi
fi

if [ "$MODE" = "demo" ]; then
	[ "$MULTIPLAYER_FLAG" != "1" ] || fail "demo builds are always singleplayer; remove --multiplayer"
	[ "$PROFILER" != "1" ] || fail "profiling is disabled in demo builds; remove --profiler"
	if [ -n "$IP_ADDRESS" ]; then
		warn "ignoring --ip_address: demo builds are singleplayer"
		IP_ADDRESS=""
	fi
	if [ -n "$MODELS_DIR" ]; then
		warn "ignoring --models in demo builds; use --demo_policies"
		MODELS_DIR=""
	fi
	MULTIPLAYER=0
else
	if [ "$MULTIPLAYER_FLAG" = "0" ]; then MULTIPLAYER=0; else MULTIPLAYER=1; fi
	if [ -n "$DEMO_POLICIES_DIR" ]; then
		warn "ignoring --demo_policies in release builds; use --models"
		DEMO_POLICIES_DIR=""
	fi
	if [ "$MULTIPLAYER" = "0" ] && [ -n "$IP_ADDRESS" ]; then
		warn "ignoring --ip_address: multiplayer is disabled"
		IP_ADDRESS=""
	fi
fi
if [ "$STEAM_FLAG" = "0" ]; then STEAM=0; else STEAM=1; fi

IP_MASTER_URL=""
IP_RELAY_URL=""
IP_ADVERTISE_ADDRESS=""
if [ -n "$IP_ADDRESS" ]; then
	case "$IP_ADDRESS" in
		http://*|https://*)
			master="${IP_ADDRESS%/}"
			scheme="${master%%://*}"
			rest="${master#*://}"
			authority="${rest%%/*}"
			[ -n "$authority" ] || fail "invalid --ip_address '$IP_ADDRESS'"
			if [ "$scheme" = "https" ]; then
				relay="wss://${rest}"
			else
				relay="ws://${rest}"
			fi
			advertise="${authority%%:*}"
			;;
		*://*)
			fail "--ip_address expects a bare host or an http(s):// URL"
			;;
		*)
			[[ "$IP_ADDRESS" =~ ^[A-Za-z0-9._-]+$ ]] || fail "invalid --ip_address '$IP_ADDRESS'"
			master="http://${IP_ADDRESS}:8080"
			relay="ws://${IP_ADDRESS}:7777"
			advertise="$IP_ADDRESS"
			;;
	esac
	IP_MASTER_URL="$master"
	IP_RELAY_URL="$relay"
	IP_ADVERTISE_ADDRESS="$advertise"
fi

command -v odin >/dev/null 2>&1 || fail "odin not found on PATH"

OUTPUT_BASE="companiaReal"
[ "$MODE" = "demo" ] && OUTPUT_BASE="companiaReal_demo"
if [ "$PLATFORM" = "windows" ]; then
	OUTPUT="${OUTPUT_BASE}.exe"
	TARGET="windows_amd64"
else
	OUTPUT="$OUTPUT_BASE"
	TARGET="linux_amd64"
fi

STEAM_LIB=""
STEAM_DEST=""
if [ "$STEAM" = "1" ]; then
	if [ "$PLATFORM" = "windows" ]; then
		STEAM_LIB="odin-steamworks/steamworks/redistributable_bin/win64/steam_api64.dll"
		STEAM_DEST="steam_api64.dll"
	else
		STEAM_LIB="odin-steamworks/steamworks/redistributable_bin/linux64/libsteam_api.so"
		STEAM_DEST="libsteam_api.so"
	fi
	[ -f "$STEAM_LIB" ] || fail "Steam runtime library not found: $STEAM_LIB"
fi

if [ "$MODE" = "demo" ]; then DEMO_VALUE=true; else DEMO_VALUE=false; fi
if [ "$MULTIPLAYER" = "1" ]; then MULTIPLAYER_VALUE=true; else MULTIPLAYER_VALUE=false; fi
if [ "$STEAM" = "1" ]; then STEAM_VALUE=true; else STEAM_VALUE=false; fi
if [ "$PROFILER" = "1" ]; then PROFILER_VALUE=true; else PROFILER_VALUE=false; fi

cmd=(odin build . "-out:${OUTPUT}" "-target:${TARGET}")
cmd+=("-define:DEMO=${DEMO_VALUE}")
cmd+=("-define:MULTIPLAYER=${MULTIPLAYER_VALUE}")
cmd+=("-define:STEAM=${STEAM_VALUE}")
cmd+=("-define:PROFILING=${PROFILER_VALUE}")
if [ "$FAST_COMP" = "1" ]; then
	cmd+=("-o:minimal")
else
	cmd+=("-o:aggressive")
fi
if [ -n "$IP_MASTER_URL" ]; then
	cmd+=("-define:MASTER_URL=${IP_MASTER_URL}")
	cmd+=("-define:RELAY_URL=${IP_RELAY_URL}")
	cmd+=("-define:ADVERTISE_ADDRESS=${IP_ADVERTISE_ADDRESS}")
fi
if [ -n "$MODELS_DIR" ]; then
	cmd+=("-define:RL_POLICY_DIR=${MODELS_DIR}")
fi
if [ -n "$DEMO_POLICIES_DIR" ]; then
	cmd+=("-define:DEMO_POLICY_DIR=${DEMO_POLICIES_DIR}")
fi

echo "Building ${MODE} (${PLATFORM}) -> ${OUTPUT}"
if ! "${cmd[@]}"; then
	fail "odin build failed"
fi

if [ "$STEAM" = "1" ]; then
	cp -f -- "$STEAM_LIB" "$STEAM_DEST"
	echo "Copied ${STEAM_DEST}"
fi
echo "Build complete: ${OUTPUT}"
