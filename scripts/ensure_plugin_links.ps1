# Restore Flutter's per-platform plugin link directories without Developer Mode.
#
# Flutter syncs a link per native plugin under
#   windows/flutter/ephemeral/.plugin_symlinks
#   linux/flutter/ephemeral/.plugin_symlinks
# on EVERY build - including a Windows-only build - and creating a symlink
# needs either Developer Mode or an elevated shell. Directory junctions need no
# privilege, and Dart's Link.existsSync() returns true for a junction, so
# Flutter sees the link as present and skips recreating it.
#
# Run this when a build fails with:
#   Building with plugins requires symlink support.
# which happens after `flutter pub get` forces the link directories to be
# rebuilt.
param([string]$Project = 'D:\mujian')

$dep = Join-Path $Project '.flutter-plugins-dependencies'
if (-not (Test-Path $dep)) { throw "missing $dep - run flutter pub get first" }

$json = Get-Content $dep -Raw | ConvertFrom-Json

$targets = @(
    @{ Key = 'windows'; Dir = 'windows\flutter\ephemeral\.plugin_symlinks' },
    @{ Key = 'linux';   Dir = 'linux\flutter\ephemeral\.plugin_symlinks' }
)

foreach ($t in $targets) {
    $links = Join-Path $Project $t.Dir
    New-Item -ItemType Directory -Force -Path $links | Out-Null
    $plugins = @($json.plugins.($t.Key))
    $made = 0
    foreach ($p in $plugins) {
        $dest = Join-Path $links $p.name
        if (Test-Path $dest) { continue }
        if (-not (Test-Path $p.path)) { Write-Warning "missing target for $($p.name): $($p.path)"; continue }
        New-Item -ItemType Junction -Path $dest -Target $p.path | Out-Null
        $made++
    }
    "{0}: {1} created, {2} total" -f $t.Key, $made, $plugins.Count
}
