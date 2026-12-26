#!/usr/bin/env bash
# 本機驗收。第一次在有網路的環境加 --prepare 取得相依套件與測試用的 Android 函式庫。
# 指定 --apk 新版.apk [--previous 前版.apk] 時也檢查發行檔，不安裝。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
prepare=0
if [[ ${1:-} == --prepare ]]; then prepare=1; shift; fi
if (( $# )); then
    python3 -B "$root/tool/check_apk.py" "$@"
fi
cd "$root"
python3 -B tool/test_check_apk.py
(
    source tool/test_resources.sh
    nr_test_slot
    nr_wait_memory
    pub=(--enforce-lockfile)
    if (( ! prepare )); then pub+=(--offline); fi
    flutter pub get "${pub[@]}"
    cd android
    # Gradle 的離線選項只管套件，測試時改從本機讀取各版 Android。
    gradle=(--no-daemon --max-workers=2 --console=plain)
    if (( ! prepare )); then
        dist=$(sed -nE 's|^distributionUrl=.*/(gradle-[^/]+)\.zip$|\1|p' gradle/wrapper/gradle-wrapper.properties)
        cache=${GRADLE_USER_HOME:-"$HOME/.gradle"}/wrapper/dists
        if [[ -z $dist ]] || ! compgen -G "$cache/$dist/*/$dist.zip.ok" >/dev/null; then
            echo '尚未取得 Gradle，第一次請用 --prepare。' >&2
            exit 1
        fi
        sdk="$PWD/.gradle/robolectric"
        mkdir -p "$sdk"
        for jar in "$HOME"/.m2/repository/org/robolectric/android-all-instrumented/*/*.jar; do
            if [[ -f $jar ]]; then ln -sf "$jar" "$sdk/"; fi
        done
        gradle+=(--offline "-PlocalAndroidSdks=$sdk")
    fi
    ./gradlew "${gradle[@]}" :app:testDebugUnitTest --rerun
)
bash tool/flutter_test.sh --no-pub \
    test/features/home/reader_journey_*_test.dart \
    test/features/reader/text_view/reader_text_view_interaction_test.dart \
    test/features/reader/text_view/reopen_line_anchor_test.dart \
    test/features/reader/reader_page_turn_settings_test.dart \
    test/features/reader/reader_offline_retry_test.dart \
    test/core/database/*_migration_test.dart \
    test/core/engine/host_rule_timeout_test.dart \
    test/support/reader_ready_test.dart
