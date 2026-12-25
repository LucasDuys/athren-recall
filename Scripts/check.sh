#!/bin/bash
source "$(dirname "$0")/env.sh"
check_reply_reliability() {
    "${swift[@]}" "${app[@]}" Tests/ReplyReliability.swift -o .work/test-reply-reliability
    .work/test-reply-reliability
}
case "${1:-test}" in
    test|--bench)
        cargo test --locked --release --lib
        cargo build --locked --release
        xcrun swiftc -swift-version 5 -parse-as-library -O App/Discovery.swift Tests/DiscoveryTests.swift -o .work/test-discovery
        .work/test-discovery "$@"
        xcrun swiftc -swift-version 5 -parse-as-library -O App/VisualClip.swift Tests/VisualClipTests.swift -o .work/test-clips
        .work/test-clips
        "${swift[@]}" "${app[@]}" Tests/PointingTests.swift -o .work/test-points
        .work/test-points
        "${swift[@]}" "${app[@]}" Tests/AskClaudeTests.swift -o .work/test-ask
        .work/test-ask
        "${swift[@]}" "${app[@]}" Tests/RepliesTests.swift -o .work/test-replies
        .work/test-replies
        check_reply_reliability
        "${swift[@]}" "${app[@]}" Tests/AboutYouTests.swift -o .work/test-about
        .work/test-about
        "${swift[@]}" "${app[@]}" Tests/{AppTests,HybridTests,MailSets}.swift -o .work/test-app
        .work/test-app "$@"
        ;;
    --ask)
        # Ask Claude when unsure: decision, what is sent, fallback. Fake CLIs only, never the real Claude.
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/AskClaudeTests.swift -o .work/test-ask
        .work/test-ask
        ;;
    --replies)
        # Reply drafts: style, prompt, key, thread layout, the dock card and its keys, fake CLIs. Never the real Claude.
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/RepliesTests.swift -o .work/test-replies
        .work/test-replies
        check_reply_reliability
        ;;
    --reply-reliability)
        cargo build --locked --release
        check_reply_reliability
        ;;
    --reply-eval)
        # Synthetic personas through the real writers (your Claude login, local Ollama). See Tests/ReplyEval.swift.
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/ReplyEval.swift -o .work/reply-eval
        .work/reply-eval "${@:2}"
        ;;
    --about)
        # About you and automatic agent connections. Temp HOME folders and fake CLIs only.
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/AboutYouTests.swift -o .work/test-about
        .work/test-about
        ;;
    --sessions)
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/SessionsTests.swift -o .work/test-sessions
        .work/test-sessions
        ;;
    --ui)
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/SurfaceTests.swift -o .work/test-ui
        .work/test-ui
        ;;
    --controls|--large-controls|--motion)
        cargo build --locked --release
        controls=.work/native-controls
        if [[ "$1" == "--large-controls" ]]; then
            swift+=(-D RECALL_LARGE_TEXT_TEST)
            controls=.work/native-large-controls
        fi
        "${swift[@]}" "${app[@]}" Tests/NativeControls.swift -o "$controls"
        "$controls" "$@"
        if [[ "$1" == "--motion" ]]; then
            mkdir -p dist/Previews
            ffmpeg -loglevel error -nostdin -y -f concat -safe 0 -i .work/header/header.ffconcat -vf fps=60 -an -c:v libx264 -crf 15 -pix_fmt yuv420p -movflags +faststart dist/Previews/Header.mp4
        fi
        ;;
    --updater)
        # Needs dist/Athren Recall.app from Scripts/build.sh.
        xcrun swiftc -swift-version 5 -parse-as-library -O App/Updater.swift Tests/UpdaterTests.swift -o .work/test-updater
        .work/test-updater
        ;;
    --terminal)
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/ClientFixture.swift -o .work/client-fixture
        "${swift[@]}" "${app[@]}" Tests/{AppTests,HybridTests,MailSets}.swift -o .work/test-app
        PYTHONDONTWRITEBYTECODE=1 python3 Tests/Terminal.py "${@:2}"
        ;;
    --clients|--handoff|--mcp|--codex-draft)
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/ClientFixture.swift -o .work/client-fixture
        if [[ "$1" == "--handoff" ]]; then
            say -v Samantha -r 177 -o .work/handoff.aiff 'Make this move like that.'
        fi
        python3 -B Tests/Clients.py "$1"
        ;;
    --memory-eval)
        # Synthetic agent-memory questions over MCP. retrieval needs no model;
        # codex/claude/proxy-* modes drive real clients (see the file header).
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/ClientFixture.swift -o .work/client-fixture
        python3 -B Tests/MemoryEval.py "${2:-retrieval}" "${@:3}"
        ;;
    --voice)
        cargo build --locked --release
        say -v Samantha -r 175 -o .work/point.aiff 'Take this animation, apply it to these buttons, keep the spacing from here.'
        "${swift[@]}" "${app[@]}" Tests/VoiceTests.swift -o .work/test-voice
        .work/test-voice .work/point.aiff
        ;;
    --ghost)
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/GhostLatency.swift -o .work/ghost-latency
        .work/ghost-latency
        ;;
    --trace|--tab-timing)
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/LiveTrace.swift -o .work/trace
        .work/trace "$1"
        ;;
    --endurance)
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/Endurance.swift -o .work/endurance
        .work/endurance "${2:-259200}"
        ;;
    --model-store)
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/ModelStoreTests.swift -o .work/test-model-store
        .work/test-model-store
        ;;
    --rank)
        "${rank_helper[@]}" -o .work/RecallRank
        "${swift_base[@]}" -O -D RECALL_RANK_TEST App/{Rerank,RankProcess,RankWire,Recognition}.swift Tests/RankProcessTests.swift -o .work/test-rank
        .work/test-rank .work/RecallRank "${RECALL_MODELS:-.work/model-store}/$(plutil -extract sha256 raw Resources/Rerank.json)"
        ;;
    --rerank)
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/RerankTests.swift -o .work/test-rerank
        .work/test-rerank "${@:2}"
        ;;
    --describe)
        cargo build --locked --release
        "${swift[@]}" -O "${@:2}" "${app[@]}" Tests/Describe.swift -o .work/describe
        .work/describe
        ;;
    --scale) cargo test --locked --release --lib scale -- --ignored --nocapture ;;
    --million)
        cargo build --locked --release
        "${swift[@]}" -O "${app[@]}" Tests/LiveTrace.swift -o .work/trace-million
        RECALL_TEST_AGED_REPLAY=1 cargo test --locked --release --lib stress:: -- --ignored --nocapture --test-threads=1
        ;;
    --lint)
        cargo fmt --check
        cargo clippy --locked --all-targets -- -D warnings
        git diff --check
        ;;
    --preview)
        shift
        cargo build --locked --release
        "${swift[@]}" "${app[@]}" Tests/{Preview,Interaction,MotionPreview}.swift -o .work/preview
        .work/preview "$@"
        ;;
    *) echo "Use check.sh [--bench | --ask | --replies | --reply-reliability | --reply-eval [args] | --about | --sessions | --ui | --controls | --large-controls | --motion | --clients | --codex-draft | --terminal | --handoff | --mcp | --memory-eval [mode] | --voice | --scale | --million | --ghost | --trace | --tab-timing | --updater | --endurance [seconds] | --describe | --model-store | --rank | --rerank [fixture] | --lint | --preview [--setup | --interaction | --actions | --popup]]" >&2; exit 2 ;;
esac
