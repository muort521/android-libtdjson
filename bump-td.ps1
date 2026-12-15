#Requires -Version 7.0
<#
.SYNOPSIS
    升级 android-libtdjson 使用的 TDLib 版本，并推送标签触发 GitHub Actions 构建。

.DESCRIPTION
    一条命令完成五件事：
      1. 解析目标版本对应的 TDLib 提交（优先用官方 tag，没有 tag 就用
         "Update version to X.Y.Z." 那条提交）；
      2. 校验该提交的 CMakeLists.txt 里 project(TDLib VERSION ...) 与目标版本一致；
      3. 改写 prepare.sh 的 git checkout 和 app/build.gradle 的 getVersionName；
      4. 提交并打 vX.Y.Z 标签；
      5. 推送分支和标签，触发 Actions（标签推送才会触发，见 .github/workflows/main.yml）。

.PARAMETER Version
    目标版本，带不带 v 都行：1.8.73 / v1.8.73 / V1.8.73。

.PARAMETER NoPush
    只提交并打本地标签，不推送。

.PARAMETER DryRun
    只解析和预览要改的内容，不写文件、不提交。

.EXAMPLE
    .\bump-td.ps1 v1.8.73

.EXAMPLE
    .\bump-td.ps1 1.8.73 -DryRun

.NOTES
    搜索接口未认证时有速率限制；可设置环境变量 GITHUB_TOKEN 提高额度。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Version,

    [switch]$NoPush,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# ---------- 基础检查 ----------

$repo = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($repo)) { $repo = (Get-Location).Path }

if (-not (Test-Path -LiteralPath (Join-Path $repo '.git'))) {
    throw "当前目录不是 Git 仓库：$repo"
}

$ver = $Version.Trim() -replace '^[vV]', ''
if ($ver -notmatch '^\d+\.\d+(\.\d+)?$') {
    throw "版本号格式不对：$Version。示例：1.8.73 或 v1.8.73"
}
$tag = "v$ver"

Write-Host "目标版本：$tag" -ForegroundColor Cyan

# ---------- 标签是否已存在 ----------

$localTag = @(git -C $repo tag --list $tag) | Where-Object { $_ }
if ($localTag) {
    throw "本地已存在标签 $tag。要重新发布请先执行：git tag -d $tag  然后删除远程标签"
}

$remoteTag = @(git -C $repo ls-remote --tags origin "refs/tags/$tag" 2>$null)
if ($remoteTag.Count -gt 0) {
    throw "远程已存在标签 $tag，不能重复发布。"
}

# ---------- 解析 TDLib 提交 ----------

function Invoke-GitHubApi {
    param([Parameter(Mandatory = $true)][string]$Uri)

    $headers = @{
        'User-Agent' = 'android-libtdjson-bump'
        'Accept'     = 'application/vnd.github+json'
    }
    if ($env:GITHUB_TOKEN) {
        $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)"
    }
    Invoke-RestMethod -Uri $Uri -Headers $headers -TimeoutSec 30
}

function Test-VersionMessage {
    param($Message, [string]$Expected)

    if (-not $Message) { return $false }
    $first = ($Message -split "`n")[0].Trim()
    return $first -match "^Update version to $([regex]::Escape($Expected))\.?$"
}

$sha = $null
$checkout = $null
$resolvedBy = $null

# 1) 官方 tag 优先
$tagLines = @(git -C $repo ls-remote --tags https://github.com/tdlib/td.git "refs/tags/$tag" 2>$null)
if ($tagLines.Count -gt 0) {
    $peeled = $tagLines | Where-Object { $_ -match '\^\{\}$' } | Select-Object -First 1
    $plain = $tagLines | Where-Object { $_ -notmatch '\^\{\}$' } | Select-Object -First 1
    $line = if ($peeled) { $peeled } else { $plain }
    $sha = ($line -split "`t")[0]
    $checkout = "tags/$tag"
    $resolvedBy = "官方 tag"
}

# 2) 没有 tag：找 "Update version to X.Y.Z." 提交
if (-not $sha) {
    $found = $null

    try {
        $commits = Invoke-GitHubApi "https://api.github.com/repos/tdlib/td/commits?path=CMakeLists.txt&per_page=100"
        foreach ($c in $commits) {
            if (Test-VersionMessage -Message $c.commit.message -Expected $ver) { $found = $c; break }
        }
    } catch {
        Write-Verbose "按文件列提交失败：$($_.Exception.Message)"
    }

    if (-not $found) {
        try {
            $search = Invoke-GitHubApi "https://api.github.com/search/commits?q=repo:tdlib/td+%22Update+version+to+$ver%22&per_page=10"
            foreach ($c in $search.items) {
                if (Test-VersionMessage -Message $c.commit.message -Expected $ver) { $found = $c; break }
            }
        } catch {
            Write-Verbose "搜索提交失败：$($_.Exception.Message)"
        }
    }

    if (-not $found) {
        throw "在 tdlib/td 既找不到标签 $tag，也找不到 'Update version to $ver.' 提交。请确认该版本是否已发布。"
    }

    $sha = $found.sha
    $checkout = $sha
    $resolvedBy = "版本提交"
}

Write-Host ("解析到提交：{0}（{1}）" -f $sha, $resolvedBy) -ForegroundColor Cyan

# ---------- 校验该提交的版本号 ----------

$rawUrl = "https://raw.githubusercontent.com/tdlib/td/$sha/CMakeLists.txt"
try {
    $cmake = (Invoke-WebRequest -Uri $rawUrl -UseBasicParsing -TimeoutSec 30).Content
} catch {
    throw "无法读取 $rawUrl：$($_.Exception.Message)"
}

if ($cmake -notmatch "project\(TDLib VERSION\s+$([regex]::Escape($ver))") {
    $actual = if ($cmake -match 'project\(TDLib VERSION\s+([0-9.]+)') { $matches[1] } else { '未知' }
    throw "提交 $sha 的 CMakeLists.txt 版本是 $actual，不是 $ver，已停止。"
}

Write-Host "CMakeLists 版本校验通过：$ver" -ForegroundColor Green

# ---------- 计算改动 ----------

$prepPath = Join-Path $repo 'prepare.sh'
$gradlePath = Join-Path $repo 'app/build.gradle'

foreach ($p in @($prepPath, $gradlePath)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少文件：$p" }
}

$prepText = Get-Content -LiteralPath $prepPath -Raw
$prepPattern = '(?m)^([ \t]*)git checkout [^\r\n]*'
$prepMatches = [regex]::Matches($prepText, $prepPattern)
if ($prepMatches.Count -ne 1) {
    throw "prepare.sh 里匹配到 $($prepMatches.Count) 处 'git checkout'，预期 1 处，已停止。"
}
$newPrep = [regex]::Replace($prepText, $prepPattern, {
        param($m)
        $m.Groups[1].Value + 'git checkout ' + $checkout
    })

$gradleText = Get-Content -LiteralPath $gradlePath -Raw
$gradlePattern = '(?s)(def getVersionName = \{ ->\s*return ")[^"]+(")'
$gradleMatches = [regex]::Matches($gradleText, $gradlePattern)
if ($gradleMatches.Count -ne 1) {
    throw "app/build.gradle 里匹配到 $($gradleMatches.Count) 处 getVersionName，预期 1 处，已停止。"
}
$newGradle = [regex]::Replace($gradleText, $gradlePattern, {
        param($m)
        $m.Groups[1].Value + $ver + $m.Groups[2].Value
    })

$prepChanged = $newPrep -ne $prepText
$gradleChanged = $newGradle -ne $gradleText

Write-Host ""
Write-Host "prepare.sh      → git checkout $checkout"
Write-Host "app/build.gradle → $ver"
Write-Host ""

if ($DryRun) {
    Write-Host "DryRun：未写入任何文件。" -ForegroundColor Yellow
    return
}

if (-not $prepChanged -and -not $gradleChanged) {
    Write-Host "两个文件都已经是 $tag，无需改动。" -ForegroundColor Yellow
    return
}

# ---------- 工作区检查 ----------

$dirty = @(git -C $repo status --porcelain --untracked-files=no)
$unexpected = $dirty | Where-Object {
    $_ -notmatch '\sprepare\.sh$' -and $_ -notmatch '\sapp/build\.gradle$'
}
if ($unexpected) {
    Write-Host "工作区还有其它未提交改动，请先处理：" -ForegroundColor Red
    $unexpected | ForEach-Object { Write-Host "  $_" }
    throw "工作区不干净，已停止。"
}

# ---------- 写入并提交 ----------

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($prepPath, $newPrep, $utf8)
[System.IO.File]::WriteAllText($gradlePath, $newGradle, $utf8)

git -C $repo add prepare.sh app/build.gradle
if ($LASTEXITCODE -ne 0) { throw "git add 失败" }

git -C $repo commit -m "build: bump tdlib to $tag" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git commit 失败（可能没有实际改动）" }

git -C $repo tag $tag | Out-Null
if ($LASTEXITCODE -ne 0) { throw "git tag 失败" }

$commit = (git -C $repo rev-parse --short HEAD).Trim()

Write-Host ""
Write-Host "已提交 $commit 并创建标签 $tag" -ForegroundColor Green

# ---------- 推送 ----------

if ($NoPush) {
    Write-Host "已指定 -NoPush，未推送。手动执行：git push origin main; git push origin $tag" -ForegroundColor Yellow
    return
}

$branch = (git -C $repo rev-parse --abbrev-ref HEAD).Trim()
git -C $repo push origin $branch
if ($LASTEXITCODE -ne 0) { throw "推送分支失败" }

git -C $repo push origin $tag
if ($LASTEXITCODE -ne 0) { throw "推送标签失败" }

# ---------- 输出 ----------

$slug = $null
$remote = git -C $repo remote get-url origin
if ($remote -match 'github\.com[:/](?<slug>[^/\s]+/[^/\s]+?)(\.git)?$') { $slug = $matches['slug'] }

Write-Host ""
Write-Host "✅ TDLib 已升级到 $tag" -ForegroundColor Green
Write-Host "   构建地址：https://github.com/$slug/actions"
Write-Host "   产物：Release $tag 下的 libs.tar.gz / jniLibs.tar.gz（只含 arm64-v8a）"