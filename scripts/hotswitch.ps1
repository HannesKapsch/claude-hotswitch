<#
  hotswitch.ps1 - switch Claude Desktop (Windows, MSIX) between saved logins.

  Only the sign-in is swapped: Network\Cookies and the login entries in config.json.
  Settings, chats, Claude Code sessions etc. stay shared.

  Usage:
    hotswitch.ps1 list | json                  saved accounts (json: for the mod)
    hotswitch.ps1 save   [name]                save the signed-in account
    hotswitch.ps1 new                          save the signed-in account, then sign out
    hotswitch.ps1 use    <name>                switch to <name>
    hotswitch.ps1 transfer <name> <session-id> switch and take that Code session along
    hotswitch.ps1 label  <name> <text>         set the label shown for an account
    hotswitch.ps1 delete <name>                remove a saved account (not the signed-in one)
  save/new/use/transfer close Claude Desktop, change the files and start it again.

  Which saved account is signed in is told by the account id in config.json
  (lastKnownAccountUuid, not a secret), never by a note of our own - so a sign-in made by
  hand can never be saved under another account's name.

  Keep this file ASCII-only: Windows PowerShell 5 (used for list/json/label/delete) reads it
  in the ANSI code page. The other actions need PowerShell 7 (System.Text.Json).
#>
param(
  [Parameter(Position = 0)][string]$Action = 'list',
  [Parameter(Position = 1)][string]$Name,
  [Parameter(Position = 2, ValueFromRemainingArguments)][string[]]$Rest
)
$ErrorActionPreference = 'Stop'

# Where things are:
#   state (saved logins, log): %USERPROFILE%\.claude-hotswitch, or $env:HOTSWITCH_HOME
#   Claude's data folder:      found below, or $env:HOTSWITCH_DATA
# HOTSWITCH_TEST=<folder>: work on a copy (folder\data, folder\state) and never touch Claude
#
# Why not %LOCALAPPDATA%: the Microsoft Store (MSIX) build of Claude Desktop runs its child
# processes - this plugin's quick reads included - with AppData virtualized, so their writes
# there land in a hidden per-app copy (Packages\Claude_...\LocalCache\Local) that the switch
# itself, started outside the app, never sees. The user profile outside AppData is not
# virtualized, so both sides see the same folder.
$Test     = $env:HOTSWITCH_TEST
$Root     = if ($Test) { Join-Path $Test 'state' } elseif ($env:HOTSWITCH_HOME) { $env:HOTSWITCH_HOME } else { Join-Path $env:USERPROFILE '.claude-hotswitch' }
New-Item -ItemType Directory -Force $Root | Out-Null
# 1.0.x kept its state in %LOCALAPPDATA%\claude-hotswitch: bring saved accounts over once.
# Both places are read (the real one, and the app's hidden copy when this runs inside the app),
# and nothing is overwritten.
if (-not $Test -and -not $env:HOTSWITCH_HOME) {
  $olds = @(
    (Join-Path $env:LOCALAPPDATA 'claude-hotswitch'),
    (Join-Path $env:LOCALAPPDATA 'Packages\Claude_pzs8sxrjxfjjc\LocalCache\Local\claude-hotswitch')
  )
  foreach ($old in $olds) {
    $op = Join-Path $old 'profiles'
    if (-not (Test-Path $op)) { continue }
    foreach ($d in Get-ChildItem $op -Directory -ErrorAction SilentlyContinue) {
      $dst = Join-Path $Root "profiles\$($d.Name)"
      if ((Test-Path (Join-Path $d.FullName 'auth.json')) -and -not (Test-Path $dst)) {
        New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
        Copy-Item $d.FullName $dst -Recurse
      }
    }
    $ob = Join-Path $old 'backup-original'
    if ((Test-Path $ob) -and -not (Test-Path (Join-Path $Root 'backup-original'))) { Copy-Item $ob (Join-Path $Root 'backup-original') -Recurse }
  }
}
$Profiles = Join-Path $Root 'profiles'
$ActiveF  = Join-Path $Root 'active.txt'
$LogF     = Join-Path $Root 'hotswitch.log'
$LockF    = Join-Path $Root 'hotswitch.lock'
$SnapDir  = Join-Path $Root 'pre-switch'
# Claude Desktop keeps its data in one of these, depending on how it was installed
# (Microsoft Store / MSIX with its data folder moved out, MSIX, or the classic installer)
function Find-ClaudeData {
  if ($env:HOTSWITCH_DATA) { return $env:HOTSWITCH_DATA }
  $candidates = @(
    (Join-Path $env:LOCALAPPDATA 'Claude-Data\claude_pzs8sxrjxfjjc'),
    (Join-Path $env:LOCALAPPDATA 'Packages\Claude_pzs8sxrjxfjjc\LocalCache\Roaming\Claude'),
    (Join-Path $env:APPDATA 'Claude')
  )
  foreach ($c in $candidates) { if (Test-Path (Join-Path $c 'config.json')) { return $c } }
  throw 'Claude Desktop not found (no config.json). Set HOTSWITCH_DATA to its data folder.'
}
$Data     = if ($Test) { Join-Path $Test 'data' } else { Find-ClaudeData }
$Config   = Join-Path $Data 'config.json'
$Cookies  = Join-Path $Data 'Network\Cookies'
$AppId    = 'Claude_pzs8sxrjxfjjc!Claude'           # Microsoft Store / MSIX install
$Classic  = Join-Path $env:LOCALAPPDATA 'AnthropicClaude\claude.exe'   # classic installer
# the login. A profile also keeps the account's organization (lastActiveOrgUuid) and a switch puts
# it in place, so the app does not start the new account with the old one's organization - but it
# is never removed: a profile saved before 1.2.0 has none, and the app then sets it itself.
$LoginKeys = @('oauth:tokenCache', 'oauth:tokenCacheV2', 'lastKnownAccountUuid')
$AuthKeys = $LoginKeys + @('lastActiveOrgUuid')
$Utf8     = New-Object Text.UTF8Encoding $false
$Mutating = @('save', 'new', 'use', 'transfer')

function Log($m) {
  $l = "{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m
  Add-Content $LogF $l
  Write-Output $m
}
function Trim-Log {
  # keep the log small: the last 500 lines
  if ((Test-Path $LogF) -and (Get-Item $LogF).Length -gt 200KB) {
    $keep = Get-Content $LogF -Tail 500
    [IO.File]::WriteAllLines($LogF, [string[]]$keep, $Utf8)
  }
}
function Check-Name($n) {
  if (-not $n -or $n -notmatch '^[A-Za-z0-9_.-]{1,32}$' -or $n -like '__*') {
    throw "Invalid name '$n' (letters, digits, _ . - only)"
  }
}
function Write-TextFile($f, $text) {
  # write a temp file next to it, then swap it in: a crash never leaves half a file
  $tmp = "$f.$PID.tmp"   # own name per process: two may write the same file at once
  [IO.File]::WriteAllText($tmp, $text, $Utf8)
  Move-Item -LiteralPath $tmp -Destination $f -Force
}

# ---- who is signed in: the account id in a JSON file (works in PowerShell 5 and 7) ----
function Get-Uuid($file) {
  if (-not (Test-Path $file)) { return '' }
  if ([IO.File]::ReadAllText($file) -match '"lastKnownAccountUuid"\s*:\s*"([0-9a-fA-F-]{36})"') { return $Matches[1].ToLower() }
  ''
}
function Get-SavedAccounts {
  @(if (Test-Path $Profiles) {
      Get-ChildItem $Profiles -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'auth.json') }
    })
}
# the saved account the signed-in login belongs to, '' when it is not saved (or nobody is signed in)
function Current-Profile {
  $uuid = Get-Uuid $Config
  if (-not $uuid) { return '' }
  foreach ($d in Get-SavedAccounts) {
    if ((Get-Uuid (Join-Path $d.FullName 'auth.json')) -eq $uuid) { return $d.Name }
  }
  ''
}
function Get-Label($dir) {
  $lf = Join-Path $dir 'label.txt'
  if (Test-Path $lf) { [IO.File]::ReadAllText($lf).Trim() } else { '' }
}
function Next-Name {
  for ($i = 1; ; $i++) { if (-not (Test-Path (Join-Path $Profiles "account$i"))) { return "account$i" } }
}
# Where to save the signed-in login: its own saved account (same account id), else a new accountN.
# (Never matched by the shown name: two accounts can both be called "Alex - Pro".)
function Name-For-Current {
  $p = Current-Profile
  if ($p) { return $p }
  Next-Name
}

# ---- Claude Desktop ----
function Get-ClaudeProcs {
  if ($Test) { return }
  # the desktop app only - never a Claude Code CLI (also named claude.exe) running in a terminal
  Get-CimInstance Win32_Process -Filter "Name='claude.exe'" |
    Where-Object { $_.ExecutablePath -like '*\WindowsApps\Claude_*\app\Claude.exe' -or $_.ExecutablePath -like '*\AnthropicClaude\app-*\claude.exe' }
}
function Stop-Claude {
  $p = Get-ClaudeProcs
  if (-not $p) { return }
  $p | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {} }
  for ($i = 0; $i -lt 100 -and (Get-ClaudeProcs); $i++) { Start-Sleep -Milliseconds 100 }
  if (Get-ClaudeProcs) { throw 'Claude Desktop could not be closed.' }
  Start-Sleep -Milliseconds 300   # let file handles go
}
# Links the app understands (found in its code):
#   claude://code/new                     a fresh, empty Code session (default after a switch)
#   claude://code/continue?session=last   the most recent Code session
#   claude://resume?session=<cli id>      imports a Code session by id into the signed-in account
# Opening a claude:// link starts the app and hands it the link at once (like its jump list).
$script:OpenLink = @('claude://code/new?source=desktop_action')
function Start-Claude {
  $links = @($script:OpenLink | Where-Object { $_ })
  if ($Test) { Log "(test) would open: $($links -join ' -> ')"; return }
  if ($links.Count -eq 0) {
    if (Test-Path $Classic) { Start-Process $Classic } else { Start-Process "shell:AppsFolder\$AppId" }
    return
  }
  Start-Process $links[0]
  foreach ($link in ($links | Select-Object -Skip 1)) { Start-Sleep -Seconds 3; Start-Process $link }
}

# ---- login files (PowerShell 7: System.Text.Json keeps every other value exactly as written) ----
# the leading comma stops PowerShell from unrolling the JsonObject into key/value pairs on return
function Read-JsonFile($f) { , [System.Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($f)) }
function Write-JsonFile($f, $node) {
  $o = [System.Text.Json.JsonSerializerOptions]::new(); $o.WriteIndented = $true
  Write-TextFile $f $node.ToJsonString($o)
}
function Has-Login {
  if (-not (Test-Path $Config)) { return $false }
  $c = Read-JsonFile $Config
  foreach ($k in 'oauth:tokenCache', 'oauth:tokenCacheV2') { if ($c.ContainsKey($k)) { return $true } }
  $false
}
function Save-Profile($n) {
  Check-Name $n
  $c = Read-JsonFile $Config
  $auth = [System.Text.Json.Nodes.JsonObject]::new()
  foreach ($k in $AuthKeys) { if ($c.ContainsKey($k)) { $auth[$k] = $c[$k].DeepClone() } }
  if (-not $auth.ContainsKey('oauth:tokenCacheV2') -and -not $auth.ContainsKey('oauth:tokenCache')) {
    throw 'No login found in config.json - are you signed in?'
  }
  $dir = Join-Path $Profiles $n
  New-Item -ItemType Directory -Force $dir | Out-Null
  if (Test-Path $Cookies) { Copy-Item $Cookies (Join-Path $dir 'Cookies.tmp') -Force; Move-Item (Join-Path $dir 'Cookies.tmp') (Join-Path $dir 'Cookies') -Force }
  Write-JsonFile (Join-Path $dir 'auth.json') $auth
  # label it with the name Claude showed for this login (written by launch.ps1 while Claude was
  # still open), unless it already has one
  $cur = Join-Path $Root 'current-label.txt'
  if (-not (Get-Label $dir) -and (Test-Path $cur)) {
    $who = [IO.File]::ReadAllText($cur).Trim()
    if ($who) { Write-TextFile (Join-Path $dir 'label.txt') $who }
  }
}
function Clear-Login {
  foreach ($f in @($Cookies, "$Cookies-journal")) { if (Test-Path $f) { Remove-Item $f -Force } }
  $c = Read-JsonFile $Config
  foreach ($k in $LoginKeys) { [void]$c.Remove($k) }   # the organization stays until a profile brings its own
  Write-JsonFile $Config $c
}
function Restore-Profile($n) {
  $dir = Join-Path $Profiles $n
  $auth = Read-JsonFile (Join-Path $dir 'auth.json')   # parse first: a broken file fails before anything changes
  if ($auth -isnot [System.Text.Json.Nodes.JsonObject] -or -not ($auth.ContainsKey('oauth:tokenCacheV2') -or $auth.ContainsKey('oauth:tokenCache'))) {
    throw "The saved login of '$n' is incomplete."
  }
  $ck = Join-Path $dir 'Cookies'
  if ((Test-Path $ck) -and -not (Test-Path $ck -PathType Leaf)) { throw "The saved login of '$n' is damaged (Cookies)." }
  Clear-Login
  if (Test-Path $ck) { Copy-Item $ck $Cookies -Force }
  $c = Read-JsonFile $Config
  foreach ($kv in @($auth)) { $c[$kv.Key] = $kv.Value.DeepClone() }
  Write-JsonFile $Config $c
}

# ---- safety: a copy of the login as it was before this run, put back if anything fails ----
function Take-Snapshot {
  if (Test-Path $SnapDir) { Remove-Item $SnapDir -Recurse -Force }
  New-Item -ItemType Directory -Force $SnapDir | Out-Null
  if (Test-Path $Config) { Copy-Item $Config (Join-Path $SnapDir 'config.json') }
  if (Test-Path $Cookies) { Copy-Item $Cookies (Join-Path $SnapDir 'Cookies') }
  $script:HasSnapshot = $true
}
function Undo-Snapshot {
  if (-not $script:HasSnapshot) { return }
  $sc = Join-Path $SnapDir 'config.json'
  if (Test-Path $sc) { Copy-Item $sc $Config -Force }
  $sk = Join-Path $SnapDir 'Cookies'
  if (Test-Path $sk) { Copy-Item $sk $Cookies -Force }
  elseif (Test-Path $Cookies) { Remove-Item $Cookies -Force }
  Log 'Login restored to how it was before the switch.'
}
# "Transfer this session": the app's own resume link imports a session into the other account as a
# bare CLI transcript, without the session's desktop state (task list, prompt additions, effort,
# star, shell folders ...). So, while Claude is closed, put the session's full local entry into the
# target account first - the resume link then opens it as it is. Fields that belong to an account
# (Remote Control, connectors, the tool snapshot) are not carried: the target's own are kept or
# the app makes them anew.
$AccountBoundFields = @('bridgeSessionIds', 'pinCopyId', 'remoteMcpServersConfig', 'enabledMcpTools', 'toolSurfaceSnapshot', 'remoteControlAutoEligible', 'surfaceNoticeUuid')
function Get-OrgOf($authFile) {
  if (-not (Test-Path $authFile)) { return '' }
  if ([IO.File]::ReadAllText($authFile) -match '"lastActiveOrgUuid"\s*:\s*"([0-9a-fA-F-]{36})"') { return $Matches[1].ToLower() }
  ''
}
function Find-SessionEntries($accountDir, $cliId) {
  @(if (Test-Path $accountDir) {
      Get-ChildItem $accountDir -Recurse -Filter 'local_*.json' -ErrorAction SilentlyContinue | Where-Object {
        $t = [IO.File]::ReadAllText($_.FullName)
        $t -match ('"cliSessionId"\s*:\s*"' + [regex]::Escape($cliId) + '"')
      } | Sort-Object LastWriteTime -Descending
    })
}
function Copy-SessionEntry($cliId, $fromUuid, $toUuid, $toOrg) {
  $sessions = Join-Path $Data 'claude-code-sessions'
  $src = @(Find-SessionEntries (Join-Path $sessions $fromUuid) $cliId) | Select-Object -First 1
  if (-not $src) { Log 'Session entry not found in the current account - the resume link imports it bare.'; return }
  $toDir = Join-Path $sessions $toUuid
  $existing = @(Find-SessionEntries $toDir $cliId)
  # the target's organization folder: where the target account already holds this session (the app
  # put it there itself), else the organization saved with its profile, else its most recently
  # used folder that is not the source's organization
  $org = if ($existing.Count) { $existing[0].Directory.Name } else { $toOrg }
  if (-not $org -and (Test-Path $toDir)) {
    $org = Get-ChildItem $toDir -Directory | Where-Object { $_.Name -ne $src.Directory.Name } |
      Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty Name
  }
  if (-not $org) { Log 'Organization of the target account unknown - the resume link imports the session bare.'; return }

  $node = Read-JsonFile $src.FullName
  foreach ($k in $AccountBoundFields) { [void]$node.Remove($k) }
  if ($existing.Count) {
    # keep what the target account already set for this session
    $old = Read-JsonFile $existing[0].FullName
    foreach ($k in $AccountBoundFields) { if ($old.ContainsKey($k)) { $node[$k] = $old[$k].DeepClone() } }
  }
  $node['isArchived'] = $false
  # A title marked as generated is only a suggestion to Claude Code when Remote Control connects, so
  # the phone showed "Chat on <PC>". The carried title is settled: mark it like one you chose.
  if ("$($node['title'])".Trim()) {
    $node['titleSource'] = 'user'
    $node['titleSetAtMs'] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  }
  $dstDir = Join-Path $toDir $org
  New-Item -ItemType Directory -Force $dstDir | Out-Null
  $dst = Join-Path $dstDir $src.Name
  Write-JsonFile $dst $node
  # bare imports of this session in the target account would show up twice: the full entry replaces
  # them. They are moved aside, not deleted (the login snapshot does not cover session files).
  $aside = Join-Path $Root ("replaced-sessions\" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
  foreach ($e in $existing) {
    if ($e.FullName -ne $dst) {
      New-Item -ItemType Directory -Force $aside | Out-Null
      Move-Item $e.FullName (Join-Path $aside "$($e.Directory.Parent.Name)_$($e.Directory.Name)_$($e.Name)") -Force
    }
  }
  Log "Session entry carried to the target account ($org\$($src.Name))."
  Save-PendingTitle $cliId "$($node['title'])"
}

# Claude Code does not read a conversation's earlier titles when it came from another account, so
# a Remote Control session started there is named "Chat on <PC>" or after the next message. The
# title is noted here and set again through Claude Code's own rename path (the hook's
# sessionTitle) when the session starts in the new account; nothing else of the old account is used.
function Save-PendingTitle($cliId, $title) {
  if (-not $title.Trim()) { return }
  $dir = Join-Path $Root 'titles'
  New-Item -ItemType Directory -Force $dir | Out-Null
  Write-TextFile (Join-Path $dir "$($cliId.ToLower()).txt") $title.Trim()
}

function Backup-Once {
  # one copy of the very first login, kept for good
  $b = Join-Path $Root 'backup-original'
  if (Test-Path $b) { return }
  New-Item -ItemType Directory -Force $b | Out-Null
  if (Test-Path $Config) { Copy-Item $Config $b }
  if (Test-Path $Cookies) { Copy-Item $Cookies $b }
}

# ---- one run at a time (a double click must not start two switches) ----
function Take-Lock {
  try {
    $script:Lock = [IO.File]::Open($LockF, 'OpenOrCreate', 'ReadWrite', 'None')
  } catch {
    Write-Output 'A switch is already running.'
    exit 3
  }
}

$script:HasSnapshot = $false
$act = $Action.ToLower()
if ($act -in $Mutating) { Take-Lock; Trim-Log }
$claudeStopped = $false
try {
  switch ($act) {
    'list' {
      $cur = Current-Profile
      $names = @(Get-SavedAccounts | ForEach-Object Name)
      if (-not $names) { 'No accounts saved yet.'; break }
      foreach ($n in $names) { if ($n -eq $cur) { "* $n (active)" } else { "  $n" } }
      if (-not $cur) { '(the signed-in account is not saved)' }
    }
    'carry' {
      # "Transfer this session" with what only the old account can open: artifacts (private to
      # the account that published them) and files sent with SendUserFile (uploaded under it).
      # The plugin has Claude export them under the old account and re-publish them under the
      # new one; these sub-actions only find them and keep track of the steps.
      #   carry scan   <transcript.jsonl>      -> {"artifacts":[links/slugs],"files":[local paths]}
      #   carry history <session-id> <transcript.jsonl> -> writes the conversation with Claude's
      #                                           readable thinking (no tool output) to history.md, prints its path
      #   carry begin  <session-id> <account>  -> starts an export to <account>, prints the folder
      #   carry status <session-id>            -> {"phase","dir","isTarget",...} or {}
      #   carry seen   <session-id>            -> remembers that Claude answered it under this account
      #   carry set    <session-id> <phase>    -> export | exported | importing | done
      $sub = "$Name".ToLower()
      $carryRoot = Join-Path $Root 'carry'
      function Carry-Dir($sid) {
        if ($sid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw "Invalid session id '$sid'." }
        Join-Path $carryRoot $sid.ToLower()
      }
      function Out-Json($obj) {
        $j = ConvertTo-Json -Compress -Depth 6 -InputObject $obj
        [regex]::Replace($j, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
      }
      switch ($sub) {
        'scan' {
          $t = "$($Rest[0])"
          if (-not ($t -like '*.jsonl') -or -not (Test-Path $t -PathType Leaf)) { throw "No transcript at '$t'." }
          $arts = New-Object System.Collections.Generic.List[string]
          $files = New-Object System.Collections.Generic.List[string]
          $linkRx = [regex]'https://claude\.ai/(?:code/)?artifact/[A-Za-z0-9-]{8,}'
          $slugRx = [regex]'\\?"slug\\?"\s*:\s*\\?"([0-9a-fA-F-]{36})'
          $filesRx = [regex]'"name"\s*:\s*"SendUserFile".*?"files"\s*:\s*\[(.*?)\]'
          $strRx = [regex]'"((?:[^"\\]|\\.)*)"'
          $cwdRx = [regex]'"cwd"\s*:\s*"((?:[^"\\]|\\.)*)"'
          # Only artifacts this session published or edited: remember the ids of those tool calls
          # (the Artifact tool's publish, the artifacts server's publish/edit/create calls) and take
          # the links and slugs from their results alone - not from reads, opens or lists, and not
          # from links merely mentioned in the chat.
          $useRx = [regex]'"type"\s*:\s*"tool_use"\s*,\s*"id"\s*:\s*"([^"]+)"\s*,\s*"name"\s*:\s*"(Artifact|mcp__claude-artifacts__(?:publish_version|publish_files|edit_version|create_from_type))"\s*,\s*"input"\s*:\s*\{\s*(?:"action"\s*:\s*"(\w+)")?'
          $resRx = [regex]'"tool_use_id"\s*:\s*"([^"]+)"'
          $publishIds = New-Object 'System.Collections.Generic.HashSet[string]'
          foreach ($line in [IO.File]::ReadLines($t)) {
            if ($line.Contains('"Artifact"') -or $line.Contains('claude-artifacts')) {
              foreach ($m in $useRx.Matches($line)) {
                $action = $m.Groups[3].Value
                if ($m.Groups[2].Value -ne 'Artifact' -or $action -eq '' -or $action -eq 'publish') { [void]$publishIds.Add($m.Groups[1].Value) }
              }
            }
            if ($publishIds.Count -gt 0 -and $line.Contains('tool_use_id')) {
              # a line may hold several results: look at each one's own stretch of text
              $hits = $resRx.Matches($line)
              for ($i = 0; $i -lt $hits.Count; $i++) {
                if (-not $publishIds.Contains($hits[$i].Groups[1].Value)) { continue }
                $from = $hits[$i].Index
                $to = if ($i + 1 -lt $hits.Count) { $hits[$i + 1].Index } else { $line.Length }
                $seg = $line.Substring($from, $to - $from)
                foreach ($m in $linkRx.Matches($seg)) { if (-not $arts.Contains($m.Value)) { $arts.Add($m.Value) } }
                foreach ($m in $slugRx.Matches($seg)) { $s = 'slug:' + $m.Groups[1].Value.ToLower(); if (-not $arts.Contains($s)) { $arts.Add($s) } }
              }
            }
            if ($line.Contains('SendUserFile')) {
              # paths may be relative to the session's working folder, which each line records
              $cwd = ''
              $cm = $cwdRx.Match($line)
              if ($cm.Success) { $cwd = ('"' + $cm.Groups[1].Value + '"') | ConvertFrom-Json }
              foreach ($m in $filesRx.Matches($line)) {
                foreach ($s in $strRx.Matches($m.Groups[1].Value)) {
                  $p = ('"' + $s.Groups[1].Value + '"') | ConvertFrom-Json
                  if ($p -and $cwd -and -not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $cwd $p }
                  if ($p -and (Test-Path $p -PathType Leaf) -and -not $files.Contains($p)) { $files.Add($p) }
                }
              }
            }
          }
          Out-Json ([ordered]@{ artifacts = @($arts); files = @($files) })
        }
        'history' {
          $dir = Carry-Dir "$($Rest[0])"
          $t = "$($Rest[1])"
          if (-not ($t -like '*.jsonl') -or -not (Test-Path -LiteralPath $t -PathType Leaf)) { throw "No transcript at '$t'." }
          New-Item -ItemType Directory -Force $dir | Out-Null
          $sb = New-Object Text.StringBuilder
          [void]$sb.AppendLine('# Conversation of this session with thinking, oldest first')
          [void]$sb.AppendLine('Messages and readable thinking in full (thinking is marked [thinking]), tool calls as one line each. Tool output is left out.')
          $lastThoughts = New-Object System.Collections.Generic.List[string]
          $room = 0
          $blob = [regex]'"data"\s*:\s*"[A-Za-z0-9+/=]{200,}"'
          foreach ($line in [IO.File]::ReadLines($t)) {
            if (-not $line.Contains('"message"')) { continue }
            if (-not ($line.Contains('"type":"text"') -or $line.Contains('"type":"thinking"') -or $line.Contains('"type":"tool_use"') -or $line.Contains('"content":"'))) { continue }
            try { $j = $blob.Replace($line, '"data":""') | ConvertFrom-Json } catch { continue }
            if ($j.type -notin 'user', 'assistant' -or $j.isSidechain -or $j.isMeta -or $j.isCompactSummary) { continue }
            $parts = New-Object System.Collections.Generic.List[string]
            $c = $j.message.content
            if ($c -is [string]) { $parts.Add($c) }
            else {
              foreach ($b in @($c)) {
                if ($b.type -eq 'text') { $parts.Add("$($b.text)") }
                elseif ($b.type -eq 'thinking' -and "$($b.thinking)".Trim()) {
                  $th = "$($b.thinking)".Trim()
                  $parts.Add("[thinking]`n$th`n[/thinking]")
                  if ($th.Length -gt 3000) { $th = $th.Substring(0, 3000) + ' ...' }
                  $lastThoughts.Add($th); $room += $th.Length
                  while ($room -gt 8000) { $room -= $lastThoughts[0].Length; $lastThoughts.RemoveAt(0) }
                }
                elseif ($b.type -eq 'image') { $parts.Add('(image)') }
                elseif ($b.type -eq 'tool_use') {
                  $what = ''
                  foreach ($k in 'description', 'file_path', 'path', 'pattern', 'query', 'url', 'command') { if ($b.input.$k) { $what = "$($b.input.$k)"; break } }
                  $what = ($what -replace '\s+', ' ').Trim()
                  if ($what.Length -gt 160) { $what = $what.Substring(0, 160) + '...' }
                  $parts.Add("- $($b.name): $what")
                }
              }
            }
            $text = [regex]::Replace(($parts -join "`n"), '(?s)<system-reminder[^>]*>.*?</system-reminder[^>]*>', '').Trim()
            if (-not $text) { continue }
            $who = if ($j.type -eq 'user') { 'User' } else { 'Claude' }
            [void]$sb.AppendLine().AppendLine("## $who $($j.timestamp)").AppendLine($text)
          }
          $hf = Join-Path $dir 'history.md'
          $all = $sb.ToString()
          Write-TextFile $hf $all
          # recent.md: only the latest thinking, short enough to go along with a message. The messages
          # themselves are in the moved session anyway; everything else is looked up in history.md.
          $recent = $lastThoughts -join "`n`n"
          Write-TextFile (Join-Path $dir 'recent.md') $recent
          Write-Output $hf
        }
        'begin' {
          $dir = Carry-Dir "$($Rest[0])"
          $target = "$($Rest[1])"
          Check-Name $target
          $auth = Join-Path $Profiles "$target\auth.json"
          if (-not (Test-Path $auth)) { throw "No saved account '$target'." }
          New-Item -ItemType Directory -Force $dir | Out-Null
          $state = [ordered]@{ phase = 'export'; target = $target; from = (Get-Uuid $Config); to = (Get-Uuid $auth); at = (Get-Date).ToString('s'); catchup = $true }
          Write-TextFile (Join-Path $dir 'state.json') (ConvertTo-Json -InputObject $state)
          Write-Output $dir
        }
        'seen' {
          # which account Claude last answered this session under. Opened under another one later -
          # moved, or switched from a different chat - Claude has to catch up (see 'due' in status).
          [void](Carry-Dir "$($Rest[0])")   # checks the id
          $seenDir = Join-Path $Root 'seen'
          New-Item -ItemType Directory -Force $seenDir | Out-Null
          Get-ChildItem $seenDir -Filter '*.txt' | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-60) } | Remove-Item -Force -ErrorAction SilentlyContinue
          Write-TextFile (Join-Path $seenDir ("$($Rest[0])".ToLower() + '.txt')) "$(Get-Uuid $Config)"
        }
        'status' {
          $dir = Carry-Dir "$($Rest[0])"
          $tf = Join-Path $Root ("titles\" + "$($Rest[0])".ToLower() + '.txt')
          $title = if (Test-Path $tf) { [IO.File]::ReadAllText($tf).Trim() } else { '' }
          $sf = Join-Path $dir 'state.json'
          $me = Get-Uuid $Config
          $seenF = Join-Path $Root ("seen\" + "$($Rest[0])".ToLower() + '.txt')
          $seen = if (Test-Path $seenF) { [IO.File]::ReadAllText($seenF).Trim() } else { '' }
          $isElsewhere = [bool]($seen -and $me -and $seen -ne $me)
          if (-not (Test-Path $sf)) {
            $out = [ordered]@{}
            if ($title) { $out.title = $title }
            if ($isElsewhere) { $out.due = $true }
            Out-Json $out
            break
          }
          $st = [IO.File]::ReadAllText($sf) | ConvertFrom-Json
          $out = [ordered]@{
            phase = $st.phase; target = $st.target; dir = $dir; from = $st.from; to = $st.to
            manifest = (Test-Path (Join-Path $dir 'manifest.json'))
            isTarget = ($st.to -and $st.to -eq $me)
            catchup = ($st.catchup -eq $true)
            due = [bool]($isElsewhere -or ($st.catchup -eq $true -and $st.to -and $st.to -eq $me))
          }
          if ($title) { $out.title = $title }
          Out-Json $out
        }
        'title-done' {
          # the moved session's title has been set again in the new account
          [void](Carry-Dir "$($Rest[0])")
          $tdir = Join-Path $Root 'titles'
          $tf = Join-Path $tdir ("$($Rest[0])".ToLower() + '.txt')
          if (Test-Path $tf) { Remove-Item $tf -Force }
          # the folder only exists while a title waits: the start hook checks it before anything else
          if ((Test-Path $tdir) -and -not (Get-ChildItem $tdir -Force)) { Remove-Item $tdir -Force }
          Write-Output 'done'
        }
        'set' {
          $dir = Carry-Dir "$($Rest[0])"
          $phase = "$($Rest[1])"
          if ($phase -notin 'export', 'exported', 'importing', 'done', 'caught-up') { throw "Invalid phase '$phase'." }
          $sf = Join-Path $dir 'state.json'
          if (-not (Test-Path $sf)) { throw 'No transfer in progress for this session.' }
          $st = [IO.File]::ReadAllText($sf) | ConvertFrom-Json
          # caught-up is not a step: Claude has been given the earlier conversation, once per move
          if ($phase -eq 'caught-up') { $st | Add-Member catchup $false -Force } else { $st.phase = $phase }
          Write-TextFile $sf (ConvertTo-Json -InputObject $st)
          Write-Output $phase
        }
        default { throw "Unknown carry action '$sub'." }
      }
    }
    'lasterror' {
      # for the mod: did the switch it just started fail? {"error": "...", "ageSeconds": n} or {}
      $out = [ordered]@{}
      if (Test-Path $LogF) {
        $last = Get-Content $LogF -Tail 1
        if ($last -match '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)  ERROR: (.*)$') {
          $at = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
          $out.error = $Matches[2]
          $out.ageSeconds = [int]((Get-Date) - $at).TotalSeconds
        }
      }
      $j = ConvertTo-Json -Compress -InputObject $out
      [regex]::Replace($j, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
    }
    'json' {
      $list =@(Get-SavedAccounts | ForEach-Object { [ordered]@{ name = $_.Name; label = (Get-Label $_.FullName) } })
      # the app's language (Settings > Language), for the mod's texts
      $locale = ''
      if ((Test-Path $Config) -and [IO.File]::ReadAllText($Config) -match '"locale"\s*:\s*"([^"]+)"') { $locale = $Matches[1] }
      $j = ConvertTo-Json -Compress -Depth 4 -InputObject ([ordered]@{ active = (Current-Profile); locale = $locale; accounts = $list })
      # escape non-ASCII (e.g. the middle dot) so the output survives any console code page
      [regex]::Replace($j, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
    }
    'label' {
      Check-Name $Name
      $dir = Join-Path $Profiles $Name
      if (-not (Test-Path $dir)) { throw "No saved account '$Name'." }
      $text = ($Rest -join ' ').Trim()
      if ($text.Length -gt 80) { throw 'Label too long (max. 80 characters).' }
      Write-TextFile (Join-Path $dir 'label.txt') $text
      Log "Label of '$Name': '$text'"
    }
    'delete' {
      Check-Name $Name
      $dir = Join-Path $Profiles $Name
      if (-not (Test-Path $dir)) { throw "No saved account '$Name'." }
      if ($Name -eq (Current-Profile)) { throw "'$Name' is signed in right now and cannot be removed." }
      Remove-Item $dir -Recurse -Force
      Log "'$Name' removed."
    }
    'save' {
      if (-not $Name) { $Name = Name-For-Current }
      Check-Name $Name
      Stop-Claude; $claudeStopped = $true; Backup-Once
      Save-Profile $Name
      Set-Content $ActiveF $Name -NoNewline
      Log "Signed-in account saved as '$Name'."
      Start-Claude
    }
    'new' {
      Stop-Claude; $claudeStopped = $true; Backup-Once; Take-Snapshot
      if (Has-Login) { $a = Name-For-Current; Save-Profile $a; Log "'$a' saved." }   # never lose a login
      Clear-Login
      Set-Content $ActiveF '' -NoNewline
      $script:OpenLink = @()   # the sign-in page should show, no session
      Log 'Signed out. Sign in to the other account - it is saved on the next switch.'
      Start-Claude
    }
    { $_ -in 'use', 'transfer' } {
      Check-Name $Name
      if (-not (Test-Path (Join-Path $Profiles "$Name\auth.json"))) { throw "No saved account '$Name'." }
      if ($act -eq 'transfer') {
        # "Transfer this session": the chat itself (~/.claude/projects/<dir>/<id>.jsonl) is shared by
        # all accounts; the app's own resume link imports it into the account signed in after the swap
        $cliId = "$($Rest[0])"
        if ($cliId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { throw "Invalid session id '$cliId'." }
        $script:OpenLink = @("claude://resume?session=$cliId")
      }
      Stop-Claude; $claudeStopped = $true; Backup-Once; Take-Snapshot
      if (Has-Login) {
        # keep the signed-in login (with its freshly refreshed tokens) under its own account
        $a = Name-For-Current
        if ($a -ne $Name) { Save-Profile $a; Log "'$a' saved." }
      }
      if ($act -eq 'transfer') {
        # while the source login is still in place: carry the session's full entry over. A failure here
        # never stops the switch - the resume link still brings the session along, only bare.
        $targetAuth = Join-Path $Profiles "$Name\auth.json"
        try { Copy-SessionEntry $cliId (Get-Uuid $Config) (Get-Uuid $targetAuth) (Get-OrgOf $targetAuth) }
        catch { Log "Session entry not carried: $($_.Exception.Message)" }
      }
      Restore-Profile $Name
      Set-Content $ActiveF $Name -NoNewline
      Log "Switched to '$Name'$(if ($act -eq 'transfer') { ' (with this session)' })."
      Start-Claude
    }
    default { throw "Unknown action '$Action'." }
  }
} catch {
  Log "ERROR: $($_.Exception.Message)"
  if ($act -in $Mutating) {
    try { Undo-Snapshot } catch { Log "ERROR while restoring: $($_.Exception.Message)" }
    # Claude was closed by this run: open it again (no session link after a failure)
    if ($claudeStopped -and -not (Get-ClaudeProcs)) { $script:OpenLink = @(); Start-Claude }
  }
  exit 1
} finally {
  if ($script:Lock) { $script:Lock.Dispose() }
}
