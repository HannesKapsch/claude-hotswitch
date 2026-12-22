# Edge-case tests for hotswitch.ps1 on fake data (dummy tokens, a fake config.json) -
# never touches Claude or the real login. Run:  pwsh -NoProfile -File tests\run-tests.ps1
$ErrorActionPreference = 'Stop'
$S   = Join-Path (Split-Path $PSScriptRoot) 'scripts\hotswitch.ps1'
$PS5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$T   = Join-Path ([IO.Path]::GetTempPath()) "hotswitch-tests-$PID"
$env:HOTSWITCH_TEST = $T
$dot = [char]0x00B7
$U = @{ A = 'aaaaaaaa-0000-4000-8000-000000000001'; B = 'bbbbbbbb-0000-4000-8000-000000000002'; C = 'cccccccc-0000-4000-8000-000000000003' }
$O = @{ A = 'a0a0a0a0-0000-4000-8000-00000000000a'; B = 'b0b0b0b0-0000-4000-8000-00000000000b'; C = 'c0c0c0c0-0000-4000-8000-00000000000c' }
$script:fail = 0; $script:pass = 0

function Reset {
  if (Test-Path $T) { Remove-Item $T -Recurse -Force }
  New-Item -ItemType Directory -Force "$T\data\Network", "$T\state" | Out-Null
}
function Login($who) {
  # a config with other settings around the login, incl. a date string that must stay as written
  $json = @"
{
  "locale": "de-DE",
  "updaterBannerStagedAt": "2026-11-01T10:00:00.000Z",
  "oauth:tokenCache": "tc-$who",
  "oauth:tokenCacheV2": "tc2-$who",
  "lastKnownAccountUuid": "$($U[$who])",
  "lastActiveOrgUuid": "$($O[$who])",
  "windowSizeWasSignedIn": true
}
"@
  [IO.File]::WriteAllText("$T\data\config.json", $json)
  [IO.File]::WriteAllText("$T\data\Network\Cookies", "cookie-$who")
}
function Who($n) { [IO.File]::WriteAllText("$T\state\current-label.txt", "$n $dot Pro") }
function Run { $out = & pwsh -NoProfile -File $S @args 2>&1; $script:code = $LASTEXITCODE; $script:out = ($out -join "`n") }
function Run5 { $out = & $PS5 -NoProfile -ExecutionPolicy Bypass -File $S @args 2>&1; $script:code = $LASTEXITCODE; $script:out = ($out -join "`n") }
function Cfg { Get-Content "$T\data\config.json" -Raw | ConvertFrom-Json -DateKind String }
function Login-Now { (Cfg).'oauth:tokenCacheV2' }
function Cookie-Now { if (Test-Path "$T\data\Network\Cookies") { [IO.File]::ReadAllText("$T\data\Network\Cookies") } else { '<none>' } }
function Saved($n) { if (Test-Path "$T\state\profiles\$n\auth.json") { (Get-Content "$T\state\profiles\$n\auth.json" -Raw | ConvertFrom-Json).'oauth:tokenCacheV2' } else { '<none>' } }
function Check($name, $cond) {
  if ($cond) { $script:pass++; Write-Host "  ok   $name" -ForegroundColor Green }
  else { $script:fail++; Write-Host "  FAIL $name" -ForegroundColor Red; Write-Host "       last output: $script:out" }
}

Write-Host '1. basic: + Konto, sign in to B, switch back and forth'
Reset; Login A; Who Alex; Run new
Check 'new saves A as account1'            ((Saved account1) -eq 'tc2-A')
Check 'new signs out'                    ((Login-Now) -eq $null -and (Cookie-Now) -eq '<none>')
Check 'new opens no link (sign-in page)' ($out -match 'would open: $' -or $out -match 'would open: *(\n|$)')
Login B; Who Sam; Run use account1
Check 'use: B saved as account2'           ((Saved account2) -eq 'tc2-B')
Check 'use: A signed in again'           ((Login-Now) -eq 'tc2-A' -and (Cookie-Now) -eq 'cookie-A')
Check 'use: opens the empty new chat'    ($out -match 'code/new')
Check 'other settings kept as written'   ((Cfg).locale -eq 'de-DE' -and (Cfg).updaterBannerStagedAt -eq '2026-11-01T10:00:00.000Z' -and (Cfg).windowSizeWasSignedIn -eq $true)
Run use account2
Check 'use account2: B signed in'          ((Login-Now) -eq 'tc2-B')
Run5 json
Check 'json (PS5): active is account2'     ($code -eq 0 -and ($out | ConvertFrom-Json).active -eq 'account2')
Check 'json (PS5): labels escaped'       ($out -match 'Sam \\u00b7 Pro')

Write-Host '2. signed in to another saved account by hand: it must not overwrite the wrong one'
Reset; Login A; Who Alex; Run new; Login B; Who Sam; Run use account1   # account1=A, account2=B, A signed in
Login B   # by hand: B signs in although A was the last one switched to
[IO.File]::WriteAllText("$T\data\config.json", ([IO.File]::ReadAllText("$T\data\config.json")).Replace('tc2-B', 'tc2-B-fresh'))
Run use account1
Check 'B (fresh tokens) went to account2'  ((Saved account2) -eq 'tc2-B-fresh')
Check 'account1 still holds A'             ((Saved account1) -eq 'tc2-A')
Check 'A signed in'                      ((Login-Now) -eq 'tc2-A')

Write-Host '3. a new, unsaved account signed in by hand gets its own entry'
Login C; Who Alex   # same shown name as account1 on purpose
Run use account2
Check 'C saved as account3'                ((Saved account3) -eq 'tc2-C')
Check 'account1 untouched (same name!)'    ((Saved account1) -eq 'tc2-A')
Check 'B signed in (its fresh tokens)'   ((Login-Now) -eq 'tc2-B-fresh')

Write-Host '4. broken saved login: nothing changes'
[IO.File]::WriteAllText("$T\state\profiles\account1\auth.json", '{ broken')
Run use account1
Check 'fails with exit 1'                ($code -eq 1)
Check 'still signed in as B'             ((Login-Now) -eq 'tc2-B-fresh' -and (Cookie-Now) -eq 'cookie-B')
Check 'Claude started again, no link'    ($out -match 'would open: *(\n|$)')

Write-Host '5. failure after the old login was removed: it is put back'
Reset; Login A; Who Alex; Run new; Login B; Who Sam; Run use account1   # A signed in
# the saved cookie file of account2 is held open by another program: the copy fails after
# the old login was already removed
$hold = [IO.File]::Open("$T\state\profiles\account2\Cookies", 'Open', 'Read', 'None')
Run use account2
$hold.Dispose()
Check 'fails with exit 1'                ($code -eq 1)
Check 'rolled back to A'                 ((Login-Now) -eq 'tc2-A' -and (Cookie-Now) -eq 'cookie-A')
Check 'log says it was put back'         ((Get-Content "$T\state\hotswitch.log" -Raw) -match 'restored to how it was')
Remove-Item "$T\state\profiles\account2\Cookies"; New-Item -ItemType Directory "$T\state\profiles\account2\Cookies" | Out-Null
Run use account2
Check 'damaged saved cookies refused'    ($code -eq 1 -and (Login-Now) -eq 'tc2-A')

Write-Host '6. one run at a time'
Reset; Login A; Who Alex; Run new; Login B; Who Sam; Run use account1
$lock = [IO.File]::Open("$T\state\hotswitch.lock", 'OpenOrCreate', 'ReadWrite', 'None')
Run use account2
$lock.Dispose()
Check 'second run exits 3'               ($code -eq 3)
Check 'nothing changed'                  ((Login-Now) -eq 'tc2-A')
Run use account2
Check 'works again after the lock'       ((Login-Now) -eq 'tc2-B')

Write-Host '7. transfer'
Run transfer account1 'x; calc'
Check 'bad session id refused'           ($code -eq 1 -and (Login-Now) -eq 'tc2-B')
Run transfer account1 11834ed6-d50b-47d6-afc3-a62637e5e9c0
Check 'transfer switches'                ((Login-Now) -eq 'tc2-A')
Check 'transfer opens the resume link'   ($out -match 'claude://resume\?session=11834ed6-d50b-47d6-afc3-a62637e5e9c0')

Write-Host '8. delete and label'
Run5 delete account1
Check 'signed-in account not removable'  ($code -eq 1 -and (Test-Path "$T\state\profiles\account1"))
Run5 label account2 'Sam (Uni)'
Check 'label set'                        ([IO.File]::ReadAllText("$T\state\profiles\account2\label.txt") -eq 'Sam (Uni)')
Run5 delete account2
Check 'other account removed'            ($code -eq 0 -and -not (Test-Path "$T\state\profiles\account2"))
Run5 delete '..\..\x'
Check 'path in name refused'             ($code -eq 1)
Run use __pending__
Check 'reserved name refused'            ($code -eq 1)

Write-Host '9. nothing set up yet'
Reset
Run5 json
Check 'json with no config works'        ($code -eq 0 -and ($out | ConvertFrom-Json).accounts.Count -eq 0)
[IO.File]::WriteAllText("$T\data\config.json", '{ "locale": "fr-FR" }')
Run new
Check 'new while signed out saves none'  ($code -eq 0 -and -not (Test-Path "$T\state\profiles"))
Run use account1
Check 'use unknown account fails'        ($code -eq 1)

Write-Host '10. lasterror tells the mod why a switch stopped'
Reset; Login A; Who Alex
Run5 lasterror
Check 'no error: empty answer'           ($code -eq 0 -and $out.Trim() -eq '{}')
Run use nobody
Run5 lasterror
$le = $out | ConvertFrom-Json
Check 'error and its age reported'       ($le.error -match "No saved account 'nobody'" -and $le.ageSeconds -lt 30)

Write-Host '11. carry: find artifacts and sent files, track the transfer'
Reset; Login A; Who Alex; Run new; Login B; Who Sam; Run use account1   # account1=A (signed in), account2=B
$work = Join-Path $T 'work'; New-Item -ItemType Directory -Force $work | Out-Null
Set-Content (Join-Path $work 'chart.png') 'png' -NoNewline
Set-Content (Join-Path $T 'abs.txt') 'txt' -NoNewline
$cwdJ = ($work | ConvertTo-Json); $absJ = ((Join-Path $T 'abs.txt') | ConvertTo-Json)
# each line in its own parentheses: 'a' + $x + 'b', 'c' would join everything into one string
$lines = @(
  ('{"type":"assistant","cwd":' + $cwdJ + ',"message":{"content":[{"type":"tool_use","id":"toolu_pub1","name":"Artifact","input":{"action":"publish","title":"A"}}]}}'),
  '{"type":"user","message":{"content":[{"tool_use_id":"toolu_pub1","type":"tool_result","content":"Published https://claude.ai/artifact/AbCdEfGh1234"}]}}',
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_open1","name":"Artifact","input":{"action":"open","url":"https://claude.ai/artifact/OpenedOnly777"}}]}}',
  '{"type":"user","message":{"content":[{"tool_use_id":"toolu_open1","type":"tool_result","content":"opened https://claude.ai/artifact/OpenedOnly777"}]}}',
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_pub2","name":"mcp__claude-artifacts__publish_version","input":{"title":"B"}},{"type":"tool_use","id":"toolu_list1","name":"mcp__claude-artifacts__list_artifacts","input":{}}]}}',
  '{"type":"user","message":{"content":[{"tool_use_id":"toolu_pub2","type":"tool_result","content":"{\"slug\":\"11111111-2222-3333-4444-555555555555\"}"},{"tool_use_id":"toolu_list1","type":"tool_result","content":"{\"slug\":\"99999999-8888-7777-6666-555555555555\"}"}]}}',
  ('{"type":"assistant","cwd":' + $cwdJ + ',"message":{"content":[{"type":"tool_use","id":"toolu_f1","name":"SendUserFile","input":{"files":["chart.png","gone.png",' + $absJ + ']}}]}}'),
  '{"type":"user","message":{"content":"see https://claude.ai/artifact/NotMine99999 in plain chat text"}}'
)
$tr = Join-Path $T 'session.jsonl'; [IO.File]::WriteAllLines($tr, [string[]]$lines)
Run5 carry scan $tr
$sc = $out | ConvertFrom-Json
Check 'scan: published artifact link'      ($sc.artifacts -contains 'https://claude.ai/artifact/AbCdEfGh1234')
Check 'scan: opened artifact ignored'       (-not ($sc.artifacts -match 'OpenedOnly'))
Check 'scan: listed slug ignored'           (-not ($sc.artifacts -match '99999999'))
Check 'scan: slug of a publish_version'     ($sc.artifacts -contains 'slug:11111111-2222-3333-4444-555555555555')
Check 'scan: link in plain chat ignored'     (-not ($sc.artifacts -match 'NotMine'))
Check 'scan: relative sent file resolved'    ($sc.files -contains (Join-Path $work 'chart.png'))
Check 'scan: absolute sent file kept'        ($sc.files -contains (Join-Path $T 'abs.txt'))
Check 'scan: missing file left out'          (-not ($sc.files -match 'gone'))
$sid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
Run5 carry begin $sid account2
Check 'begin: carry folder made'             ($code -eq 0 -and (Test-Path (Join-Path $T "state\carry\$sid\state.json")))
Run5 carry status $sid
$cs = $out | ConvertFrom-Json
Check 'status: export phase, not target yet' ($cs.phase -eq 'export' -and $cs.isTarget -eq $false -and $cs.manifest -eq $false)
Run5 carry set $sid exported
Run use account2
Run5 carry status $sid
$cs = $out | ConvertFrom-Json
Check 'status: after switch this is target'  ($cs.phase -eq 'exported' -and $cs.isTarget -eq $true)
Run5 carry set $sid bogus
Check 'set: unknown phase refused'           ($code -eq 1)
Run5 carry begin '..\evil' account2
Check 'begin: bad session id refused'        ($code -eq 1)

Write-Host '12. transfer carries the full session entry and the organization'
Reset; Login A; Who Alex; Run new; Login B; Who Sam; Run use account1   # account1=A (signed in), account2=B
Check 'org of A back in config'              ((Cfg).lastActiveOrgUuid -eq $O.A)
$cli = 'cccccccc-dddd-4eee-8fff-000000000001'
$srcDir = Join-Path $T "data\claude-code-sessions\$($U.A)\$($O.A)"; New-Item -ItemType Directory -Force $srcDir | Out-Null
$srcEntry = [ordered]@{ sessionId = 'local_src'; cliSessionId = $cli; title = 'Work'; titleSource = 'auto'; effort = 'high'; turnBoxDeclared = $true; turnBoxMounted = $true; isStarred = $true; bridgeSessionIds = @('br-A'); promptAppendSnapshot = @{ append = 'desktop rules' }; isArchived = $false }
[IO.File]::WriteAllText((Join-Path $srcDir 'local_src.json'), ($srcEntry | ConvertTo-Json -Depth 5))
$dstDir = Join-Path $T "data\claude-code-sessions\$($U.B)\$($O.B)"; New-Item -ItemType Directory -Force $dstDir | Out-Null
$bare = [ordered]@{ sessionId = "local_$cli"; cliSessionId = $cli; fromCliTranscript = $true; bridgeSessionIds = @('br-B'); promptAppendSnapshot = @{ append = '' } }
[IO.File]::WriteAllText((Join-Path $dstDir "local_$cli.json"), ($bare | ConvertTo-Json -Depth 5))
Run transfer account2 $cli
$carried = Join-Path $dstDir 'local_src.json'
Check 'full entry now in the target account' (Test-Path $carried)
$ce = if (Test-Path $carried) { Get-Content $carried -Raw | ConvertFrom-Json } else { $null }
Check 'desktop state kept (task list, effort)' ($ce.turnBoxDeclared -eq $true -and $ce.effort -eq 'high' -and $ce.promptAppendSnapshot.append -eq 'desktop rules')
Check 'carried title is marked as settled'   ($ce.title -eq 'Work' -and $ce.titleSource -eq 'user' -and $ce.titleSetAtMs -gt 0)
Check 'target Remote Control link kept'      (@($ce.bridgeSessionIds) -contains 'br-B' -and -not (@($ce.bridgeSessionIds) -contains 'br-A'))
Check 'bare import replaced'                 (-not (Test-Path (Join-Path $dstDir "local_$cli.json")))
Check 'replaced entry kept aside'           (@(Get-ChildItem (Join-Path $T 'state\replaced-sessions') -Recurse -Filter "*local_$cli.json" -ErrorAction SilentlyContinue).Count -eq 1)
Check 'source entry untouched'               (Test-Path (Join-Path $srcDir 'local_src.json'))
Check 'switched, org of B in config'         ((Login-Now) -eq 'tc2-B' -and (Cfg).lastActiveOrgUuid -eq $O.B)
Check 'opens the resume link'                ($out -match "claude://resume\?session=$cli")
$tf = Join-Path $T "state\titles\$cli.txt"
Check 'title noted for the new account'      ((Test-Path $tf) -and [IO.File]::ReadAllText($tf) -eq 'Work')
Run5 carry status $cli
Check 'status reports the title'             ($code -eq 0 -and ($out | ConvertFrom-Json).title -eq 'Work')
# the start hook hands the title to Claude Code; non-ASCII arrives escaped
$uml = 'Pr' + [char]0xFC + 'fung'
[IO.File]::WriteAllText($tf, $uml, (New-Object Text.UTF8Encoding $false))
$H = Join-Path $PSScriptRoot '..\scripts\title-hook.ps1'
$hk = ('{"session_id":"' + $cli + '","source":"resume"}') | & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H
$hj = ($hk -join '') | ConvertFrom-Json
Check 'hook: sets the session title'          ($hj.hookSpecificOutput.hookEventName -eq 'SessionStart' -and $hj.hookSpecificOutput.sessionTitle -eq $uml)
Check 'hook: output is ASCII'                (($hk -join '') -match '\\u00fc' -and ($hk -join '') -notmatch '[^\x00-\x7F]')
$hk2 = '{"session_id":"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee","source":"resume"}' | & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H
Check 'hook: other sessions get nothing'     (-not ($hk2 -join '').Trim() -and $LASTEXITCODE -eq 0)
# the plugin's way in (arguments), with the transcript: kept while the title is unchanged
$tr = Join-Path $T 'title-test.jsonl'
[IO.File]::WriteAllLines($tr, [string[]]@(('{"type":"custom-title","customTitle":"' + $uml + '","sessionId":"' + $cli + '"}'), '{"type":"user"}'), (New-Object Text.UTF8Encoding $false))
$ha = & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H $cli $tr
Check 'hook (plugin): title while unchanged'  ((($ha -join '') | ConvertFrom-Json).hookSpecificOutput.sessionTitle -eq $uml -and (Test-Path $tf))
Check 'hook: note kept for later starts'      (Test-Path $tf)
# renamed since: that name stands, the note is dropped
[IO.File]::AppendAllText($tr, ('{"type":"custom-title","customTitle":"Renamed","sessionId":"' + $cli + '"}' + "`n"))
$hr = & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H $cli $tr
Check 'hook: renamed since -> nothing'        (-not ($hr -join '').Trim() -and -not (Test-Path $tf))
# an old note is dropped
New-Item -ItemType Directory -Force (Split-Path $tf) | Out-Null; [IO.File]::WriteAllText($tf, 'Old', (New-Object Text.UTF8Encoding $false)); (Get-Item $tf).LastWriteTime = (Get-Date).AddDays(-20)
$ho = & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H $cli
Check 'hook: old note dropped'                (-not ($ho -join '').Trim() -and -not (Test-Path $tf))
New-Item -ItemType Directory -Force (Split-Path $tf) | Out-Null; [IO.File]::WriteAllText($tf, 'Work', (New-Object Text.UTF8Encoding $false))
Run5 carry title-done $cli
Check 'title-done: note and folder removed'  ($code -eq 0 -and -not (Test-Path (Join-Path $T 'state\titles')))
$hk3 = ('{"session_id":"' + $cli + '","source":"resume"}') | & $PS5 -NoProfile -ExecutionPolicy Bypass -File $H
Check 'hook: nothing once the title is set'   (-not ($hk3 -join '').Trim() -and $LASTEXITCODE -eq 0)
Run transfer account1 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
Check 'unknown session: switch still works'  ($code -eq 0 -and (Login-Now) -eq 'tc2-A')
# a profile saved before 1.2.0 has no organization: the switch must not remove the app's own
$p2 = Join-Path $T 'state\profiles\account2\auth.json'
$j2 = Get-Content $p2 -Raw | ConvertFrom-Json; $j2.PSObject.Properties.Remove('lastActiveOrgUuid'); $j2 | ConvertTo-Json | Set-Content $p2
Run use account2
Check 'old profile: organization not removed' ((Login-Now) -eq 'tc2-B' -and (Cfg).lastActiveOrgUuid -eq $O.A)

Write-Host '12b. the conversation as a file, with the readable thinking'
$ht = Join-Path $T 'hist.jsonl'
[IO.File]::WriteAllLines($ht, [string[]]@(
  '{"type":"user","timestamp":"t1","message":{"role":"user","content":"please fix the lamp<system-reminder>HIDDEN</system-reminder>"}}',
  '{"type":"assistant","timestamp":"t2","message":{"content":[{"type":"thinking","thinking":"ATHOUGHT","signature":"SIG"}]}}',
  '{"type":"assistant","timestamp":"t3","message":{"content":[{"type":"thinking","thinking":"ATHOUGHT","signature":"SIG"},{"type":"text","text":"the lamp is fixed"},{"type":"tool_use","name":"Read","input":{"file_path":"lamp.txt"}}]}}',
  '{"type":"user","message":{"content":[{"type":"tool_result","content":"TOOLOUTPUT","tool_use_id":"x"}]}}',
  '{"type":"user","isMeta":true,"message":{"content":"METALINE"}}'
), (New-Object Text.UTF8Encoding $false))
Run5 carry history $cli $ht
$hist = if ($code -eq 0) { [IO.File]::ReadAllText($out.Trim()) } else { '' }
Check 'history: messages and tool calls'      ($hist -match 'please fix the lamp' -and $hist -match 'the lamp is fixed' -and $hist -match '- Read: lamp.txt')
Check 'history: thinking kept, no signature'  ($hist -match '\[thinking\]\s+ATHOUGHT' -and $hist -notmatch 'SIG')
Check 'history: latest thinking beside it'   ([IO.File]::ReadAllText((Join-Path (Split-Path $out.Trim()) 'recent.md')) -match 'ATHOUGHT')
$big = 1..400 | ForEach-Object { '{"type":"assistant","timestamp":"t","message":{"content":[{"type":"thinking","thinking":"thought ' + $_ + ' ' + ('x' * 400) + '"},{"type":"text","text":"MESSAGE"}]}}' }
[IO.File]::WriteAllLines($ht, [string[]]$big, (New-Object Text.UTF8Encoding $false))
Run5 carry history $cli $ht
$rec = [IO.File]::ReadAllText((Join-Path (Split-Path $out.Trim()) 'recent.md'))
Check 'history: latest thinking stays short' ($rec.Length -le 8200 -and $rec -match 'thought 400 ' -and $rec -notmatch 'thought 1 |MESSAGE')
Run5 carry begin $cli account2
Run5 carry status $cli
$c1 = ($out | ConvertFrom-Json).catchup
Run5 carry set $cli caught-up
Run5 carry status $cli
Check 'catch-up: due after begin, once'       ($c1 -eq $true -and ($out | ConvertFrom-Json).catchup -eq $false -and ($out | ConvertFrom-Json).phase -eq 'export')
Run5 carry seen $cli
Run5 carry status $cli
$d1 = ($out | ConvertFrom-Json).due
$seenF = Get-ChildItem $env:HOTSWITCH_TEST -Recurse -Filter "$cli.txt" | Where-Object { $_.Directory.Name -eq 'seen' } | Select-Object -First 1
[IO.File]::WriteAllText($seenF.FullName, '00000000-0000-4000-8000-00000000dead')
Run5 carry status $cli
Check 'due: only under another account'       (-not $d1 -and ($out | ConvertFrom-Json).due -eq $true)
Remove-Item $seenF.FullName
Check 'history: no tool output or meta text'  ($hist -and $hist -notmatch 'TOOLOUTPUT|METALINE|HIDDEN')

Write-Host '13. the log stays small'
Reset; Login A; Who Alex
[IO.File]::WriteAllLines("$T\state\hotswitch.log", [string[]](1..20000 | ForEach-Object { "line $_ xxxxxxxxxxxxxxxxxxxx" }))
Run new
Check 'log trimmed'                      ((Get-Content "$T\state\hotswitch.log").Count -le 510)

Remove-Item $T -Recurse -Force
Write-Host ''
Write-Host "$script:pass passed, $script:fail failed" -ForegroundColor ($(if ($script:fail) { 'Red' } else { 'Green' }))
exit $script:fail
