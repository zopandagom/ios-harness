#!/bin/bash
# 템플릿이 깨지지 않았는지 확인한다. 로컬과 CI(.github/workflows/template.yml)가 같이 쓴다.
#   0. 하네스 업데이트: 사본 하네스로 만든 프로젝트에 다음 버전 변경을 update-app.sh 로 가져온다 (충돌 없음·충돌·옛 한 줄 형식).
#   1. iOS 기본 변형(네트워크 금지, UI 테스트 없음): 생성 → no_network 규칙 확인 → make lint → make test → 하네스 문서 보호 확인.
#   2. macOS 네트워크 허용 변형: 생성 → no_network 규칙·iOS 블록이 빠졌는지 확인 → UI 테스트 켜기(앞뒤로 서명 분기 확인) → make lint → make test.
#   3. 나머지 조합(iOS 네트워크 허용, macOS 네트워크 금지): 생성만 하고 no_network 규칙 유무를 본다 (macOS 는 서명 분기도).
#      토큰·블록 표시 잔여는 new-app.sh 가 매번 검사한다.
# 사용: test-template.sh [작업 디렉터리]   (기본: build/template-test)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="${1:-$root/build/template-test}"
rm -rf "$work"
mkdir -p "$work"

check() { # <디렉터리>: SwiftFormat·doc-refs 처럼 git 루트를 기준으로 도는 도구를 위해 git init 후 lint·test
  (cd "$1" && git init -q -b main && make lint && make test)
}

# <디렉터리> <기대 값>: Makefile 의 SIGNING 이 펼쳐진 값을 빌드 없이 확인한다 (macOS 는 UITests 폴더 유무로 갈린다).
expect_signing() {
  local got
  got=$(cd "$1" && printf 'print-signing:\n\t@echo $(SIGNING)\n' | make -s --no-print-directory -f Makefile -f - print-signing)
  [[ "$got" == "$2" ]] || { echo "FAIL: $1 의 SIGNING 이 '$got' 입니다 (기대 '$2')." >&2; exit 1; }
}
adhoc='CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM='

# UI 테스트 타깃(필요할 때 켜는 Project.app(uiTests: true), ARCHITECTURE §3)을 켜고 앱을 띄우는 테스트 하나를 넣는다.
# check 의 make test 가 UI 테스트까지 돌린다 (macOS 는 ad-hoc 서명이어야 Runner 가 뜬다).
# 타깃 템플릿은 플랫폼 공통이라 macOS 변형에서만 켜서 타깃 생성과 ad-hoc 서명 분기를 함께 본다. iOS 변형은 기본 상태(꺼짐)를 본다.
enable_ui_tests() {
  local app="$1/Projects/App"
  perl -0pi -e 's/\]\n\)\n\z/],\n  uiTests: true\n)\n/' "$app/Project.swift"
  grep -q 'uiTests: true' "$app/Project.swift" || { echo "FAIL: App 매니페스트에 uiTests 를 켜지 못했습니다." >&2; exit 1; }
  mkdir -p "$app/UITests"
  cat >"$app/UITests/LaunchUITests.swift" <<'SWIFT'
import XCTest

final class LaunchUITests: XCTestCase {
  @MainActor
  func testLaunch() {
    let app = XCUIApplication()
    app.launch()
    XCTAssertEqual(app.state, .runningForeground)
  }
}
SWIFT
}

# 하네스 업데이트: 하네스 사본(v1)으로 만든 프로젝트를 고친 뒤, 사본을 고쳐(v2) update-app.sh 로 가져온다.
# 프로젝트 소유 파일(DEVELOPMENT_PLAN)은 프로젝트에서 고친 줄과 하네스에서 고친 줄이 모두 남고 충돌이 없어야 한다.
# 하네스 소유 경로(docs/harness)는 새 생성본으로 바뀌고(CHECKSUMS 통과), 프로젝트가 고쳤던 파일은 옮길 대상으로 나와야 한다.
# 같은 줄을 서로 고치면(v3) 성공으로 끝나되 그 파일이 충돌로 남고 목록에 나와야 한다.
update_check() {
  local h="$work/harness" p="$work/Updated" plan=docs/DEVELOPMENT_PLAN.md owned=docs/harness/CONVENTIONS.md out
  local g=(git -c user.name=test -c user.email=test@example.com)
  mkdir -p "$h"
  cp -R "$root/template" "$root/scripts" "$root/.claude-plugin" "$h/"
  (cd "$h" && git init -q -b main && git add -A && "${g[@]}" commit -q -m v1)
  "$h/scripts/new-app.sh" --dest "$p" --name UpdatedApp --bundle-id com.example.updated --platform macos >/dev/null
  (cd "$p" && git init -q -b main && git add -A && "${g[@]}" commit -q -m init)
  perl -pi -e 'print "프로젝트 고유 줄\n" if $. == 1' "$p/$plan" # 하네스는 끝에, 프로젝트는 앞에 고친다
  echo "프로젝트가 하네스 문서에 쓴 줄" >>"$p/$owned"
  (cd "$p" && "${g[@]}" commit -q -am project)
  echo "하네스 새 줄" >>"$h/template/$plan"
  echo "하네스 문서 새 줄" >>"$h/template/$owned"
  jq '.version = "99.0.0"' "$h/.claude-plugin/plugin.json" >"$h/plugin.json" && mv "$h/plugin.json" "$h/.claude-plugin/plugin.json"
  (cd "$h" && "${g[@]}" commit -q -am v2)
  out=$("$h/scripts/update-app.sh" "$p") || { echo "FAIL: 업데이트가 실패했습니다." >&2; exit 1; }
  grep -q '프로젝트 고유 줄' "$p/$plan" && grep -q '하네스 새 줄' "$p/$plan" ||
    { echo "FAIL: 업데이트 뒤 프로젝트 줄 또는 하네스 줄이 없습니다." >&2; exit 1; }
  grep -q '하네스 문서 새 줄' "$p/$owned" && ! grep -q '프로젝트가 하네스 문서에 쓴 줄' "$p/$owned" &&
    (cd "$p/docs/harness" && shasum -a 256 -c --quiet CHECKSUMS) && grep -q "^  $owned\$" <<<"$out" ||
    { echo "FAIL: docs/harness 가 새 생성본으로 바뀌지 않았거나 프로젝트 수정이 옮길 대상으로 나오지 않았습니다:" >&2; echo "$out" >&2; exit 1; }
  grep -qx 'version=99.0.0' "$p/.harness-version" && grep -qx 'platform=macos' "$p/.harness-version" ||
    { echo "FAIL: .harness-version 이 새 버전·입력으로 바뀌지 않았습니다." >&2; exit 1; }
  [[ -z $(git -C "$p" diff --name-only --diff-filter=U) ]] || { echo "FAIL: 업데이트에 충돌이 남았습니다." >&2; exit 1; }

  # 충돌: 프로젝트와 하네스(v3)가 같은 줄을 다르게 고치면 성공으로 끝나되 그 파일이 충돌로 남고 목록에 나와야 한다.
  (cd "$p" && git add -A && "${g[@]}" commit -q -m harness-update)
  perl -pi -e 's/^하네스 새 줄$/프로젝트가 고친 줄/' "$p/$plan"
  (cd "$p" && "${g[@]}" commit -q -am project-edit)
  perl -pi -e 's/^하네스 새 줄$/하네스가 다시 고친 줄/' "$h/template/$plan"
  jq '.version = "99.0.1"' "$h/.claude-plugin/plugin.json" >"$h/plugin.json" && mv "$h/plugin.json" "$h/.claude-plugin/plugin.json"
  (cd "$h" && "${g[@]}" commit -q -am v3)
  out=$("$h/scripts/update-app.sh" "$p") || { echo "FAIL: 충돌이 있는 업데이트가 실패 코드로 끝났습니다." >&2; exit 1; }
  grep -q "^  $plan\$" <<<"$out" && [[ $(git -C "$p" diff --name-only --diff-filter=U) == "$plan" ]] ||
    { echo "FAIL: 충돌 파일이 목록에 없거나 충돌로 남지 않았습니다:" >&2; echo "$out" >&2; exit 1; }
  grep -qx 'version=99.0.1' "$p/.harness-version" || { echo "FAIL: 충돌이 있을 때 .harness-version 이 갱신되지 않았습니다." >&2; exit 1; }

  # 옛 한 줄 형식(버전만): 태그 ios-harness--v0.5.0 의 new-app.sh 로 만든 프로젝트를 이 하네스로 올린다.
  # 태그가 이 레포에 없으면(CI 의 얕은 checkout) update-app.sh 가 공개 레포에서 받는다.
  # 옛 new-app.sh 는 git 레포 안에 놓이면 그 레포의 커밋을 적으므로, 사본은 레포 밖 임시 디렉터리에 둔다.
  local old lp="$work/LegacyUpdated" tag=ios-harness--v0.5.0
  old=$(mktemp -d "${TMPDIR:-/tmp}/harness-0.5.0.XXXXXX")
  if git -C "$root" cat-file -e "$tag^{commit}" 2>/dev/null; then
    git -C "$root" archive "$tag" | tar -x -C "$old"
  else
    git clone -q --depth 1 --branch "$tag" "$(jq -r .repository "$root/.claude-plugin/plugin.json")" "$old" && rm -rf "$old/.git"
  fi
  "$old/scripts/new-app.sh" --dest "$lp" --name LegacyApp --bundle-id com.example.legacy >/dev/null
  [[ $(cat "$lp/.harness-version") == 0.5.0 ]] || { echo "FAIL: 옛 형식 .harness-version 을 만들지 못했습니다." >&2; exit 1; }
  (cd "$lp" && git init -q -b main && git add -A && "${g[@]}" commit -q -m init)
  "$root/scripts/update-app.sh" "$lp" --name LegacyApp --bundle-id com.example.legacy --os-version 26.0
  grep -qx "version=$(jq -r .version "$root/.claude-plugin/plugin.json")" "$lp/.harness-version" ||
    { echo "FAIL: 옛 형식 프로젝트의 .harness-version 이 새 형식으로 바뀌지 않았습니다." >&2; exit 1; }
  [[ -z $(git -C "$lp" diff --name-only --diff-filter=U) ]] || { echo "FAIL: 옛 형식 업데이트에 충돌이 남았습니다." >&2; exit 1; }
  rm -rf "$old"
}
update_check

# 하네스 문서 보호: 편집 훅이 docs/harness 는 막고(exit 2) 프로젝트 문서는 통과(exit 0)시키는지,
# make check-harness-docs 가 파일 추가·내용 수정에 실패하는지 생성본에서 본다. 확인 뒤 생성본을 되돌린다.
harness_docs_check() {
  local p=$1 rc
  hook() {
    rc=0
    printf '{"tool_input":{"file_path":"%s"}}' "$p/$1" | CLAUDE_PROJECT_DIR="$p" "$p/.claude/hooks/protect-harness-docs.sh" 2>/dev/null || rc=$?
    [[ $rc == "$2" ]] || { echo "FAIL: 편집 훅이 $1 에 exit $rc (기대 $2)" >&2; exit 1; }
  }
  hook docs/harness/CONVENTIONS.md 2
  hook docs/PRODUCT.md 0
  (cd "$p" && make -s check-harness-docs) || { echo "FAIL: 손대지 않은 docs/harness 가 검사에 실패했습니다." >&2; exit 1; }
  touch "$p/docs/harness/.DS_Store" # Finder 가 만드는 파일은 git 이 무시하므로 검사도 보지 않아야 한다
  (cd "$p" && make -s check-harness-docs) || { echo "FAIL: docs/harness 의 .DS_Store 를 더한 파일로 셌습니다." >&2; exit 1; }
  rm "$p/docs/harness/.DS_Store"
  echo x >"$p/docs/harness/ADDED.md"
  ! (cd "$p" && make -s check-harness-docs >/dev/null 2>&1) || { echo "FAIL: docs/harness 에 더한 파일을 검사가 잡지 못했습니다." >&2; exit 1; }
  rm "$p/docs/harness/ADDED.md"
  cp "$p/docs/harness/WORKFLOW.md" "$work/WORKFLOW.md.orig"
  echo x >>"$p/docs/harness/WORKFLOW.md"
  ! (cd "$p" && make -s check-harness-docs >/dev/null 2>&1) || { echo "FAIL: docs/harness 내용 수정을 검사가 잡지 못했습니다." >&2; exit 1; }
  mv "$work/WORKFLOW.md.orig" "$p/docs/harness/WORKFLOW.md"
}

"$root/scripts/new-app.sh" --dest "$work/Sample" --name SampleApp --display-name "샘플 앱" \
  --bundle-id com.example.sampleapp --os-version 26.0
grep -q 'no_network' "$work/Sample/.swiftlint.yml" || { echo "FAIL: 기본 변형에 no_network 규칙이 없습니다." >&2; exit 1; }
check "$work/Sample"
harness_docs_check "$work/Sample"

"$root/scripts/new-app.sh" --dest "$work/MacSample" --name MacSampleApp --bundle-id com.example.macsample \
  --platform macos --allow-network
if grep -q 'no_network' "$work/MacSample/.swiftlint.yml"; then
  echo "FAIL: --allow-network 인데 no_network 규칙이 남았습니다." >&2
  exit 1
fi
if grep -rqI --exclude-dir=.git -E 'iPhone|UILaunchScreen|platform=iOS' "$work/MacSample"; then
  echo "FAIL: macOS 변형에 iOS 블록이 남았습니다." >&2
  exit 1
fi
expect_signing "$work/MacSample" CODE_SIGNING_ALLOWED=NO
enable_ui_tests "$work/MacSample"
expect_signing "$work/MacSample" "$adhoc"
check "$work/MacSample"

# 생성만 하는 조합. <디렉터리> <no_network 규칙이 있어야 하면 1> <new-app.sh 인자…>
generate_only() {
  local dir=$1 want=$2 has=0
  shift 2
  "$root/scripts/new-app.sh" --dest "$work/$dir" "$@"
  grep -q 'no_network' "$work/$dir/.swiftlint.yml" && has=1
  ((has == want)) || { echo "FAIL: $dir 의 no_network 규칙 유무가 기대($want)와 다릅니다." >&2; exit 1; }
}
generate_only NetworkedIOS 0 --name NetworkedApp --bundle-id com.example.networked --allow-network
generate_only OfflineMac 1 --name OfflineMacApp --bundle-id com.example.offlinemac --platform macos
expect_signing "$work/OfflineMac" CODE_SIGNING_ALLOWED=NO
echo "PASS: 템플릿 생성 · lint · 빌드 · 테스트 (iOS, macOS+UI 테스트) + 생성 확인 (iOS 네트워크 허용, macOS 네트워크 금지)"
