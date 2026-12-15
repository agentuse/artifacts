#!/bin/sh
# After npm run build, run: sh ios/UITests/run.sh SIMULATOR_UDID [xcodebuild options]
set -eu

device=${1:?Pass the simulator UDID}
shift
cd "$(dirname "$0")/../.."

scratch=$(mktemp -d)
server_pid=
cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir "$scratch/canvas"
cp ios/UITests/Fixtures/counter.html ios/UITests/Fixtures/overview.html ios/UITests/Fixtures/canvas.json "$scratch/canvas/"
run_artifacts() {
    env -i PATH="$PATH" AGENTUSE_ARTIFACTS_HOME="$scratch/store" node dist/bin.js "$@"
}
# The same moving test pattern as a file, two bundle types, an artboard and an Inbox clip.
clip=ios/UITests/Fixtures/pattern.mp4
mkdir "$scratch/html" "$scratch/markdown" "$scratch/board"
for folder in html markdown board; do cp "$clip" "$scratch/$folder/"; done
cp ios/UITests/Fixtures/video.html "$scratch/html/index.html"
cp ios/UITests/Fixtures/video.html "$scratch/board/"
printf '![Test pattern](pattern.mp4)\n' > "$scratch/markdown/index.md"
cat > "$scratch/board/canvas.json" <<'JSON'
{"pages":[{"name":"Clips","frames":[{"file":"video.html","title":"Test pattern","width":640,"height":540}]}]}
JSON
run_artifacts submit "$scratch/html" --title "Video HTML fixture" --new
run_artifacts submit "$scratch/board" --title "Video canvas fixture" --new
run_artifacts submit "$scratch/markdown" --title "Video Markdown fixture" --new
run_artifacts submit "$clip" --title "Video file fixture" --new
printf '%s\n' '{"status":"done","agent":"test","title":"Inbox video fixture","summary":"Test pattern"}' > "$scratch/card.json"
run_artifacts handback "$scratch/card.json" --media "$clip"
printf '%s\n' '{"status":"done","agent":"test","title":"Inbox video tiles fixture","summary":"Two test clips"}' > "$scratch/tiles.json"
cp "$clip" "$scratch/second-pattern.mp4"
run_artifacts handback "$scratch/tiles.json" --media "$clip" "$scratch/second-pattern.mp4"

run_artifacts submit ios/UITests/Fixtures/counter.html --title "Fullscreen HTML fixture" --new
run_artifacts submit "$scratch/canvas" --title "Fullscreen canvas fixture" --new

env -i PATH="$PATH" AGENTUSE_ARTIFACTS_HOME="$scratch/store" \
    node dist/bin.js serve --port 18781 > "$scratch/server.log" 2>&1 &
server_pid=$!

for attempt in 1 2 3 4 5 6 7 8 9 10; do
    [ ! -f "$scratch/store/.serve.pid" ] || break
    kill -0 "$server_pid" 2>/dev/null || break
    sleep 1
done
if [ ! -f "$scratch/store/.serve.pid" ]; then
    cat "$scratch/server.log" >&2
    printf 'The fixture server did not start.\n' >&2
    exit 1
fi
port=$(node -e 'const binding = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); console.log(binding.port)' \
    "$scratch/store/.serve.pid")

xcodegen generate --spec ios/project.yml
TEST_RUNNER_ARTIFACTS_UI_TEST_SERVER="http://127.0.0.1:$port" \
    xcodebuild -project ios/Artifacts.xcodeproj -scheme ArtifactsUI \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    CODE_SIGNING_ALLOWED=NO "$@" test
