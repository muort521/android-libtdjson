#!/bin/bash -e
#
# 在 GitHub Actions 的 prepare job 里运行（也可本地跑：需要 bash、git、curl、jq）。
#
# 做的事：
#   1. 解析 TDLib 目标提交：优先官方 tag vX.Y.Z；没有 tag 时在 master 上找
#      "Update version to X.Y.Z." 那条提交
#   2. 回读该提交的 CMakeLists.txt 校验版本号，避免改错
#   3. 改仓库里两处版本：prepare.sh 的 git checkout、app/build.gradle 的 getVersionName
#   4. 提交并推送 main，然后打标签 vX.Y.Z（推送不会触发新的构建）
#   5. 输出 sha / tag / version / bumped 给工作流的后续 job
#
# 标签已存在时：跳过 1–4，直接复用该标签的提交并输出 sha（用于重跑失败的构建）。
#
# 用法：
#   INPUT_TAG=v1.8.73 GH_TOKEN=xxx ./scripts/bump-td.sh
#   DRY_RUN=1 INPUT_TAG=v1.8.73 ./scripts/bump-td.sh   # 只改文件不提交，用于本地验证

set -o pipefail

: "${INPUT_TAG:?需要 INPUT_TAG，例如 v1.8.73}"

TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
API_TD="https://api.github.com/repos/tdlib/td"
DRY_RUN="${DRY_RUN:-0}"

# 在 Actions 里写 GITHUB_OUTPUT；本地直跑时打到终端
emit() {
	if [ -n "${GITHUB_OUTPUT:-}" ]; then
		echo "$1" >>"$GITHUB_OUTPUT"
	else
		echo "[out] $1"
	fi
}

VERSION="${INPUT_TAG#v}"
VERSION="${VERSION#V}"
TAG="v$VERSION"

if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
	echo "::error::版本号不合法：$INPUT_TAG（期望形如 v1.8.73）"
	exit 1
fi

emit "version=$VERSION"
emit "tag=$TAG"

# ---------------------------------------------------------------- 1. 标签是否已存在
# 已存在也照样重建：用当前仓库代码 + 同一 TDLib 版本重新构建，标签随后强制指到新的提交。
# 这样重跑老标签时也能带上新的流水线改动（比如新增的 ABI）。
git fetch --tags --quiet origin 2>/dev/null || true
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
	echo "$TAG 已存在，将用当前代码重建并把标签移到新提交"
fi

# ---------------------------------------------------------------- 2. 解析 TDLib 提交
SOURCE_KIND="tag"
TD_SHA="$(git ls-remote --tags https://github.com/tdlib/td.git "refs/tags/v$VERSION" | awk 'NR==1{print $1}')"
SOURCE="tag v$VERSION"

if [ -z "$TD_SHA" ]; then
	echo "tdlib/td 上没有 v$VERSION 标签，改在 master 上找版本提交"
	SOURCE_KIND="commit"
	TD_SHA="$(curl -fsS \
		-H "Authorization: Bearer ${TOKEN}" \
		-H "Accept: application/vnd.github+json" \
		"$API_TD/commits?path=CMakeLists.txt&per_page=100" |
		jq -r --arg msg "Update version to $VERSION." \
			'first(.[] | select(.commit.message | startswith($msg)) | .sha) // empty')"
	SOURCE="master 上的版本提交"
fi

if [ -z "$TD_SHA" ] || [ "$TD_SHA" = "null" ]; then
	echo "::error::找不到 TDLib $VERSION：既没有 v$VERSION 标签，也没有对应的版本提交"
	exit 1
fi

# ---------------------------------------------------------------- 3. 校验版本
# 目标提交的 CMakeLists.txt 里必须是 project(TDLib VERSION X.Y.Z
fetch_cmakelists() {
	curl -fsSL --max-time 60 "$RAW_URL" && return 0
	if command -v jq >/dev/null 2>&1; then
		curl -fsSL --max-time 60 \
			-H "Authorization: Bearer ${TOKEN}" \
			-H "Accept: application/vnd.github+json" \
			"$API_TD/contents/CMakeLists.txt?ref=$TD_SHA" | jq -r .content | tr -d '\n' | base64 -d
	fi
}
RAW_URL="https://raw.githubusercontent.com/tdlib/td/$TD_SHA/CMakeLists.txt"

if CMAKE_LIST="$(fetch_cmakelists 2>/dev/null)" && [ -n "$CMAKE_LIST" ]; then
	# 注意：不能用 printf|grep -q。开了 pipefail 后 grep -q 提前退出会让 printf
	# 收到 SIGPIPE（Broken pipe），整条管道返回 141，把匹配成功误判成不匹配。
	if [[ "$CMAKE_LIST" != *"project(TDLib VERSION $VERSION"* ]]; then
		echo "::error::$TD_SHA 的 CMakeLists.txt 里不是 $VERSION 版本，已中止"
		echo "实际读取到的开头内容：${CMAKE_LIST:0:300}"
		exit 1
	fi
elif [ "$SOURCE_KIND" = "commit" ]; then
	# 靠版本提交定位时必须校验，拿不到内容就不能瞎猜
	echo "::error::无法读取 $TD_SHA 的 CMakeLists.txt，不能确认是 $VERSION 版本，已中止"
	exit 1
else
	echo "::warning::无法下载 CMakeLists.txt 校验内容，按官方 tag v$VERSION 继续"
fi
echo "TDLib $VERSION -> $TD_SHA（来源：$SOURCE）"

# ---------------------------------------------------------------- 4. 改文件
sed -i -E "s#^([[:space:]]*git checkout )[0-9a-f]{7,40}#\1$TD_SHA#" prepare.sh
if ! grep -q "$TD_SHA" prepare.sh; then
	echo "::error::prepare.sh 里没找到 git checkout 行，改动失败"
	exit 1
fi

# getVersionName 块里的 return "x.y.z"
sed -i -E "/def getVersionName/,/^}/ s#return \"[^\"]*\"#return \"$VERSION\"#" app/build.gradle
if ! grep -q "return \"$VERSION\"" app/build.gradle; then
	echo "::error::app/build.gradle 里没找到 getVersionName 的 return 行，改动失败"
	exit 1
fi

echo "已更新版本文件："
git --no-pager diff --stat

if [ "$DRY_RUN" = "1" ]; then
	echo "DRY_RUN=1，跳过提交与打标签"
	exit 0
fi

# ---------------------------------------------------------------- 5. 提交、推送、打标签
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git add prepare.sh app/build.gradle
BUMPED=false
if git diff --cached --quiet; then
	echo "版本文件没有变化，跳过提交"
else
	git commit -m "build: bump tdlib to $TAG"
	git push origin "HEAD:main"
	BUMPED=true
fi

git tag -f "$TAG"
git push --force origin "refs/tags/$TAG"

SHA="$(git rev-parse HEAD)"
echo "已推送 $TAG -> $SHA"
emit "sha=$SHA"
emit "bumped=$BUMPED"