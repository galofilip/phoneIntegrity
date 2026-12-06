#Requires -Version 5.1
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Invoke-AdbRoot {
    param([Parameter(Mandatory)][string]$Script)
    $clean = $Script -replace "`r", ""
    return ($clean | adb shell su 2>&1)
}

function Ensure-AdbInstalled {
    $adbCmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($adbCmd) {
        return
    }

    $candidateDirs = @(
        "$env:LOCALAPPDATA\Android\platform-tools",
        "$env:LOCALAPPDATA\Android\Sdk\platform-tools",
        "C:\platform-tools"
    )

    foreach ($dir in $candidateDirs) {
        if (Test-Path "$dir\adb.exe") {
            $env:PATH = "$dir;$env:PATH"
            Write-Host "[INFO] Found ADB at $dir and added it to PATH." -ForegroundColor Cyan
            return
        }
    }

    Write-Host "[INFO] ADB not found. Downloading official Google Android Platform Tools..." -ForegroundColor Cyan
    $installRoot = "$env:LOCALAPPDATA\Android"
    $platformToolsDir = "$installRoot\platform-tools"
    $zipPath = "$env:TEMP\platform-tools-latest-windows.zip"

    try {
        New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
        Invoke-WebRequest -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zipPath -UseBasicParsing
        if (Test-Path $platformToolsDir) {
            Remove-Item $platformToolsDir -Recurse -Force
        }
        Expand-Archive -Path $zipPath -DestinationPath $installRoot -Force
        Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

        $env:PATH = "$platformToolsDir;$env:PATH"
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($userPath -notlike "*$platformToolsDir*") {
            $newUserPath = if ([string]::IsNullOrWhiteSpace($userPath)) { $platformToolsDir } else { "$userPath;$platformToolsDir" }
            [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
        }

        if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
            throw "adb.exe was not found after extraction."
        }
        Write-Host "[INFO] ADB installed successfully to $platformToolsDir." -ForegroundColor Green
    } catch {
        Write-Host "[FAIL] Could not install ADB automatically: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

function Test-DeviceRoot {
    $state = (adb get-state 2>&1) -join ""
    if ($state.Trim() -ne "device") {
        Write-Host "[FAIL] No authorized Android device detected over ADB (status: '$($state.Trim())'). Check USB cable and USB Debugging." -ForegroundColor Red
        exit 1
    }

    $idOut = (Invoke-AdbRoot "id") -join "`n"
    if ($idOut -notmatch "uid=0\(") {
        Write-Host "[FAIL] Root (su) access was denied or unavailable. Check Magisk superuser permissions." -ForegroundColor Red
        exit 1
    }
}

function Invoke-IntegrityDiagnostics {
    $issues = [System.Collections.Generic.List[object]]::new()
    $leafExpiry = ""

    $diagScript = @'
TS_MOD="/data/adb/modules/tricky_store"
TS_DIR="/data/adb/tricky_store"
PIF="/data/adb/pif.prop"

if [ ! -d "$TS_MOD" ]; then
  echo "ISSUE|TS_MOD_MISSING|TrickyStore module folder is missing ($TS_MOD)"
else
  [ -f "$TS_MOD/disable" ] && echo "ISSUE|TS_DISABLED|TrickyStore module is disabled in Magisk"
  if [ -L "$TS_MOD/action.sh" ] || [ -L "$TS_MOD/banner.png" ] || [ -L "$TS_MOD/webroot" ]; then
    echo "ISSUE|TS_TAMPERED|TrickyStore module files were modified by an addon (triggers verify1 tamper check)"
  fi
fi

KPID=$(pidof keystore2)
if [ -z "$KPID" ]; then
  echo "ISSUE|KEYSTORE_MISSING|keystore2 process is not running"
elif ! grep -q "libtricky_store.so" "/proc/$KPID/maps" 2>/dev/null; then
  echo "ISSUE|TS_NOT_INJECTED|libtricky_store.so is not injected into keystore2 (TrickyStore daemon not running)"
fi

if [ -f "$TS_DIR/tee_status" ] && ! grep -q "teeBroken=false" "$TS_DIR/tee_status" 2>/dev/null; then
  echo "ISSUE|TEE_BROKEN|tee_status does not report teeBroken=false"
fi

if [ ! -f "$TS_DIR/keybox.xml" ]; then
  echo "ISSUE|KB_MISSING|keybox.xml is missing from /data/adb/tricky_store/"
else
  PERM=$(stat -c "%a" "$TS_DIR/keybox.xml" 2>/dev/null)
  [ "$PERM" = "644" ] || echo "ISSUE|KB_PERM|keybox.xml permissions are $PERM instead of 644"
  grep -q "BEGIN EC PRIVATE KEY" "$TS_DIR/keybox.xml" || echo "ISSUE|KB_FORMAT|keybox.xml private key is not in SEC1 'BEGIN EC PRIVATE KEY' format"
fi

if [ ! -f "$TS_DIR/target.txt" ]; then
  echo "ISSUE|TARGET_MISSING|target.txt is missing from /data/adb/tricky_store/"
else
  grep -q "!" "$TS_DIR/target.txt" && echo "ISSUE|TARGET_BANG|target.txt contains '!' suffixes (forces broken-TEE fallback mode)"
  for pkg in com.google.android.gms com.android.vending com.google.android.gsf; do
    if ! grep -qx "$pkg" "$TS_DIR/target.txt"; then
      echo "ISSUE|TARGET_PKGS|target.txt is missing core Google package '$pkg'"
      break
    fi
  done
fi

if [ ! -f "$PIF" ]; then
  echo "ISSUE|PIF_MISSING|/data/adb/pif.prop is missing"
else
  grep -q "^spoofProvider=false" "$PIF" 2>/dev/null || echo "ISSUE|PIF_SPOOF_PROVIDER|spoofProvider is not set to false in /data/adb/pif.prop"
  PIF_PATCH=$(grep "^SECURITY_PATCH=" "$PIF" 2>/dev/null | cut -d= -f2 | tr -d '\r')
  TS_PATCH=$(grep -v "^#" "$TS_DIR/security_patch.txt" 2>/dev/null | grep -v "^$" | head -n 1 | cut -d= -f2 | tr -d '\r')
  if [ -n "$PIF_PATCH" ] && [ "$PIF_PATCH" != "$TS_PATCH" ]; then
    echo "ISSUE|PATCH_MISMATCH|security_patch.txt ('$TS_PATCH') does not match pif.prop SECURITY_PATCH ('$PIF_PATCH')"
  fi
fi

echo "===KEYBOX_XML==="
cat "$TS_DIR/keybox.xml" 2>/dev/null
'@

    $raw = Invoke-AdbRoot $diagScript
    $joined = $raw -join "`n"

    foreach ($line in $raw) {
        if ($line -match "^ISSUE\|([^|]+)\|(.+)$") {
            $issues.Add([PSCustomObject]@{
                Code    = $Matches[1]
                Message = $Matches[2]
            })
        }
    }

    $hasKeyboxFile = -not ($issues | Where-Object { $_.Code -eq "KB_MISSING" })
    if ($hasKeyboxFile -and ($joined -match "===KEYBOX_XML===")) {
        $xmlText = ($joined -split "===KEYBOX_XML===")[1].Trim()
        if ($xmlText) {
            try {
                $xml = [xml]$xmlText
                $crl = (Invoke-WebRequest -Uri "https://android.googleapis.com/attestation/status" -UseBasicParsing).Content | ConvertFrom-Json
                $nodes = $xml.SelectNodes("//Certificate")
                if ($nodes.Count -eq 0) {
                    $issues.Add([PSCustomObject]@{ Code = "KB_CERT_INVALID"; Message = "keybox.xml contains 0 certificates" })
                }
                $i = 1
                foreach ($node in $nodes) {
                    $b64 = ($node.InnerText -replace '-----BEGIN CERTIFICATE-----|-----END CERTIFICATE-----|\s', '')
                    $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($b64))
                    $serial = $cert.SerialNumber.ToLower().TrimStart('0')
                    if ($i -eq 1) { $leafExpiry = $cert.NotAfter }
                    if ((Get-Date) -lt $cert.NotBefore -or (Get-Date) -gt $cert.NotAfter) {
                        $issues.Add([PSCustomObject]@{
                            Code    = "KB_CERT_INVALID"
                            Message = "keybox.xml Certificate #$i is expired or not yet valid ($($cert.NotBefore.ToString('yyyy-MM-dd')) -> $($cert.NotAfter.ToString('yyyy-MM-dd')))"
                        })
                        break
                    }
                    if ($crl.entries.PSObject.Properties.Name -contains $serial) {
                        $issues.Add([PSCustomObject]@{
                            Code    = "KB_CERT_INVALID"
                            Message = "keybox.xml Certificate #$i is REVOKED on Google's attestation revocation list"
                        })
                        break
                    }
                    $i++
                }
            } catch {
                $issues.Add([PSCustomObject]@{
                    Code    = "KB_CERT_INVALID"
                    Message = "Could not parse keybox.xml or check Google revocation list: $($_.Exception.Message)"
                })
            }
        }
    }

    return [PSCustomObject]@{
        Issues     = $issues
        LeafExpiry = $leafExpiry
    }
}

function Save-Snapshot {
    $snapScript = @'
SNAP="/data/local/tmp/pif_autofix_snap"
rm -rf "$SNAP"
mkdir -p "$SNAP/tricky_store" "$SNAP/mod_tricky_store"

[ -f /data/adb/pif.prop ] && cp -a /data/adb/pif.prop "$SNAP/pif.prop"
for f in keybox.xml target.txt security_patch.txt; do
  [ -f "/data/adb/tricky_store/$f" ] && cp -a "/data/adb/tricky_store/$f" "$SNAP/tricky_store/$f"
done

TS_MOD="/data/adb/modules/tricky_store"
if [ -d "$TS_MOD" ]; then
  [ -f "$TS_MOD/module.prop" ] && cp -a "$TS_MOD/module.prop" "$SNAP/mod_tricky_store/module.prop"
  [ -f "$TS_MOD/disable" ] && touch "$SNAP/mod_tricky_store/had_disable"
  for link in action.sh banner.png webroot; do
    [ -L "$TS_MOD/$link" ] && readlink "$TS_MOD/$link" > "$SNAP/mod_tricky_store/${link}.link"
  done
fi
echo "SNAP_OK"
'@
    $out = (Invoke-AdbRoot $snapScript) -join "`n"
    if ($out -notmatch "SNAP_OK") {
        Write-Host "[FAIL] Could not create pre-fix backup snapshot on device." -ForegroundColor Red
        exit 1
    }
}

function Restore-Snapshot {
    $restoreScript = @'
SNAP="/data/local/tmp/pif_autofix_snap"
[ -d "$SNAP" ] || exit 0

if [ -f "$SNAP/pif.prop" ]; then
  cp -a "$SNAP/pif.prop" /data/adb/pif.prop
else
  rm -f /data/adb/pif.prop
fi

for f in keybox.xml target.txt security_patch.txt; do
  if [ -f "$SNAP/tricky_store/$f" ]; then
    cp -a "$SNAP/tricky_store/$f" "/data/adb/tricky_store/$f"
  else
    rm -f "/data/adb/tricky_store/$f"
  fi
done

TS_MOD="/data/adb/modules/tricky_store"
if [ -d "$TS_MOD" ]; then
  [ -f "$SNAP/mod_tricky_store/module.prop" ] && cp -a "$SNAP/mod_tricky_store/module.prop" "$TS_MOD/module.prop"
  if [ -f "$SNAP/mod_tricky_store/had_disable" ]; then
    touch "$TS_MOD/disable"
  else
    rm -f "$TS_MOD/disable"
  fi
  for link in action.sh banner.png webroot; do
    rm -f "$TS_MOD/$link"
    if [ -f "$SNAP/mod_tricky_store/${link}.link" ]; then
      ln -s "$(cat "$SNAP/mod_tricky_store/${link}.link")" "$TS_MOD/$link"
    fi
  done
fi

rm -rf "$SNAP"
killall com.google.android.gms.unstable 2>/dev/null
echo "RESTORE_OK"
'@
    Invoke-AdbRoot $restoreScript | Out-Null
}

function Clear-Snapshot {
    Invoke-AdbRoot "rm -rf /data/local/tmp/pif_autofix_snap" | Out-Null
}

# --- Main Execution ---
Ensure-AdbInstalled
Test-DeviceRoot

Write-Host "[INFO] Running Play Integrity & TrickyStore diagnostics..." -ForegroundColor Cyan
$initial = Invoke-IntegrityDiagnostics

if ($initial.Issues.Count -eq 0) {
    Write-Host "SUCCESS: Everything is properly configured and active (Keybox valid until $($initial.LeafExpiry))." -ForegroundColor Green
    exit 0
}

Write-Host "[WARN] Found $($initial.Issues.Count) problem(s). Creating backup snapshot and attempting fixes..." -ForegroundColor Yellow
Save-Snapshot

$codes = $initial.Issues | ForEach-Object { $_.Code } | Select-Object -Unique
$attemptedFixes = [System.Collections.Generic.List[object]]::new()

# 1. Fetch initial pif.prop if missing
if ($codes -contains "PIF_MISSING") {
    $pifFetchOut = (Invoke-AdbRoot @'
if [ -f /data/adb/modules/playintegrityfix/action.sh ]; then
  sh /data/adb/modules/playintegrityfix/action.sh >/dev/null 2>&1
  echo "PIF_FETCHED=1"
else
  echo "PIF_FETCHED=0"
fi
'@) -join "`n"
    $fixDesc = if ($pifFetchOut -match "PIF_FETCHED=1") {
        "Ran Play Integrity Fix action.sh to download initial /data/adb/pif.prop"
    } else {
        "Checked for /data/adb/modules/playintegrityfix/action.sh (not found)"
    }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "PIF_MISSING" }).Message
        Fix     = $fixDesc
    })
}

# 2. Refresh keybox (before target.txt / security_patch.txt cleanup, in case TrickyBox overwrites them)
if ($codes -contains "KB_MISSING" -or $codes -contains "KB_FORMAT" -or $codes -contains "KB_CERT_INVALID") {
    $kbOut = (Invoke-AdbRoot @'
TB_ACT=""
for mp in /data/adb/modules/*/module.prop; do
  if grep -qiE "^id=.*tricky.*box" "$mp" 2>/dev/null; then
    MOD_DIR="${mp%/*}"
    [ -f "$MOD_DIR/action.sh" ] && TB_ACT="$MOD_DIR/action.sh"
    break
  fi
done

if [ -n "$TB_ACT" ]; then
  sh "$TB_ACT" >/dev/null 2>&1
  echo "FIX_METHOD=Triggered TrickyBox action.sh to fetch an updated keybox.xml"
elif [ -f /sdcard/tricky_backup/keybox.xml ]; then
  mkdir -p /data/adb/tricky_store
  cp /sdcard/tricky_backup/keybox.xml /data/adb/tricky_store/keybox.xml
  chmod 644 /data/adb/tricky_store/keybox.xml
  echo "FIX_METHOD=Restored keybox.xml from /sdcard/tricky_backup/keybox.xml"
else
  echo "FIX_METHOD=Checked for TrickyBox updater or /sdcard/tricky_backup/keybox.xml (none available)"
fi
'@) -join "`n"

    $method = if ($kbOut -match "FIX_METHOD=(.+)") { $Matches[1].Trim() } else { "Attempted keybox refresh" }
    $kbProblems = ($initial.Issues | Where-Object { $_.Code -in @("KB_MISSING", "KB_FORMAT", "KB_CERT_INVALID") } | ForEach-Object { $_.Message }) -join "; "
    $attemptedFixes.Add([PSCustomObject]@{ Problem = $kbProblems; Fix = $method })
}

# 3. Fix TrickyStore disabled / tampered state
if ($codes -contains "TS_DISABLED") {
    Invoke-AdbRoot "rm -f /data/adb/modules/tricky_store/disable" | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "TS_DISABLED" }).Message
        Fix     = "Removed /data/adb/modules/tricky_store/disable to re-enable TrickyStore"
    })
}

if ($codes -contains "TS_TAMPERED") {
    Invoke-AdbRoot @'
TS_MOD="/data/adb/modules/tricky_store"
for link in action.sh banner.png webroot; do
  [ -L "$TS_MOD/$link" ] && rm -f "$TS_MOD/$link"
done
chmod 644 "$TS_MOD/module.prop"
'@ | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "TS_TAMPERED" }).Message
        Fix     = "Removed addon symlinks from /data/adb/modules/tricky_store/"
    })
}

# 4. Fix PIF spoofProvider=false (always re-check in case pif.prop was just fetched in step 1)
$spFixOut = (Invoke-AdbRoot @'
PIF="/data/adb/pif.prop"
if [ -f "$PIF" ] && ! grep -q "^spoofProvider=false" "$PIF" 2>/dev/null; then
  if grep -q "^spoofProvider=" "$PIF" 2>/dev/null; then
    sed -i 's/^spoofProvider=.*/spoofProvider=false/' "$PIF"
  else
    echo "spoofProvider=false" >> "$PIF"
  fi
  echo "SP_CHANGED=1"
else
  echo "SP_CHANGED=0"
fi
'@) -join "`n"

if (($codes -contains "PIF_SPOOF_PROVIDER") -or ($spFixOut -match "SP_CHANGED=1")) {
    $spProb = ($initial.Issues | Where-Object { $_.Code -eq "PIF_SPOOF_PROVIDER" }).Message
    if (-not $spProb) { $spProb = "spoofProvider defaulted to true in newly fetched /data/adb/pif.prop" }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $spProb
        Fix     = "Set spoofProvider=false in /data/adb/pif.prop"
    })
}

# 5. Fix target.txt (always re-check in case TrickyBox rewrote it in step 2)
$targetFixOut = (Invoke-AdbRoot @'
TS_DIR="/data/adb/tricky_store"
mkdir -p "$TS_DIR"
CHANGED=0
if [ ! -f "$TS_DIR/target.txt" ]; then
  printf "com.google.android.gms\ncom.android.vending\ncom.android.gsf\n" > "$TS_DIR/target.txt"
  CHANGED=1
else
  if grep -q "!" "$TS_DIR/target.txt"; then
    sed -i 's/!//g' "$TS_DIR/target.txt"
    CHANGED=1
  fi
  for pkg in com.google.android.gms com.android.vending com.google.android.gsf; do
    if ! grep -qx "$pkg" "$TS_DIR/target.txt"; then
      echo "$pkg" >> "$TS_DIR/target.txt"
      CHANGED=1
    fi
  done
fi
echo "TARGET_CHANGED=$CHANGED"
'@) -join "`n"

if (($codes -contains "TARGET_MISSING" -or $codes -contains "TARGET_BANG" -or $codes -contains "TARGET_PKGS") -or ($targetFixOut -match "TARGET_CHANGED=1")) {
    $tProb = ($initial.Issues | Where-Object { $_.Code -in @("TARGET_MISSING", "TARGET_BANG", "TARGET_PKGS") } | ForEach-Object { $_.Message }) -join "; "
    if (-not $tProb) { $tProb = "target.txt was modified during keybox update" }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $tProb
        Fix     = "Cleaned '!' flags and ensured com.google.android.gms, com.android.vending, and com.android.gsf are in target.txt"
    })
}

# 6. Fix security_patch.txt mismatch (always re-check in case pif.prop or keybox was updated)
$patchFixOut = (Invoke-AdbRoot @'
PIF="/data/adb/pif.prop"
TS_DIR="/data/adb/tricky_store"
PIF_PATCH=$(grep "^SECURITY_PATCH=" "$PIF" 2>/dev/null | cut -d= -f2 | tr -d '\r')
TS_PATCH=$(grep -v "^#" "$TS_DIR/security_patch.txt" 2>/dev/null | grep -v "^$" | head -n 1 | cut -d= -f2 | tr -d '\r')
if [ -n "$PIF_PATCH" ] && [ "$PIF_PATCH" != "$TS_PATCH" ]; then
  echo "$PIF_PATCH" > "$TS_DIR/security_patch.txt"
  echo "PATCH_CHANGED=1"
else
  echo "PATCH_CHANGED=0"
fi
'@) -join "`n"

if (($codes -contains "PATCH_MISMATCH") -or ($patchFixOut -match "PATCH_CHANGED=1")) {
    $pProb = ($initial.Issues | Where-Object { $_.Code -eq "PATCH_MISMATCH" }).Message
    if (-not $pProb) { $pProb = "security_patch.txt did not match pif.prop SECURITY_PATCH" }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $pProb
        Fix     = "Synced /data/adb/tricky_store/security_patch.txt with SECURITY_PATCH in /data/adb/pif.prop"
    })
}

# 7. Fix keybox.xml permissions
if ($codes -contains "KB_PERM") {
    Invoke-AdbRoot "[ -f /data/adb/tricky_store/keybox.xml ] && chmod 644 /data/adb/tricky_store/keybox.xml" | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "KB_PERM" }).Message
        Fix     = "Set /data/adb/tricky_store/keybox.xml permissions to 644"
    })
}

# 8. Start TrickyStore daemon if not injected into keystore2
if ($codes -contains "TS_NOT_INJECTED" -or $codes -contains "TS_TAMPERED" -or $codes -contains "TS_DISABLED") {
    Invoke-AdbRoot @'
KPID=$(pidof keystore2)
if [ -n "$KPID" ] && ! grep -q "libtricky_store.so" "/proc/$KPID/maps" 2>/dev/null; then
  sh /data/adb/modules/tricky_store/service.sh >/dev/null 2>&1 &
  sleep 3
fi
'@ | Out-Null
    if ($codes -contains "TS_NOT_INJECTED") {
        $attemptedFixes.Add([PSCustomObject]@{
            Problem = ($initial.Issues | Where-Object { $_.Code -eq "TS_NOT_INJECTED" }).Message
            Fix     = "Started /data/adb/modules/tricky_store/service.sh to inject libtricky_store.so into keystore2"
        })
    }
}

# Restart DroidGuard so Play Services picks up changes
Invoke-AdbRoot "killall com.google.android.gms.unstable 2>/dev/null" | Out-Null
Start-Sleep -Seconds 2

# --- Post-Fix Verification ---
$after = Invoke-IntegrityDiagnostics

if ($after.Issues.Count -eq 0) {
    Clear-Snapshot
    Write-Host "`nSUCCESS: All detected issues were fixed automatically (Keybox valid until $($after.LeafExpiry)):" -ForegroundColor Green
    foreach ($item in $attemptedFixes) {
        Write-Host " - Problem: $($item.Problem)" -ForegroundColor Yellow
        Write-Host "   Fixed by: $($item.Fix)" -ForegroundColor Cyan
    }
    exit 0
} else {
    Write-Host "`nFAIL: Automatic fixes did not resolve all problems. Reverting all changes..." -ForegroundColor Red
    Restore-Snapshot
    Write-Host "All changes have been undone (original files restored)." -ForegroundColor Yellow

    if ($attemptedFixes.Count -gt 0) {
        Write-Host "`nAttempted fixes that did not solve the issue:" -ForegroundColor Yellow
        foreach ($item in $attemptedFixes) {
            Write-Host " - Problem: $($item.Problem)" -ForegroundColor Gray
            Write-Host "   Tried:   $($item.Fix)" -ForegroundColor Gray
        }
    }

    Write-Host "`nRemaining unresolved problem(s):" -ForegroundColor Red
    foreach ($rem in $after.Issues) {
        Write-Host " - $($rem.Message)" -ForegroundColor Red
    }
    exit 1
}