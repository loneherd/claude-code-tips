# Claude Code custom status line (PowerShell)
# Shows: model | directory | context window | 5-hour usage | 7-day usage | spend limit
# Color-coded bars: green < 50%, yellow 50-74%, red 75-89%, bright red 90%+ (empty cells gray)
#
# Install:
#   1. Copy this file to ~/.claude/statusline.ps1
#   2. Add to ~/.claude/settings.json:
#      "statusLine": {
#        "type": "command",
#        "command": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:/Users/YourName/.claude/statusline.ps1\""
#      }

$ErrorActionPreference = 'SilentlyContinue'
$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $d = $raw | ConvertFrom-Json } catch { exit 0 }
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$e = [char]27
function Paint([string]$code, [string]$text) { "$e[${code}m$text$e[0m" }

function UsageColor([double]$p) {
  if ($p -ge 90) { '1;31' }
  elseif ($p -ge 75) { '31' }
  elseif ($p -ge 50) { '33' }
  else { '32' }
}

# Bar: filled part in the usage color, empty cells dim gray, so the level is visible at any
# percentage. Any usage above 0 shows at least a sliver.
function Bar([double]$p) {
  # 5 cells wide, 1/8-cell resolution: full blocks, then one partial block (left eighths).
  $eighths = [math]::Min(40, [math]::Max(0, [math]::Round($p * 40 / 100)))
  if ($p -gt 0 -and $eighths -eq 0) { $eighths = 1 }
  $full = [math]::Floor($eighths / 8); $rem = $eighths % 8
  $fill = [string][char]0x2588 * $full
  if ($rem) { $fill += [string][char](0x2590 - $rem) }   # U+258F (1/8) .. U+2589 (7/8)
  $empty = 5 - $full - [int][bool]$rem
  (Paint (UsageColor $p) $fill) + (Paint '90' ([string][char]0x2591 * $empty))
}

function ResetLabel([double]$epoch) {
  $t   = [DateTimeOffset]::FromUnixTimeSeconds([long]$epoch).ToLocalTime().DateTime
  $now = Get-Date
  if ($t -le $now) { return 'now' }
  $clock = $t.ToString('h:mmtt').ToLower() -replace 'm$', ''
  if ($t.Date -eq $now.Date) { return $clock }
  if ($t.Date -eq $now.Date.AddDays(1)) { return "tmrw $clock" }
  return "$($t.ToString('ddd')) $clock"
}

function Window([string]$label, $w) {
  if ($null -eq $w) { return $null }
  $p = [double]$w.used_percentage
  $c = UsageColor $p
  $txt = (Paint $c $label) + ' ' + (Bar $p) + ' ' + (Paint $c "$([math]::Round($p))%")
  if ($w.resets_at) { $txt += ' ' + (Paint '90' ([string][char]0x21BB + (ResetLabel $w.resets_at))) }
  $txt
}

$parts = @()

if ($d.model.display_name) { $parts += Paint '36' $d.model.display_name }

if ($d.workspace.current_dir) {
  $dir = Split-Path -Leaf $d.workspace.current_dir
  if ($dir) { $parts += Paint '34' $dir }
}

function Tokens([double]$n) {
  if ($n -ge 1000000) { return "$([math]::Round($n / 1000000, 1))M" -replace '\.0M$', 'M' }
  if ($n -ge 1000)    { return "$([math]::Round($n / 1000))k" }
  return "$([math]::Round($n))"
}

function Parse-Size($v) {
  if ($null -eq $v -or "$v" -eq '' -or "$v" -eq 'auto') { return $null }
  if ("$v" -match '^\s*([\d.]+)\s*([kKmM]?)\s*$') {
    $n = [double]$Matches[1]
    switch ($Matches[2].ToLower()) { 'k' { $n *= 1000 } 'm' { $n *= 1000000 } }
    return $n
  }
  return $null
}

# Context: measured against the AUTO-COMPACT window (where compaction happens), not the
# model's full window. Claude Code's used_percentage already uses that window (v2.1.336+),
# but the payload does not state the window size, so it is resolved here:
#   1. CLAUDE_CODE_AUTO_COMPACT_WINDOW env var (highest precedence in Claude Code)
#   2. autoCompactWindow in project local / project / user settings
#   3. derived from total_input_tokens / used_percentage, snapped to a standard size
#   4. before the first response: 400k on native 1M models (Claude Code's "auto"), else the window
$cw = $d.context_window
if ($cw -and $cw.context_window_size) {
  $full = [double]$cw.context_window_size
  $used = [double]$cw.total_input_tokens
  if (-not $used -and $cw.current_usage) {
    $u = $cw.current_usage
    $used = [double]$u.input_tokens + [double]$u.cache_creation_input_tokens + [double]$u.cache_read_input_tokens
  }

  $limit = Parse-Size $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW
  if (-not $limit) {
    $dir = $d.workspace.project_dir; if (-not $dir) { $dir = $d.cwd }
    foreach ($f in @("$dir/.claude/settings.local.json", "$dir/.claude/settings.json", "$HOME/.claude/settings.json")) {
      if (Test-Path -LiteralPath $f) {
        $v = Parse-Size ((Get-Content -Raw -LiteralPath $f | ConvertFrom-Json).autoCompactWindow)
        if ($v) { $limit = $v; break }
      }
    }
  }
  $pct = $cw.used_percentage
  if (-not $limit -and $pct -gt 0 -and $used -gt 0) {
    $est = $used * 100 / [double]$pct
    $limit = [math]::Round($est / 10000) * 10000
    foreach ($s in 200000, 400000, 500000, 1000000) { if ([math]::Abs($est - $s) / $s -le 0.06) { $limit = $s; break } }
  }
  if (-not $limit) { $limit = if ($full -ge 1000000) { 400000 } else { $full } }
  if ($limit -gt $full) { $limit = $full }

  $p = if ($pct -ne $null -and -not $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW) { [double]$pct } else { 100 * $used / $limit }
  $c = UsageColor $p
  $parts += (Paint $c 'ctx') + ' ' + (Bar $p) + ' ' + (Paint $c "$(Tokens $used)/$(Tokens $limit) $([math]::Round($p))%")
}

$rl = $d.rate_limits
if ($rl) {
  $s = Window '5h' $rl.five_hour;     if ($s) { $parts += $s }
  $w = Window '7d' $rl.seven_day;     if ($w) { $parts += $w }
  $l = Window '$'  $rl.spend_limit;   if ($l) { $parts += $l }
}
if (-not $rl -or (-not $rl.five_hour -and -not $rl.seven_day -and -not $rl.spend_limit)) {
  $parts += Paint '90' 'usage n/a'
}

[Console]::Out.Write(($parts -join (Paint '90' ' | ')))
