<#
.SYNOPSIS
  Read-only listing of NTFS creation times for credo-cleanup.py own-rm (#257).

.DESCRIPTION
  WSL reports no birth time on a Windows drive (drvfs), so a directory tree a Bash command
  created there cannot be proven as the session's own from the WSL side. credo-cleanup.py
  starts this script once per own-rm of such a tree (bounded by a timeout) and compares the
  creation times itself. The delete always happens on the WSL side through drvfs.

  Windows PowerShell 5.1 and .NET Framework only; nothing to install, no admin rights. It only
  reads attributes, creation times and the link type of reparse points: it never changes, moves
  or deletes anything, and it never enters a reparse point (symlink, junction, mount point):
  such an entry is listed with its own attributes and not followed. Every path is opened with
  the \\?\ prefix: no MAX_PATH (260 characters) limit, whatever the LongPathsEnabled setting,
  and no Win32 normalization (a trailing dot or space is not stripped).

  Output (UTF-8, one record per line, fields separated by a tab):
    NOW     <current time, FILETIME UTC>
    ANCHOR  <creation time, FILETIME UTC> <attributes>          the created directory (-Anchor)
    E       <creation time, FILETIME UTC> <attributes> <kind> <path below -Path, \ separated; empty for -Path>
  kind: - no reparse point, S a symbolic link (NT symlink, file or directory), J a junction or
  mount point, R any other reparse point (a WSL symlink, a cloud placeholder, an app alias, ...,
  also an NT symlink whose link type cannot be read, e.g. C:\Users\All Users: LinkType is empty).
    END     <number of E lines>
  Exit codes: 0 complete listing, 2 more than -Max entries, 3 an error (an ERR line follows).
#>
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Anchor,
    [int]$Max = 200000
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
$sb = New-Object System.Text.StringBuilder
$tab = [char]9
$dirFlag = [int][System.IO.FileAttributes]::Directory
$reparseFlag = [int][System.IO.FileAttributes]::ReparsePoint

function Get-Record([string]$full) {
    $attr = [int][System.IO.File]::GetAttributes($full)
    $ct = [System.IO.File]::GetCreationTimeUtc($full).ToFileTimeUtc()
    $kind = '-'
    if ($attr -band $reparseFlag) {
        # LinkType: SymbolicLink for an NT symlink, Junction for a junction or mount point;
        # anything else is R. Get-Item reads the link itself, it never follows it.
        $lt = (Get-Item -Force -LiteralPath $full).LinkType
        if ($lt -eq 'SymbolicLink') { $kind = 'S' } elseif ($lt -eq 'Junction') { $kind = 'J' } else { $kind = 'R' }
    }
    return @($ct, $attr, $kind)
}

function Get-Long([string]$p) {
    if ($p.StartsWith('\\?\')) { return $p }
    return '\\?\' + $p
}

try {
    [void]$sb.Append('NOW').Append($tab).Append([DateTime]::UtcNow.ToFileTimeUtc()).Append("`n")
    $a = Get-Record (Get-Long $Anchor)
    [void]$sb.Append('ANCHOR').Append($tab).Append($a[0]).Append($tab).Append($a[1]).Append("`n")
    $top = Get-Long $Path
    $root = $top.TrimEnd('\')
    $stack = New-Object System.Collections.Stack
    $stack.Push('')
    $n = 0
    while ($stack.Count -gt 0) {
        $rel = [string]$stack.Pop()
        if ($rel -eq '') { $full = $top } else { $full = $root + '\' + $rel }
        $r = Get-Record $full
        [void]$sb.Append('E').Append($tab).Append($r[0]).Append($tab).Append($r[1]).Append($tab).Append($r[2]).Append($tab).Append($rel).Append("`n")
        $n++
        if ($n -gt $Max) { exit 2 }
        if (($r[1] -band $dirFlag) -and -not ($r[1] -band $reparseFlag)) {
            foreach ($child in [System.IO.Directory]::EnumerateFileSystemEntries($full)) {
                $name = [System.IO.Path]::GetFileName($child)
                if ($rel -eq '') { $stack.Push($name) } else { $stack.Push($rel + '\' + $name) }
            }
        }
    }
    [void]$sb.Append('END').Append($tab).Append($n).Append("`n")
    [Console]::Out.Write($sb.ToString())
    exit 0
} catch {
    $msg = ($_.Exception.Message -replace '[\r\n\t]+', ' ')
    [Console]::Out.Write('ERR' + $tab + $msg + "`n")
    exit 3
}
