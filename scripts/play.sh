#!/bin/bash
# Game night on the laptop: starts the FlexTok decoder, the game server and a public
# Cloudflare tunnel, then prints the link to share. Ctrl-C stops all three.
#   scripts/play.sh              FlexTok + tunnel
#   scripts/play.sh --no-flextok stand-in decoder only (starts instantly)
#   scripts/play.sh --local      no tunnel, just http://localhost:8787
#   scripts/play.sh --no-publish don't point the always-on Netlify site at this laptop
# With the tunnel up, the tunnel address is published to the Netlify site (public/live.json, then
# a deploy), so the permanent link plays on this laptop's models for as long as this script runs.
set -euo pipefail
cd "$(dirname "$0")/.."
PY="${FLEXTOK_PYTHON:-$HOME/miniforge3/envs/IF_py3p11/bin/python}"
PORT="${PORT:-8787}"
SITE="${SITE_URL:-https://how-few-bytes.netlify.app}"
FLEXTOK=1 TUNNEL=1 PUBLISH=1
for a in "$@"; do
	case "$a" in
		--no-flextok) FLEXTOK=0 ;;
		--local) TUNNEL=0 ;;
		--no-publish) PUBLISH=0 ;;
		*) echo "unknown option $a"; exit 1 ;;
	esac
done

# Tells the Netlify site where this laptop is ("" = nowhere: back to its own stand-in API)
publish() {
	[ -n "$1" ] && printf '{"url":"%s"}\n' "$1" > public/live.json || rm -f public/live.json
	netlify deploy --prod --dir=public --functions=netlify/functions > /dev/null 2>&1
}
cleanup() {
	kill $(jobs -p) 2> /dev/null || true
	pkill -f "cloudflared tunnel --no-autoupdate --url http://localhost:$PORT" 2> /dev/null || true
	if [ -f public/live.json ]; then
		echo "Pointing $SITE back at its own stand-in API..."
		publish "" || echo "  couldn't redeploy; the site falls back on its own when this laptop stops answering"
	fi
}
trap cleanup EXIT

if [ "$FLEXTOK" = 1 ]; then
	echo "Loading FlexTok (about a minute; the game runs on the stand-in until it's ready)..."
	HF_HUB_OFFLINE=1 "$PY" decoder/flextok_server.py 2> >(grep -v -e Warning -e posembs >&2) &
fi
PORT="$PORT" ALLOW_ORIGINS="$SITE" node server/local.js &

if [ "$TUNNEL" = 1 ]; then
	# Quick tunnels sometimes fail to start or drop: keep one up for as long as the game runs,
	# and re-publish whenever the address changes
	(
		log="$(mktemp -t howfewbytes-tunnel)"
		while :; do
			cloudflared tunnel --no-autoupdate --url "http://localhost:$PORT" 2>&1 | tee "$log" |
				grep --line-buffered -oE 'https://[a-z0-9-]+\.trycloudflare\.com' | grep --line-buffered -v '//api\.' |
				while read -r url; do
					[ "$url" = "${seen:-}" ] && continue
					seen="$url"
					if [ "$PUBLISH" = 1 ] && command -v netlify > /dev/null && publish "$url"; then
						printf '\n  Share this link with the players:  %s\n  (it is using this laptop through %s)\n\n' "$SITE" "$url"
					else
						printf '\n  Share this link with the players:  %s\n\n' "$url"
					fi
				done || true
			echo "The tunnel stopped: $(grep -E 'ERR|error' "$log" | tail -1 | cut -c1-160)"
			echo "Starting a new one in 5 s..."
			sleep 5
		done
	) &
fi
wait
