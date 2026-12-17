# A session that "Transfer this session" moved to another account gets its title back.
# Claude Code does not read titles a conversation got under another account, so Remote Control would
# name it "Chat on <PC>" or after its next message. hotswitch.ps1 notes the title on transfer
# (titles\<session id>.txt); this script hands it to Claude Code as the session's title
# (hookSpecificOutput.sessionTitle), Claude Code's own rename path. Nothing else is touched.
#
# Two ways in:
#   - as Claude Code's SessionStart hook: the hook input (session_id, transcript_path) on stdin
#   - from the plugin:  title-hook.ps1 <session id> <transcript path>
# Both print {"hookSpecificOutput":{"hookEventName":"SessionStart","sessionTitle":"..."}} or nothing.
#
# The note is kept, so the title also comes back when Remote Control is turned on later or the
# session restarts. It is dropped once the title was changed since (by you or by the app: the
# transcript's latest title record differs) and after 14 days.
# Never fails: exit code 0 and no output on any problem. Windows PowerShell 5 compatible, ASCII only.
param([string]$SessionId = '', [string]$Transcript = '')
$ErrorActionPreference = 'Stop'
try {
  $root = if ($env:HOTSWITCH_TEST) { Join-Path $env:HOTSWITCH_TEST 'state' } elseif ($env:HOTSWITCH_HOME) { $env:HOTSWITCH_HOME } else { Join-Path $env:USERPROFILE '.claude-hotswitch' }
  $dir = Join-Path $root 'titles'
  if (-not (Test-Path $dir)) { exit 0 }
  if (-not $SessionId) {
    $in = [Console]::In.ReadToEnd() | ConvertFrom-Json
    $SessionId = "$($in.session_id)"
    $Transcript = "$($in.transcript_path)"
  }
  if ($SessionId -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { exit 0 }
  $f = Join-Path $dir ($SessionId.ToLower() + '.txt')
  if (-not (Test-Path $f)) { exit 0 }

  function Drop-Note {
    Remove-Item $f -Force -ErrorAction SilentlyContinue
    if (-not (Get-ChildItem $dir -Force -ErrorAction SilentlyContinue)) { Remove-Item $dir -Force -ErrorAction SilentlyContinue }
  }

  $title = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8).Trim()
  if (-not $title -or ((Get-Date) - (Get-Item $f).LastWriteTime).TotalDays -gt 14) { Drop-Note; exit 0 }

  # renamed since the transfer? Then that name stands and the note is done.
  if ($Transcript -and $Transcript.EndsWith('.jsonl') -and (Test-Path -LiteralPath $Transcript -PathType Leaf)) {
    $text = [IO.File]::ReadAllText($Transcript, [Text.Encoding]::UTF8)
    $at = $text.LastIndexOf('"type":"custom-title"')
    if ($at -ge 0) {
      $m = [regex]::Match($text.Substring($at, [Math]::Min(4000, $text.Length - $at)), '"customTitle":"((?:[^"\\]|\\.)*)"')
      if ($m.Success) {
        $latest = ('"' + $m.Groups[1].Value + '"') | ConvertFrom-Json
        $latest = "$latest".Trim()
        # Claude Code may store a long title cut short: that is still the same title
        $same = $latest -and ($latest -eq $title -or $title.StartsWith($latest) -or $latest.StartsWith($title))
        if (-not $same) { Drop-Note; exit 0 }
      }
    }
  }

  $out = @{ hookSpecificOutput = @{ hookEventName = 'SessionStart'; sessionTitle = $title } }
  $json = ConvertTo-Json -Compress -Depth 4 -InputObject $out
  # escape everything outside ASCII, so no console code page can garble the title
  [Console]::Out.Write([regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value }))
} catch {
  # a title is a nicety: never get in the way of the session
}
exit 0
