# Make the Recall key trust no build (as after a rebuild), then time `Recall --mcp`: it must exit, not wait on a dialog.
security set-generic-password-partition-list -S apple-tool: -s nl.athren.recall -a local-index-v1 -k admin >/dev/null 2>&1 || echo "partition list not set"
"/Applications/Athren Recall.app/Contents/MacOS/Recall" --mcp </dev/null >/tmp/mcp.out 2>&1 & pid=$!
for i in $(seq 1 40); do kill -0 $pid 2>/dev/null || break; sleep 0.25; done
if kill -0 $pid 2>/dev/null; then echo "MCP HUNG on a keychain dialog"; kill $pid; pkill -x SecurityAgent; else echo "MCP exited without a dialog: $(head -c 120 /tmp/mcp.out)"; fi
