#!/usr/bin/env pwsh
<#
.SYNOPSIS
    I214 第 3 期 CI 守门 · 脚本 2：检查测试库 datasource 是否误指向业务库。

.DESCRIPTION
    读取 backend/src/test/resources/application.yml，抽取 spring.datasource.url。

    判定为「指向业务库」的条件（同时满足）：
      - url 中出现 `3307/meiyetec` 或 `localhost:3307`
      - 且 url 中不出现 `meiyetec_test`

    （业务库 = meiyetec@3307；测试库 = meiyetec_test@3309）

    退出码：指向业务库 → 1（CI 红）；否则 → 0。

.NOTES
    PowerShell 7 语法（pwsh）。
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

Write-Host "[OK] check-test-datasource: 未指向业务库" -ForegroundColor Green
Write-Host "  url : $datasourceUrl" -ForegroundColor DarkGray
exit 0
