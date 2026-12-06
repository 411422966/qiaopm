#!/usr/bin/env pwsh
<#
.SYNOPSIS
    I214 第 3 期 CI 守门 · 脚本 1：扫描「没有 WHERE 条件的 DELETE FROM」语句。

.DESCRIPTION
    扫描范围：
      - backend/src/main/**            （含 java + resources/mapper/*.xml）
      - backend/src/test/**
    排除目录（迁移/种子脚本，允许无 WHERE 的清理语句）：
      - backend/src/main/resources/db/test-init/
      - backend/src/main/resources/db/sql/
      - backend/src/main/resources/db/migration/
      - backend/src/main/resources/db/migration-baseline/

    判定逻辑：
      1. 命中 `DELETE FROM <表>` 后，从该位置截取到最近的 `;`（最多 800 字符）为该语句的文本片段；
         —— 跨行字符串拼接（Java "..." + "..."）不会因此被截断，能正确识别拼接在后面的 WHERE。
      2. 该片段内若无 WHERE 关键字 → 判定为「无 WHERE 的 DELETE」。
      3. 片段起点按换行数换算成行号。

    输出格式（每行一条）：<文件:行号> <语句片段>
    退出码：命中 → 1；未命中 → 0。

.NOTES
    PowerShell 7 语法（pwsh）。
    用途：CI PR 必跑守门；防止新增无 WHERE 的全表 DELETE 误伤业务数据。
    失败处理：CI job 直接红；本地可单独执行定位。
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = "",
    [string[]]$IncludeExt = @('.java', '.xml', '.yml', '.yaml', '.sql', '.properties'),
    [int]$MaxSnippet = 160
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---------- 路径解析 ----------
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $ProjectRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
}
$ProjectRoot = (Resolve-Path $ProjectRoot).Path

function Get-RelPath([string]$full) {
    return $full.Replace($ProjectRoot, '').TrimStart('/', '\')
}

# 排除的相对路径片段
$ExcludedFragments = @(
    'resources/db/test-init',
    'resources/db/sql',
    'resources/db/migration',
    'resources/db/migration-baseline'
)

function Test-Excluded([string]$relPath) {
    $norm = $relPath.Replace('\', '/')
    foreach ($frag in $ExcludedFragments) {
        if ($norm -like "*$frag*") { return $true }
    }
    return $false
}

# ---------- 收集文件 ----------
$scanRoots = @(
    (Join-Path $ProjectRoot 'backend/src/main'),
    (Join-Path $ProjectRoot 'backend/src/test')
)

$files = New-Object System.Collections.Generic.List[string]
foreach ($root in $scanRoots) {
    if (-not (Test-Path $root)) { continue }
    foreach ($f in Get-ChildItem -Path $root -Recurse -File) {
        if ($IncludeExt -notcontains $f.Extension) { continue }
        $rel = Get-RelPath $f.FullName
        if (Test-Excluded $rel) { continue }
        $files.Add($f.FullName)
    }
}

# ---------- 扫描 ----------
$deleteRe = [regex]::new('(?i)\bDELETE\s+FROM\s+(?<table>[`"\w\.]+)')
$whereRe  = [regex]::new('(?i)\bWHERE\b')

$hits = New-Object System.Collections.Generic.List[string]
$totalScanned = 0

foreach ($path in $files) {
    $content = Get-Content -LiteralPath $path -Raw -ErrorAction SilentlyContinue
    if ([string]::IsNullOrEmpty($content)) { continue }
    $totalScanned++

    foreach ($m in $deleteRe.Matches($content)) {
        # 截取到最近的 ';'（最多 800 字符）
        $tailLen = [Math]::Min(800, $content.Length - $m.Index)
        $tail = $content.Substring($m.Index, $tailLen)
        $semi = $tail.IndexOf(';')
        $stmt = if ($semi -ge 0) { $tail.Substring(0, $semi) } else { $tail }

        if ($whereRe.IsMatch($stmt)) { continue }   # 有 WHERE → 合规

        # 行号
        $lineNo = ($content.Substring(0, $m.Index) -split "`n").Count

        # 片段：压成单行
        $snippet = ($stmt -replace '\s+', ' ').Trim()
        if ($snippet.Length -gt $MaxSnippet) {
            $snippet = $snippet.Substring(0, $MaxSnippet) + '...'
        }

        $hits.Add((Get-RelPath $path) + ":" + $lineNo + " " + $snippet)
    }
}

# ---------- 输出 ----------
if ($hits.Count -gt 0) {
    Write-Host "[FAIL] check-no-where-delete: $($hits.Count) 处无 WHERE 的 DELETE FROM" -ForegroundColor Red
    Write-Host "扫描文件数: $totalScanned" -ForegroundColor DarkGray
    foreach ($h in $hits) { Write-Host $h }
    exit 1
}

Write-Host "[OK] check-no-where-delete: 未发现无 WHERE 的 DELETE FROM（扫描 $totalScanned 个文件）" -ForegroundColor Green
exit 0
