#!/usr/bin/env pwsh
<#
.SYNOPSIS
    I214 第 3 期 CI 守门 · 脚本 2：检查测试库 datasource 是否误指向业务库。

.DESCRIPTION
    两段检查：

    [1] 配置层：读取 backend/src/test/resources/application.yml，抽取 spring.datasource.url。
        判定为「指向业务库」的条件（同时满足）：
          - url 中出现 `3307/meiyetec` 或 `localhost:3307`
          - 且 url 中不出现 `meiyetec_test`

        （业务库 = meiyetec@3307；测试库 = meiyetec_test@3309）

    [2] 源码层：递归扫描 backend/src/test/java/**/*.java，命中以下任一即失败
          - localhost:3307
          - 3307/meiyetec
          - root123456（业务库超级用户口令）
          - table_schema = 'meiyetec'（应改用 DATABASE()）

    退出码：任一检查失败 → 1（CI 红）；否则 → 0。

.NOTES
    兼容 Windows PowerShell 5.1 与 PowerShell 7。
    用途：CI PR 必跑守门；防止测试连回业务库写数据（I214 核心问题）。
    失败处理：CI job 直接红，本地执行可打印实际 url 定位。
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = "",
    [string]$ConfigFile = ""
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---------- 路径解析 ----------
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $ProjectRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
}
$ProjectRoot = (Resolve-Path $ProjectRoot).Path

if ([string]::IsNullOrWhiteSpace($ConfigFile)) {
    $ConfigFile = Join-Path $ProjectRoot 'backend/src/test/resources/application.yml'
}

if (-not (Test-Path $ConfigFile)) {
    Write-Host "[FAIL] check-test-datasource: 找不到配置文件 $ConfigFile" -ForegroundColor Red
    exit 1
}

# ---------- 抽取 datasource url ----------
$lines = Get-Content -LiteralPath $ConfigFile
$datasourceUrl = $null
$inDatasource = $false
$datasourceIndent = $null

foreach ($line in $lines) {
    if ($line -match '^\s*#') { continue }

    # 进入 spring: → datasource: 块
    if ($line -match '^(?<indent>\s*)datasource\s*:\s*$') {
        $inDatasource = $true
        $datasourceIndent = $Matches['indent']
        continue
    }

    if (-not $inDatasource) { continue }

    # 离开 datasource 块（缩进回退且不是 datasource 子键）
    if ($datasourceIndent -ne $null -and $line -match '^(?<indent>\s*)\S' -and $Matches['indent'].Length -le $datasourceIndent.Length) {
        break
    }

    if ($line -match '^\s*url\s*:\s*(?<val>.*)$') {
        $datasourceUrl = $Matches['val'].Trim()
        break
    }
}

if ([string]::IsNullOrWhiteSpace($datasourceUrl)) {
    Write-Host "[FAIL] check-test-datasource: 未在 $ConfigFile 中解析到 spring.datasource.url" -ForegroundColor Red
    exit 1
}

# ---------- 判定 ----------
$isBusiness = ($datasourceUrl -match '3307/meiyetec') -or ($datasourceUrl -match 'localhost:3307')
$isTest    = $datasourceUrl -match 'meiyetec_test'

if ($isBusiness -and -not $isTest) {
    Write-Host "[FAIL] check-test-datasource: 测试 datasource 指向业务库！" -ForegroundColor Red
    Write-Host "  文件: $ConfigFile"
    Write-Host "  url : $datasourceUrl"
    Write-Host "  期望: meiyetec_test（3309），禁止连接业务库 meiyetec（3307）" -ForegroundColor Red
    exit 1
}

Write-Host "[OK] check-test-datasource: yml 未指向业务库" -ForegroundColor Green
Write-Host "  url : $datasourceUrl" -ForegroundColor DarkGray

# ---------- [2] 源码层扫描：backend/src/test/java/**/*.java ----------
$JavaRoot = Join-Path $ProjectRoot 'backend/src/test/java'

if (-not (Test-Path $JavaRoot)) {
    Write-Host "[FAIL] check-test-datasource: 找不到测试源码目录 $JavaRoot" -ForegroundColor Red
    exit 1
}

# 注意：PowerShell 单引号字符串内的单引号需写成两个单引号
$forbiddenPatterns = @(
    'localhost:3307',
    '3307/meiyetec',
    'root123456',
    'table_schema\s*=\s*[''"]meiyetec[''"]'
)

$javaHits = @()
$javaFiles = Get-ChildItem -Path $JavaRoot -Recurse -Filter *.java -File
foreach ($pattern in $forbiddenPatterns) {
    $found = $javaFiles | Select-String -Pattern $pattern -ErrorAction SilentlyContinue
    if ($null -ne $found) {
        foreach ($m in $found) {
            $lineText = $m.Line.Trim()
            if ($lineText.Length -gt 160) { $lineText = $lineText.Substring(0, 160) + '...' }
            $javaHits += [pscustomobject]@{
                File    = $m.Path
                Line    = $m.LineNumber
                Pattern = $pattern
                Text    = $lineText
            }
        }
    }
}

if ($javaHits.Count -gt 0) {
    Write-Host "[FAIL] check-test-datasource: src/test/java 中存在硬编码业务库地址 / 凭据 / schema 字面量" -ForegroundColor Red
    Write-Host "  期望: 使用 SPRING_DATASOURCE_* 环境变量（兜底 meiyetec_test@3309 / mt），schema 用 DATABASE()" -ForegroundColor Red
    foreach ($h in ($javaHits | Sort-Object File, Line)) {
        Write-Host ("  {0}:{1}: {2}" -f $h.File, $h.Line, $h.Text) -ForegroundColor Red
        Write-Host ("      命中模式: {0}" -f $h.Pattern) -ForegroundColor DarkGray
    }
    Write-Host ("  共 {0} 处命中" -f $javaHits.Count) -ForegroundColor Red
    exit 1
}

Write-Host "[OK] check-test-datasource: src/test/java 无硬编码业务库地址 / 凭据 / schema 字面量" -ForegroundColor Green
exit 0
