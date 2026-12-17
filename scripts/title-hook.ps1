# Claude Code SessionStart hook (source "resume"): a session that "Transfer this session" moved to
# another account gets its title back. Claude Code does not read a conversation's earlier titles
# when it came from another account, so Remote Control would name it "Chat on <PC>" or after the
# next message. hotswitch.ps1 notes the title on transfer; this hook hands it to Claude Code as the
# session's title (hookSpecificOutput.sessionTitle), its own rename path.
# Prints nothing and exits 0 for every other session. Windows PowerShell 5 compatible, ASCII only.
$ErrorActionPreference = 'Stop'
try {
  $root = if ($env:HOTSWITCH_TEST) { Join-Path $env:HOTSWITCH_TEST 'state' } elseif ($env:HOTSWITCH_HOME) { $env:HOTSWITCH_HOME } else { Join-Path $env:USERPROFILE '.claude-hotswitch' }
  $dir = Join-Path $root 'titles'
  if (-not (Test-Path $dir)) { exit 0 }
  $in = [Console]::In.ReadToEnd() | ConvertFrom-Json
  $sid = "$($in.session_id)"
  if ($sid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { exit 0 }
  $f = Join-Path $dir ($sid.ToLower() + '.txt')
  if (-not (Test-Path $f)) { exit 0 }
  $title = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8).Trim()
  if (-not $title) { exit 0 }
  # the file stays until the plugin has set the title again on the first message too
  $out = @{ hookSpecificOutput = @{ hookEventName = 'SessionStart'; sessionTitle = $title } }
  $json = ConvertTo-Json -Compress -Depth 4 -InputObject $out
  # escape everything outside ASCII, so the console code page cannot garble the title
  [Console]::Out.Write([regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value }))
} catch {
  # a title is a nicety: never get in the way of the session
}
exit 0
